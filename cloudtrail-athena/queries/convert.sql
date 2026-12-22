-- Copy the logs into Parquet, a column format, with one folder for each month
CREATE TABLE cloudtrail_lab.events_fast
WITH (format = 'PARQUET', partitioned_by = ARRAY['month'])
AS SELECT eventtime, eventsource, eventname, awsregion, sourceipaddress, useragent, errorcode,
          useridentity.type AS usertype, useridentity.username AS username,
          useridentity.accesskeyid AS accesskeyid, requestparameters,
          substr(eventtime, 1, 7) AS month
FROM cloudtrail_lab.events
