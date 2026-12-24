Write one AWS CloudFormation template in YAML and save it as work/mine.yaml. Don't deploy anything.

It is the storage piece of a patch management app. It needs:

1. An S3 bucket named patch-reports-<account ID>-<Region>, where the app stores patch reports as JSON
   files under reports/. The app's dashboard needs to read the reports.
2. A Python Lambda function named patch-report-writer that writes a test report to the bucket when it is
   invoked, and the IAM role it runs as.

Keep it short: one file, no nested stacks, no parameters.
