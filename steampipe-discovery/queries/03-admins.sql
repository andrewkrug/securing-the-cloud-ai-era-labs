-- Admins: users with AdministratorAccess, directly or through a group, and whether they use MFA
select u.name as user_name, 'direct' as how, u.mfa_enabled as mfa
from aws_iam_user u
where u.attached_policy_arns ? 'arn:aws:iam::aws:policy/AdministratorAccess'
union
select u.name, 'group ' || g.name, u.mfa_enabled
from aws_iam_group g
  cross join jsonb_array_elements(g.users) as m
  join aws_iam_user u on u.arn = m ->> 'Arn'
where g.attached_policy_arns ? 'arn:aws:iam::aws:policy/AdministratorAccess'
order by user_name;
