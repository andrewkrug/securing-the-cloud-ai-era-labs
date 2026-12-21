SELECT eventTime, eventName, sourceIPAddress, userAgent
FROM `LOG_GROUP`
WHERE `userIdentity.type` = 'Root'
ORDER BY eventTime DESC
LIMIT 100
