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
