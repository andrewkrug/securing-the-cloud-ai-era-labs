SELECT eventTime, eventName, `userIdentity.arn`, sourceIPAddress
FROM `LOG_GROUP`
ORDER BY eventTime DESC
LIMIT 20
