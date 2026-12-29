#!/bin/bash
# Put the class app back to its starting state between labs. One command:
#
#   ./reset.sh        asks first
#   ./reset.sh -y     does not ask
#
# Replaces both practice servers with fresh ones from the pinned older image (so every patch is waiting
# again), clears the runs, approvals and history from the table, and restarts the app and the gateway
# (which empties the gateway's token budget). The network, the image, the keys and your settings stay.
# Signals (Grafana) keep their data; pass --signals to empty them too.
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
source ./config.env
source ./bin/lib.sh

start=$(date +%s)
assume_yes=""; signals=""
for arg in "$@"; do
  case "$arg" in -y) assume_yes=1 ;; --signals) signals=1 ;; *) echo "Unknown option: $arg" >&2; exit 1 ;; esac
done
need aws
need python3
ensure_tofu

account=$(aws sts get-caller-identity --query Account --output text)
echo "Account: $account   Region: $AWS_REGION   App: $APP_NAME"
if [ -z "$assume_yes" ]; then
  read -r -p "Replace both practice servers and delete every run? [y/N] " answer
  [ "$answer" = "y" ] || [ "$answer" = "Y" ] || { echo "Stopped."; exit 1; }
fi

! nothing_deployed || { echo "Nothing deployed yet (no state bucket s3://$STATE_BUCKET): run ./deploy.sh first." >&2; exit 1; }
tofu_init
image=$(tf output -raw image 2>/dev/null || true)
arch=$(tf output -raw cpu_architecture 2>/dev/null || true)
deployed_path=$(tf output -raw model_path 2>/dev/null || echo direct)
# Only the two servers are touched (-target), with the settings of the last deploy (not today's
# environment), so a fixed server comes back fixed.
[ -f "$LAST_DEPLOY" ] || { echo "No record of the last deploy's settings. Run ./deploy.sh first." >&2; exit 1; }
[ -n "$image" ] || { echo "No deployed image found. Run ./deploy.sh first." >&2; exit 1; }

step "Replacing the practice servers (about 2 minutes, then 2 more before Systems Manager sees them)"
log=$(mktemp)
if ! tf apply -input=false -auto-approve -no-color -var-file="$LAST_DEPLOY" -var image="$image" -var cpu_architecture="$arch" \
  -target='aws_instance.server["web-1"]' -target='aws_instance.server["worker-1"]' \
  -replace='aws_instance.server["web-1"]' -replace='aws_instance.server["worker-1"]' >"$log" 2>&1; then
  tail -30 "$log" >&2; rm -f "$log"; exit 1
fi
grep -E "^Apply complete" "$log" || true; rm -f "$log"

step "Deleting runs, approvals and history"
python3 - "$APP_NAME" "$AWS_REGION" <<'EOF'
import json, subprocess, sys
table, region = sys.argv[1], sys.argv[2]
def aws(*args):
    return json.loads(subprocess.run(["aws", "dynamodb", *args, "--region", region, "--output", "json"],
                                     capture_output=True, text=True, check=True).stdout or "{}")
keys, start = [], None
while True:
    page = aws("scan", "--table-name", table, "--projection-expression", "pk, sk", *(["--exclusive-start-key", json.dumps(start)] if start else []))
    keys += page.get("Items", [])
    start = page.get("LastEvaluatedKey")
    if not start:
        break
for i in range(0, len(keys), 25):
    items = {table: [{"DeleteRequest": {"Key": k}} for k in keys[i:i + 25]]}
    aws("batch-write-item", "--request-items", json.dumps(items))
print(f"Deleted {len(keys)} items.")
EOF

step "Restarting the app and the gateway"
services=("$APP_NAME")
[ "$deployed_path" = "direct" ] || services+=("$APP_NAME-gateway")
[ -z "$signals" ] || services+=("$APP_NAME-signals")
for s in "${services[@]}"; do
  aws ecs update-service --cluster "$APP_NAME" --service "$s" --force-new-deployment --query service.serviceName --output text
done
aws ecs wait services-stable --cluster "$APP_NAME" --services "${services[@]}"

elapsed=$(( $(date +%s) - start ))
echo
echo "Reset in $((elapsed / 60)) min $((elapsed % 60)) s. The app runs in a new container: restart ./tunnel.sh."
