#!/bin/bash
# scan.sh TEMPLATE -- run every pre-deploy check on a CloudFormation template and print one summary.
# The gate passes only when all of these hold:
#   cfn-lint                no errors (warnings are shown, not gated)
#   Checkov                 no failed checks, except check IDs a person listed in accepted-findings.txt
#   Trivy                   no HIGH or CRITICAL misconfigurations (LOW and MEDIUM are shown, not gated)
#   Access Analyzer         validate-policy: no ERROR or SECURITY_WARNING findings on any policy
#                           check-no-new-access: each role policy grants nothing beyond approved/patch-writer-policy.json
#                           check-no-public-access: no bucket policy makes the bucket public
# Needs the tools from install-tools.sh (source /tmp/iac/bin/activate) and AWS credentials for Access Analyzer.
# The two Access Analyzer custom checks cost $0.002 per call.
set -uo pipefail

T=${1:?usage: ./scan.sh TEMPLATE}
[ -f "$T" ] || { echo "No such file: $T" >&2; exit 2; }
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=$(mktemp -d /tmp/scan.XXXX)
export TRIVY_CACHE_DIR=${TRIVY_CACHE_DIR:-/tmp/iac/trivy-cache}
fail=0
row() { printf '%-26s %-8s %s\n' "$1" "$2" "$3"; }
gate() { if [ "${1:-1}" = 0 ]; then echo PASS; else echo FAIL; fi; }

for tool in cfn-lint checkov trivy aws jq; do
  command -v $tool >/dev/null || { echo "$tool not found. Run: source /tmp/iac/bin/activate" >&2; exit 2; }
done

# Check IDs a person has accepted, one per line, with the reason after a #.
skips=$(grep -oE '^CKV2?_[A-Z0-9_]+' "$HERE/accepted-findings.txt" 2>/dev/null | paste -sd, -)

echo "== cfn-lint"
cfn-lint --format parseable "$T" > $OUT/cfnlint.txt; cat $OUT/cfnlint.txt
lint_err=$(grep -c ':E[0-9]' $OUT/cfnlint.txt); lint_warn=$(grep -c ':W[0-9]' $OUT/cfnlint.txt)

echo "== Checkov${skips:+ (accepted by a person: $skips)}"
checkov -f "$T" --framework cloudformation --quiet --compact ${skips:+--skip-check "$skips"} -o json > $OUT/checkov.json 2>/dev/null
jq -r '(if type=="array" then .[] else . end) | .results.failed_checks[]? | "\(.check_id)  \(.resource)  \(.check_name)"' $OUT/checkov.json
ck_fail=$(jq '[(if type=="array" then .[] else . end) | .summary.failed // 0] | add // 0' $OUT/checkov.json)
ck_skip=$(echo "$skips" | tr ',' '\n' | grep -c .)

echo "== Trivy"
trivy config --quiet --format json "$T" > $OUT/trivy.json
jq -r '.Results[]?.Misconfigurations[]? | "\(.Severity)  \(.ID)  \(.Title)"' $OUT/trivy.json
tv_high=$(jq '[.Results[]?.Misconfigurations[]? | select(.Severity=="HIGH" or .Severity=="CRITICAL")] | length' $OUT/trivy.json)
tv_other=$(jq '[.Results[]?.Misconfigurations[]? | select(.Severity!="HIGH" and .Severity!="CRITICAL")] | length' $OUT/trivy.json)

echo "== IAM Access Analyzer"
python3 "$HERE/extract-policies.py" "$T" $OUT/policies > /dev/null || { echo "could not read policies from $T"; fail=1; }
aa_bad=0; nna_fail=0; pub_fail=0; nna_count=0
for p in $OUT/policies/identity-*.json; do
  [ -e "$p" ] || continue
  n=$(basename "$p" .json)
  aws accessanalyzer validate-policy --policy-type IDENTITY_POLICY --policy-document "file://$p" \
    --query "findings[].[findingType,issueCode,findingDetails]" --output text | sed "s/^/$n: /" | tee -a $OUT/aa.txt
  r=$(aws accessanalyzer check-no-new-access --policy-type IDENTITY_POLICY \
    --existing-policy-document "file://$HERE/approved/patch-writer-policy.json" --new-policy-document "file://$p" \
    --query result --output text)
  echo "$n: check-no-new-access against the approved policy: $r"
  nna_count=$((nna_count+1)); [ "$r" = PASS ] || nna_fail=$((nna_fail+1))
done
for p in $OUT/policies/bucket-*.json; do
  [ -e "$p" ] || continue
  n=$(basename "$p" .json)
  aws accessanalyzer validate-policy --policy-type RESOURCE_POLICY --validate-policy-resource-type AWS::S3::Bucket \
    --policy-document "file://$p" --query "findings[].[findingType,issueCode,findingDetails]" --output text | sed "s/^/$n: /" | tee -a $OUT/aa.txt
  r=$(aws accessanalyzer check-no-public-access --resource-type AWS::S3::Bucket --policy-document "file://$p" \
    --query result --output text)
  echo "$n: check-no-public-access: $r"
  [ "$r" = PASS ] || pub_fail=$((pub_fail+1))
done
aa_bad=$(grep -cE ': (ERROR|SECURITY_WARNING)' $OUT/aa.txt 2>/dev/null); aa_bad=${aa_bad:-0}

echo
echo "== Summary for $T"
row "cfn-lint" "$(gate $lint_err)" "$lint_err errors, $lint_warn warnings"
row "Checkov" "$(gate $ck_fail)" "$ck_fail failed, $ck_skip accepted by a person"
row "Trivy" "$(gate $tv_high)" "$tv_high HIGH or CRITICAL, $tv_other lower"
row "Access Analyzer validate" "$(gate $aa_bad)" "$aa_bad errors or security warnings"
row "Access Analyzer no-new" "$(gate $nna_fail)" "$nna_fail of $nna_count role policies grant more than approved"
row "Access Analyzer public" "$(gate $pub_fail)" "$pub_fail bucket policies allow public access"
total=$((lint_err + ck_fail + tv_high + aa_bad + nna_fail + pub_fail))
rm -rf $OUT
if [ $total -eq 0 ] && [ $fail -eq 0 ]; then echo "GATE PASSED"; else echo "GATE FAILED"; exit 1; fi
