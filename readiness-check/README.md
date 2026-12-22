# Day 1 readiness check

Day 1 starts with setting up an account safely: an admin role instead of root, short-lived
command line credentials, and a billing alarm. If you already work in AWS, you may have all of
that. This check tells you in about fifteen minutes whether you can skip labs 1 to 4 and start
at lab 5, CloudTrail.

## 1. Check your account

In AWS CloudShell, or a terminal where the AWS CLI is set up, signed in the way you normally work:

```bash
./check.sh
```

It only reads, and takes under a minute. It checks that:

- the AWS CLI works, and you are not signed in as the root user
- your CLI uses short-lived credentials, not a long-lived access key
- a default Region is set
- the root user has no access keys (and MFA, in your own account)
- every user who can sign in to the console has MFA
- a billing alarm or a budget exists

A failed line names the lab that fixes it.

## 2. Answer these without looking anything up

Answers are at the end. If you get one wrong, read the lab it names, or ask.

1. You find an access key in a public repository. Name the first two commands you run, in order.
2. What is the difference between an IAM user, an IAM role, and an Identity Center user? Which one should people use day to day?
3. Your CLI call fails with `AccessDenied`. Name two ways to find out which policy denied it.
4. A teammate's script works on their laptop and fails in CloudShell with "You must specify a region". What is missing, and where is it set?
5. Why does a billing alarm live in us-east-1, whatever Region you work in?
6. What does `aws sts get-caller-identity` tell you, and why is it the first command to run in a new terminal?

## 3. Decide

- **Every check passed and you got five or six questions right:** start at lab 5. Skim the Day 1 slides on login types during lab time.
- **One or two checks failed:** do just the labs they name, then go on to lab 5.
- **More than that:** do Day 1 in order. It sets up what Days 2 to 4 build on.

## Answers

1. Deactivate the key (`aws iam update-access-key --status Inactive`), then look up what it did (`aws cloudtrail lookup-events --lookup-attributes AttributeKey=AccessKeyId,AttributeValue=<key>`). Delete it once you know what it touched.
2. A user has long-lived credentials of its own. A role has none: whoever takes it on gets temporary credentials. An Identity Center user signs in once and takes on roles in many accounts. People should use Identity Center, or roles; IAM users are for the few things that need them.
3. Read the error message, which often names the policy type that denied it. Then use the IAM policy simulator, or look up the call in CloudTrail and read `errorCode` and `errorMessage`. *(Lab 4-3 uses the simulator)*
4. A default Region. Set `AWS_REGION`, or `region` in `~/.aws/config` for the profile. CloudShell sets it from the console's Region; a script may run under a different profile. *(Lab 3)*
5. Billing metrics are published only in us-east-1. *(Lab 4)*
6. The account, the user or role, and the session you are using. It shows which credentials the CLI found before you change anything with them. *(Lab 3)*
