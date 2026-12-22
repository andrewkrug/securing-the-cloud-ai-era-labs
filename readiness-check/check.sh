#!/bin/bash
# Day 1 readiness check. Reads your account and changes nothing. Takes under a minute.
# If every line passes and you can answer the questions in README.md, skip the Day 1
# set-up labs (1 to 4) and start at lab 5.
set -uo pipefail
export AWS_PAGER=""
pass=0; fail=0
ok()  { printf '  \033[32mPASS\033[0m  %s\n' "$1"; pass=$((pass+1)); }
note() { printf '  \033[33mNOTE\033[0m  %s\n        %s\n' "$1" "$2"; }
bad() { printf '  \033[31mFAIL\033[0m  %s\n        %s\n' "$1" "$2"; fail=$((fail+1)); }

echo "Readiness check"
if ! who=$(aws sts get-caller-identity --output json 2>/dev/null); then
    bad "The AWS CLI can call AWS" "Set up command line access first (lab 3)."
    exit 1
fi
ok "The AWS CLI can call AWS"
arn=$(jq -r .Arn <<<"$who")

case "$arn" in
    *:root) bad "Not signed in as the root user" "Use an IAM role or Identity Center user, never root (lab 2)." ;;
    *)      ok  "Not signed in as the root user" ;;
esac

key=$(aws configure get aws_access_key_id 2>/dev/null || true)
if [[ -n "${AWS_SESSION_TOKEN:-}" || -n "${AWS_CONTAINER_CREDENTIALS_FULL_URI:-}" || "$key" == ASIA* || -z "$key" ]]; then
    ok "Short-lived credentials (no long-lived key in your CLI config)"
else
    bad "Short-lived credentials" "Your CLI uses a long-lived key ($(cut -c1-4 <<<"$key")...). Use aws-vault, CloudShell or 'aws sso login' (lab 3)."
fi

region=${AWS_REGION:-${AWS_DEFAULT_REGION:-$(aws configure get region 2>/dev/null)}}
if [[ -n "$region" ]]; then ok "A default Region is set ($region)"; else bad "A default Region is set" "Set AWS_REGION, for example us-west-2."; fi

if summary=$(aws iam get-account-summary --output json 2>/dev/null); then
    [[ $(jq .SummaryMap.AccountMFAEnabled <<<"$summary") == 1 ]] \
        && ok "The root user has MFA" \
        || note "The root user has no MFA" "In your own account, add it in the console (lab 2). In a class account the platform holds root, so you can ignore this."
    [[ $(jq .SummaryMap.AccountAccessKeysPresent <<<"$summary") == 0 ]] \
        && ok "The root user has no access keys" \
        || bad "The root user has no access keys" "Delete them in the console, under Security credentials."
else
    bad "Can read the IAM account summary" "Use a role with at least read-only access."
fi

users=$(aws iam generate-credential-report >/dev/null 2>&1; sleep 3; aws iam get-credential-report --query Content --output text 2>/dev/null | base64 -d 2>/dev/null)
if [[ -n "$users" ]]; then
    nomfa=$(awk -F, 'NR>1 && $1!="<root_account>" && $4=="true" && $8=="false" {print $1}' <<<"$users" | paste -sd, -)
    [[ -z "$nomfa" ]] && ok "Every user who can sign in has MFA" || bad "Every user who can sign in has MFA" "No MFA: $nomfa"
fi

alarms=$(aws cloudwatch describe-alarms --region us-east-1 --query "length(MetricAlarms[?Namespace=='AWS/Billing'])" --output text 2>/dev/null || echo 0)
budgets=$(aws budgets describe-budgets --account-id "$(jq -r .Account <<<"$who")" --query 'length(Budgets)' --output text 2>/dev/null || echo 0)
if [[ "${alarms:-0}" != 0 && "$alarms" != None ]] || [[ "${budgets:-0}" != 0 && "$budgets" != None ]]; then
    ok "A billing alarm or budget exists"
else
    bad "A billing alarm or budget exists" "Set one up so a mistake can't run up a bill (lab 4)."
fi

echo
echo "$pass passed, $fail failed."
[[ $fail == 0 ]] && echo "Ready: answer the questions in README.md, then start at lab 5." \
                 || echo "Do the labs named above before Day 2, or ask the instructor."
