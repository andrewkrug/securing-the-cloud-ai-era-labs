#!/bin/bash
# AWS WAF on the private load balancer in front of the gateway (MODEL_PATH=waf). deploy.sh and
# destroy.sh call this; you don't need to.
#
#   bin/waf.sh up      make (or update) the web ACL with the AI Security rules, and attach it
#   bin/waf.sh down    detach and delete it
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

case "${1:-}" in
  up)
    target=$(tf output -json waf_target)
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
    id=$(acl_id)
    if [ "$id" = "None" ] || [ -z "$id" ]; then
      arn=$(aws wafv2 create-web-acl --scope REGIONAL --name "$name" --default-action Allow={} \
        --visibility-config "$vis" --rules "$rules" --query Summary.ARN --output text) || {
        echo "Could not make the web ACL. If the error mentions AWSManagedRulesAISecurityRuleSet, update the AWS CLI (CloudShell has a new one)." >&2; exit 1; }
    else
      token=$(aws wafv2 get-web-acl --scope REGIONAL --name "$name" --id "$id" --query LockToken --output text)
      aws wafv2 update-web-acl --scope REGIONAL --name "$name" --id "$id" --lock-token "$token" \
        --default-action Allow={} --visibility-config "$vis" --rules "$rules" >/dev/null
      arn=$(aws wafv2 get-web-acl --scope REGIONAL --name "$name" --id "$id" --query WebACL.ARN --output text)
    fi
    # A new web ACL can take a few seconds before it can be attached.
    for _ in 1 2 3 4 5 6; do
      aws wafv2 associate-web-acl --web-acl-arn "$arn" --resource-arn "$alb" >/dev/null 2>&1 && break
      sleep 5
    done
    aws wafv2 get-web-acl-for-resource --resource-arn "$alb" --query WebACL.Name --output text | grep -qx "$name"
    echo "AWS WAF: $name (AI Security rules) is attached to the gateway's load balancer."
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
  *) echo "Usage: bin/waf.sh up|down" >&2; exit 1 ;;
esac
