-- GMP workflow, signing and evidence (4.3 slice 4).
--
-- Run authority: a run's owner is autoflow.invID, its operator is autoflow.operatorID, an administrator is a
-- person whose effective level is 3 or above. A selected or delegated investigator is never the owner. The guards
-- below take the person from @US3_ACTING_ID when a program declares one (us_gmp_sign names the signer) and from
-- the verified caller otherwise. They only refuse; nothing here changes a stored row.
--
-- Evidence triggers: the history table and the signed entries of a live e-sign row are append-only, whoever
-- connects, and the triggers do not depend on @US3_ACTOR_ID.

DELIMITER $$

-- The person a GMP write is made for: the signer a program declares, else the verified caller
DROP FUNCTION IF EXISTS us3_gmp_actor$$
CREATE FUNCTION us3_gmp_actor()
  RETURNS INT
  NOT DETERMINISTIC
  NO SQL

BEGIN
  RETURN NULLIF( COALESCE( @US3_ACTING_ID, @US3_ID ), 0 );
END$$

-- The numeric ID before the first "." of an assignee label ("12. Last, First"), or NULL
DROP FUNCTION IF EXISTS us3_gmp_entry_id$$
CREATE FUNCTION us3_gmp_entry_id( p_entry TEXT CHARACTER SET utf8mb4 )
  RETURNS INT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( p_entry IS NULL OR NOT ( p_entry REGEXP '^[0-9]+[.]' ) ) THEN
    RETURN NULL;
  END IF;
  RETURN CAST( SUBSTRING_INDEX( p_entry, '.', 1 ) AS UNSIGNED );
END$$

-- 1 when a JSON array of labels names the person
DROP FUNCTION IF EXISTS us3_gmp_list_has$$
CREATE FUNCTION us3_gmp_list_has( p_list LONGTEXT CHARACTER SET utf8mb4, p_personID INT )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  IF ( p_list IS NULL OR p_personID IS NULL OR NOT JSON_VALID( p_list ) OR COALESCE( JSON_TYPE( p_list ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  SET n = JSON_LENGTH( p_list );
  WHILE ( i < n ) DO
    IF ( us3_gmp_entry_id( JSON_UNQUOTE( JSON_EXTRACT( p_list, CONCAT( '$[', i, ']' ) ) ) ) <=> p_personID ) THEN
      RETURN 1;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 0;
END$$

-- The stored level of an active, enabled person, else NULL. The signing chain never uses a group-conveyed level.
DROP FUNCTION IF EXISTS us3_gmp_stored_level$$
CREATE FUNCTION us3_gmp_stored_level( p_personID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_level INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_level = NULL;

  SELECT userlevel INTO l_level FROM people
  WHERE  personID = p_personID AND activated = 1 AND account_enabled = 1;
  RETURN l_level;
END$$

-- 1 when the run has a live or history record
DROP FUNCTION IF EXISTS us3_run_exists$$
CREATE FUNCTION us3_run_exists( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM autoflow WHERE ID = p_autoflowID )
      OR EXISTS ( SELECT 1 FROM autoflowHistory WHERE ID = p_autoflowID );
END$$

-- The run a (runID, instrument name) pair names, or NULL
DROP FUNCTION IF EXISTS us3_run_id$$
CREATE FUNCTION us3_run_id( p_runID INT, p_optima VARCHAR(300) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT MIN( ID ) INTO l_id FROM autoflow WHERE runID = p_runID AND optimaName = p_optima;
  RETURN l_id;
END$$

-- The run an analysis request belongs to, or NULL
DROP FUNCTION IF EXISTS us3_request_run_id$$
CREATE FUNCTION us3_request_run_id( p_requestID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT autoflowID INTO l_id FROM autoflowAnalysis WHERE requestID = p_requestID LIMIT 1;
  RETURN l_id;
END$$

-- The run a GMP report row belongs to, or NULL
DROP FUNCTION IF EXISTS us3_report_run_id$$
CREATE FUNCTION us3_report_run_id( p_reportID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT autoflowHistoryID INTO l_id FROM autoflowGMPReport WHERE ID = p_reportID;
  RETURN l_id;
END$$

-- The run an e-sign row belongs to (live, else history), or NULL
DROP FUNCTION IF EXISTS us3_esign_run_id$$
CREATE FUNCTION us3_esign_run_id( p_eSignID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT autoflowID INTO l_id FROM autoflowGMPReportEsign WHERE ID = p_eSignID;
  IF ( l_id IS NULL ) THEN
    SELECT autoflowID INTO l_id FROM autoflowGMPReportEsignHistory WHERE ID = p_eSignID;
  END IF;
  RETURN l_id;
END$$

-- How a person stands to a run: 'owner', 'operator', 'admin' or NULL (also NULL for no such run). A person who
-- is not active and enabled stands in no way. The administrator test uses the effective level.
DROP FUNCTION IF EXISTS us3_run_authority$$
CREATE FUNCTION us3_run_authority( p_personID INT, p_autoflowID INT )
  RETURNS VARCHAR(8)
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_inv   INT DEFAULT NULL;
  DECLARE l_op    INT DEFAULT NULL;
  DECLARE l_found TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  IF ( p_personID IS NULL OR p_autoflowID IS NULL OR us3_gmp_stored_level( p_personID ) IS NULL ) THEN
    RETURN NULL;
  END IF;

  SELECT invID, operatorID, 1 INTO l_inv, l_op, l_found FROM autoflow WHERE ID = p_autoflowID;
  IF ( l_found = 0 ) THEN
    SELECT invID, operatorID, 1 INTO l_inv, l_op, l_found FROM autoflowHistory WHERE ID = p_autoflowID;
  END IF;
  IF ( l_found = 0 ) THEN
    RETURN NULL;
  END IF;

  IF ( l_inv <=> p_personID ) THEN
    RETURN 'owner';
  ELSEIF ( l_op <=> p_personID ) THEN
    RETURN 'operator';
  ELSEIF ( COALESCE( us3_person_authority( p_personID ), 0 ) >= 3 ) THEN
    RETURN 'admin';
  END IF;
  RETURN NULL;
END$$

-- 1 when the person is named in the operator, reviewer or approver list of the run's e-sign row (live, else history)
DROP FUNCTION IF EXISTS us3_run_signer$$
CREATE FUNCTION us3_run_signer( p_personID INT, p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_ops   LONGTEXT;
  DECLARE l_revs  LONGTEXT;
  DECLARE l_apps  LONGTEXT;
  DECLARE l_found TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  IF ( p_personID IS NULL OR us3_gmp_stored_level( p_personID ) IS NULL ) THEN
    RETURN 0;
  END IF;
  SELECT operatorListJson, reviewersListJson, approversListJson, 1 INTO l_ops, l_revs, l_apps, l_found
  FROM   autoflowGMPReportEsign WHERE autoflowID = p_autoflowID;
  IF ( l_found = 0 ) THEN
    SELECT operatorListJson, reviewersListJson, approversListJson, 1 INTO l_ops, l_revs, l_apps, l_found
    FROM   autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID;
  END IF;
  IF ( l_found = 0 ) THEN
    RETURN 0;
  END IF;
  RETURN us3_gmp_list_has( l_ops, p_personID ) OR us3_gmp_list_has( l_revs, p_personID )
         OR us3_gmp_list_has( l_apps, p_personID );
END$$

-- The GMP report rule for one run: active, enabled, stored level 2 or above, and named in the operator,
-- reviewer or approver list of the live e-sign row (the history row only when there is no live row).
DROP FUNCTION IF EXISTS us3_gmp_report_reader$$
CREATE FUNCTION us3_gmp_report_reader( p_personID INT, p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  IF ( COALESCE( us3_gmp_stored_level( p_personID ), 0 ) < 2 ) THEN
    RETURN 0;
  END IF;
  RETURN us3_run_signer( p_personID, p_autoflowID );
END$$

-- 1 when the run has a GMP report row or an e-sign row, live or history
DROP FUNCTION IF EXISTS us3_gmp_run_protected$$
CREATE FUNCTION us3_gmp_run_protected( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE autoflowHistoryID = p_autoflowID )
      OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsign WHERE autoflowID = p_autoflowID )
      OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID );
END$$

-- 1 when the run's signing is complete: its e-sign row has moved to history
DROP FUNCTION IF EXISTS us3_gmp_completed$$
CREATE FUNCTION us3_gmp_completed( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID );
END$$

-- The number of entries in the signed array of an e-sign status document (0 for anything else)
DROP FUNCTION IF EXISTS us3_gmp_signed_count$$
CREATE FUNCTION us3_gmp_signed_count( p_doc LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS INT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( p_doc IS NULL OR NOT JSON_VALID( p_doc ) OR COALESCE( JSON_TYPE( p_doc ), '' ) <> 'OBJECT' ) THEN
    RETURN 0;
  END IF;
  IF ( COALESCE( JSON_TYPE( JSON_EXTRACT( p_doc, '$.signed' ) ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  RETURN JSON_LENGTH( JSON_EXTRACT( p_doc, '$.signed' ) );
END$$

-- The number of entries in the to_sign array (0 for anything else)
DROP FUNCTION IF EXISTS us3_gmp_to_sign_count$$
CREATE FUNCTION us3_gmp_to_sign_count( p_doc LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS INT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( p_doc IS NULL OR NOT JSON_VALID( p_doc ) OR COALESCE( JSON_TYPE( p_doc ), '' ) <> 'OBJECT' ) THEN
    RETURN 0;
  END IF;
  IF ( COALESCE( JSON_TYPE( JSON_EXTRACT( p_doc, '$.to_sign' ) ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  RETURN JSON_LENGTH( JSON_EXTRACT( p_doc, '$.to_sign' ) );
END$$

-- The label (decoded) a signed entry is keyed by
DROP FUNCTION IF EXISTS us3_gmp_signed_key$$
CREATE FUNCTION us3_gmp_signed_key( p_doc LONGTEXT CHARACTER SET utf8mb4, p_i INT )
  RETURNS TEXT CHARACTER SET utf8mb4
  DETERMINISTIC
  NO SQL

BEGIN
  RETURN JSON_UNQUOTE( JSON_EXTRACT( JSON_KEYS( JSON_EXTRACT( p_doc, CONCAT( '$.signed[', p_i, ']' ) ) ), '$[0]' ) );
END$$

-- One field (decoded) of the object a signed entry holds
DROP FUNCTION IF EXISTS us3_gmp_signed_field$$
CREATE FUNCTION us3_gmp_signed_field( p_doc LONGTEXT CHARACTER SET utf8mb4, p_i INT, p_field VARCHAR(32) )
  RETURNS TEXT CHARACTER SET utf8mb4
  DETERMINISTIC
  NO SQL

BEGIN
  RETURN JSON_UNQUOTE( JSON_EXTRACT( JSON_EXTRACT( JSON_EXTRACT( p_doc, CONCAT( '$.signed[', p_i, ']' ) ), '$.*' ),
                                     CONCAT( '$[0].', p_field ) ) );
END$$

-- 1 when every signed entry of the old document is in the new one, in the same place, with the same signer,
-- comment, decision and time. Anything added to an entry (the notifier's stamp) does not count as a change.
DROP FUNCTION IF EXISTS us3_gmp_signed_preserved$$
CREATE FUNCTION us3_gmp_signed_preserved( p_old LONGTEXT CHARACTER SET utf8mb4, p_new LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  SET n = us3_gmp_signed_count( p_old );
  IF ( n = 0 ) THEN
    RETURN 1;
  END IF;
  IF ( us3_gmp_signed_count( p_new ) < n ) THEN
    RETURN 0;
  END IF;
  WHILE ( i < n ) DO
    IF ( NOT ( us3_gmp_signed_key( p_old, i ) <=> us3_gmp_signed_key( p_new, i ) )
         OR NOT ( us3_gmp_signed_field( p_old, i, 'Comment' )  <=> us3_gmp_signed_field( p_new, i, 'Comment' ) )
         OR NOT ( us3_gmp_signed_field( p_old, i, 'Decision' ) <=> us3_gmp_signed_field( p_new, i, 'Decision' ) )
         OR NOT ( us3_gmp_signed_field( p_old, i, 'timeDate' ) <=> us3_gmp_signed_field( p_new, i, 'timeDate' ) ) ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 1;
END$$

-- 1 when everyone who signed in the document is still listed in the same role in the new lists
DROP FUNCTION IF EXISTS us3_gmp_roles_kept$$
CREATE FUNCTION us3_gmp_roles_kept( p_doc LONGTEXT CHARACTER SET utf8mb4,
                                    p_old_ops LONGTEXT CHARACTER SET utf8mb4, p_old_revs LONGTEXT CHARACTER SET utf8mb4,
                                    p_old_apps LONGTEXT CHARACTER SET utf8mb4,
                                    p_new_ops LONGTEXT CHARACTER SET utf8mb4, p_new_revs LONGTEXT CHARACTER SET utf8mb4,
                                    p_new_apps LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;
  DECLARE l_q TEXT CHARACTER SET utf8mb4;

  SET n = us3_gmp_signed_count( p_doc );
  WHILE ( i < n ) DO
    SET l_q = JSON_QUOTE( us3_gmp_signed_key( p_doc, i ) );
    IF ( ( COALESCE( JSON_VALID( p_old_ops ), 0 )  = 1 AND COALESCE( JSON_CONTAINS( p_old_ops,  l_q ), 0 ) = 1
           AND NOT ( COALESCE( JSON_VALID( p_new_ops ), 0 )  = 1 AND COALESCE( JSON_CONTAINS( p_new_ops,  l_q ), 0 ) = 1 ) )
      OR ( COALESCE( JSON_VALID( p_old_revs ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_old_revs, l_q ), 0 ) = 1
           AND NOT ( COALESCE( JSON_VALID( p_new_revs ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_new_revs, l_q ), 0 ) = 1 ) )
      OR ( COALESCE( JSON_VALID( p_old_apps ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_old_apps, l_q ), 0 ) = 1
           AND NOT ( COALESCE( JSON_VALID( p_new_apps ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_new_apps, l_q ), 0 ) = 1 ) ) ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 1;
END$$

-- 1 when the person may be named in a role: active, enabled, stored level 2 or above, and for a reviewer or
-- approver holding that GMP role. p_role is 'operators', 'reviewers' or 'approvers'.
DROP FUNCTION IF EXISTS us3_gmp_assignee_ok$$
CREATE FUNCTION us3_gmp_assignee_ok( p_personID INT, p_role VARCHAR(12) )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_role VARCHAR(12) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_role = NULL;

  IF ( COALESCE( us3_gmp_stored_level( p_personID ), 0 ) < 2 ) THEN
    RETURN 0;
  END IF;
  SELECT gmpReviewerRole INTO l_role FROM people WHERE personID = p_personID;
  RETURN CASE p_role WHEN 'operators' THEN 1
                     WHEN 'reviewers' THEN COALESCE( l_role, '' ) = 'REVIEWER'
                     WHEN 'approvers' THEN COALESCE( l_role, '' ) = 'APPROVER'
                     ELSE 0 END;
END$$

-- Why a set of three role lists cannot be assigned, or '' when it can: each entry names a person who
-- may hold the role, and nobody is named twice. A list that is not valid JSON is left to the column's own check.
DROP FUNCTION IF EXISTS us3_gmp_lists_problem$$
CREATE FUNCTION us3_gmp_lists_problem( p_ops LONGTEXT CHARACTER SET utf8mb4, p_revs LONGTEXT CHARACTER SET utf8mb4,
                                       p_apps LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS VARCHAR(120)
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE r INT DEFAULT 0;
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;
  DECLARE l_role VARCHAR(12);
  DECLARE l_list LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_id INT;
  DECLARE l_seen VARCHAR(4000) DEFAULT ',';

  WHILE ( r < 3 ) DO
    SET l_role = ELT( r + 1, 'operators', 'reviewers', 'approvers' );
    SET l_list = ELT( r + 1, p_ops, p_revs, p_apps );
    IF ( l_list IS NOT NULL AND JSON_VALID( l_list ) ) THEN
      IF ( JSON_TYPE( l_list ) <> 'ARRAY' ) THEN
        RETURN CONCAT( l_role, ' is not a list' );
      END IF;
      SET i = 0;
      SET n = JSON_LENGTH( l_list );
      WHILE ( i < n ) DO
        SET l_id = us3_gmp_entry_id( JSON_UNQUOTE( JSON_EXTRACT( l_list, CONCAT( '$[', i, ']' ) ) ) );
        IF ( l_id IS NULL ) THEN
          RETURN CONCAT( l_role, ' has an entry without a person ID' );
        ELSEIF ( us3_gmp_assignee_ok( l_id, l_role ) = 0 ) THEN
          RETURN CONCAT( 'person ', l_id, ' cannot be assigned as ', l_role );
        ELSEIF ( LOCATE( CONCAT( ',', l_id, ',' ), l_seen ) > 0 ) THEN
          RETURN CONCAT( 'person ', l_id, ' is named twice' );
        END IF;
        SET l_seen = CONCAT( l_seen, l_id, ',' );
        SET i = i + 1;
      END WHILE;
    END IF;
    SET r = r + 1;
  END WHILE;
  RETURN '';
END$$

-- 1 when two JSON arrays hold the same strings in the same order (decoded), 0 otherwise; two missing lists are equal
DROP FUNCTION IF EXISTS us3_gmp_lists_equal$$
CREATE FUNCTION us3_gmp_lists_equal( p_a LONGTEXT CHARACTER SET utf8mb4, p_b LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;
  DECLARE l_a TINYINT;
  DECLARE l_b TINYINT;

  SET l_a = COALESCE( JSON_VALID( p_a ), 0 ) = 1 AND COALESCE( JSON_TYPE( p_a ), '' ) = 'ARRAY';
  SET l_b = COALESCE( JSON_VALID( p_b ), 0 ) = 1 AND COALESCE( JSON_TYPE( p_b ), '' ) = 'ARRAY';
  IF ( l_a = 0 OR l_b = 0 ) THEN
    RETURN l_a = l_b;
  END IF;
  SET n = JSON_LENGTH( p_a );
  IF ( n <> JSON_LENGTH( p_b ) ) THEN
    RETURN 0;
  END IF;
  WHILE ( i < n ) DO
    IF ( NOT ( JSON_UNQUOTE( JSON_EXTRACT( p_a, CONCAT( '$[', i, ']' ) ) ) <=> JSON_UNQUOTE( JSON_EXTRACT( p_b, CONCAT( '$[', i, ']' ) ) ) ) ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 1;
END$$

-- 1 when the label is a key of a signed entry of the status document
DROP FUNCTION IF EXISTS us3_gmp_label_signed$$
CREATE FUNCTION us3_gmp_label_signed( p_doc LONGTEXT CHARACTER SET utf8mb4, p_label TEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  SET n = us3_gmp_signed_count( p_doc );
  WHILE ( i < n ) DO
    IF ( us3_gmp_signed_key( p_doc, i ) <=> p_label ) THEN
      RETURN 1;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 0;
END$$

-- 1 when a role whose every party has signed is given a different list
DROP FUNCTION IF EXISTS us3_gmp_complete_role_changed$$
CREATE FUNCTION us3_gmp_complete_role_changed( p_doc LONGTEXT CHARACTER SET utf8mb4,
                                               p_old LONGTEXT CHARACTER SET utf8mb4, p_new LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  IF ( COALESCE( JSON_VALID( p_old ), 0 ) = 0 OR COALESCE( JSON_TYPE( p_old ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  SET n = JSON_LENGTH( p_old );
  IF ( n = 0 ) THEN
    RETURN 0;
  END IF;
  WHILE ( i < n ) DO
    IF ( us3_gmp_label_signed( p_doc, JSON_UNQUOTE( JSON_EXTRACT( p_old, CONCAT( '$[', i, ']' ) ) ) ) = 0 ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN us3_gmp_lists_equal( p_old, p_new ) = 0;
END$$

-- A refusal: sets the error the caller shows and returns @NOTPERMITTED
DROP FUNCTION IF EXISTS us3_gmp_refuse$$
CREATE FUNCTION us3_gmp_refuse( p_reason VARCHAR(200) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @NOTPERMITTED;
  SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', p_reason );
  RETURN @NOTPERMITTED;
END$$

-- The guard of every run writer. Verifies the caller, then requires a stand in the run:
--   'run'    owner, operator or administrator
--   'owner'  owner or administrator
--   'signer' owner, operator, administrator or a person named in the run's e-sign lists
--   'admin'  administrator
-- A run that does not exist passes, so the procedure reports it as it did before.
DROP FUNCTION IF EXISTS us3_run_guard$$
CREATE FUNCTION us3_run_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_mode VARCHAR(8) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;
  DECLARE l_actor  INT;
  DECLARE l_auth   VARCHAR(8);
  DECLARE l_ok     TINYINT DEFAULT 0;

  SET l_status = verify_user( p_personGUID, p_password );
  IF ( l_status <> @OK ) THEN
    RETURN l_status;
  END IF;
  IF ( p_autoflowID IS NULL OR us3_run_exists( p_autoflowID ) = 0 ) THEN
    RETURN @OK;
  END IF;

  SET l_actor = us3_gmp_actor();
  SET l_auth  = us3_run_authority( l_actor, p_autoflowID );
  SET l_ok = CASE p_mode WHEN 'run'    THEN l_auth IS NOT NULL
                         WHEN 'owner'  THEN COALESCE( l_auth IN ( 'owner', 'admin' ), 0 )
                         WHEN 'signer' THEN l_auth IS NOT NULL OR us3_run_signer( l_actor, p_autoflowID ) = 1
                         WHEN 'admin'  THEN COALESCE( l_auth = 'admin', 0 )
                         ELSE 0 END;
  IF ( l_ok = 1 ) THEN
    RETURN @OK;
  END IF;
  RETURN us3_gmp_refuse( 'only the run''s owner, operator or an administrator may do that for this run' );
END$$

-- The guard of the forward stage writers: the run guard, then the move is forward (or the same stage). A move
-- back needs an administrator and is refused outright once the run has a GMP report row.
DROP FUNCTION IF EXISTS us3_stage_guard$$
CREATE FUNCTION us3_stage_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_new VARCHAR(16) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;
  DECLARE l_cur    INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_cur = NULL;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' );
  IF ( l_status <> @OK OR p_autoflowID IS NULL ) THEN
    RETURN l_status;
  END IF;
  SELECT status + 0 INTO l_cur FROM autoflow WHERE ID = p_autoflowID;
  IF ( l_cur IS NOT NULL
       AND FIELD( p_new, 'LIVE_UPDATE', 'EDITING', 'EDIT_DATA', 'ANALYSIS', 'REPORT', 'E-SIGNATURES' ) < l_cur ) THEN
    IF ( EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE autoflowHistoryID = p_autoflowID ) ) THEN
      RETURN us3_gmp_refuse( 'a run with a GMP report does not move back to an earlier stage' );
    END IF;
    IF ( COALESCE( us3_run_authority( us3_gmp_actor(), p_autoflowID ), '' ) <> 'admin' ) THEN
      RETURN us3_gmp_refuse( 'only an administrator moves a run back to an earlier stage' );
    END IF;
  END IF;
  RETURN @OK;
END$$

-- The guard of the writers that start a run over: an administrator, or the owner or operator of a run that
-- failed. Never for a run that has a GMP report row.
DROP FUNCTION IF EXISTS us3_stage_reset_guard$$
CREATE FUNCTION us3_stage_reset_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;
  DECLARE l_failed INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_failed = 0;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' );
  IF ( l_status <> @OK OR p_autoflowID IS NULL OR us3_run_exists( p_autoflowID ) = 0 ) THEN
    RETURN l_status;
  END IF;
  IF ( EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE autoflowHistoryID = p_autoflowID ) ) THEN
    RETURN us3_gmp_refuse( 'a run with a GMP report is not started over' );
  END IF;
  SELECT COALESCE( failedID, 0 ) INTO l_failed FROM autoflow WHERE ID = p_autoflowID;
  IF ( COALESCE( us3_run_authority( us3_gmp_actor(), p_autoflowID ), '' ) <> 'admin' AND l_failed = 0 ) THEN
    RETURN us3_gmp_refuse( 'only an administrator starts a run that has not failed over' );
  END IF;
  RETURN @OK;
END$$

-- The guard of the delete family. A run with a GMP report row or an e-sign row, live or history, is never deleted
-- from, except the live autoflow row after its history row exists (kind 'move'). Every other run needs a stand.
DROP FUNCTION IF EXISTS us3_delete_guard$$
CREATE FUNCTION us3_delete_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_kind VARCHAR(8) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, IF( p_kind = 'move', 'signer', 'run' ) );
  IF ( l_status <> @OK OR p_autoflowID IS NULL ) THEN
    RETURN l_status;
  END IF;
  IF ( us3_gmp_run_protected( p_autoflowID ) = 1
       AND NOT ( p_kind = 'move' AND EXISTS ( SELECT 1 FROM autoflowHistory WHERE ID = p_autoflowID ) ) ) THEN
    RETURN us3_gmp_refuse( 'the records of a run with a GMP report or e-signatures cannot be deleted' );
  END IF;
  RETURN @OK;
END$$

-- The guard of the report writers: a stand in the run, and no change once signing is complete
DROP FUNCTION IF EXISTS us3_report_guard$$
CREATE FUNCTION us3_report_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_mode VARCHAR(8) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, p_mode );
  IF ( l_status <> @OK OR p_autoflowID IS NULL ) THEN
    RETURN l_status;
  END IF;
  IF ( us3_gmp_completed( p_autoflowID ) = 1 ) THEN
    RETURN us3_gmp_refuse( 'the report of a completed run cannot be replaced' );
  END IF;
  RETURN @OK;
END$$

-- Writes the recovery of a stage to the audit when it was made from outside the run (an administrator who is not
-- a person named in the run's e-sign lists) or when p_always is 1. p_old is the value removed.
DROP PROCEDURE IF EXISTS us3_stage_recover_audit$$
CREATE PROCEDURE us3_stage_recover_audit( p_autoflowID INT, p_stage VARCHAR(32), p_old TEXT, p_always TINYINT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_actor INT;
  DECLARE l_auth  VARCHAR(8);

  SET l_actor = us3_gmp_actor();
  SET l_auth  = us3_run_authority( l_actor, p_autoflowID );
  IF ( p_always = 1 OR ( l_auth = 'admin' AND us3_run_signer( l_actor, p_autoflowID ) = 0 ) ) THEN
    CALL us3_access_audit( 'GMP_STAGE_RECOVER', l_actor, 'autoflow_stage', CONCAT( p_autoflowID, ':', p_stage ),
                           IF( claim_is_owned( p_old ), JSON_REMOVE( p_old, '$.owner' ), p_old ),
                           'unknown', NULL );
  END IF;
END$$

-- ----------------------------------------------------------------------------
-- Evidence triggers. They run for every account, with or without @US3_ACTOR_ID.

DROP TRIGGER IF EXISTS autoflowGMPReportEsignHistory_au_evidence$$
CREATE TRIGGER autoflowGMPReportEsignHistory_au_evidence AFTER UPDATE ON autoflowGMPReportEsignHistory FOR EACH ROW
BEGIN
  IF ( NOT ( NEW.ID <=> OLD.ID AND NEW.autoflowID <=> OLD.autoflowID AND NEW.autoflowName <=> OLD.autoflowName
             AND NEW.operatorListJson <=> OLD.operatorListJson AND NEW.reviewersListJson <=> OLD.reviewersListJson
             AND NEW.approversListJson <=> OLD.approversListJson AND NEW.smeListJson <=> OLD.smeListJson
             AND NEW.eSignStatusJson <=> OLD.eSignStatusJson AND NEW.eSignStatusAll <=> OLD.eSignStatusAll
             AND NEW.createUpdateLogJson <=> OLD.createUpdateLogJson AND NEW.data <=> OLD.data ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a completed e-signature record cannot be changed';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReportEsignHistory_ad_evidence$$
CREATE TRIGGER autoflowGMPReportEsignHistory_ad_evidence AFTER DELETE ON autoflowGMPReportEsignHistory FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a completed e-signature record cannot be deleted';
END$$

DROP TRIGGER IF EXISTS autoflowGMPReportEsign_au_evidence$$
CREATE TRIGGER autoflowGMPReportEsign_au_evidence AFTER UPDATE ON autoflowGMPReportEsign FOR EACH ROW
BEGIN
  IF ( us3_gmp_signed_count( OLD.eSignStatusJson ) > 0 ) THEN
    IF ( us3_gmp_signed_preserved( OLD.eSignStatusJson, NEW.eSignStatusJson ) = 0 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a signature cannot be changed or removed';
    END IF;
    IF ( us3_gmp_roles_kept( OLD.eSignStatusJson, OLD.operatorListJson, OLD.reviewersListJson, OLD.approversListJson,
                             NEW.operatorListJson, NEW.reviewersListJson, NEW.approversListJson ) = 0 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: someone who signed stays in their role';
    END IF;
  END IF;
  IF ( OLD.eSignStatusAll = 'YES' AND NEW.eSignStatusAll <> 'YES' ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a completed signing is not reopened';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReportEsign_ad_evidence$$
CREATE TRIGGER autoflowGMPReportEsign_ad_evidence AFTER DELETE ON autoflowGMPReportEsign FOR EACH ROW
BEGIN
  IF ( us3_gmp_signed_count( OLD.eSignStatusJson ) > 0
       AND NOT EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory h
                        WHERE  h.ID = OLD.ID AND h.autoflowID = OLD.autoflowID
                          AND  h.eSignStatusJson <=> OLD.eSignStatusJson AND h.eSignStatusAll <=> OLD.eSignStatusAll
                          AND  h.operatorListJson <=> OLD.operatorListJson AND h.reviewersListJson <=> OLD.reviewersListJson
                          AND  h.approversListJson <=> OLD.approversListJson AND h.smeListJson <=> OLD.smeListJson
                          AND  h.createUpdateLogJson <=> OLD.createUpdateLogJson AND h.data <=> OLD.data ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a signed e-signature record is deleted only after its history copy exists';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReport_ad_evidence$$
CREATE TRIGGER autoflowGMPReport_ad_evidence AFTER DELETE ON autoflowGMPReport FOR EACH ROW
BEGIN
  IF ( EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = OLD.autoflowHistoryID )
       OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsign e
                   WHERE  e.autoflowID = OLD.autoflowHistoryID AND us3_gmp_signed_count( e.eSignStatusJson ) > 0 ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: the report of a signed run cannot be deleted';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReport_au_evidence$$
CREATE TRIGGER autoflowGMPReport_au_evidence AFTER UPDATE ON autoflowGMPReport FOR EACH ROW
BEGIN
  IF ( EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = OLD.autoflowHistoryID )
       AND NOT ( NEW.data <=> OLD.data AND NEW.html_s <=> OLD.html_s ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: the report of a completed run cannot be replaced';
  END IF;
END$$

-- An operation record of a GMP signature or reassignment is never changed, except that the receipt of a
-- record written without one is completed once.
DROP TRIGGER IF EXISTS operationRecord_au_evidence$$
CREATE TRIGGER operationRecord_au_evidence AFTER UPDATE ON operationRecord FOR EACH ROW
BEGIN
  IF ( OLD.kind LIKE 'gmp.%'
       AND NOT ( NEW.operationID <=> OLD.operationID AND NEW.kind <=> OLD.kind AND NEW.roots <=> OLD.roots
                 AND NEW.actingPersonID <=> OLD.actingPersonID AND NEW.authPersonID <=> OLD.authPersonID
                 AND NEW.client <=> OLD.client AND NEW.requestSHA256 <=> OLD.requestSHA256
                 AND NEW.createdAt <=> OLD.createdAt AND ( OLD.receipt IS NULL OR NEW.receipt <=> OLD.receipt ) ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: an operation record of a signature is not changed';
  END IF;
END$$

DROP TRIGGER IF EXISTS operationRecord_ad_evidence$$
CREATE TRIGGER operationRecord_ad_evidence AFTER DELETE ON operationRecord FOR EACH ROW
BEGIN
  IF ( OLD.kind LIKE 'gmp.%' ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: an operation record of a signature is not deleted';
  END IF;
END$$

-- ----------------------------------------------------------------------------
-- Read-only checks of the evidence

-- The digest of the stored report archive next to the digest in the last gmp.sign receipt for it.
-- result is 'match', 'mismatch' or 'no receipt' (a legacy signature, or a receipt that carries no digest).
-- Analyst level; reads only.
DROP PROCEDURE IF EXISTS gmp_evidence_verify$$
CREATE PROCEDURE gmp_evidence_verify( p_personGUID CHAR(36), p_password VARCHAR(80), p_reportID INT )
  READS SQL DATA

BEGIN
  DECLARE l_current CHAR(64) DEFAULT NULL;
  DECLARE l_receipt TEXT DEFAULT NULL;
  DECLARE l_digest  VARCHAR(64) DEFAULT NULL;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  CALL config();
  IF ( verify_userlevel( p_personGUID, p_password, @US3_ANALYST ) <> @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
  ELSE
    SELECT SHA2( data, 256 ), 1 INTO l_current, l_found FROM autoflowGMPReport WHERE ID = p_reportID;
    IF ( l_found = 0 ) THEN
      SELECT @NO_AUTOFLOW_RECORD AS status;
    ELSE
      SELECT receipt INTO l_receipt FROM operationRecord
      WHERE  kind = 'gmp.sign' AND receipt IS NOT NULL AND JSON_VALID( receipt )
        AND  roots LIKE CONCAT( '%"aggregate":"gmpReport","id":', p_reportID, '}%' )
      ORDER BY createdAt DESC, operationID DESC LIMIT 1;
      IF ( l_receipt IS NOT NULL ) THEN
        SET l_digest = COALESCE( JSON_UNQUOTE( JSON_EXTRACT( l_receipt, '$.report_sha256' ) ),
                                 JSON_UNQUOTE( JSON_EXTRACT( l_receipt, '$.archive_sha256' ) ),
                                 JSON_UNQUOTE( JSON_EXTRACT( l_receipt, '$.data_sha256' ) ) );
      END IF;
      SELECT @OK AS status, l_current AS current_sha256, l_digest AS receipt_sha256,
             CASE WHEN l_digest IS NULL THEN 'no receipt'
                  WHEN LOWER( l_digest ) = LOWER( l_current ) THEN 'match'
                  ELSE 'mismatch' END AS result;
    END IF;
  END IF;
END$$

-- What a person sees of a run's signing in a comparison: the overall status always, and the signer rows
-- (names, decisions, comments, times) only to a person who passes the report rule for that run. The caller is
-- the token's person.
DROP PROCEDURE IF EXISTS gmp_signing_summary$$
CREATE PROCEDURE gmp_signing_summary( p_token VARCHAR(128), p_autoflowID INT )
  READS SQL DATA

gmp_signing_summary: BEGIN
  DECLARE l_actor   INT DEFAULT NULL;
  DECLARE l_status  LONGTEXT DEFAULT NULL;
  DECLARE l_all     VARCHAR(3) DEFAULT NULL;
  DECLARE l_live    TINYINT DEFAULT 1;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_overall VARCHAR(24);
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR us3_gmp_stored_level( l_actor ) IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE gmp_signing_summary;
  END IF;

  SELECT eSignStatusJson, eSignStatusAll, 1 INTO l_status, l_all, l_found
  FROM   autoflowGMPReportEsign WHERE autoflowID = p_autoflowID;
  IF ( l_found = 0 ) THEN
    SELECT eSignStatusJson, eSignStatusAll, 1 INTO l_status, l_all, l_found
    FROM   autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID;
    SET l_live = 0;
  END IF;
  IF ( l_found = 0 ) THEN
    SELECT @NO_AUTOFLOW_RECORD AS status;
    LEAVE gmp_signing_summary;
  END IF;

  SET l_overall = IF( us3_gmp_to_sign_count( l_status ) = 0 OR l_all = 'YES', 'COMPLETED',
                      IF( us3_gmp_signed_count( l_status ) = 0, 'NOT STARTED', 'PARTIALLY COMPLETED' ) );
  IF ( us3_gmp_report_reader( l_actor, p_autoflowID ) = 1 ) THEN
    SELECT @OK AS status, l_overall AS overall, 1 AS may_see_signers, l_live AS live, l_status AS eSignStatusJson;
  ELSE
    SELECT @OK AS status, l_overall AS overall, 0 AS may_see_signers, l_live AS live, NULL AS eSignStatusJson;
  END IF;
END$$

DELIMITER ;
