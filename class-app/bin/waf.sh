#!/bin/bash
# AWS WAF on the private load balancer in front of the gateway (MODEL_PATH=waf). deploy.sh and
# destroy.sh call this; you don't need to.
#
#   bin/waf.sh up          make (or update) the web ACL with the AI Security rules, and attach it
#   bin/waf.sh limit KB    how much of a request body WAF reads: 8 (the default), 16, 32, 48 or 64.
#                          Above 8 KB, AWS charges extra for each request with a body over 8 KB.
#   bin/waf.sh down        detach and delete it
#
# WAF_BODY_LIMIT (in KB, default 8) is the inspection limit that "up" sets.
#
# Made with the AWS CLI, not OpenTofu: the AWS provider can't set the rule group's Guardrails setting
# yet. Needs an AWS CLI from 2026-12 or later (CloudShell has one).
set -euo pipefail
cd "$(dirname "$0")/.."
HERE=$(pwd)
source ./config.env
source ./bin/lib.sh
ensure_tofu
name="$APP_NAME-model-path"

acl_id() {
  aws wafv2 list-web-acls --scope REGIONAL --query "WebACLs[?Name=='$name'].Id | [0]" --output text
}

body_limit() {  # the web ACL's association config for a body inspection limit in KB
  case "$1" in 8|16|32|48|64) ;; *) echo "The limit is 8, 16, 32, 48 or 64 (KB), not '$1'." >&2; exit 1 ;; esac
  echo "{\"RequestBody\":{\"APPLICATION_LOAD_BALANCER\":{\"DefaultSizeInspectionLimit\":\"KB_$1\"}}}"
}

case "${1:-}" in
  up)
    # deploy.sh has prepared OpenTofu already; run on its own (a new session), prepare it first.
    target=$(tf output -json waf_target 2>/dev/null) || { tofu_init >/dev/null; target=$(tf output -json waf_target); }
    alb=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["alb_arn"])' <<<"$target")
    role=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["guardrails_role_arn"])' <<<"$target")
    rules=$(python3 - "$role" "$APP_NAME" <<'EOF'
import json, sys
role, app = sys.argv[1], sys.argv[2]
print(json.dumps([{
    "Name": "ai-security", "Priority": 1, "OverrideAction": {"None": {}},
    "Statement": {"ManagedRuleGroupStatement": {
        "VendorName": "AWS", "Name": "AWSManagedRulesAISecurityRuleSet",
        # The prompt attack checks use Amazon Bedrock Guardrails, called by WAF with this role.
        "ManagedRuleGroupConfigs": [{"AWSManagedRulesAISecurityRuleSet": {"BedrockGuardrails": {"ProtectRequestOnly": {"RoleArn": role}}}}]}},
    "VisibilityConfig": {"CloudWatchMetricsEnabled": True, "MetricName": f"{app}-ai-security", "SampledRequestsEnabled": True}}]))
EOF
)
    vis="CloudWatchMetricsEnabled=true,MetricName=$name,SampledRequestsEnabled=true"
    assoc=$(body_limit "${WAF_BODY_LIMIT:-8}")
    id=$(acl_id)
    if [ "$id" = "None" ] || [ -z "$id" ]; then
      arn=$(aws wafv2 create-web-acl --scope REGIONAL --name "$name" --default-action Allow={} \
        --visibility-config "$vis" --rules "$rules" --association-config "$assoc" --query Summary.ARN --output text) || {
        echo "Could not make the web ACL. If the error mentions AWSManagedRulesAISecurityRuleSet, update the AWS CLI (CloudShell has a new one)." >&2; exit 1; }
    else
      token=$(aws wafv2 get-web-acl --scope REGIONAL --name "$name" --id "$id" --query LockToken --output text)
      aws wafv2 update-web-acl --scope REGIONAL --name "$name" --id "$id" --lock-token "$token" \
        --default-action Allow={} --visibility-config "$vis" --rules "$rules" --association-config "$assoc" >/dev/null
      arn=$(aws wafv2 get-web-acl --scope REGIONAL --name "$name" --id "$id" --query WebACL.ARN --output text)
    fi
    # A new web ACL (or a new load balancer) can take a minute or more before it can be attached.
    for i in $(seq 1 24); do
      err=$(aws wafv2 associate-web-acl --web-acl-arn "$arn" --resource-arn "$alb" 2>&1 >/dev/null) && break
      [ "$i" = 24 ] || sleep 5
    done
    aws wafv2 get-web-acl-for-resource --resource-arn "$alb" --query WebACL.Name --output text | grep -qx "$name" || {
      echo "Could not attach $name to the load balancer after 2 minutes: ${err:-unknown error}" >&2
      echo "Run bin/waf.sh up again in a minute (deploy.sh does nothing else after this step)." >&2; exit 1; }
    echo "AWS WAF: $name (AI Security rules) is attached to the gateway's load balancer."
    ;;
  limit)
    assoc=$(body_limit "${2:-}")
    id=$(acl_id)
    [ "$id" != "None" ] && [ -n "$id" ] || { echo "No web ACL $name: deploy with MODEL_PATH=waf first." >&2; exit 1; }
    acl=$(aws wafv2 get-web-acl --scope REGIONAL --name "$name" --id "$id" --output json)
    token=$(python3 -c 'import json,sys; print(json.load(sys.stdin)["LockToken"])' <<<"$acl")
    rules=$(python3 -c 'import json,sys; print(json.dumps(json.load(sys.stdin)["WebACL"]["Rules"]))' <<<"$acl")
    aws wafv2 update-web-acl --scope REGIONAL --name "$name" --id "$id" --lock-token "$token" --default-action Allow={} \
      --visibility-config "CloudWatchMetricsEnabled=true,MetricName=$name,SampledRequestsEnabled=true" \
      --rules "$rules" --association-config "$assoc" >/dev/null
    echo "AWS WAF: $name now reads the first $2 KB of each request body (takes effect in about 30 seconds)."
    ;;
  down)
    id=$(acl_id)
    [ "$id" != "None" ] && [ -n "$id" ] || exit 0
    arn=$(aws wafv2 get-web-acl --scope REGIONAL --name "$name" --id "$id" --query WebACL.ARN --output text)
    for res in $(aws wafv2 list-resources-for-web-acl --web-acl-arn "$arn" --resource-type APPLICATION_LOAD_BALANCER --query 'ResourceArns[]' --output text); do
      aws wafv2 disassociate-web-acl --resource-arn "$res"
    done
    for _ in 1 2 3 4 5 6; do
      token=$(aws wafv2 get-web-acl --scope REGIONAL --name "$name" --id "$id" --query LockToken --output text)
      aws wafv2 delete-web-acl --scope REGIONAL --name "$name" --id "$id" --lock-token "$token" 2>/dev/null && break
      sleep 5
    done
    echo "AWS WAF: removed $name."
    ;;
  *) echo "Usage: bin/waf.sh up | limit KB | down" >&2; exit 1 ;;
esac
