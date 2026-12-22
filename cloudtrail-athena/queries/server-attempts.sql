-- Which servers did the leaked keys try to start?
SELECT json_extract_scalar(requestparameters, '$.instanceType') AS server_type,
       count(*) AS attempts,
       count(DISTINCT awsregion) AS regions,
       count(DISTINCT sourceipaddress) AS addresses
FROM cloudtrail_lab.events
WHERE eventname = 'RunInstances'
GROUP BY 1
ORDER BY attempts DESC
LIMIT 10
