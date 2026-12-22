# Investigate CloudTrail logs with Athena

Search 3.5 years of real CloudTrail logs, 1.9 million events, with SQL. Nothing to install,
no servers to run, and each question costs about a tenth of a cent.

The logs come from [flaws.cloud](http://flaws.cloud), a training site that people attack on
purpose. Its owner, Scott Piper, [anonymized the logs and published
them](https://summitroute.com/blog/2020/10/09/public_dataset_of_cloudtrail_logs_from_flaws_cloud/).

## Why Athena

- **The logs stay in S3.** There is nothing to load first. You describe the files as a table and start asking.
- **It grows with the data.** The same query works on a day of logs or on years of them, from many accounts.
- **You pay for what you read.** $5 for each TB in us-west-2, with a 10 MB minimum for each query. No queries, no bill for Athena.
- **You control the cost.** Convert the logs to Parquet, split them by month, and each query reads only the part it needs.

We measured the last one with the queries in this folder. Both gave the same answer:

| One month of events | Read | Time | Cost |
|---|---|---|---|
| From the original logs | 251.7 MB | 8.6 seconds | $0.0013 |
| From Parquet, split by month | less than 0.1 MB | 0.5 seconds | $0.00005 (the minimum) |

For new events, alarms and quick searches, use CloudWatch, as in
[CloudTrail logging with CloudWatch](../cloudtrail-logging/). Use Athena for long history and
large volumes.

## Use it

In AWS CloudShell, signed in with an administrator role, in **us-west-2 (Oregon)**:

```bash
./deploy.sh            # about two minutes
./query.sh             # lists the queries
./query.sh overview    # runs one, and shows what it cost
```

The stack copies the logs from the course's bucket into a bucket in your account, then sets up
an Athena workgroup, a database and a table. The workgroup stops any query at 1 GB.

To see the difference Parquet makes:

```bash
./query.sh convert           # run this one once
./query.sh one-month-slow
./query.sh one-month-fast
```

## Clean up

```bash
./cleanup.sh
```

This deletes the stack, the logs and the query results. Storing them costs less than a cent a month.
