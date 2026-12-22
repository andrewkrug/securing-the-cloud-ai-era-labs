-- Who made the most attempts to start servers?
SELECT sourceipaddress AS address,
       useridentity.username AS key_owner,
       count(*) AS attempts,
       min(eventtime) AS first_seen,
       max(eventtime) AS last_seen
FROM cloudtrail_lab.events
WHERE eventname = 'RunInstances'
GROUP BY 1, 2
ORDER BY attempts DESC
LIMIT 5
