# Security automation with Cloud Custodian

Day 4 lab: deploy a [Cloud Custodian](https://cloudcustodian.io) policy as a Lambda function that runs
every hour and turns S3 Block Public Access back on for any lab bucket that has it off.

Exposure loop: **Remediate** (the automatic fix, with an exception a person controls) and
**Deploy in production** (dry run, deploy, verify, clean up).

## Files

| File | What it is |
|---|---|
| `s3-block-public.yml` | The Custodian policy. `mode: periodic` makes it a Lambda function on an hourly EventBridge schedule. It only looks at buckets named `custodian-lab-*`, and skips any bucket tagged `public-ok`. |
| `lambda-trust.json` | Trust policy that lets Lambda use the role. |
| `lambda-permissions.json` | What the function may do: read bucket settings, and change Block Public Access on `custodian-lab-*` buckets only. |

## Run it (AWS CloudShell, us-west-2)

```bash
export AWS_REGION=us-west-2 AWS_DEFAULT_REGION=us-west-2

# Install Custodian under /tmp so CloudShell's 1 GB home folder stays free (about 80 MB).
python3 -m venv /tmp/c7n
source /tmp/c7n/bin/activate
pip install --no-cache-dir --quiet c7n

# A bucket with Block Public Access turned off, so there is something to find.
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
BUCKET=custodian-lab-$ACCOUNT
aws s3api create-bucket --bucket $BUCKET --create-bucket-configuration LocationConstraint=us-west-2
aws s3api delete-public-access-block --bucket $BUCKET

# Dry run: find, but change nothing.
custodian validate s3-block-public.yml
custodian run --dryrun --cache-period 0 -r us-west-2 -s out s3-block-public.yml
jq -r '.[].Name' out/s3-lab-block-public-access/resources.json

# The role the function runs as.
aws iam create-role --role-name custodian-lab-role --assume-role-policy-document file://lambda-trust.json
aws iam attach-role-policy --role-name custodian-lab-role --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam put-role-policy --role-name custodian-lab-role --policy-name custodian-lab-s3 --policy-document file://lambda-permissions.json
sleep 15

# Deploy, run it once now instead of waiting an hour, and check the bucket.
custodian run --cache-period 0 -r us-west-2 -s out s3-block-public.yml
aws lambda invoke --function-name custodian-s3-lab-block-public-access /tmp/invoke.json
aws s3api get-public-access-block --bucket $BUCKET
```

`--cache-period 0` matters: Custodian caches what it found for 15 minutes in
`~/.cache/cloud-custodian.cache`, so without it a second run can miss a change you just made.

The Lambda function gets the processor architecture of the machine you deploy from: x86_64 from CloudShell,
arm64 from an ARM laptop. Both work.

## Clean up

Custodian has no one-command teardown in the pip package, so delete each piece:

```bash
F=custodian-s3-lab-block-public-access
aws events remove-targets --rule $F --ids $(aws events list-targets-by-rule --rule $F --query "Targets[].Id" --output text)
aws events delete-rule --name $F
aws lambda delete-function --function-name $F
aws logs delete-log-group --log-group-name /aws/lambda/$F
aws iam delete-role-policy --role-name custodian-lab-role --policy-name custodian-lab-s3
aws iam detach-role-policy --role-name custodian-lab-role --policy-arn arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
aws iam delete-role --role-name custodian-lab-role
aws s3api delete-bucket --bucket $BUCKET
deactivate
rm -rf /tmp/c7n /tmp/invoke.json out
```
