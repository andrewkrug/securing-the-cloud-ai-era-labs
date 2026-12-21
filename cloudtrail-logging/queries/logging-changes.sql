SELECT eventTime, eventName, `userIdentity.arn`, sourceIPAddress
FROM `LOG_GROUP`
WHERE eventSource = 'cloudtrail.amazonaws.com'
  AND eventName IN ('StopLogging', 'DeleteTrail', 'UpdateTrail', 'PutEventSelectors')
ORDER BY eventTime DESC
LIMIT 100
