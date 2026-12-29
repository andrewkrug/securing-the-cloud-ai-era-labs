#!/bin/bash
# Show what ./deploy.sh would change in your account, and change nothing. One command:
#
#   ./plan.sh
#
# It runs OpenTofu's plan with the same settings deploy.sh uses (config.env and the environment), then
# lists each resource that would be created, changed, replaced or destroyed. Read it before every
# ./deploy.sh that changes infra/: a "replace" means the old resource is deleted and a new one made.
# OpenTofu's plan plays the part of a CloudFormation change set.
set -euo pipefail
cd "$(dirname "$0")"
HERE=$(pwd)
source ./config.env
source ./bin/lib.sh

need aws
need python3
ensure_tofu
! nothing_deployed || { echo "Nothing deployed yet (no state bucket s3://$STATE_BUCKET): run ./deploy.sh first." >&2; exit 1; }
tofu_init
image=$(tf output -raw image 2>/dev/null || true)
arch=$(tf output -raw cpu_architecture 2>/dev/null || true)
[ -n "$image" ] || { echo "Nothing deployed yet: run ./deploy.sh first." >&2; exit 1; }

planfile="$TF_DATA_DIR/review.tfplan"
step "Planning (nothing is changed)"
tofu_vars
tf plan -input=false -compact-warnings -no-color -out="$planfile" "${TOFU_VARS[@]}" \
  -var image="$image" -var cpu_architecture="$arch" >"$TF_DATA_DIR/review.log" 2>&1 || {
  tail -30 "$TF_DATA_DIR/review.log" >&2; exit 1; }
cp "$TF_DATA_DIR/review.log" "$HERE/infra/last-plan.txt"

step "What ./deploy.sh would change (full plan: infra/last-plan.txt)"
tf show -json "$planfile" | python3 -c '
import json, sys
plan = json.load(sys.stdin)
words = {("create",): "create", ("update",): "change", ("delete",): "DESTROY",
         ("delete", "create"): "REPLACE", ("create", "delete"): "REPLACE"}
rows = []
for rc in plan.get("resource_changes", []):
    actions = tuple(rc["change"]["actions"])
    if actions in (("no-op",), ("read",)):
        continue
    why = ""
    paths = rc["change"].get("replace_paths") or []
    if paths:
        why = "  (forced by: " + ", ".join(".".join(str(p) for p in path) for path in paths) + ")"
    rows.append((words.get(actions, "/".join(actions)), rc["address"], why))
if not rows:
    print("  No changes. The account already matches infra/.")
for word, address, why in rows:
    print(f"  {word:8} {address}{why}")
counts = {}
for word, _, _ in rows:
    counts[word] = counts.get(word, 0) + 1
if rows:
    print()
    print("  " + ", ".join(f"{n} to {w.lower()}" for w, n in counts.items()))
'
rm -f "$planfile"
if [ "$(app_image_tag)" != "${image##*:}" ]; then
  echo
  echo "  The app's code changed too: ./deploy.sh will build and push a new image, and restart the app."
fi
echo
echo "Nothing was changed. If this is what you expect, run ./deploy.sh"
