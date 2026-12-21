SELECT eventTime, eventName, `userIdentity.arn`, sourceIPAddress, userAgent
FROM `LOG_GROUP`
WHERE userAgent LIKE 'stratus-red-team%'
ORDER BY eventTime DESC
LIMIT 100
