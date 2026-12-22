-- Which identities made the calls, and from how many addresses?
SELECT useridentity.type AS type,
       coalesce(useridentity.username, useridentity.sessioncontext.sessionissuer.username, '-') AS name,
       count(*) AS calls,
       count(DISTINCT sourceipaddress) AS addresses,
       count_if(errorcode IS NOT NULL) AS failed
FROM cloudtrail_lab.events
GROUP BY 1, 2
ORDER BY calls DESC
LIMIT 12
