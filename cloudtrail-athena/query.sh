#!/bin/bash
# Run one of the queries in queries/ with Athena, and show what it cost.
#   ./query.sh <query-name>     for example: ./query.sh overview
set -euo pipefail
export AWS_PAGER="" AWS_REGION=us-west-2
cd "$(dirname "$0")"

name="${1:-}"
if [[ ! -f "queries/$name.sql" ]]; then
    echo "Usage: ./query.sh <query-name>"
    echo "Queries:"
    ls queries/*.sql | sed 's|queries/||; s/\.sql$//; s/^/  /'
    exit 1
fi

account=$(aws sts get-caller-identity --query Account --output text)
query=$(sed "s|BUCKET|cloudtrail-athena-$account-$AWS_REGION|g" "queries/$name.sql")
echo "$query"
echo

id=$(aws athena start-query-execution --work-group cloudtrail-lab --query-string "$query" --query QueryExecutionId --output text)
while :; do
    run=$(aws athena get-query-execution --query-execution-id "$id" --query QueryExecution --output json)
    case "$(jq -r .Status.State <<<"$run")" in
        SUCCEEDED) break ;;
        FAILED|CANCELLED) echo "The query failed: $(jq -r .Status.StateChangeReason <<<"$run")"; exit 1 ;;
    esac
    sleep 1
done

aws athena get-query-results --query-execution-id "$id" --max-items 51 --output json \
    | jq -r '.ResultSet.Rows[] | [.Data[] | .VarCharValue // "-"] | @tsv' | column -t -s $'\t'
echo
# Athena charges $5 for each TB it reads in us-west-2, and at least 10 MB for each query.
jq -r '.Statistics | "\(.DataScannedInBytes) \(.EngineExecutionTimeInMillis)"' <<<"$run" | awk '{
    mb = $1 / 1e6; cost = ($1 > 1e7 ? $1 : 1e7) * 5 / 1e12
    printf "Read %s in %.1f seconds. Cost: about $%.5f\n", (mb < 0.1 ? "less than 0.1 MB" : sprintf("%.1f MB", mb)), $2 / 1000, cost }'
