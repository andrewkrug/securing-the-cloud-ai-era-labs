SELECT eventName, eventSource, `userIdentity.arn`, errorCode, COUNT(*) AS attempts
FROM `LOG_GROUP`
WHERE errorCode LIKE '%UnauthorizedOperation%' OR errorCode LIKE 'AccessDenied%'
GROUP BY eventName, eventSource, `userIdentity.arn`, errorCode
ORDER BY attempts DESC
LIMIT 100
