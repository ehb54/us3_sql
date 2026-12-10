--
-- us3_report_authz_procs.sql
--
-- Who may read an ordinary (desktop) report in the web pages, and the audit of exports. The report pages ask
-- these routines and ignore any level or ID the request carries. The rule uses the person's effective level
-- (groups included), read now:
--   level 0 and anything outside 1 to 5: no report;
--   level 1: only the reports of an investigator who granted them collaboration;
--   level 2: their own reports and those of an investigator who granted them collaboration;
--   level 3, 4 and 5: the reports of every investigator of the instance.
-- A request names a report, a triple or a document; each resolves to its parent report and a refusal looks
-- like a missing record. Nothing here changes a stored report.
-- Run as us3admin
--

DELIMITER $$

-- Whether a person working at p_level may read the reports of investigator p_ownerID
DROP FUNCTION IF EXISTS us3_report_owner_readable$$
CREATE FUNCTION us3_report_owner_readable( p_actor INT, p_level INT, p_ownerID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  IF ( p_actor IS NULL OR p_level IS NULL OR p_level < 1 OR p_level > 5 ) THEN
    RETURN 0;
  END IF;
  IF ( p_level >= 3 ) THEN
    RETURN 1;
  END IF;
  IF ( p_level = 2 AND p_ownerID = p_actor ) THEN
    RETURN 1;
  END IF;
  RETURN EXISTS ( SELECT 1 FROM permits WHERE personID = p_ownerID AND collaboratorID = p_actor );
END$$

-- Whether the person may read the report: 1 or 0. A report that does not exist is 0.
DROP FUNCTION IF EXISTS us3_report_readable$$
CREATE FUNCTION us3_report_readable( p_actor INT, p_reportID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_owner INT DEFAULT NULL;
  DECLARE l_n     INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_owner = NULL;

  IF ( p_actor IS NULL OR p_reportID IS NULL ) THEN
    RETURN 0;
  END IF;
  SELECT COUNT(*) INTO l_n FROM report WHERE reportID = p_reportID;
  IF ( l_n = 0 ) THEN
    RETURN 0;
  END IF;
  SET l_level = us3_person_authority( p_actor );
  IF ( l_level IS NULL OR l_level < 1 OR l_level > 5 ) THEN
    RETURN 0;
  END IF;
  IF ( l_level >= 3 ) THEN
    RETURN 1;
  END IF;
  SELECT personID INTO l_owner FROM reportPerson WHERE reportID = p_reportID;
  IF ( l_owner IS NULL ) THEN
    RETURN 0;
  END IF;
  RETURN us3_report_owner_readable( p_actor, l_level, l_owner );
END$$

-- May the signed-in person read this report? Returns the status and the owner.
DROP PROCEDURE IF EXISTS report_read_authorize$$
CREATE PROCEDURE report_read_authorize( p_token VARCHAR(128), p_reportID INT )
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_owner INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_owner = NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( us3_report_readable( l_actor, p_reportID ) = 1 ) THEN
    SELECT personID INTO l_owner FROM reportPerson WHERE reportID = p_reportID;
    SELECT @OK AS status, p_reportID AS reportID, l_owner AS ownerID;
  ELSE
    SELECT @NOTPERMITTED AS status, NULL AS reportID, NULL AS ownerID;
  END IF;
END$$

-- The same for a triple or a combination (a report triple), through its parent report
DROP PROCEDURE IF EXISTS report_read_authorize_triple$$
CREATE PROCEDURE report_read_authorize_triple( p_token VARCHAR(128), p_reportTripleID INT )
  READS SQL DATA

BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_report INT DEFAULT NULL;
  DECLARE l_owner  INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_owner = NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  SELECT reportID INTO l_report FROM reportTriple WHERE reportTripleID = p_reportTripleID;
  IF ( us3_report_readable( l_actor, l_report ) = 1 ) THEN
    SELECT personID INTO l_owner FROM reportPerson WHERE reportID = l_report;
    SELECT @OK AS status, l_report AS reportID, l_owner AS ownerID;
  ELSE
    SELECT @NOTPERMITTED AS status, NULL AS reportID, NULL AS ownerID;
  END IF;
END$$

-- The same for a document. A document not linked to a triple of a report has no parent and is refused for
-- everyone. A document linked to triples of more than one report must pass for each.
DROP PROCEDURE IF EXISTS report_read_authorize_document$$
CREATE PROCEDURE report_read_authorize_document( p_token VARCHAR(128), p_reportDocumentID INT )
  READS SQL DATA

BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_report INT DEFAULT NULL;
  DECLARE l_first  INT DEFAULT NULL;
  DECLARE l_total  INT DEFAULT 0;
  DECLARE l_ok     INT DEFAULT 0;
  DECLARE l_done   TINYINT DEFAULT 0;
  DECLARE cur CURSOR FOR
    SELECT DISTINCT t.reportID
    FROM   documentLink l JOIN reportTriple t ON t.reportTripleID = l.reportTripleID
    WHERE  l.reportDocumentID = p_reportDocumentID;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_done = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    OPEN cur;
    FETCH cur INTO l_report;
    WHILE l_done = 0 DO
      SET l_total = l_total + 1;
      IF ( l_total = 1 ) THEN
        SET l_first = l_report;
      END IF;
      IF ( us3_report_readable( l_actor, l_report ) = 1 ) THEN
        SET l_ok = l_ok + 1;
      END IF;
      FETCH cur INTO l_report;
    END WHILE;
    CLOSE cur;
  END IF;

  IF ( l_total > 0 AND l_ok = l_total ) THEN
    SELECT @OK AS status, l_first AS reportID, ( SELECT personID FROM reportPerson WHERE reportID = l_first ) AS ownerID;
  ELSE
    SELECT @NOTPERMITTED AS status, NULL AS reportID, NULL AS ownerID;
  END IF;
END$$

-- The investigators the report picker offers the signed-in person (never themselves). First result set: the
-- status. Second: the investigators.
DROP PROCEDURE IF EXISTS report_picker_owners$$
CREATE PROCEDURE report_picker_owners( p_token VARCHAR(128) )
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  SET l_level = us3_person_authority( l_actor );
  IF ( l_actor IS NULL OR l_level IS NULL OR l_level < 1 OR l_level > 5 ) THEN
    SELECT @NOTPERMITTED AS status;
  ELSE
    SELECT @OK AS status;
    IF ( l_level >= 3 ) THEN
      SELECT personID, lname, fname FROM people WHERE personID <> l_actor ORDER BY lname, fname;
    ELSE
      SELECT DISTINCT p.personID, p.lname, p.fname
      FROM   permits m JOIN people p ON p.personID = m.personID
      WHERE  m.collaboratorID = l_actor AND p.personID <> l_actor
      ORDER BY p.lname, p.fname;
    END IF;
  END IF;
END$$

-- The reports of one investigator the signed-in person may read. First result set: the status, which is not
-- OK for an investigator the person may not read. Second: reportID and runID.
DROP PROCEDURE IF EXISTS report_list$$
CREATE PROCEDURE report_list( p_token VARCHAR(128), p_personID INT )
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  SET l_level = us3_person_authority( l_actor );
  IF ( l_actor IS NULL OR us3_report_owner_readable( l_actor, l_level, p_personID ) = 0 ) THEN
    SELECT @NOTPERMITTED AS status;
  ELSE
    SELECT @OK AS status;
    SELECT report.reportID, report.runID
    FROM   reportPerson JOIN report ON report.reportID = reportPerson.reportID
    WHERE  reportPerson.personID = p_personID
    ORDER BY report.runID;
  END IF;
END$$

-- Whether the signed-in person may take the export of a page and what it is. Only the host operator takes
-- the cross-instance statistics export. Used by the page that builds the data and again at delivery.
DROP PROCEDURE IF EXISTS export_authorize$$
CREATE PROCEDURE export_authorize( p_token VARCHAR(128), p_page VARCHAR(64) )
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  SET l_level = us3_person_authority( l_actor );
  IF ( l_actor IS NOT NULL AND l_level = 5 AND p_page = 'globaldb_stats' ) THEN
    SELECT @OK AS status;
  ELSE
    SELECT @NOTPERMITTED AS status;
  END IF;
END$$

-- Decides again at delivery and records the export: the page and the number of rows. The web account has no
-- access to access_audit.
DROP PROCEDURE IF EXISTS export_audit$$
CREATE PROCEDURE export_audit( p_token VARCHAR(128), p_page VARCHAR(64), p_rows INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  SET l_level = us3_person_authority( l_actor );
  IF ( l_actor IS NOT NULL AND l_level = 5 AND p_page = 'globaldb_stats' ) THEN
    CALL us3_access_audit( 'DATA_EXPORT', l_actor, 'export', p_page, NULL,
                           JSON_OBJECT( 'page', p_page, 'rows', IFNULL( p_rows, 0 ) ), NULL );
    SELECT @OK AS status;
  ELSE
    SELECT @NOTPERMITTED AS status;
  END IF;
END$$

DELIMITER ;
