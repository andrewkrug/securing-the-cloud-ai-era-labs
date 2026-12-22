-- People: who can sign in, with or without MFA, and who holds access keys.
-- Reads the users live. (The IAM credential report has the same facts, but AWS reuses one for up to four hours, so it can miss new users.)
select
  u.name                                             as user_name,
  u.login_profile is not null                        as console,
  u.mfa_enabled                                      as mfa,
  exists (select 1 from aws_iam_access_key k
          where k.user_name = u.name and k.status = 'Active') as has_key,
  date_part('day', now() - u.create_date)::int       as age_days
from aws_iam_user u
order by has_key desc, mfa;
