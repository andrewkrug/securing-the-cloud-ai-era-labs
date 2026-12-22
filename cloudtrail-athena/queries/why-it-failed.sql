-- Why did the attempts to start servers fail?
SELECT errorcode, count(*) AS attempts
FROM cloudtrail_lab.events
WHERE eventname = 'RunInstances' AND errorcode IS NOT NULL
GROUP BY 1
ORDER BY attempts DESC
LIMIT 10
