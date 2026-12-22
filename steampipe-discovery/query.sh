#!/bin/bash
# Run one of the queries in queries/ with Steampipe.
#   ./query.sh <query-name>     for example: ./query.sh keys
#   ./query.sh shell            opens Steampipe's own prompt, to write your own
set -euo pipefail
export AWS_PAGER="" AWS_REGION=us-west-2 STEAMPIPE_INSTALL_DIR=/tmp/steampipe
cd "$(dirname "$0")"
steampipe=$STEAMPIPE_INSTALL_DIR/bin/steampipe
[[ -x "$steampipe" ]] || { echo "Run ./install.sh first."; exit 1; }

name="${1:-}"
[[ "$name" == shell ]] && exec "$steampipe" query
file=$(ls queries/*-"$name".sql 2>/dev/null | head -1 || true)
if [[ -z "$name" || -z "$file" ]]; then
    echo "Usage: ./query.sh <query-name>   or   ./query.sh shell"
    echo "Queries, in the order the lab uses them:"
    for f in queries/*.sql; do
        printf '  %-12s %s\n' "$(basename "$f" .sql | sed 's/^[0-9]*-//')" "$(head -1 "$f" | sed 's/^-- //')"
    done
    exit 1
fi
cat "$file"
echo
# The credential report is made on request. Ask for a fresh one before a query that reads it.
if grep -q aws_iam_credential_report "$file"; then
    until [[ $(aws iam generate-credential-report --query State --output text) == COMPLETE ]]; do sleep 2; done
fi
"$steampipe" query "$file"
