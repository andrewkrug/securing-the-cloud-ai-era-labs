#!/bin/bash
# Run one of the queries in queries/ against your CloudTrail events.
#   ./query.sh <query-name> [hours-back]     for example: ./query.sh stratus 3
set -euo pipefail
export AWS_PAGER=""
cd "$(dirname "$0")"

name="${1:-}"
hours="${2:-24}"
if [[ ! -f "queries/$name.sql" || ! "$hours" =~ ^[0-9]+$ ]]; then
    echo "Usage: ./query.sh <query-name> [hours-back]"
    echo "Queries:"
    ls queries | sed 's/\.sql$//; s/^/  /'
    exit 1
fi

group="${LOG_GROUP:-$(aws logs describe-log-groups --log-group-name-prefix /aws/cloudtrail/account-cloudtrail \
    --query 'sort_by(logGroups,&creationTime)[-1].logGroupName' --output text)}"
if [[ -z "$group" || "$group" == "None" ]]; then
    echo "No CloudTrail log group found in this Region. Run ./deploy.sh first."
    exit 1
fi

query=$(sed "s|LOG_GROUP|$group|" "queries/$name.sql")
echo "$query"
echo

now=$(date +%s)
# With SQL, the log group is named in the query, not in a separate option.
id=$(aws logs start-query --query-language SQL --query-string "$query" \
    --start-time $((now - hours * 3600)) --end-time "$now" --query queryId --output text)

for _ in $(seq 60); do
    status=$(aws logs get-query-results --query-id "$id" --query status --output text)
    case "$status" in
        Complete) break ;;
        Failed|Cancelled|Timeout) echo "The query ended with: $status"; exit 1 ;;
    esac
    sleep 2
done
if [[ "$status" != "Complete" ]]; then echo "The query is still running. Try again shortly."; exit 1; fi

results=$(aws logs get-query-results --query-id "$id" --output json)
if [[ $(jq '.results | length' <<<"$results") -eq 0 ]]; then
    echo "No matching events. New events usually take about 5 minutes to show up."
    exit 0
fi
jq -r '(.results[0] | map(.field) | map(select(. != "@ptr"))) as $f
    | ($f | @tsv), (.results[] | (map({(.field): .value}) | add) as $r | [$f[] | $r[.] // "-"] | @tsv)' <<<"$results" \
    | column -t -s $'\t'
