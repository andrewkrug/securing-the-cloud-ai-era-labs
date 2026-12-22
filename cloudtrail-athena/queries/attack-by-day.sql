-- When did the attempts happen? The busiest days
SELECT substr(eventtime, 1, 10) AS day,
       count(*) AS attempts,
       count(DISTINCT sourceipaddress) AS addresses
FROM cloudtrail_lab.events
WHERE eventname = 'RunInstances'
GROUP BY 1
ORDER BY attempts DESC
LIMIT 6
