-- Servers: each server's image, whether it allows the old metadata service, and its patch state
select
  i.tags ->> 'Name'                           as name,
  i.instance_id,
  i.instance_state                            as state,
  i.public_ip_address                         as public_ip,
  i.metadata_options ->> 'HttpTokens'         as imds_tokens,
  p.missing_count                             as missing,
  p.security_non_compliant_count              as security_missing,
  p.critical_non_compliant_count              as critical_missing,
  p.operation_end_time                        as last_scan
from aws_ec2_instance i
  left join aws_ssm_managed_instance_patch_state p on p.instance_id = i.instance_id
where i.instance_state <> 'terminated'
order by security_missing desc nulls last;
