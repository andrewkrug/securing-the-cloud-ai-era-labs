-- What did they try most, and how often did it work?
SELECT eventname,
       count(*) AS calls,
       count_if(errorcode IS NULL) AS worked,
       count(DISTINCT sourceipaddress) AS addresses
FROM cloudtrail_lab.events
WHERE useridentity.username IN ('backup', 'Level6')
GROUP BY 1
ORDER BY calls DESC
LIMIT 10
