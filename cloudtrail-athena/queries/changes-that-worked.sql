-- Which risky changes worked, leaving out the root user and AWS services?
SELECT eventtime, eventname,
       coalesce(useridentity.username, useridentity.sessioncontext.sessionissuer.username, '-') AS name,
       sourceipaddress AS address
FROM cloudtrail_lab.events
WHERE errorcode IS NULL
  AND eventname IN ('RunInstances', 'CreateUser', 'CreateAccessKey', 'AttachUserPolicy',
                    'PutUserPolicy', 'PutBucketPolicy', 'PutBucketAcl', 'StopLogging', 'DeleteTrail')
  AND useridentity.type NOT IN ('Root', 'AWSService')
ORDER BY eventtime
LIMIT 50
