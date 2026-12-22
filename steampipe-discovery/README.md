# Discover exposure with Steampipe

Ask your AWS account questions in SQL: who holds long-lived keys, which admins skip MFA, what an
agent's role is allowed to do, and which servers are both open to the internet and behind on
patches. This is the first two steps of the exposure loop: **discover** what is exposed, then
**prioritize** it with context.

[Steampipe](https://steampipe.io) is open source (AGPL-3.0, plugins Apache-2.0). It reads the AWS
APIs live, using your own credentials, and shows the results as Postgres tables. Nothing is copied
out of your account, and it only reads.

## Why Steampipe

- **One language for every service.** IAM, EC2, Systems Manager and Bedrock are all just tables, and you can join them.
- **Live answers.** Each query calls the AWS APIs, so it shows the account as it is now.
- **Read only.** It never changes anything. A read-only role is enough to run every query here.
- **Easy to hand to an agent.** A question in SQL is easy for an agent to run and check, and easy for you to review.

## Set up

In AWS CloudShell, signed in with an administrator role, in **us-west-2 (Oregon)**:

```bash
./deploy.sh      # plants the exposures. About three minutes
./install.sh     # a pinned Steampipe, checked against its published checksum. About a minute
./query.sh       # lists the queries
```

`deploy.sh` adds a few things that are common in real accounts:

| What | Why it matters |
|---|---|
| `lab-build-bot`, a user with an access key | Long-lived keys leak. This one can also pass roles to new servers, which is a privilege escalation path |
| `lab-dana`, an admin with no MFA | Dana has no password yet. The day Dana gets one, a single stolen secret is enough to run the account |
| `lab-patch-agent`, a role for an AI agent | It can run commands on any server, pass any role and use all of Bedrock. The agent needs far less |
| `lab-patch-target`, a server | Open to SSH from anywhere, allows the old metadata service, and starts from a year-old image |

The access key's secret is never shown or stored anywhere you can read. The server has no key pair,
so nobody can log in to it. Its patch scan only reports: it installs nothing.

`install.sh` puts Steampipe in `/tmp/steampipe`, not your home folder. CloudShell's home folder
holds 1 GB, and the AWS plugin alone is about 350 MB. Run `./install.sh` again in a new CloudShell
session.

## Discover

Run each query and read what it found:

```bash
./query.sh people        # who can sign in, with or without MFA, and who holds keys
./query.sh keys          # every access key, its age, and when it was last used
./query.sh admins        # administrators, directly or through a group
./query.sh agent-roles   # roles AI services or functions can take on, and their riskiest permissions
./query.sh agents        # Bedrock agents and AgentCore runtimes, and the role each runs as
./query.sh servers       # servers, the metadata service setting, and missing patches
./query.sh open          # security group rules that let anyone in
```

The patch scan's results can take five to ten minutes to show up. If `servers` shows no patch
counts yet, go on to `open` and come back to it. Expect about a hundred missing security patches.

`agents` finds nothing in a new account. Run it again in the class app's account on Day 3.

## Prioritize

A finding on its own is not a priority. The server is missing patches, and so are many servers. It
matters more because it is also reachable from the internet. Join the two:

```bash
./query.sh priority
```

Now write your own. Open Steampipe's prompt with `./query.sh shell`, then try:

1. Add the instance role's permissions to `priority`. A reachable, unpatched server with a powerful role is worse than one with none.
2. Find users whose access key has never been used. Those are the easiest to delete.
3. Find roles that any account can take on. Start from `assume_role_policy_std` in `aws_iam_role`.

Type `.inspect aws_iam_role` to see a table's columns, and `.exit` to leave.

## Remediate

Each finding has a fix you can make from the command line. Pick one, make the change, then run the
same query again to check it worked:

```bash
# Delete the build user's key, instead of rotating it. Nothing uses it.
key=$(aws iam list-access-keys --user-name lab-build-bot --query 'AccessKeyMetadata[0].AccessKeyId' --output text)
aws iam delete-access-key --user-name lab-build-bot --access-key-id "$key"
./query.sh keys

# Require tokens for the metadata service (IMDSv2).
id=$(aws ec2 describe-instances --filters Name=tag:Name,Values=lab-patch-target Name=instance-state-name,Values=running \
    --query 'Reservations[0].Instances[0].InstanceId' --output text)
aws ec2 modify-instance-metadata-options --instance-id "$id" --http-tokens required --http-endpoint enabled
./query.sh servers
```

In a real account, the fix goes into the template the resource came from, or the next deploy puts
the exposure back. That is the fourth step of the loop: deploy the fix in production, and check it.

## Clean up

```bash
./cleanup.sh
```

This deletes everything `deploy.sh` planted, including any fixes you made. Steampipe disappears
when your CloudShell session ends, or remove it with `rm -rf /tmp/steampipe`.
