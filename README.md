# Securing the Cloud in the AI Era: Labs

Hands-on labs for Securing the Cloud in the AI Era, a course like a Volume II of
Securing the Cloud Foundations. New students can start here too.

> **Status: in progress.** More labs are coming, and the course title may change.

## The course

16 hours, taught as four half days.

| Day | Topic |
|---|---|
| 1 | AWS fundamentals, finding your way around the console, and the types of user logins |
| 2 | Observability and security: using logs, metrics, monitors and traces to detect security issues |
| 3 | Identity and access, and purple teaming the cloud |
| 4 | Building security automations, and using agents for infrastructure as code |

## Labs

- [CloudTrail logging with CloudWatch](cloudtrail-logging/): record API calls and search them with SQL
- [Investigate CloudTrail logs with Athena](cloudtrail-athena/): find an attack in 3.5 years of real logs
- [Discover exposure with Steampipe](steampipe-discovery/): ask your account in SQL what is exposed, then decide what to fix first
- [Security automation with Cloud Custodian](custodian-automation/): deploy a scheduled policy that turns S3 Block Public Access back on
- [An AI coding agent writes the infrastructure](agent-iac/): your agent writes CloudFormation, open source scanners and Access Analyzer gate it, and a person ships it
- [Day 1 readiness check](readiness-check/): find out in fifteen minutes whether you can skip the set-up labs

## How these labs work

- **Command line first.** Labs use the console only when they really need it.
- **Open source first.** Labs lean heavily on open source tools.
- **Kept working.** Every lab is written so it can be run, checked and recorded automatically.

## Before you run a lab

Use an AWS account made for learning, never one that holds real work or data. Labs create
real resources that can cost money, and some run attack techniques on purpose. Only run
them in accounts you own, and finish the cleanup steps.

## License

[Apache License 2.0](LICENSE)
