-- The same question, from the Parquet copy
SELECT eventname, count(*) AS calls
FROM cloudtrail_lab.events_fast
WHERE month = '2018-05'
GROUP BY 1
ORDER BY calls DESC, eventname
LIMIT 5
