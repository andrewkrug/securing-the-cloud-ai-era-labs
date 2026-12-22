-- Keys: every long-lived access key, how old it is, and when it was last used
select
  user_name,
  access_key_id,
  status,
  date_part('day', now() - create_date)::int as age_days,
  coalesce(access_key_last_used_date::text, 'never')        as last_used,
  coalesce(nullif(access_key_last_used_service, 'N/A'), '-')               as last_service
from aws_iam_access_key
order by create_date;
