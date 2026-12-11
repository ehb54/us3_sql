--
-- us3_gmp_esign_procs.sql
--
-- GMP e-signature record: authority helpers for the existing e-signature procedures, and
-- two atomic operations, contract version 1.
--   sign_gmp_review_record     apply the caller's own signature, checked against the expected revision
--   archive_gmp_review_record  copy a fully signed record to history and delete it in one transaction
--   gmp_review_capabilities    supported operation and version pairs
--   get_gmp_review_revision    the stored revision of one e-signature record
-- Authority, as the desktop applies it: only the person at the head of to_sign signs; the run's
-- owner or a user of level 3 or more (a run manager) reassigns, resets and removes; a person who
-- signed may archive a record that is fully signed. Run as us3admin, after us3_autoflow_procs.sql
--

DELIMITER $$

-- Person ID at the head of to_sign ("12. Lname, Fname" gives 12), or NULL when there is none
DROP FUNCTION IF EXISTS gmp_esign_head_id$$
CREATE FUNCTION gmp_esign_head_id( p_json LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS INT
  DETERMINISTIC NO SQL

BEGIN
  DECLARE l_name VARCHAR(400) CHARACTER SET utf8mb4;

  IF ( p_json IS NULL OR JSON_VALID( p_json ) = 0 OR JSON_TYPE( p_json ) <> 'OBJECT' ) THEN
    RETURN NULL;
  END IF;
  IF ( IFNULL( JSON_TYPE( JSON_EXTRACT( p_json, '$.to_sign' ) ), '' ) <> 'ARRAY' OR
       JSON_LENGTH( p_json, '$.to_sign' ) = 0 ) THEN
    RETURN NULL;
  END IF;
  IF ( IFNULL( JSON_TYPE( JSON_EXTRACT( p_json, '$.to_sign[0]' ) ), '' ) <> 'STRING' ) THEN
    RETURN NULL;
  END IF;
  SET l_name = SUBSTRING_INDEX( JSON_VALUE( p_json, '$.to_sign[0]' ), '.', 1 );
  IF ( l_name NOT REGEXP '^[0-9]{1,9}$' ) THEN
    RETURN NULL;
  END IF;
  RETURN CAST( l_name AS UNSIGNED );
END$$

-- 1 when the person already has an entry in signed
DROP FUNCTION IF EXISTS gmp_esign_has_signed$$
CREATE FUNCTION gmp_esign_has_signed( p_json LONGTEXT CHARACTER SET utf8mb4, p_person INT )
  RETURNS TINYINT
  DETERMINISTIC NO SQL

BEGIN
  DECLARE l_n    INT;
  DECLARE l_i    INT DEFAULT 0;
  DECLARE l_k    INT;
  DECLARE l_j    INT;
  DECLARE l_keys LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_key  VARCHAR(400) CHARACTER SET utf8mb4;

  IF ( p_person IS NULL OR p_json IS NULL OR JSON_VALID( p_json ) = 0 OR JSON_TYPE( p_json ) <> 'OBJECT' ) THEN
    RETURN 0;
  END IF;
  IF ( IFNULL( JSON_TYPE( JSON_EXTRACT( p_json, '$.signed' ) ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;

  SET l_n = JSON_LENGTH( p_json, '$.signed' );
  WHILE l_i < l_n DO
    IF ( IFNULL( JSON_TYPE( JSON_EXTRACT( p_json, CONCAT( '$.signed[', l_i, ']' ) ) ), '' ) = 'OBJECT' ) THEN
      SET l_keys = JSON_KEYS( p_json, CONCAT( '$.signed[', l_i, ']' ) );
      SET l_k = JSON_LENGTH( l_keys );
      SET l_j = 0;
      WHILE l_j < l_k DO
        SET l_key = SUBSTRING_INDEX( JSON_VALUE( l_keys, CONCAT( '$[', l_j, ']' ) ), '.', 1 );
        IF ( l_key REGEXP '^[0-9]{1,9}$' AND CAST( l_key AS UNSIGNED ) = p_person ) THEN
          RETURN 1;
        END IF;
        SET l_j = l_j + 1;
      END WHILE;
    END IF;
    SET l_i = l_i + 1;
  END WHILE;
  RETURN 0;
END$$

-- 1 when the verified caller (@US3_ID, @USERLEVEL from verify_user) manages the run: a user of
-- level 3 or more, or the investigator the run belongs to, live or in history
DROP FUNCTION IF EXISTS gmp_esign_is_run_manager$$
CREATE FUNCTION gmp_esign_is_run_manager( p_autoflowID INT )
  RETURNS TINYINT
  READS SQL DATA

BEGIN
  DECLARE l_inv   INT DEFAULT NULL;
  DECLARE l_found INT DEFAULT 0;

  IF ( @US3_ID IS NULL ) THEN
    RETURN 0;
  END IF;
  IF ( @USERLEVEL >= @US3_ADMIN ) THEN
    RETURN 1;
  END IF;

  SELECT COUNT(*), MAX( invID ) INTO l_found, l_inv FROM autoflow WHERE ID = p_autoflowID;
  IF ( l_found = 0 ) THEN
    SELECT MAX( invID ) INTO l_inv FROM autoflowHistory WHERE ID = p_autoflowID;
  END IF;
  RETURN IF( l_inv IS NOT NULL AND l_inv = @US3_ID, 1, 0 );
END$$

-- 1 when the verified caller may copy the record to history or delete it: a run manager, or a person
-- who signed it once it is fully signed. 1 for a missing record, so the caller reports it as missing.
DROP FUNCTION IF EXISTS gmp_esign_may_archive$$
CREATE FUNCTION gmp_esign_may_archive( p_eSignID INT )
  RETURNS TINYINT
  READS SQL DATA

BEGIN
  DECLARE l_found    INT DEFAULT 0;
  DECLARE l_autoflow INT;
  DECLARE l_json     LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_all      VARCHAR(3);

  SELECT COUNT(*), MAX( autoflowID ), MAX( eSignStatusJson ), MAX( eSignStatusAll )
  INTO   l_found, l_autoflow, l_json, l_all
  FROM   autoflowGMPReportEsign WHERE ID = p_eSignID;
  IF ( l_found = 0 ) THEN
    RETURN 1;
  END IF;
  IF ( gmp_esign_is_run_manager( l_autoflow ) = 1 ) THEN
    RETURN 1;
  END IF;
  RETURN IF( l_all = 'YES' AND gmp_esign_has_signed( l_json, @US3_ID ) = 1, 1, 0 );
END$$

-- Capabilities: the operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS gmp_review_capabilities$$
CREATE PROCEDURE gmp_review_capabilities( p_person_guid CHAR(36),
                                          p_credential  VARCHAR(80) )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET @US3_ID = NULL;
  SET l_status = verify_user( p_person_guid, p_credential );
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status = @OK ) THEN
    SELECT 'OK' AS outcome, 'sign_gmp_review_record' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'archive_gmp_review_record', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision of one e-signature record, for the caller to pass as expected_revision.
-- Same access as get_gmp_review_info_by_autoflowID.
DROP PROCEDURE IF EXISTS get_gmp_review_revision$$
CREATE PROCEDURE get_gmp_review_revision( p_person_guid CHAR(36),
                                          p_credential  VARCHAR(80),
                                          p_autoflow_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_user( p_person_guid, p_credential );
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS esign_id, NULL AS revision;
  ELSEIF ( ( SELECT COUNT(*) FROM autoflowGMPReportEsign WHERE autoflowID = p_autoflow_id ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS esign_id, NULL AS revision;
  ELSE
    SELECT 'OK' AS outcome, ID AS esign_id, rowVersion AS revision
    FROM   autoflowGMPReportEsign WHERE autoflowID = p_autoflow_id;
  END IF;
END$$

-- Applies the caller's signature to one e-signature record in one transaction. Only the person
-- at the head of to_sign may sign. The entry is moved from to_sign to signed by the server, so
-- no other part of the stored signature JSON can change.
--
-- Returns one row: outcome, esign_id, revision, complete. The ID and revision are NULL unless
-- the outcome is SAVED or REPLAYED; complete is 1 when no one is left to sign.
--   SAVED                  the signature was written
--   REPLAYED               the same request was saved before; the original result is returned
--   TRANSACTION_ACTIVE     called inside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or the caller is not at the head of to_sign
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   INVALID_PAYLOAD        malformed request
--   NOT_FOUND              the record does not exist
--   ALREADY_COMPLETE       everyone has signed; nothing is left to sign
--   STALE_REVISION         the record changed since expected_revision
--   KEY_CONFLICT           request key reused with other contents or by another person
--   WRITE_FAILED           a database error; the changes of this call were rolled back
DROP PROCEDURE IF EXISTS sign_gmp_review_record$$
CREATE PROCEDURE sign_gmp_review_record( p_person_guid       CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_expected_revision BIGINT UNSIGNED,
                                         p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own         TINYINT DEFAULT 0;
  DECLARE l_prev_coord  INT;
  DECLARE l_prev_acting INT;
  DECLARE l_actor       INT;
  DECLARE l_status      INT;
  DECLARE l_key         CHAR(36);
  DECLARE l_sha         CHAR(64);
  DECLARE l_esign_id    INT;
  DECLARE l_autoflow_id INT;
  DECLARE l_comment     LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_decision    VARCHAR(100) CHARACTER SET utf8mb4;
  DECLARE l_time        VARCHAR(100) CHARACTER SET utf8mb4;
  DECLARE l_count       INT;
  DECLARE l_dup         TINYINT DEFAULT 0;
  DECLARE l_cur_rev     BIGINT UNSIGNED;
  DECLARE l_cur_json    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_cur_all     VARCHAR(3);
  DECLARE l_head        VARCHAR(400) CHARACTER SET utf8mb4;
  DECLARE l_new_json    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_has_signed  TINYINT;
  DECLARE l_complete    TINYINT DEFAULT NULL;
  DECLARE l_revision    BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_rec_kind    VARCHAR(64);
  DECLARE l_rec_actor   INT;
  DECLARE l_rec_sha     CHAR(64);
  DECLARE l_rec_receipt TEXT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_COORDINATED = l_prev_coord;
    SET @US3_ACTING_ID = l_prev_acting;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, NULL AS esign_id, NULL AS revision, NULL AS complete;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'sign_gmp_review_record cannot run inside a transaction';
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS esign_id, NULL AS revision, NULL AS complete;
    LEAVE main;
  END IF;

  SET l_prev_coord  = @US3_COORDINATED;
  SET l_prev_acting = @US3_ACTING_ID;
  SET @US3_COORDINATED = 1;
  SET @US3_ACTING_ID = NULL;
  SET @US3_ID = NULL;

  body: BEGIN
    SET l_status = verify_user( p_person_guid, p_credential );
    SET l_actor  = @US3_ID;
    IF ( l_status <> @OK OR l_actor IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;

    IF ( p_contract_version IS NULL OR p_contract_version <> 1 ) THEN
      SET l_outcome = 'INCOMPATIBLE_CONTRACT';
      SET @US3_LAST_ERROR = 'unsupported contract version';
      LEAVE body;
    END IF;

    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );

    IF ( p_expected_revision IS NULL ) THEN
      SET @US3_LAST_ERROR = 'a signature needs expected_revision';
      LEAVE body;
    END IF;
    IF ( p_payload IS NULL OR JSON_VALID( p_payload ) = 0 OR JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( p_payload ) <> 5 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.esign_id', '$.autoflow_id', '$.comment',
                             '$.decision', '$.time_date' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly esign_id, autoflow_id, comment, decision and time_date';
      LEAVE body;
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.esign_id' ) ) <> 'INTEGER' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.autoflow_id' ) ) <> 'INTEGER' ) THEN
      SET @US3_LAST_ERROR = 'esign_id and autoflow_id must be integers';
      LEAVE body;
    END IF;
    SET l_esign_id    = JSON_VALUE( p_payload, '$.esign_id' );
    SET l_autoflow_id = JSON_VALUE( p_payload, '$.autoflow_id' );
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.comment' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.decision' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.time_date' ) ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'comment, decision and time_date must be text';
      LEAVE body;
    END IF;
    SET l_comment  = JSON_VALUE( p_payload, '$.comment' );
    SET l_decision = JSON_VALUE( p_payload, '$.decision' );
    SET l_time     = JSON_VALUE( p_payload, '$.time_date' );
    IF ( CHAR_LENGTH( l_decision ) = 0 OR CHAR_LENGTH( l_time ) = 0 OR
         CHAR_LENGTH( JSON_VALUE( p_payload, '$.decision' ) ) > 100 OR
         CHAR_LENGTH( JSON_VALUE( p_payload, '$.time_date' ) ) > 100 ) THEN
      SET @US3_LAST_ERROR = 'decision and time_date must be 1 to 100 characters';
      LEAVE body;
    END IF;

    SET l_sha = SHA2( CONCAT_WS( '|', 'gmp.esign.sign', p_contract_version, l_esign_id, l_autoflow_id,
                                 p_expected_revision, SHA2( l_comment, 256 ), SHA2( l_decision, 256 ),
                                 SHA2( l_time, 256 ) ), 256 );

    START TRANSACTION;
    SET l_own = 1;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'gmp.esign.sign', '[]', l_actor, l_actor,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;
      IF ( l_rec_kind <> 'gmp.esign.sign' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;
      SET l_esign_id = JSON_VALUE( l_rec_receipt, '$.esign_id' );
      SET l_revision = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_complete = JSON_VALUE( l_rec_receipt, '$.complete' );
      SET l_outcome  = 'REPLAYED';
      LEAVE body;
    END IF;

    SELECT COUNT(*), MAX( rowVersion ), MAX( eSignStatusJson ), MAX( eSignStatusAll )
    INTO   l_count, l_cur_rev, l_cur_json, l_cur_all
    FROM   autoflowGMPReportEsign
    WHERE  ID = l_esign_id AND autoflowID = l_autoflow_id FOR UPDATE;
    IF ( l_count = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the e-signature record does not exist';
      LEAVE body;
    END IF;

    IF ( l_cur_all = 'YES' OR gmp_esign_head_id( l_cur_json ) IS NULL ) THEN
      SET l_outcome = 'ALREADY_COMPLETE';
      SET @US3_LAST_ERROR = 'no one is left to sign this record';
      LEAVE body;
    END IF;
    IF ( gmp_esign_head_id( l_cur_json ) <> l_actor ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'the caller is not the next person to sign';
      LEAVE body;
    END IF;
    IF ( l_cur_rev <> p_expected_revision ) THEN
      SET l_outcome = 'STALE_REVISION';
      SET @US3_LAST_ERROR = 'the e-signature record changed since expected_revision';
      LEAVE body;
    END IF;

    SET l_head = JSON_VALUE( l_cur_json, '$.to_sign[0]' );
    SET l_new_json = JSON_REMOVE( l_cur_json, '$.to_sign[0]' );
    IF ( IFNULL( JSON_TYPE( JSON_EXTRACT( l_new_json, '$.signed' ) ), '' ) = 'ARRAY' ) THEN
      SET l_new_json = JSON_ARRAY_APPEND( l_new_json, '$.signed',
                         JSON_OBJECT( l_head, JSON_OBJECT( 'Comment', l_comment, 'Decision', l_decision,
                                                           'timeDate', l_time ) ) );
    ELSE
      SET l_new_json = JSON_SET( l_new_json, '$.signed',
                         JSON_ARRAY( JSON_OBJECT( l_head, JSON_OBJECT( 'Comment', l_comment, 'Decision', l_decision,
                                                                        'timeDate', l_time ) ) ) );
    END IF;
    SET l_complete = IF( JSON_LENGTH( l_new_json, '$.to_sign' ) = 0, 1, 0 );

    UPDATE autoflowGMPReportEsign
    SET    eSignStatusJson = l_new_json,
           eSignStatusAll  = IF( l_complete = 1, 'YES', 'NO' )
    WHERE  ID = l_esign_id;

    SELECT rowVersion INTO l_revision FROM autoflowGMPReportEsign WHERE ID = l_esign_id;

    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'gmpReport', 'id', l_autoflow_id ) ),
      receipt = JSON_OBJECT( 'esign_id', l_esign_id, 'revision', l_revision, 'complete', l_complete )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_esign_id = NULL;
    SET l_revision = NULL;
    SET l_complete = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_esign_id AS esign_id, l_revision AS revision, l_complete AS complete;
END$$

-- Copies a fully signed e-signature record to history and deletes it in one transaction. Either
-- both happen or neither does. A run manager, or a person who signed the record, may archive it.
--
-- Returns one row: outcome, esign_id, revision. The ID and the revision of the history row are
-- NULL unless the outcome is SAVED or REPLAYED.
--   SAVED                  the record is in history and gone from the live table
--   REPLAYED               the same request was saved before; the original result is returned
--   TRANSACTION_ACTIVE     called inside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or the caller neither manages the run nor signed
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   INVALID_PAYLOAD        malformed request
--   NOT_FOUND              the record does not exist
--   ALREADY_ARCHIVED       a history row for this record exists
--   NOT_COMPLETE           someone has still to sign
--   STALE_REVISION         the record changed since expected_revision
--   KEY_CONFLICT           request key reused with other contents or by another person
--   WRITE_FAILED           a database error; the changes of this call were rolled back
DROP PROCEDURE IF EXISTS archive_gmp_review_record$$
CREATE PROCEDURE archive_gmp_review_record( p_person_guid       CHAR(36),
                                            p_credential        VARCHAR(80),
                                            p_contract_version  INT UNSIGNED,
                                            p_request_key       CHAR(36),
                                            p_expected_revision BIGINT UNSIGNED,
                                            p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own         TINYINT DEFAULT 0;
  DECLARE l_prev_coord  INT;
  DECLARE l_prev_acting INT;
  DECLARE l_actor       INT;
  DECLARE l_status      INT;
  DECLARE l_key         CHAR(36);
  DECLARE l_sha         CHAR(64);
  DECLARE l_esign_id    INT;
  DECLARE l_autoflow_id INT;
  DECLARE l_count       INT;
  DECLARE l_dup         TINYINT DEFAULT 0;
  DECLARE l_cur_rev     BIGINT UNSIGNED;
  DECLARE l_cur_json    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_cur_all     VARCHAR(3);
  DECLARE l_revision    BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_rec_kind    VARCHAR(64);
  DECLARE l_rec_actor   INT;
  DECLARE l_rec_sha     CHAR(64);
  DECLARE l_rec_receipt TEXT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_COORDINATED = l_prev_coord;
    SET @US3_ACTING_ID = l_prev_acting;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, NULL AS esign_id, NULL AS revision;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'archive_gmp_review_record cannot run inside a transaction';
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS esign_id, NULL AS revision;
    LEAVE main;
  END IF;

  SET l_prev_coord  = @US3_COORDINATED;
  SET l_prev_acting = @US3_ACTING_ID;
  SET @US3_COORDINATED = 1;
  SET @US3_ACTING_ID = NULL;
  SET @US3_ID = NULL;

  body: BEGIN
    SET l_status = verify_user( p_person_guid, p_credential );
    SET l_actor  = @US3_ID;
    IF ( l_status <> @OK OR l_actor IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;

    IF ( p_contract_version IS NULL OR p_contract_version <> 1 ) THEN
      SET l_outcome = 'INCOMPATIBLE_CONTRACT';
      SET @US3_LAST_ERROR = 'unsupported contract version';
      LEAVE body;
    END IF;

    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );

    IF ( p_expected_revision IS NULL ) THEN
      SET @US3_LAST_ERROR = 'an archive needs expected_revision';
      LEAVE body;
    END IF;
    IF ( p_payload IS NULL OR JSON_VALID( p_payload ) = 0 OR JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( p_payload ) <> 2 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.esign_id', '$.autoflow_id' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly esign_id and autoflow_id';
      LEAVE body;
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.esign_id' ) ) <> 'INTEGER' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.autoflow_id' ) ) <> 'INTEGER' ) THEN
      SET @US3_LAST_ERROR = 'esign_id and autoflow_id must be integers';
      LEAVE body;
    END IF;
    SET l_esign_id    = JSON_VALUE( p_payload, '$.esign_id' );
    SET l_autoflow_id = JSON_VALUE( p_payload, '$.autoflow_id' );

    SET l_sha = SHA2( CONCAT_WS( '|', 'gmp.esign.archive', p_contract_version, l_esign_id, l_autoflow_id,
                                 p_expected_revision ), 256 );

    START TRANSACTION;
    SET l_own = 1;

    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'gmp.esign.archive', '[]', l_actor, l_actor,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;
      IF ( l_rec_kind <> 'gmp.esign.archive' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;
      SET l_esign_id = JSON_VALUE( l_rec_receipt, '$.esign_id' );
      SET l_revision = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome  = 'REPLAYED';
      LEAVE body;
    END IF;

    SELECT COUNT(*), MAX( rowVersion ), MAX( eSignStatusJson ), MAX( eSignStatusAll )
    INTO   l_count, l_cur_rev, l_cur_json, l_cur_all
    FROM   autoflowGMPReportEsign
    WHERE  ID = l_esign_id AND autoflowID = l_autoflow_id FOR UPDATE;
    IF ( l_count = 0 ) THEN
      SELECT COUNT(*) INTO l_count FROM autoflowGMPReportEsignHistory
      WHERE  ID = l_esign_id AND autoflowID = l_autoflow_id;
      SET l_outcome = IF( l_count > 0, 'ALREADY_ARCHIVED', 'NOT_FOUND' );
      SET @US3_LAST_ERROR = IF( l_count > 0, 'the record is already in history', 'the e-signature record does not exist' );
      LEAVE body;
    END IF;

    IF ( gmp_esign_is_run_manager( l_autoflow_id ) = 0 AND gmp_esign_has_signed( l_cur_json, l_actor ) = 0 ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'the caller neither manages the run nor signed the record';
      LEAVE body;
    END IF;
    IF ( l_cur_all <> 'YES' ) THEN
      SET l_outcome = 'NOT_COMPLETE';
      SET @US3_LAST_ERROR = 'the record is not fully signed';
      LEAVE body;
    END IF;
    IF ( l_cur_rev <> p_expected_revision ) THEN
      SET l_outcome = 'STALE_REVISION';
      SET @US3_LAST_ERROR = 'the e-signature record changed since expected_revision';
      LEAVE body;
    END IF;

    SELECT COUNT(*) INTO l_count FROM autoflowGMPReportEsignHistory
    WHERE  ID = l_esign_id OR autoflowID = l_autoflow_id;
    IF ( l_count > 0 ) THEN
      SET l_outcome = 'ALREADY_ARCHIVED';
      SET @US3_LAST_ERROR = 'a history row for this record exists';
      LEAVE body;
    END IF;

    -- Explicit columns: the row-version columns are the history row's own
    INSERT INTO autoflowGMPReportEsignHistory ( ID, autoflowID, autoflowName, operatorListJson,
                                                reviewersListJson, approversListJson, smeListJson,
                                                eSignStatusJson, eSignStatusAll, createUpdateLogJson, data )
      SELECT ID, autoflowID, autoflowName, operatorListJson,
             reviewersListJson, approversListJson, smeListJson,
             eSignStatusJson, eSignStatusAll, createUpdateLogJson, data
      FROM   autoflowGMPReportEsign WHERE ID = l_esign_id AND autoflowID = l_autoflow_id;
    IF ( ROW_COUNT() <> 1 ) THEN
      SET l_outcome = 'WRITE_FAILED';
      SET @US3_LAST_ERROR = 'the e-signature record was not copied to history';
      LEAVE body;
    END IF;

    DELETE FROM autoflowGMPReportEsign WHERE ID = l_esign_id AND autoflowID = l_autoflow_id;
    IF ( ROW_COUNT() <> 1 ) THEN
      SET l_outcome = 'WRITE_FAILED';
      SET @US3_LAST_ERROR = 'the e-signature record was not deleted';
      LEAVE body;
    END IF;

    SELECT rowVersion INTO l_revision FROM autoflowGMPReportEsignHistory WHERE ID = l_esign_id;

    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'gmpReport', 'id', l_autoflow_id ) ),
      receipt = JSON_OBJECT( 'esign_id', l_esign_id, 'revision', l_revision )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_esign_id = NULL;
    SET l_revision = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_esign_id AS esign_id, l_revision AS revision;
END$$

DELIMITER ;
