#!/bin/bash
# Remove everything deploy.sh created, including the saved model key and, last, the bucket that holds
# OpenTofu's state. One command:
#
#   ./destroy.sh        asks first
#   ./destroy.sh -y     does not ask
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
source ./config.env
source ./bin/lib.sh

start=$(date +%s)
assume_yes=""; [ "${1:-}" != "-y" ] || assume_yes=1
need aws
need python3
ensure_tofu

account=$(aws sts get-caller-identity --query Account --output text)
echo "Account: $account   Region: $AWS_REGION   App: $APP_NAME"
if [ "${1:-}" != "-y" ]; then
  read -r -p "Remove the app, the practice servers and all their data from this account? [y/N] " answer
  [ "$answer" = "y" ] || [ "$answer" = "Y" ] || { echo "Stopped."; exit 1; }
fi

./bin/waf.sh down
if nothing_deployed; then
  echo "No state bucket (s3://$STATE_BUCKET): nothing was deployed with OpenTofu here, or it was removed already."
else
  tofu_init
  step "Removing the app, servers and network (about 3 minutes)"
  tofu_destroy -var image=""
fi

step "Removing the saved keys"
for p in model-api-key gateway-app-key; do
  aws ssm delete-parameter --region "$AWS_REGION" --name "/$APP_NAME/$p" 2>/dev/null && echo "Removed /$APP_NAME/$p" || true
done

remove_state_bucket

elapsed=$(( $(date +%s) - start ))
echo
echo "Removed in $((elapsed / 60)) min $((elapsed % 60)) s."
