-- Agent roles: roles that AI services or functions can take on, and their riskiest permissions
with trusted as (
  select r.name, r.arn, r.inline_policies_std, r.attached_policy_arns,
         string_agg(distinct svc, ', ') as taken_on_by
  from aws_iam_role r
    cross join jsonb_array_elements(r.assume_role_policy_std -> 'Statement') as s
    cross join jsonb_array_elements_text(s -> 'Principal' -> 'Service') as svc
  where svc in ('bedrock.amazonaws.com', 'bedrock-agentcore.amazonaws.com', 'lambda.amazonaws.com')
    and r.path = '/'
  group by r.name, r.arn, r.inline_policies_std, r.attached_policy_arns
)
select
  t.name as role_name,
  t.taken_on_by,
  string_agg(distinct a, ', ') filter (
    where (a like '%*' and a !~ ':(describe|get|list)') or a in ('iam:passrole', 'ssm:sendcommand', 'lambda:updatefunctioncode')
  ) as risky_actions,
  coalesce(jsonb_array_length(t.attached_policy_arns), 0) as managed_policies
from trusted t
  left join lateral jsonb_array_elements(t.inline_policies_std) as p on true
  left join lateral jsonb_array_elements(p -> 'PolicyDocument' -> 'Statement') as s on s ->> 'Effect' = 'Allow'
  left join lateral jsonb_array_elements_text(s -> 'Action') as a on true
group by t.name, t.taken_on_by, t.attached_policy_arns
order by risky_actions nulls last;
