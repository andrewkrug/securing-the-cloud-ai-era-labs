-- People: who can sign in, with or without MFA, and who holds access keys
select
  user_name,
  password_enabled                                   as console,
  mfa_active                                         as mfa,
  access_key_1_active or access_key_2_active         as has_key,
  date_part('day', now() - user_creation_time)::int  as age_days
from aws_iam_credential_report
where user_name <> '<root_account>'
order by has_key desc, mfa;
