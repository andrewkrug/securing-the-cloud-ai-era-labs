# CloudTrail logging with CloudWatch

Records the API calls made in one AWS account and makes them searchable.

- **S3** holds the encrypted record you keep, with file validation turned on.
- **CloudWatch Logs** holds a 30-day copy you search with SQL, and raises alarms on root use and denied calls.

CloudTrail Lake used to do the searching. It closed to new customers on May 31, 2026, and
[AWS recommends CloudWatch instead](https://docs.aws.amazon.com/awscloudtrail/latest/userguide/cloudtrail-lake-service-availability-change.html).

## Use it

In AWS CloudShell, signed in with an administrator role:

```bash
./deploy.sh                 # about 2 minutes
./query.sh                  # lists the queries
./query.sh recent-activity  # searches the last 24 hours
./query.sh stratus 3        # searches the last 3 hours
```

New events usually take about 5 minutes to show up, and AWS doesn't guarantee a time.

## Exercise it with Stratus Red Team (Lab 6)

```bash
./setup-stratus.sh          # about a minute; installs a pinned, checksummed Stratus in /tmp/stratus
source /tmp/stratus/env.sh  # puts stratus on your PATH and keeps its Terraform files in /tmp
stratus detonate aws.defense-evasion.cloudtrail-stop --cleanup
./query.sh stratus 1        # after about 10-15 minutes
```

Stratus is about 400 MB and downloads about 400 MB more on first use, so everything goes in `/tmp`
rather than CloudShell's 1 GB home folder. CloudShell empties `/tmp` when the session ends: run the
first two commands again in a new session. Remove it with `rm -rf ~/.stratus-red-team /tmp/stratus`.

## How long logs are kept

The S3 copy moves to cheaper storage as it ages, then is deleted after a year:
Standard-IA at day 30, Glacier Instant Retrieval at day 90, Deep Archive at day 180, deleted at day 365.
Each colder class bills a minimum stay (30, 90 and 180 days), so a log that moves or is deleted
sooner is still billed for the rest. If you change `RetentionInDays`, `GlacierTransitionDays` or
`DeepArchiveTransitionDays`, keep those gaps. To keep logs for less than a year, drop the colder
transitions instead of squeezing them.

## Costs

The encryption key costs about $1 a month. CloudWatch Logs charges for the data it takes in,
stores and searches, which is small in a quiet learning account. CloudTrail Insights charges
for the events it analyzes. Clean up when you finish.

## Clean up

```bash
./cleanup.sh <stack-name>   # deploy.sh prints the name
```

This deletes the stack and all of its logs. The encryption key is scheduled for deletion
30 days later (AWS's minimum window), as `cleanup.sh` notes.
