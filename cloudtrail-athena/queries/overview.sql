-- How much is here, and who is in it?
SELECT count(*) AS events,
       min(eventtime) AS first_event,
       max(eventtime) AS last_event,
       count(DISTINCT sourceipaddress) AS addresses,
       count(DISTINCT eventname) AS different_calls
FROM cloudtrail_lab.events
