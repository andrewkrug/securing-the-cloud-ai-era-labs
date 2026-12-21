#!/bin/bash
# Remove a stack made by deploy.sh, including the logs in its buckets.
#   ./cleanup.sh <stack-name>
set -euo pipefail
export AWS_PAGER=""

stack="${1:?Usage: ./cleanup.sh <stack-name>}"

resource() {
    aws cloudformation describe-stack-resource --stack-name "$stack" --logical-resource-id "$1" \
        --query StackResourceDetail.PhysicalResourceId --output text
}

empty_bucket() {
    local bucket="$1" batch
    while :; do
        batch=$(aws s3api list-object-versions --bucket "$bucket" --max-items 1000 --output json |
            jq -c '{Objects: [(.Versions // [])[], (.DeleteMarkers // [])[] | {Key, VersionId}], Quiet: true}')
        [[ $(jq '.Objects | length' <<<"$batch") -eq 0 ]] && break
        aws s3api delete-objects --bucket "$bucket" --delete "$batch" >/dev/null
    done
}

trail=$(resource CloudTrail)
main=$(resource CloudTrailS3Bucket)
access=$(resource LoggingBucket)

echo "This deletes the stack $stack and every log in:"
echo "  $main"
echo "  $access"
read -r -p "Type the stack name to continue: " answer
[[ "$answer" == "$stack" ]] || { echo "Nothing was deleted."; exit 1; }

aws cloudtrail stop-logging --name "$trail"
aws s3api put-bucket-logging --bucket "$main" --bucket-logging-status '{}'
empty_bucket "$main"
empty_bucket "$access"
aws cloudformation delete-stack --stack-name "$stack"
aws cloudformation wait stack-delete-complete --stack-name "$stack"
echo "Deleted $stack. Its encryption key is scheduled for deletion in 30 days."
