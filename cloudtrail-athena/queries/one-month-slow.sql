-- One month of attempts, from the original logs
SELECT eventname, count(*) AS calls
FROM cloudtrail_lab.events
WHERE eventtime LIKE '2018-05%'
GROUP BY 1
ORDER BY calls DESC, eventname
LIMIT 5
