-- Priority: servers that are reachable from the internet AND missing security patches, worst first
with open_groups as (
  select distinct group_id, string_agg(distinct from_port::text, ', ') as open_ports
  from aws_vpc_security_group_rule
  where not is_egress and (cidr_ipv4 = '0.0.0.0/0' or cidr_ipv6 = '::/0')
  group by group_id
)
select
  i.tags ->> 'Name'                      as name,
  i.instance_id,
  i.public_ip_address                    as public_ip,
  o.open_ports,
  p.security_non_compliant_count         as security_missing,
  p.critical_non_compliant_count         as critical_missing,
  i.metadata_options ->> 'HttpTokens'    as imds_tokens,
  split_part(i.iam_instance_profile_arn, '/', 2) as instance_profile
from aws_ec2_instance i
  cross join jsonb_array_elements(i.security_groups) as sg
  join open_groups o on o.group_id = sg ->> 'GroupId'
  left join aws_ssm_managed_instance_patch_state p on p.instance_id = i.instance_id
where i.instance_state = 'running'
  and i.public_ip_address is not null
order by p.critical_non_compliant_count desc nulls last, p.security_non_compliant_count desc nulls last;
