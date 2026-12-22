-- Open: security group rules that let anyone on the internet in
select
  g.group_name,
  r.group_id,
  r.ip_protocol,
  r.from_port,
  r.to_port,
  coalesce(r.cidr_ipv4, r.cidr_ipv6) as source
from aws_vpc_security_group_rule r
  join aws_vpc_security_group g on g.group_id = r.group_id
where not r.is_egress
  and (r.cidr_ipv4 = '0.0.0.0/0' or r.cidr_ipv6 = '::/0')
order by r.from_port;
