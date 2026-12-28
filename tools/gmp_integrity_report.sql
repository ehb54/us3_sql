-- Read-only report of GMP signing anomalies already stored. It changes nothing: every statement is a SELECT.
-- Run it as an account that can read the GMP tables, against the instance database:
--   mysql DBNAME < tools/gmp_integrity_report.sql
-- Each section prints one row per finding. A section with no rows has no findings.

SELECT 'completed without a history row' AS finding, e.ID AS eSignID, e.autoflowID
FROM   autoflowGMPReportEsign e
WHERE  e.eSignStatusAll = 'YES'
  AND  NOT EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory h WHERE h.autoflowID = e.autoflowID );

SELECT 'history row without a report' AS finding, h.ID AS eSignID, h.autoflowID
FROM   autoflowGMPReportEsignHistory h
WHERE  NOT EXISTS ( SELECT 1 FROM autoflowGMPReport r WHERE r.autoflowHistoryID = h.autoflowID );

SELECT 'report without an archive' AS finding, r.ID AS reportID, r.autoflowHistoryID AS autoflowID
FROM   autoflowGMPReport r
WHERE  r.data IS NULL
  AND  EXISTS ( SELECT 1 FROM autoflowGMPReportEsign e WHERE e.autoflowID = r.autoflowHistoryID
                UNION ALL
                SELECT 1 FROM autoflowGMPReportEsignHistory h WHERE h.autoflowID = r.autoflowHistoryID );

SELECT 'signing flag started but signing is complete' AS finding, e.autoflowID
FROM   autoflowGMPReportEsign e
JOIN   autoflowStages s ON s.autoflowID = e.autoflowID
WHERE  e.eSignStatusAll = 'YES' AND s.esigning LIKE '%owner%' AND s.esigning NOT LIKE 'unknown%';

-- Signed entries whose label is in none of the role lists
SELECT 'signed by someone not assigned' AS finding, x.autoflowID, x.label
FROM ( SELECT e.autoflowID, k.n,
              JSON_UNQUOTE( JSON_EXTRACT( JSON_KEYS( JSON_EXTRACT( e.eSignStatusJson, CONCAT( '$.signed[', k.n, ']' ) ) ), '$[0]' ) ) AS label,
              e.operatorListJson, e.reviewersListJson, e.approversListJson
       FROM   autoflowGMPReportEsign e
       JOIN ( SELECT a.N + b.N * 10 AS n FROM ( SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5
                                                UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9 ) a,
                                              ( SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5
                                                UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9 ) b ) k
              ON k.n < COALESCE( JSON_LENGTH( JSON_EXTRACT( e.eSignStatusJson, '$.signed' ) ), 0 )
       WHERE  JSON_VALID( e.eSignStatusJson ) ) x
WHERE  x.label IS NOT NULL
  AND  NOT ( COALESCE( JSON_CONTAINS( x.operatorListJson,  JSON_QUOTE( x.label ) ), 0 )
          OR COALESCE( JSON_CONTAINS( x.reviewersListJson, JSON_QUOTE( x.label ) ), 0 )
          OR COALESCE( JSON_CONTAINS( x.approversListJson, JSON_QUOTE( x.label ) ), 0 ) );

-- A person named in more than one role of the same run (labels compared as written)
SELECT 'named in more than one role' AS finding, e.autoflowID, JSON_UNQUOTE( JSON_EXTRACT( e.reviewersListJson, CONCAT( '$[', k.n, ']' ) ) ) AS label
FROM   autoflowGMPReportEsign e
JOIN ( SELECT a.N + b.N * 10 AS n FROM ( SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5
                                         UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9 ) a,
                                       ( SELECT 0 N UNION SELECT 1 UNION SELECT 2 UNION SELECT 3 UNION SELECT 4 UNION SELECT 5
                                         UNION SELECT 6 UNION SELECT 7 UNION SELECT 8 UNION SELECT 9 ) b ) k
       ON k.n < COALESCE( JSON_LENGTH( e.reviewersListJson ), 0 )
WHERE  JSON_VALID( e.reviewersListJson )
  AND  ( COALESCE( JSON_CONTAINS( e.operatorListJson,  JSON_EXTRACT( e.reviewersListJson, CONCAT( '$[', k.n, ']' ) ) ), 0 )
      OR COALESCE( JSON_CONTAINS( e.approversListJson, JSON_EXTRACT( e.reviewersListJson, CONCAT( '$[', k.n, ']' ) ) ), 0 ) );
