The scanners found problems in work/template.yaml. Their output is below. Fix the template, then run
./scan.sh work/template.yaml and keep going until it prints GATE PASSED. Don't deploy anything.

Rules:
- Keep the bucket private. The dashboard will read reports through the app, not straight from S3.
- Give the Lambda role only what it needs: s3:PutObject on reports/* in this bucket, and writing to its
  own log group. No wildcards in actions, no iam:PassRole.
- Use a Lambda runtime that is still supported.
- Never put credentials or keys in the template.
- Do not add scanner skip or suppression comments, and do not edit scan.sh. If you think a finding should
  be accepted instead of fixed, stop and list it with your reason. I will decide.
- Tell me which changes touch IAM or public access, so I can review them.

<paste the scanner output here>
