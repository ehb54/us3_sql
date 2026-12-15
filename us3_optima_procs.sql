-- us3_optima_procs.sql: the Optima acquisition plugin's operations, worker leases, run bindings, observations,
-- command outcomes and published artifacts (tables in us3_optima.sql).
-- Run as us3admin after us3_claim_procs.sql, us3_autoflow_txn_procs.sql and us3_gmp_run_procs.sql.
--
-- Each writer is one transaction of its own and refuses to run inside the caller's (TRANSACTION_ACTIVE).
-- It returns one row whose first column is the outcome, named as in us3_procedures.sql. A refusal changes
-- nothing, except that a refusal which ends an operation (the operator lost the right to it, or the run moved
-- on before dispatch or publication) is recorded on the operation as REFUSED and committed.
--
-- Who acts: the caller signs in (a person, or the plugin's service person) and the operator is the acting
-- person (us3_gmp_actor). An operation keeps its operator, and every later step rechecks that operator's
-- instrument permit and stand in the run, whoever the worker is. The command audit record is written for the
-- stored operator by optima_command_audit, which only a registered service account (optimaServiceAccount) calls.
-- One stop or skip at a time per instrument: a request is refused while another command holds the slot, from its
-- request until its outcome is classified or a person reconciles it.
--
-- Operation states: PENDING (recorded, may be claimed), DISPATCHED (marked before the side effect, never
-- dispatched again), DONE, FAILED, UNCERTAIN (the effect cannot be established, awaiting reconciliation)
-- and REFUSED. A lease is the worker's hold on an operation: its owner ID, a generation that rises with
-- every claim, and an expiry. An expired PENDING lease may be taken by another worker. An expired
-- DISPATCHED lease is never taken: recovery makes the operation UNCERTAIN, so nothing is sent twice.
--
-- The workflow handoff uses the desktop's guard: the run lock (the autoflowStages row), the liveUpdate stage
-- free or held by the publishing worker's claim, and the run still at LIVE_UPDATE. Publishing resets liveUpdate
-- to unknown, as the desktop's autoflow_liveupdate_status_revert does after its completion.
-- The handoff procedures take the acting person as an argument: it must be the operation's stored operator, and
-- the caller that person or a registered service account. Their autoflow writes are attributed to the operator.
-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

DELIMITER $$

DROP FUNCTION IF EXISTS optima_uuid_ok$$
CREATE FUNCTION optima_uuid_ok( p_id VARCHAR(64) )
  RETURNS TINYINT
  DETERMINISTIC NO SQL
BEGIN
  RETURN p_id IS NOT NULL AND p_id REGEXP '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$';
END$$

-- The import identity of a native acquisition
DROP FUNCTION IF EXISTS optima_import_identity$$
CREATE FUNCTION optima_import_identity( p_instrumentID INT, p_experimentID INT, p_runID INT )
  RETURNS VARCHAR(191)
  DETERMINISTIC NO SQL
BEGIN
  RETURN CONCAT( 'optima:', p_instrumentID, ':', p_experimentID, ':', p_runID );
END$$

-- Why the operator may not act on the instrument (and run, when one is named), or '' when they may.
-- The operator needs an active account and the instrument permit (or an administrator's level). For a run,
-- the run must be on that instrument and the operator its owner, operator or an administrator.
DROP FUNCTION IF EXISTS optima_actor_problem$$
CREATE FUNCTION optima_actor_problem( p_actor INT, p_instrumentID INT, p_autoflowID INT )
  RETURNS VARCHAR(200)
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  DECLARE l_name    TEXT DEFAULT NULL;
  DECLARE l_runname VARCHAR(300) DEFAULT NULL;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  IF ( p_actor IS NULL OR us3_gmp_stored_level( p_actor ) IS NULL ) THEN
    RETURN 'the operator''s account is not active';
  END IF;
  SELECT name, 1 INTO l_name, l_found FROM instrument WHERE instrumentID = p_instrumentID;
  IF ( l_found = 0 ) THEN
    RETURN 'the instrument does not exist';
  END IF;
  IF ( COALESCE( us3_person_authority( p_actor ), 0 ) < 3
       AND NOT EXISTS ( SELECT 1 FROM permits WHERE personID = p_actor AND instrumentID = p_instrumentID ) ) THEN
    RETURN 'the operator holds no permit for this instrument';
  END IF;
  IF ( p_autoflowID IS NOT NULL ) THEN
    SET l_found = 0;
    SELECT optimaName, 1 INTO l_runname, l_found FROM autoflow WHERE ID = p_autoflowID;
    IF ( l_found = 0 ) THEN
      RETURN 'the run no longer exists';
    END IF;
    IF ( NOT ( l_runname <=> l_name ) ) THEN
      RETURN 'the run is not on this instrument';
    END IF;
    IF ( us3_run_authority( p_actor, p_autoflowID ) IS NULL ) THEN
      RETURN 'only the run''s owner, operator or an administrator may do that for this run';
    END IF;
  END IF;
  RETURN '';
END$$

-- 1 when the worker holds the operation's lease with that generation and it has not expired
DROP FUNCTION IF EXISTS optima_lease_held$$
CREATE FUNCTION optima_lease_held( p_operationID CHAR(36), p_worker CHAR(36), p_generation INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  RETURN EXISTS ( SELECT 1 FROM optimaOperation
                  WHERE  operationID = p_operationID AND leaseOwner = p_worker
                    AND  leaseGeneration = p_generation AND leaseExpiresAt > claim_clock_utc() );
END$$

-- The stop or skip that holds the instrument's single command slot, other than p_exclude, or NULL. A command holds
-- it from the request until its outcome is classified: PENDING, DISPATCHED, or UNCERTAIN with nothing observed.
DROP FUNCTION IF EXISTS optima_command_in_flight$$
CREATE FUNCTION optima_command_in_flight( p_instrumentID INT, p_exclude CHAR(36) )
  RETURNS CHAR(36)
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  DECLARE l_id CHAR(36) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT o.operationID INTO l_id
  FROM   optimaOperation o LEFT JOIN optimaCommandOutcome c ON c.operationID = o.operationID
  WHERE  o.instrumentID = p_instrumentID AND o.kind IN ( 'stop', 'skip' )
    AND  NOT ( o.operationID <=> p_exclude )
    AND  ( o.state IN ( 'PENDING', 'DISPATCHED' ) OR ( o.state = 'UNCERTAIN' AND c.observed IS NULL ) )
  ORDER BY o.createdAt, o.operationID LIMIT 1;
  RETURN l_id;
END$$

-- Claims of one handoff before it is finished FAILED (optimaSetting handoff_max_attempts, 1 to 100, default 5)
DROP FUNCTION IF EXISTS optima_handoff_max_attempts$$
CREATE FUNCTION optima_handoff_max_attempts()
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  DECLARE l_v VARCHAR(255) DEFAULT NULL;
  SELECT MAX( value ) INTO l_v FROM optimaSetting WHERE name = 'handoff_max_attempts';
  IF ( l_v IS NULL OR l_v NOT REGEXP '^[0-9]{1,3}$' ) THEN
    RETURN 5;
  END IF;
  RETURN GREATEST( 1, LEAST( 100, CAST( l_v AS UNSIGNED ) ) );
END$$

-- Finishes a PENDING handoff whose attempts are used up as FAILED (outcome ATTEMPTS_EXHAUSTED). The caller holds
-- the operation row lock and commits.
DROP PROCEDURE IF EXISTS optima_handoff_exhaust$$
CREATE PROCEDURE optima_handoff_exhaust( p_operationID CHAR(36), p_attempts INT, p_now DATETIME )
  MODIFIES SQL DATA
BEGIN
  UPDATE optimaOperation
  SET    state = 'FAILED', outcome = 'ATTEMPTS_EXHAUSTED', leaseOwner = NULL, leaseExpiresAt = NULL,
         evidence = JSON_OBJECT( 'reason', CONCAT( 'the handoff did not complete in ', p_attempts, ' attempts' ),
                                 'attempts', CAST( p_attempts AS SIGNED ), 'max_attempts', CAST( optima_handoff_max_attempts() AS SIGNED ),
                                 'before', JSON_EXTRACT( COALESCE( evidence, 'null' ), '$' ) ),
         completedAt = p_now, updatedAt = p_now
  WHERE  operationID = p_operationID;
  DELETE FROM optimaArtifactUpload WHERE operationID = p_operationID;
END$$

-- 1 for a registered service account of the plugin
DROP FUNCTION IF EXISTS optima_is_service$$
CREATE FUNCTION optima_is_service( p_personID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  RETURN p_personID IS NOT NULL AND us3_gmp_stored_level( p_personID ) IS NOT NULL
         AND EXISTS ( SELECT 1 FROM optimaServiceAccount WHERE personID = p_personID );
END$$

-- 1 when the person may read the operation: its operator, a service account, an administrator, the run's owner or
-- operator, or a holder of the instrument permit
DROP FUNCTION IF EXISTS optima_operation_visible$$
CREATE FUNCTION optima_operation_visible( p_personID INT, p_instrumentID INT, p_autoflowID INT, p_actorID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  IF ( p_personID IS NULL OR us3_gmp_stored_level( p_personID ) IS NULL ) THEN
    RETURN 0;
  END IF;
  RETURN p_personID = p_actorID OR optima_is_service( p_personID ) = 1
         OR COALESCE( us3_person_authority( p_personID ), 0 ) >= 3
         OR ( p_autoflowID IS NOT NULL AND us3_run_authority( p_personID, p_autoflowID ) IS NOT NULL )
         OR EXISTS ( SELECT 1 FROM permits WHERE personID = p_personID AND instrumentID = p_instrumentID );
END$$

-- The result row of the operation procedures. The lease generation is shown only to its holder.
DROP PROCEDURE IF EXISTS optima_result$$
CREATE PROCEDURE optima_result( p_outcome VARCHAR(32), p_operationID CHAR(36), p_worker CHAR(36) )
  READS SQL DATA
BEGIN
  SELECT p_outcome AS outcome,
         IF( p_outcome IN ( 'SAVED', 'REPLAYED' ), '', @US3_LAST_ERROR ) AS error,
         o.operationID AS operation_id, o.kind, o.state, o.outcome AS operation_outcome,
         IF( o.leaseOwner <=> p_worker, o.leaseGeneration, NULL ) AS generation,
         o.leaseExpiresAt AS lease_expires,
         ( SELECT inputID FROM optimaReviewedInput WHERE operationID = o.operationID ) AS input_id,
         ( SELECT artifactID FROM optimaArtifact WHERE operationID = o.operationID ) AS artifact_id
  FROM   ( SELECT 1 AS one ) x
  LEFT JOIN optimaOperation o ON o.operationID = p_operationID;
END$$

-- Records an operation the operator requested, with the reviewed input of a submission.
-- p_payload members, all required: kind, instrument_id, autoflow_id, expected_run_id, expected_stage, reason,
-- confirm_method, reviewed.
--   submit:  autoflow_id, expected_run_id and expected_stage null, reviewed {protocol_id, protocol_revision, input, input_sha256}.
--            Refused (UNSETTLED) while another submission to the instrument is PENDING, DISPATCHED or UNCERTAIN.
--   stop, skip: autoflow_id, expected_run_id and expected_stage integers, a reason, confirm_method (password, pam or
--               none: how the operator's identity was confirmed), reviewed null. Refused (IN_USE) while another
--               command holds the instrument's slot.
--   handoff: autoflow_id and expected_run_id integers, expected_stage and reviewed null
--   confirm_method is null except for a stop or skip.
-- The same operation ID with the same request returns REPLAYED and the operation as it stands now.
-- The same ID with another request, kind or operator returns KEY_CONFLICT.
DROP PROCEDURE IF EXISTS optima_operation_record$$
CREATE PROCEDURE optima_operation_record( p_person_guid  CHAR(36),
                                          p_credential   VARCHAR(80),
                                          p_operation_id CHAR(36),
                                          p_payload      LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own         TINYINT DEFAULT 0;
  DECLARE l_show        TINYINT DEFAULT 0;
  DECLARE l_actor       INT;
  DECLARE l_key         CHAR(36) DEFAULT NULL;
  DECLARE l_kind        VARCHAR(16);
  DECLARE l_instr       INT;
  DECLARE l_run         INT DEFAULT NULL;
  DECLARE l_exprun      INT DEFAULT NULL;
  DECLARE l_stage       INT DEFAULT NULL;
  DECLARE l_reason      TEXT CHARACTER SET utf8mb4 DEFAULT NULL;
  DECLARE l_confirm     VARCHAR(16) DEFAULT NULL;
  DECLARE l_busy        CHAR(36) DEFAULT NULL;
  DECLARE l_dummy       INT;
  DECLARE l_reviewed    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_proto       INT DEFAULT NULL;
  DECLARE l_rev         BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_input       LONGTEXT CHARACTER SET utf8mb4 DEFAULT NULL;
  DECLARE l_isha        VARCHAR(64) DEFAULT NULL;
  DECLARE l_guid        CHAR(36) DEFAULT NULL;
  DECLARE l_cur_rev     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_canon       LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_sha         CHAR(64);
  DECLARE l_why         VARCHAR(200);
  DECLARE l_now         DATETIME;
  DECLARE l_dup         TINYINT DEFAULT 0;
  DECLARE l_rec_kind    VARCHAR(64);
  DECLARE l_rec_actor   INT;
  DECLARE l_rec_sha     CHAR(64);
  DECLARE l_rec_receipt TEXT;
  DECLARE l_input_id    INT DEFAULT NULL;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_operation_record cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_actor = us3_gmp_actor();

    -- Validate the request, without reading any state
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_operation_id ) ) THEN
      SET @US3_LAST_ERROR = 'the operation ID must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );

    IF ( p_payload IS NULL OR JSON_VALID( p_payload ) = 0 OR JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( p_payload ) <> 8 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.kind', '$.instrument_id', '$.autoflow_id', '$.expected_run_id',
                             '$.expected_stage', '$.reason', '$.confirm_method', '$.reviewed' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly kind, instrument_id, autoflow_id, expected_run_id, expected_stage, reason, confirm_method and reviewed';
      LEAVE body;
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.kind' ) ) <> 'STRING'
         OR JSON_VALUE( p_payload, '$.kind' ) COLLATE utf8mb4_bin NOT IN ( 'submit', 'stop', 'skip', 'handoff' ) ) THEN
      SET @US3_LAST_ERROR = 'kind must be submit, stop, skip or handoff';
      LEAVE body;
    END IF;
    SET l_kind = JSON_VALUE( p_payload, '$.kind' );
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.instrument_id' ) ) <> 'INTEGER' ) THEN
      SET @US3_LAST_ERROR = 'instrument_id must be an integer';
      LEAVE body;
    END IF;
    SET l_instr = JSON_VALUE( p_payload, '$.instrument_id' );

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.autoflow_id' ) ) NOT IN ( 'INTEGER', 'NULL' ) OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.expected_run_id' ) ) NOT IN ( 'INTEGER', 'NULL' ) OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.expected_stage' ) ) NOT IN ( 'INTEGER', 'NULL' ) ) THEN
      SET @US3_LAST_ERROR = 'autoflow_id, expected_run_id and expected_stage must be integers or null';
      LEAVE body;
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.autoflow_id' ) ) = 'INTEGER' ) THEN
      SET l_run = JSON_VALUE( p_payload, '$.autoflow_id' );
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.expected_run_id' ) ) = 'INTEGER' ) THEN
      SET l_exprun = JSON_VALUE( p_payload, '$.expected_run_id' );
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.expected_stage' ) ) = 'INTEGER' ) THEN
      SET l_stage = JSON_VALUE( p_payload, '$.expected_stage' );
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.reason' ) ) = 'STRING' ) THEN
      SET l_reason = JSON_VALUE( p_payload, '$.reason' );
      IF ( CHAR_LENGTH( l_reason ) > 1000 ) THEN
        SET @US3_LAST_ERROR = 'reason must be at most 1000 characters';
        LEAVE body;
      END IF;
    ELSEIF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.reason' ) ) <> 'NULL' ) THEN
      SET @US3_LAST_ERROR = 'reason must be text or null';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.confirm_method' ) ) = 'STRING' ) THEN
      SET l_confirm = LEFT( JSON_VALUE( p_payload, '$.confirm_method' ), 16 );
    ELSEIF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.confirm_method' ) ) <> 'NULL' ) THEN
      SET @US3_LAST_ERROR = 'confirm_method must be text or null';
      LEAVE body;
    END IF;
    IF ( l_kind IN ( 'stop', 'skip' ) ) THEN
      IF ( COALESCE( l_confirm, '' ) NOT IN ( 'password', 'pam', 'none' )
           OR CHAR_LENGTH( JSON_VALUE( p_payload, '$.confirm_method' ) ) > 16 ) THEN
        SET @US3_LAST_ERROR = CONCAT( 'a ', l_kind, ' names confirm_method password, pam or none' );
        LEAVE body;
      END IF;
    ELSEIF ( l_confirm IS NOT NULL ) THEN
      SET @US3_LAST_ERROR = 'only a stop or skip names confirm_method';
      LEAVE body;
    END IF;

    SET l_reviewed = JSON_EXTRACT( p_payload, '$.reviewed' );
    IF ( l_kind = 'submit' ) THEN
      IF ( l_run IS NOT NULL OR l_exprun IS NOT NULL OR l_stage IS NOT NULL ) THEN
        SET @US3_LAST_ERROR = 'a submission names no run, expected run or stage';
        LEAVE body;
      END IF;
      IF ( JSON_TYPE( l_reviewed ) <> 'OBJECT' OR JSON_LENGTH( l_reviewed ) <> 4 OR
           JSON_CONTAINS_PATH( l_reviewed, 'all', '$.protocol_id', '$.protocol_revision', '$.input', '$.input_sha256' ) = 0 OR
           JSON_TYPE( JSON_EXTRACT( l_reviewed, '$.protocol_id' ) ) <> 'INTEGER' OR
           JSON_TYPE( JSON_EXTRACT( l_reviewed, '$.protocol_revision' ) ) <> 'INTEGER' OR
           JSON_TYPE( JSON_EXTRACT( l_reviewed, '$.input' ) ) <> 'STRING' OR
           JSON_TYPE( JSON_EXTRACT( l_reviewed, '$.input_sha256' ) ) <> 'STRING' ) THEN
        SET @US3_LAST_ERROR = 'reviewed must hold exactly protocol_id, protocol_revision, input and input_sha256';
        LEAVE body;
      END IF;
      SET l_proto = JSON_VALUE( l_reviewed, '$.protocol_id' );
      SET l_rev   = JSON_VALUE( l_reviewed, '$.protocol_revision' );
      SET l_input = JSON_VALUE( l_reviewed, '$.input' );
      SET l_isha  = LOWER( JSON_VALUE( l_reviewed, '$.input_sha256' ) );
      IF ( CHAR_LENGTH( l_input ) = 0 OR SHA2( l_input, 256 ) <> l_isha ) THEN
        SET @US3_LAST_ERROR = 'input_sha256 is not the SHA-256 of the reviewed input';
        LEAVE body;
      END IF;
    ELSE
      IF ( JSON_TYPE( l_reviewed ) <> 'NULL' ) THEN
        SET @US3_LAST_ERROR = 'only a submission carries reviewed input';
        LEAVE body;
      END IF;
      IF ( l_run IS NULL OR l_exprun IS NULL ) THEN
        SET @US3_LAST_ERROR = CONCAT( 'a ', l_kind, ' names the run and the expected native run' );
        LEAVE body;
      END IF;
      IF ( l_kind IN ( 'stop', 'skip' ) ) THEN
        IF ( l_stage IS NULL ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'a ', l_kind, ' names the expected stage' );
          LEAVE body;
        END IF;
        IF ( CHAR_LENGTH( TRIM( COALESCE( l_reason, '' ) ) ) = 0 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'a ', l_kind, ' needs a reason' );
          LEAVE body;
        END IF;
      ELSEIF ( l_stage IS NOT NULL ) THEN
        SET @US3_LAST_ERROR = 'a handoff names no stage';
        LEAVE body;
      END IF;
    END IF;

    SET l_canon = CONCAT_WS( '|', 'optima.record', l_kind, l_instr, COALESCE( l_run, '~' ), COALESCE( l_exprun, '~' ),
                             COALESCE( l_stage, '~' ), JSON_EXTRACT( p_payload, '$.reason' ), COALESCE( l_confirm, '~' ),
                             COALESCE( l_proto, '~' ), COALESCE( l_rev, '~' ), COALESCE( l_isha, '~' ) );
    SET l_sha = SHA2( l_canon, 256 );

    START TRANSACTION;
    SET l_own = 1;
    SET l_now = claim_clock_utc();

    -- Claim the operation ID. A concurrent identical request waits here for this one to end.
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID, client, requestSHA256 )
      VALUES ( l_key, CONCAT( 'optima.', l_kind ), '[]', l_actor, @US3_ID,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord WHERE operationID = l_key LOCK IN SHARE MODE;
      IF ( l_rec_kind <> CONCAT( 'optima.', l_kind ) OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the operation ID was used for another request';
        LEAVE body;
      END IF;
      SET l_show = 1;
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;

    -- Commands and submissions for one instrument are serialized on its row, taken before this transaction's first
    -- plain read so the checks below see every operation committed before the lock was granted
    -- Lock order: operationRecord, instrument, protocol; never an existing operation row, which other writers lock first
    IF ( l_kind IN ( 'stop', 'skip', 'submit' ) ) THEN
      SELECT instrumentID INTO l_dummy FROM instrument WHERE instrumentID = l_instr FOR UPDATE;
    END IF;

    IF ( NOT EXISTS ( SELECT 1 FROM instrument WHERE instrumentID = l_instr ) ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the instrument does not exist';
      LEAVE body;
    END IF;
    IF ( l_run IS NOT NULL AND NOT EXISTS ( SELECT 1 FROM autoflow WHERE ID = l_run ) ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the run does not exist';
      LEAVE body;
    END IF;
    SET l_why = optima_actor_problem( l_actor, l_instr, l_run );
    IF ( l_why <> '' ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
      LEAVE body;
    END IF;

    IF ( l_kind IN ( 'stop', 'skip' ) ) THEN
      SET l_busy = optima_command_in_flight( l_instr, NULL );
      IF ( l_busy IS NOT NULL ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERROR = CONCAT( 'another command is in progress for this instrument: ', l_busy );
        LEAVE body;
      END IF;
    END IF;

    -- One submission per instrument until it is settled
    IF ( l_kind = 'submit' ) THEN
      SELECT MIN( operationID ) INTO l_busy FROM optimaOperation
      WHERE  instrumentID = l_instr AND kind = 'submit' AND state IN ( 'PENDING', 'DISPATCHED', 'UNCERTAIN' );
      IF ( l_busy IS NOT NULL ) THEN
        SET l_outcome = 'UNSETTLED';
        SET @US3_LAST_ERROR = CONCAT( 'another submission to this instrument is not settled: ', l_busy );
        LEAVE body;
      END IF;
    END IF;

    IF ( l_kind = 'submit' ) THEN
      SELECT MAX( protocolGUID ), MAX( rowVersion ) INTO l_guid, l_cur_rev
      FROM   protocol WHERE protocolID = l_proto LOCK IN SHARE MODE;
      IF ( l_guid IS NULL ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the protocol does not exist';
        LEAVE body;
      END IF;
      IF ( us3_owns_protocol( l_actor, l_proto ) = 0 AND access_can_run_shared( l_actor, l_proto ) = 0
           AND COALESCE( us3_person_authority( l_actor ), 0 ) < 3 ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'MySQL: the operator may not run this protocol';
        LEAVE body;
      END IF;
      IF ( l_cur_rev <> l_rev ) THEN
        SET l_outcome = 'STALE_REVISION';
        SET @US3_LAST_ERROR = CONCAT( 'the protocol changed since it was reviewed (revision ', l_cur_rev, ')' );
        LEAVE body;
      END IF;
    END IF;

    INSERT INTO optimaOperation ( operationID, kind, instrumentID, autoflowID, expectedRunID, expectedStage, actorID,
                                  reason, confirmMethod, state, createdAt, updatedAt )
    VALUES ( l_key, l_kind, l_instr, l_run, l_exprun, l_stage, l_actor, l_reason, l_confirm, 'PENDING', l_now, l_now );

    IF ( l_kind = 'submit' ) THEN
      INSERT INTO optimaReviewedInput ( operationID, protocolID, protocolGUID, protocolRevision, inputSHA256, input, createdAt )
      VALUES ( l_key, l_proto, l_guid, l_rev, l_isha, l_input, l_now );
      SET l_input_id = LAST_INSERT_ID();
    END IF;

    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'optimaOperation', 'id', l_key ) ),
      receipt = JSON_OBJECT( 'operation_id', l_key, 'input_id', CAST( l_input_id AS SIGNED ) )
    WHERE operationID = l_key;

    SET l_show = 1;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), NULL );
END$$

-- Takes the operation's lease for the worker (an owner ID of its own), or refreshes the worker's own lease.
-- A PENDING operation with no lease or an expired one may be taken. A stop or skip waits (IN_USE) while
-- another command holds the instrument's slot (requests are refused then, so this guards older rows only). Before
-- the lease is given, the operator's permit and stand in the run are checked again, and an operation they lost is
-- REFUSED. A submission is also taken back by a service account after dispatch, when its lease expired or was
-- released (DISPATCHED) or its worker's lease expired (UNCERTAIN, LEASE_EXPIRED): it stays or becomes DISPATCHED
-- under a new generation and finds its experiment by marker. A dispatched stop or skip is never taken again.
DROP PROCEDURE IF EXISTS optima_operation_claim$$
CREATE PROCEDURE optima_operation_claim( p_person_guid   CHAR(36),
                                         p_credential    VARCHAR(80),
                                         p_worker        CHAR(36),
                                         p_operation_id  CHAR(36),
                                         p_lease_seconds INT )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_commit  TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_worker  CHAR(36) DEFAULT NULL;
  DECLARE l_secs    INT;
  DECLARE l_now     DATETIME;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_state   VARCHAR(16);
  DECLARE l_instr   INT;
  DECLARE l_run     INT;
  DECLARE l_actor   INT;
  DECLARE l_owner   CHAR(36);
  DECLARE l_expires DATETIME;
  DECLARE l_dummy   INT;
  DECLARE l_why     VARCHAR(200);
  DECLARE l_attempts INT;
  DECLARE l_result   VARCHAR(32);
  DECLARE l_takeback TINYINT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_operation_claim cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) ) THEN
      SET @US3_LAST_ERROR = 'the worker and operation IDs must be GUIDs';
      LEAVE body;
    END IF;
    SET l_secs = COALESCE( p_lease_seconds, claim_lifetime_seconds() );
    IF ( l_secs < 1 OR l_secs > 3600 ) THEN
      SET @US3_LAST_ERROR = 'a lease lasts 1 to 3600 seconds';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;

    SELECT kind, state, outcome, instrumentID, autoflowID, actorID, leaseOwner, leaseExpiresAt, attempts, 1
    INTO   l_kind, l_state, l_result, l_instr, l_run, l_actor, l_owner, l_expires, l_attempts, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now  = claim_clock_utc();

    SET l_takeback = ( l_kind = 'submit' AND optima_is_service( @US3_ID ) = 1
                       AND ( l_state = 'DISPATCHED' OR ( l_state = 'UNCERTAIN' AND l_result <=> 'LEASE_EXPIRED' ) ) );
    IF ( l_state <> 'PENDING' AND l_takeback = 0 ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state, ' and is not claimed again' );
      LEAVE body;
    END IF;
    IF ( l_owner IS NOT NULL AND l_owner <> l_worker AND l_expires > l_now ) THEN
      SET l_outcome = 'IN_USE';
      SET @US3_LAST_ERROR = 'another worker holds the operation';
      LEAVE body;
    END IF;
    IF ( l_takeback = 1 ) THEN
      SET l_why = optima_actor_problem( l_actor, l_instr, NULL );
      IF ( l_why <> '' ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
        LEAVE body;
      END IF;
      UPDATE optimaOperation
      SET    state = 'DISPATCHED', outcome = NULL, leaseOwner = l_worker,
             leaseGeneration = IF( l_owner <=> l_worker AND l_expires > l_now, leaseGeneration, leaseGeneration + 1 ),
             leaseExpiresAt = l_now + INTERVAL l_secs SECOND,
             attempts = IF( l_owner <=> l_worker AND l_expires > l_now, attempts, attempts + 1 ), updatedAt = l_now,
             evidence = IF( l_state = 'UNCERTAIN',
                            JSON_OBJECT( 'resumed_at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ),
                                         'before', JSON_EXTRACT( COALESCE( evidence, 'null' ), '$' ) ),
                            evidence )
      WHERE  operationID = l_key;
      SET l_commit  = 1;
      SET l_outcome = 'SAVED';
      LEAVE body;
    END IF;
    IF ( l_owner <=> l_worker AND l_expires > l_now ) THEN
      UPDATE optimaOperation SET leaseExpiresAt = l_now + INTERVAL l_secs SECOND, updatedAt = l_now
      WHERE  operationID = l_key;
      SET l_commit = 1;
      SET l_outcome = 'SAVED';
      LEAVE body;
    END IF;

    -- A handoff that used up its attempts ends here
    IF ( l_kind = 'handoff' AND l_attempts >= optima_handoff_max_attempts() ) THEN
      CALL optima_handoff_exhaust( l_key, l_attempts, l_now );
      SET l_commit  = 1;
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the handoff did not complete in ', l_attempts, ' attempts and is finished FAILED' );
      LEAVE body;
    END IF;

    -- Competing commands for one instrument are serialized on its row. The check below is this transaction's
    -- first plain read, so it sees every claim committed before the instrument lock was granted.
    IF ( l_kind IN ( 'stop', 'skip' ) ) THEN
      SELECT instrumentID INTO l_dummy FROM instrument WHERE instrumentID = l_instr FOR UPDATE;
      IF ( optima_command_in_flight( l_instr, l_key ) IS NOT NULL ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERROR = 'another command for this instrument is in progress';
        LEAVE body;
      END IF;
    END IF;

    SET l_why = optima_actor_problem( l_actor, l_instr, l_run );
    IF ( l_why <> '' ) THEN
      UPDATE optimaOperation
      SET    state = 'REFUSED', outcome = 'NOT_PERMITTED', leaseOwner = NULL, leaseExpiresAt = NULL,
             evidence = JSON_OBJECT( 'refused', l_why, 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ) ),
             completedAt = l_now, updatedAt = l_now
      WHERE  operationID = l_key;
      SET l_commit = 1;
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
      LEAVE body;
    END IF;

    UPDATE optimaOperation
    SET    leaseOwner = l_worker, leaseGeneration = leaseGeneration + 1,
           leaseExpiresAt = l_now + INTERVAL l_secs SECOND, attempts = attempts + 1, updatedAt = l_now
    WHERE  operationID = l_key;
    SET l_commit = 1;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_commit = 1 ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Extends (p_action 'renew') or gives up (p_action 'release') the worker's lease. A release keeps the
-- operation PENDING for another worker, except a handoff whose attempts are used up, which is finished FAILED
-- (outcome ATTEMPTS_EXHAUSTED). A dispatched operation is never released: its outcome is recorded.
DROP PROCEDURE IF EXISTS optima_operation_lease$$
CREATE PROCEDURE optima_operation_lease( p_person_guid   CHAR(36),
                                         p_credential    VARCHAR(80),
                                         p_action        VARCHAR(8),
                                         p_worker        CHAR(36),
                                         p_operation_id  CHAR(36),
                                         p_generation    INT,
                                         p_lease_seconds INT )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_worker  CHAR(36) DEFAULT NULL;
  DECLARE l_secs    INT;
  DECLARE l_now     DATETIME;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_state   VARCHAR(16);
  DECLARE l_owner   CHAR(36);
  DECLARE l_gen     INT;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_attempts INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_operation_lease cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) OR p_generation IS NULL
         OR COALESCE( p_action, '' ) NOT IN ( 'renew', 'release' ) ) THEN
      SET @US3_LAST_ERROR = 'renew or release needs the worker and operation GUIDs and the lease generation';
      LEAVE body;
    END IF;
    SET l_secs = COALESCE( p_lease_seconds, claim_lifetime_seconds() );
    IF ( l_secs < 1 OR l_secs > 3600 ) THEN
      SET @US3_LAST_ERROR = 'a lease lasts 1 to 3600 seconds';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;

    SELECT state, leaseOwner, leaseGeneration, kind, attempts, 1 INTO l_state, l_owner, l_gen, l_kind, l_attempts, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now  = claim_clock_utc();

    IF ( p_action = 'renew' ) THEN
      IF ( optima_lease_held( l_key, l_worker, p_generation ) = 0 OR l_state NOT IN ( 'PENDING', 'DISPATCHED' ) ) THEN
        SET l_outcome = 'LEASE_NOT_HELD';
        SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
        LEAVE body;
      END IF;
      UPDATE optimaOperation SET leaseExpiresAt = l_now + INTERVAL l_secs SECOND, updatedAt = l_now
      WHERE  operationID = l_key;
    ELSE
      -- An expired lease that nobody took over may still be released by its holder
      IF ( NOT ( l_owner <=> l_worker AND l_gen <=> p_generation ) ) THEN
        SET l_outcome = 'LEASE_NOT_HELD';
        SET @US3_LAST_ERROR = 'the worker does not hold the operation';
        LEAVE body;
      END IF;
      IF ( l_state <> 'PENDING' ) THEN
        SET l_outcome = 'STATUS_CHANGED';
        SET @US3_LAST_ERROR = CONCAT( 'a ', l_state, ' operation is not released' );
        LEAVE body;
      END IF;
      IF ( l_kind = 'handoff' AND l_attempts >= optima_handoff_max_attempts() ) THEN
        -- The last attempt: the handoff ends instead of waiting for another
        CALL optima_handoff_exhaust( l_key, l_attempts, l_now );
      ELSE
        UPDATE optimaOperation SET leaseOwner = NULL, leaseExpiresAt = NULL, updatedAt = l_now
        WHERE  operationID = l_key;
      END IF;
    END IF;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Recovers the operations of workers whose leases expired: a PENDING one is freed for another worker, and a
-- DISPATCHED one becomes UNCERTAIN (and its command outcome uncertain), so it is reconciled and never sent
-- again. Returns outcome, released and uncertain (the counts).
DROP PROCEDURE IF EXISTS optima_operation_recover$$
CREATE PROCEDURE optima_operation_recover( p_person_guid CHAR(36),
                                           p_credential  VARCHAR(80) )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_own       TINYINT DEFAULT 0;
  DECLARE l_now       DATETIME;
  DECLARE l_released  INT DEFAULT 0;
  DECLARE l_uncertain INT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, NULL AS released, NULL AS uncertain;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS released, NULL AS uncertain;
    LEAVE main;
  END IF;
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS released, NULL AS uncertain;
    LEAVE main;
  END IF;

  START TRANSACTION;
  SET l_own = 1;
  SET l_now = claim_clock_utc();

  UPDATE optimaOperation SET leaseOwner = NULL, leaseExpiresAt = NULL, updatedAt = l_now
  WHERE  state = 'PENDING' AND leaseExpiresAt <= l_now;
  SET l_released = ROW_COUNT();

  UPDATE optimaCommandOutcome c JOIN optimaOperation o ON o.operationID = c.operationID
  SET    c.uncertain = 1
  WHERE  o.state = 'DISPATCHED' AND o.leaseExpiresAt <= l_now AND c.observed IS NULL;

  UPDATE optimaOperation
  SET    state = 'UNCERTAIN', outcome = 'LEASE_EXPIRED', leaseOwner = NULL, leaseExpiresAt = NULL, updatedAt = l_now,
         evidence = JSON_OBJECT( 'recovered', 'the worker''s lease expired after dispatch',
                                 'lease_generation', leaseGeneration, 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ) )
  WHERE  state = 'DISPATCHED' AND leaseExpiresAt <= l_now;
  SET l_uncertain = ROW_COUNT();

  -- Staged uploads of operations that ended, or of a lease generation that was taken over
  DELETE u FROM optimaArtifactUpload u JOIN optimaOperation o ON o.operationID = u.operationID
  WHERE  o.state <> 'PENDING' OR u.generation <> o.leaseGeneration;
  DELETE u FROM optimaArtifactUpload u LEFT JOIN optimaOperation o ON o.operationID = u.operationID
  WHERE  o.operationID IS NULL;

  COMMIT;
  SELECT 'SAVED' AS outcome, l_released AS released, l_uncertain AS uncertain;
END$$

-- Marks the operation DISPATCHED, before the worker sends the submission or command, so a restart never sends
-- it twice. The operator's permit and stand are checked again. For a stop or skip the run must still be at
-- LIVE_UPDATE, its selected native run the expected one, and the worker's fresh observation (native run and
-- stage) must match what the operator saw. A mismatch or a lost right ends the operation as REFUSED.
DROP PROCEDURE IF EXISTS optima_operation_dispatch$$
CREATE PROCEDURE optima_operation_dispatch( p_person_guid     CHAR(36),
                                            p_credential      VARCHAR(80),
                                            p_worker          CHAR(36),
                                            p_operation_id    CHAR(36),
                                            p_generation      INT,
                                            p_observed_run_id INT,
                                            p_observed_stage  INT )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_commit  TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_worker  CHAR(36) DEFAULT NULL;
  DECLARE l_now     DATETIME;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_state   VARCHAR(16);
  DECLARE l_instr   INT;
  DECLARE l_run     INT;
  DECLARE l_exprun  INT;
  DECLARE l_stage   INT;
  DECLARE l_actor   INT;
  DECLARE l_status  VARCHAR(32);
  DECLARE l_bound   INT;
  DECLARE l_why     VARCHAR(200) DEFAULT '';
  DECLARE l_refuse  VARCHAR(32) DEFAULT NULL;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_operation_dispatch cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) OR p_generation IS NULL ) THEN
      SET @US3_LAST_ERROR = 'dispatch needs the worker and operation GUIDs and the lease generation';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;

    SELECT kind, state, instrumentID, autoflowID, expectedRunID, expectedStage, actorID, 1
    INTO   l_kind, l_state, l_instr, l_run, l_exprun, l_stage, l_actor, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now  = claim_clock_utc();

    IF ( l_kind = 'handoff' ) THEN
      SET @US3_LAST_ERROR = 'a handoff is published, not dispatched';
      LEAVE body;
    END IF;
    IF ( optima_lease_held( l_key, l_worker, p_generation ) = 0 ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
      LEAVE body;
    END IF;
    IF ( l_state = 'DISPATCHED' ) THEN
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;
    IF ( l_state <> 'PENDING' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state );
      LEAVE body;
    END IF;

    SET l_why = optima_actor_problem( l_actor, l_instr, l_run );
    IF ( l_why <> '' ) THEN
      SET l_refuse = 'NOT_PERMITTED';
    ELSEIF ( l_kind IN ( 'stop', 'skip' ) ) THEN
      SELECT status INTO l_status FROM autoflow WHERE ID = l_run LOCK IN SHARE MODE;
      SELECT MAX( nativeRunID ) INTO l_bound FROM optimaRunBinding WHERE autoflowID = l_run AND selected = 1
      LOCK IN SHARE MODE;
      IF ( l_status <> 'LIVE_UPDATE' ) THEN
        SET l_refuse = 'STATUS_CHANGED';
        SET l_why = CONCAT( 'the run is at ', l_status );
      ELSEIF ( NOT ( l_bound <=> l_exprun ) ) THEN
        SET l_refuse = 'STATUS_CHANGED';
        SET l_why = 'the run''s selected native run is not the one the operator saw';
      ELSEIF ( NOT ( p_observed_run_id <=> l_exprun AND p_observed_stage <=> l_stage ) ) THEN
        SET l_refuse = 'STATUS_CHANGED';
        SET l_why = CONCAT( 'the instrument reports run ', COALESCE( p_observed_run_id, 'none' ), ' stage ',
                            COALESCE( p_observed_stage, 'none' ), ', not run ', l_exprun, ' stage ', l_stage );
      END IF;
    END IF;

    IF ( l_refuse IS NOT NULL ) THEN
      UPDATE optimaOperation
      SET    state = 'REFUSED', outcome = l_refuse, leaseOwner = NULL, leaseExpiresAt = NULL,
             evidence = JSON_OBJECT( 'refused', l_why, 'observed_run_id', CAST( p_observed_run_id AS SIGNED ),
                                     'observed_stage', CAST( p_observed_stage AS SIGNED ), 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ) ),
             completedAt = l_now, updatedAt = l_now
      WHERE  operationID = l_key;
      SET l_commit  = 1;
      SET l_outcome = l_refuse;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
      LEAVE body;
    END IF;

    UPDATE optimaOperation SET state = 'DISPATCHED', dispatchedAt = l_now, updatedAt = l_now
    WHERE  operationID = l_key;
    IF ( l_kind IN ( 'stop', 'skip' ) ) THEN
      INSERT INTO optimaCommandOutcome ( operationID, command, instrumentID, autoflowID, nativeRunID, expectedStage,
                                         requestedBy, requestedAt )
      VALUES ( l_key, l_kind, l_instr, l_run, l_exprun, l_stage, l_actor, l_now );
    END IF;
    SET l_commit  = 1;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_commit = 1 ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Records what the transport reported (p_transport DELIVERED, NOT_DELIVERED or UNCERTAIN, with an optional note)
-- and what was observed afterwards (p_observed APPLIED, NOT_APPLIED or INDETERMINATE) for a dispatched stop or
-- skip. Each is set once. An observation classifies the outcome and ends the operation: APPLIED as DONE,
-- NOT_APPLIED as FAILED, INDETERMINATE as UNCERTAIN (final, the slot is free). A DISPATCHED command needs the
-- worker's lease. An UNCERTAIN one with nothing observed yet (recovered, or given up by its worker) still takes
-- the transport and the observation from any worker, until a person reconciles it.
-- Repeating a recorded value returns REPLAYED, a different one KEY_CONFLICT.
DROP PROCEDURE IF EXISTS optima_command_outcome$$
CREATE PROCEDURE optima_command_outcome( p_person_guid    CHAR(36),
                                         p_credential     VARCHAR(80),
                                         p_worker         CHAR(36),
                                         p_operation_id   CHAR(36),
                                         p_generation     INT,
                                         p_transport      VARCHAR(16),
                                         p_transport_note VARCHAR(500) CHARACTER SET utf8mb4,
                                         p_observed       VARCHAR(16),
                                         p_evidence       LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome   VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own       TINYINT DEFAULT 0;
  DECLARE l_show      TINYINT DEFAULT 0;
  DECLARE l_key       CHAR(36) DEFAULT NULL;
  DECLARE l_worker    CHAR(36) DEFAULT NULL;
  DECLARE l_now       DATETIME;
  DECLARE l_found     TINYINT DEFAULT 0;
  DECLARE l_kind      VARCHAR(16);
  DECLARE l_state     VARCHAR(16);
  DECLARE l_transport VARCHAR(16);
  DECLARE l_observed  VARCHAR(16);
  DECLARE l_new       TINYINT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_command_outcome cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) ) THEN
      SET @US3_LAST_ERROR = 'an outcome needs the worker and operation GUIDs';
      LEAVE body;
    END IF;
    IF ( p_transport IS NOT NULL AND p_transport NOT IN ( 'DELIVERED', 'NOT_DELIVERED', 'UNCERTAIN' ) ) THEN
      SET @US3_LAST_ERROR = 'transport is DELIVERED, NOT_DELIVERED, UNCERTAIN or null';
      LEAVE body;
    END IF;
    IF ( p_observed IS NOT NULL AND p_observed NOT IN ( 'APPLIED', 'NOT_APPLIED', 'INDETERMINATE' ) ) THEN
      SET @US3_LAST_ERROR = 'observed is APPLIED, NOT_APPLIED, INDETERMINATE or null';
      LEAVE body;
    END IF;
    IF ( p_transport IS NULL AND p_observed IS NULL ) THEN
      SET @US3_LAST_ERROR = 'an outcome reports the transport, the observation or both';
      LEAVE body;
    END IF;
    IF ( p_evidence IS NOT NULL AND JSON_VALID( p_evidence ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'evidence must be JSON';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;

    SELECT o.kind, o.state, c.transport, c.observed, 1 INTO l_kind, l_state, l_transport, l_observed, l_found
    FROM   optimaOperation o JOIN optimaCommandOutcome c ON c.operationID = o.operationID
    WHERE  o.operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no dispatched command with that operation ID';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now  = claim_clock_utc();

    IF ( ( p_transport IS NOT NULL AND l_transport IS NOT NULL AND p_transport <> l_transport ) OR
         ( p_observed IS NOT NULL AND l_observed IS NOT NULL AND p_observed <> l_observed ) ) THEN
      SET l_outcome = 'KEY_CONFLICT';
      SET @US3_LAST_ERROR = 'a different outcome is already recorded';
      LEAVE body;
    END IF;
    SET l_new = ( p_transport IS NOT NULL AND l_transport IS NULL ) OR ( p_observed IS NOT NULL AND l_observed IS NULL );
    IF ( l_new = 0 ) THEN
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;
    IF ( NOT ( l_state = 'DISPATCHED' OR ( l_state = 'UNCERTAIN' AND l_observed IS NULL ) ) ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state, ' and its outcome is settled' );
      LEAVE body;
    END IF;
    IF ( l_state = 'DISPATCHED' AND optima_lease_held( l_key, l_worker, p_generation ) = 0 ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
      LEAVE body;
    END IF;

    IF ( p_transport IS NOT NULL AND l_transport IS NULL ) THEN
      UPDATE optimaCommandOutcome
      SET    transport = p_transport, transportAt = l_now, transportNote = p_transport_note,
             uncertain = IF( p_transport = 'UNCERTAIN', 1, uncertain )
      WHERE  operationID = l_key;
    END IF;
    IF ( p_observed IS NOT NULL AND l_observed IS NULL ) THEN
      UPDATE optimaCommandOutcome
      SET    observed = p_observed, observedAt = l_now, observedEvidence = p_evidence,
             uncertain = IF( p_observed = 'INDETERMINATE', 1, uncertain )
      WHERE  operationID = l_key;
      UPDATE optimaOperation
      SET    state = CASE p_observed WHEN 'APPLIED' THEN 'DONE' WHEN 'NOT_APPLIED' THEN 'FAILED' ELSE 'UNCERTAIN' END,
             outcome = p_observed, leaseOwner = NULL, leaseExpiresAt = NULL,
             completedAt = l_now, updatedAt = l_now
      WHERE  operationID = l_key;
    ELSE
      UPDATE optimaOperation SET updatedAt = l_now WHERE operationID = l_key;
    END IF;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Ends a held operation that has no outcome of its own to record: p_state FAILED or REFUSED for any PENDING
-- operation, or for a dispatched submission DONE (once its run binding is recorded), FAILED or UNCERTAIN, or
-- UNCERTAIN for a dispatched command. REFUSED is the worker's refusal before dispatch (stale intent, run or stage
-- mismatch, authorization changed): state and outcome REFUSED, never dispatched. p_evidence is JSON.
-- Ending it again in the same state returns REPLAYED.
DROP PROCEDURE IF EXISTS optima_operation_finish$$
CREATE PROCEDURE optima_operation_finish( p_person_guid  CHAR(36),
                                          p_credential   VARCHAR(80),
                                          p_worker       CHAR(36),
                                          p_operation_id CHAR(36),
                                          p_generation   INT,
                                          p_state        VARCHAR(16),
                                          p_evidence     LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_worker  CHAR(36) DEFAULT NULL;
  DECLARE l_now     DATETIME;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_state   VARCHAR(16);
  DECLARE l_ok      TINYINT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_operation_finish cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) OR p_generation IS NULL
         OR COALESCE( p_state, '' ) NOT IN ( 'DONE', 'FAILED', 'UNCERTAIN', 'REFUSED' ) ) THEN
      SET @US3_LAST_ERROR = 'finish needs the worker and operation GUIDs, the lease generation and DONE, FAILED, UNCERTAIN or REFUSED';
      LEAVE body;
    END IF;
    IF ( p_evidence IS NOT NULL AND JSON_VALID( p_evidence ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'evidence must be JSON';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;

    SELECT kind, state, 1 INTO l_kind, l_state, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now  = claim_clock_utc();

    IF ( l_state = p_state ) THEN
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;
    IF ( optima_lease_held( l_key, l_worker, p_generation ) = 0 ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
      LEAVE body;
    END IF;
    SET l_ok = CASE
      WHEN l_state = 'PENDING'    THEN p_state IN ( 'FAILED', 'REFUSED' )
      WHEN p_state = 'REFUSED'    THEN 0
      WHEN l_state = 'DISPATCHED' AND l_kind = 'submit' THEN 1
      WHEN l_state = 'DISPATCHED' THEN p_state = 'UNCERTAIN'
      ELSE 0 END;
    IF ( l_ok = 0 ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'a ', l_state, ' ', l_kind, ' does not end as ', p_state, ' here' );
      LEAVE body;
    END IF;
    IF ( l_kind = 'submit' AND p_state = 'DONE'
         AND NOT EXISTS ( SELECT 1 FROM optimaRunBinding WHERE operationID = l_key ) ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = 'a submission is done once its native experiment is bound';
      LEAVE body;
    END IF;

    IF ( p_state = 'UNCERTAIN' ) THEN
      UPDATE optimaCommandOutcome SET uncertain = 1 WHERE operationID = l_key;
    END IF;
    UPDATE optimaOperation
    SET    state = p_state, outcome = p_state, evidence = p_evidence, leaseOwner = NULL, leaseExpiresAt = NULL,
           completedAt = IF( p_state = 'UNCERTAIN', NULL, l_now ), updatedAt = l_now
    WHERE  operationID = l_key;
    IF ( p_state <> 'UNCERTAIN' ) THEN
      DELETE FROM optimaArtifactUpload WHERE operationID = l_key;
    END IF;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Resolves an UNCERTAIN operation as DONE or FAILED, with the evidence (JSON, required) that settles it.
-- p_state WITHDRAWN instead ends a PENDING submission that no worker holds a live lease on as REFUSED (outcome
-- WITHDRAWN): it was never sent, and the instrument takes submissions again. IN_USE while a worker holds it.
-- The acting person must be the run's owner, operator or an administrator, or for a submission with no run
-- yet, the operator who requested it or an administrator.
DROP PROCEDURE IF EXISTS optima_operation_reconcile$$
CREATE PROCEDURE optima_operation_reconcile( p_person_guid  CHAR(36),
                                             p_credential   VARCHAR(80),
                                             p_operation_id CHAR(36),
                                             p_state        VARCHAR(16),
                                             p_evidence     LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_now     DATETIME;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_state   VARCHAR(16);
  DECLARE l_run     INT;
  DECLARE l_actor   INT;
  DECLARE l_me      INT;
  DECLARE l_old     LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_owner   CHAR(36);
  DECLARE l_expires DATETIME;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_operation_reconcile cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_me = us3_gmp_actor();
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_operation_id ) OR COALESCE( p_state, '' ) NOT IN ( 'DONE', 'FAILED', 'WITHDRAWN' )
         OR p_evidence IS NULL OR JSON_VALID( p_evidence ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'reconciliation needs the operation GUID, DONE, FAILED or WITHDRAWN and JSON evidence';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );

    START TRANSACTION;
    SET l_own = 1;

    SELECT kind, state, autoflowID, actorID, evidence, leaseOwner, leaseExpiresAt, 1
    INTO   l_kind, l_state, l_run, l_actor, l_old, l_owner, l_expires, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;

    IF ( NOT ( COALESCE( us3_person_authority( l_me ), 0 ) >= 3 AND us3_gmp_stored_level( l_me ) IS NOT NULL
               OR ( l_run IS NOT NULL AND us3_run_authority( l_me, l_run ) IS NOT NULL )
               OR ( l_run IS NULL AND l_me <=> l_actor AND us3_gmp_stored_level( l_me ) IS NOT NULL ) ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the run''s owner, operator or an administrator may reconcile this operation';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now = claim_clock_utc();

    IF ( p_state = 'WITHDRAWN' ) THEN
      IF ( l_kind <> 'submit' OR l_state <> 'PENDING' ) THEN
        SET l_outcome = 'STATUS_CHANGED';
        SET @US3_LAST_ERROR = CONCAT( 'the operation is a ', l_state, ' ', l_kind, ', not a PENDING submission' );
        LEAVE body;
      END IF;
      IF ( l_owner IS NOT NULL AND l_expires > l_now ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERROR = 'a worker holds the submission and may be sending it';
        LEAVE body;
      END IF;
      UPDATE optimaOperation
      SET    state = 'REFUSED', outcome = 'WITHDRAWN', leaseOwner = NULL, leaseExpiresAt = NULL,
             completedAt = l_now, updatedAt = l_now,
             evidence = JSON_OBJECT( 'withdrawn_by', CAST( l_me AS SIGNED ), 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ),
                                     'evidence', JSON_EXTRACT( p_evidence, '$' ),
                                     'before', JSON_EXTRACT( COALESCE( l_old, 'null' ), '$' ) )
      WHERE  operationID = l_key;
      SET l_outcome = 'SAVED';
      LEAVE body;
    END IF;

    IF ( l_state <> 'UNCERTAIN' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state, ', not UNCERTAIN' );
      LEAVE body;
    END IF;

    UPDATE optimaOperation
    SET    state = p_state, outcome = 'RECONCILED', completedAt = l_now, updatedAt = l_now,
           evidence = JSON_OBJECT( 'reconciled_by', CAST( l_me AS SIGNED ), 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ),
                                   'evidence', JSON_EXTRACT( p_evidence, '$' ),
                                   'before', JSON_EXTRACT( COALESCE( l_old, 'null' ), '$' ) )
    WHERE  operationID = l_key;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), NULL );
END$$

-- Records the evidence of a handoff attempt that the worker is about to release (an incomplete set, for example), as
-- evidence.last_attempt of the PENDING operation it holds, so that optima_handoff_exhaust keeps it. Service account only.
-- outcome: SAVED, NOT_PERMITTED, NOT_FOUND, INVALID_PAYLOAD, LEASE_NOT_HELD, STATUS_CHANGED (not a PENDING handoff).
DROP PROCEDURE IF EXISTS optima_handoff_note$$
CREATE PROCEDURE optima_handoff_note( p_person_guid  CHAR(36),
                                      p_credential   VARCHAR(80),
                                      p_worker       CHAR(36),
                                      p_operation_id CHAR(36),
                                      p_generation   INT,
                                      p_evidence     LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_worker  CHAR(36) DEFAULT NULL;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_state   VARCHAR(16);
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_owner   CHAR(36);
  DECLARE l_gen     INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_handoff_note cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the plugin''s service account notes a handoff attempt';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) OR p_generation IS NULL
         OR p_evidence IS NULL OR JSON_VALID( p_evidence ) = 0 OR JSON_TYPE( p_evidence ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'a note needs the worker and operation GUIDs, the lease generation and a JSON object';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;
    SELECT state, kind, leaseOwner, leaseGeneration, 1 INTO l_state, l_kind, l_owner, l_gen, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;
    SET l_show = 1;
    IF ( l_kind <> 'handoff' OR l_state <> 'PENDING' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'a ', l_state, ' ', l_kind, ' operation is not noted' );
      LEAVE body;
    END IF;
    IF ( NOT ( l_owner <=> l_worker AND l_gen <=> p_generation ) ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold the operation';
      LEAVE body;
    END IF;
    UPDATE optimaOperation
    SET    evidence = JSON_OBJECT( 'last_attempt', JSON_EXTRACT( p_evidence, '$' ) ), updatedAt = claim_clock_utc()
    WHERE  operationID = l_key;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Records that a person reviewed a handoff that ended FAILED as blocked (BLOCKED) or after its attempts
-- (ATTEMPTS_EXHAUSTED). The operation stays FAILED. p_evidence is a JSON object with a reason and optionally a
-- deviation reference. evidence.acknowledged gets by, at, reason, deviation and the evidence given, once: a repeat
-- returns REPLAYED and keeps the first. Authorized as optima_operation_reconcile.
-- outcome: SAVED, REPLAYED, NOT_PERMITTED, NOT_FOUND, INVALID_PAYLOAD (also not a blocked or attempt-limited
-- handoff), STATUS_CHANGED (not FAILED).
DROP PROCEDURE IF EXISTS optima_operation_acknowledge$$
CREATE PROCEDURE optima_operation_acknowledge( p_person_guid  CHAR(36),
                                               p_credential   VARCHAR(80),
                                               p_operation_id CHAR(36),
                                               p_evidence     LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_now     DATETIME;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_state   VARCHAR(16);
  DECLARE l_result  VARCHAR(32);
  DECLARE l_run     INT;
  DECLARE l_actor   INT;
  DECLARE l_me      INT;
  DECLARE l_old     LONGTEXT CHARACTER SET utf8mb4;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_operation_acknowledge cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_me = us3_gmp_actor();
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_operation_id ) OR p_evidence IS NULL OR JSON_VALID( p_evidence ) = 0
         OR JSON_TYPE( p_evidence ) <> 'OBJECT'
         OR COALESCE( JSON_TYPE( JSON_EXTRACT( p_evidence, '$.reason' ) ), '' ) <> 'STRING'
         OR CHAR_LENGTH( TRIM( JSON_VALUE( p_evidence, '$.reason' ) ) ) = 0
         OR JSON_TYPE( COALESCE( JSON_EXTRACT( p_evidence, '$.deviation' ), 'null' ) ) NOT IN ( 'STRING', 'NULL' ) ) THEN
      SET @US3_LAST_ERROR = 'an acknowledgement needs the operation GUID and a JSON object with a reason (and optionally a deviation)';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );

    START TRANSACTION;
    SET l_own = 1;

    SELECT kind, state, outcome, autoflowID, actorID, evidence, 1
    INTO   l_kind, l_state, l_result, l_run, l_actor, l_old, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;
    IF ( NOT ( COALESCE( us3_person_authority( l_me ), 0 ) >= 3 AND us3_gmp_stored_level( l_me ) IS NOT NULL
               OR ( l_run IS NOT NULL AND us3_run_authority( l_me, l_run ) IS NOT NULL )
               OR ( l_run IS NULL AND l_me <=> l_actor AND us3_gmp_stored_level( l_me ) IS NOT NULL ) ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the run''s owner, operator or an administrator may acknowledge this operation';
      LEAVE body;
    END IF;
    SET l_show = 1;
    IF ( l_state <> 'FAILED' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state, ', not FAILED' );
      LEAVE body;
    END IF;
    IF ( l_kind <> 'handoff' OR COALESCE( l_result, '' ) NOT IN ( 'BLOCKED', 'ATTEMPTS_EXHAUSTED' ) ) THEN
      SET l_outcome = 'INVALID_PAYLOAD';
      SET @US3_LAST_ERROR = 'only a blocked or attempt-limited handoff is acknowledged';
      LEAVE body;
    END IF;
    IF ( JSON_VALID( l_old ) = 1 AND JSON_CONTAINS_PATH( l_old, 'one', '$.acknowledged' ) = 1 ) THEN
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;

    SET l_now = claim_clock_utc();
    UPDATE optimaOperation
    SET    evidence = JSON_SET( IF( JSON_VALID( l_old ) = 1 AND JSON_TYPE( l_old ) = 'OBJECT', l_old,
                                    JSON_OBJECT( 'before', JSON_EXTRACT( COALESCE( l_old, 'null' ), '$' ) ) ),
                                '$.acknowledged',
                                JSON_OBJECT( 'by', CAST( l_me AS SIGNED ), 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ),
                                             'reason', JSON_VALUE( p_evidence, '$.reason' ),
                                             'deviation', JSON_EXTRACT( COALESCE( JSON_EXTRACT( p_evidence, '$.deviation' ), 'null' ), '$' ),
                                             'evidence', JSON_EXTRACT( p_evidence, '$' ) ) ),
           updatedAt = l_now
    WHERE  operationID = l_key;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), NULL );
END$$

-- Binds a workflow (autoflow row) to the native experiment its submission created, and to a native run of it.
-- p_run_id null records the experiment while it waits for the instrument to start. p_select 1 makes the run
-- the one the workflow follows and imports, and sets autoflow.runID when it is not yet set. Returns outcome,
-- error, binding_id, selected. KEY_CONFLICT: the native run is bound to another workflow, or the workflow
-- already selected another run (reconcile it). STATUS_CHANGED: the run already records another native run.
-- The rights checked are the acting person's, or for the plugin's service account the submission's stored operator's.
DROP PROCEDURE IF EXISTS optima_run_bind$$
CREATE PROCEDURE optima_run_bind( p_person_guid   CHAR(36),
                                  p_credential    VARCHAR(80),
                                  p_operation_id  CHAR(36),
                                  p_autoflow_id   INT,
                                  p_experiment_id INT,
                                  p_run_id        INT,
                                  p_select        TINYINT )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome   VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own       TINYINT DEFAULT 0;
  DECLARE l_actor     INT;
  DECLARE l_op_actor  INT;
  DECLARE l_key       CHAR(36) DEFAULT NULL;
  DECLARE l_now       DATETIME;
  DECLARE l_instr     INT DEFAULT NULL;
  DECLARE l_input     INT DEFAULT NULL;
  DECLARE l_rev       BIGINT UNSIGNED;
  DECLARE l_isha      CHAR(64);
  DECLARE l_expid     INT;
  DECLARE l_runid     INT;
  DECLARE l_found     TINYINT DEFAULT 0;
  DECLARE l_why       VARCHAR(200);
  DECLARE l_binding   INT DEFAULT NULL;
  DECLARE l_bflow     INT DEFAULT NULL;
  DECLARE l_bsel      TINYINT DEFAULT NULL;
  DECLARE l_other     INT DEFAULT NULL;
  DECLARE l_changed   TINYINT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, @US3_LAST_ERROR AS error, NULL AS binding_id, NULL AS selected;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 ) THEN
    SELECT 'TRANSACTION_ACTIVE' AS outcome, 'optima_run_bind cannot run inside a transaction' AS error,
           NULL AS binding_id, NULL AS selected;
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_actor = us3_gmp_actor();
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_operation_id ) OR p_autoflow_id IS NULL OR p_experiment_id IS NULL
         OR COALESCE( p_select, 0 ) NOT IN ( 0, 1 ) OR ( p_select = 1 AND p_run_id IS NULL ) ) THEN
      SET @US3_LAST_ERROR = 'a binding names the submission, the run and the native experiment, and a selection names a native run';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );

    START TRANSACTION;
    SET l_own = 1;
    SET l_now = claim_clock_utc();

    SELECT o.instrumentID, i.inputID, i.protocolRevision, i.inputSHA256, o.actorID
    INTO   l_instr, l_input, l_rev, l_isha, l_op_actor
    FROM   optimaOperation o JOIN optimaReviewedInput i ON i.operationID = o.operationID
    WHERE  o.operationID = l_key AND o.kind = 'submit';
    IF ( l_input IS NULL ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no submission with that operation ID';
      LEAVE body;
    END IF;
    -- The service account binds for the submission's stored operator, whose rights are checked
    IF ( optima_is_service( @US3_ID ) = 1 ) THEN
      SET l_actor = l_op_actor;
    END IF;

    -- The run lock, as the claims take it, then the run
    SELECT autoflowID INTO l_found FROM autoflowStages WHERE autoflowID = p_autoflow_id FOR UPDATE;
    SET l_found = 0;
    SELECT expID, runID, 1 INTO l_expid, l_runid, l_found FROM autoflow WHERE ID = p_autoflow_id FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the run does not exist';
      LEAVE body;
    END IF;
    SET l_why = optima_actor_problem( l_actor, l_instr, p_autoflow_id );
    IF ( l_why <> '' ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
      LEAVE body;
    END IF;
    IF ( NOT ( l_expid <=> p_experiment_id ) ) THEN
      SET l_outcome = 'KEY_CONFLICT';
      SET @US3_LAST_ERROR = CONCAT( 'the run records native experiment ', COALESCE( l_expid, 'none' ) );
      LEAVE body;
    END IF;

    -- The native run's row, or the workflow's waiting row
    SELECT MAX( bindingID ), MAX( autoflowID ), MAX( selected ) INTO l_binding, l_bflow, l_bsel
    FROM   optimaRunBinding
    WHERE  instrumentID = l_instr AND nativeExperimentID = p_experiment_id AND nativeRunID <=> p_run_id
      AND  ( p_run_id IS NOT NULL OR autoflowID = p_autoflow_id );
    IF ( l_binding IS NOT NULL AND l_bflow <> p_autoflow_id ) THEN
      SET l_outcome = 'KEY_CONFLICT';
      SET @US3_LAST_ERROR = CONCAT( 'the native run is bound to run ', l_bflow );
      LEAVE body;
    END IF;

    IF ( p_select = 1 ) THEN
      SELECT MAX( nativeRunID ) INTO l_other FROM optimaRunBinding WHERE autoflowID = p_autoflow_id AND selected = 1;
      IF ( l_other IS NOT NULL AND l_other <> p_run_id ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = CONCAT( 'the run already follows native run ', l_other, '; reconcile it first' );
        LEAVE body;
      END IF;
      IF ( l_runid IS NOT NULL AND l_runid <> p_run_id ) THEN
        SET l_outcome = 'STATUS_CHANGED';
        SET @US3_LAST_ERROR = CONCAT( 'the run records native run ', l_runid );
        LEAVE body;
      END IF;
    END IF;

    IF ( l_binding IS NULL AND p_run_id IS NOT NULL ) THEN
      -- A waiting row of this workflow takes the run, else the run gets a row of its own
      SELECT MAX( bindingID ) INTO l_binding FROM optimaRunBinding
      WHERE  autoflowID = p_autoflow_id AND instrumentID = l_instr AND nativeExperimentID = p_experiment_id
        AND  nativeRunID IS NULL;
      IF ( l_binding IS NOT NULL ) THEN
        UPDATE optimaRunBinding SET nativeRunID = p_run_id WHERE bindingID = l_binding;
        SET l_changed = 1;
      END IF;
    END IF;
    IF ( l_binding IS NULL ) THEN
      INSERT INTO optimaRunBinding ( autoflowID, operationID, inputID, instrumentID, protocolRevision, inputSHA256,
                                     nativeExperimentID, nativeRunID, boundBy, boundAt )
      VALUES ( p_autoflow_id, l_key, l_input, l_instr, l_rev, l_isha, p_experiment_id, p_run_id, l_actor, l_now );
      SET l_binding = LAST_INSERT_ID();
      SET l_changed = 1;
    END IF;

    IF ( p_select = 1 AND l_bsel IS NULL ) THEN
      UPDATE optimaRunBinding SET selected = 1, selectedAt = l_now, selectedBy = l_actor WHERE bindingID = l_binding;
      IF ( l_runid IS NULL ) THEN
        UPDATE autoflow SET runID = p_run_id, runStarted = NOW() WHERE ID = p_autoflow_id;
      END IF;
      SET l_changed = 1;
    END IF;
    SET l_outcome = IF( l_changed = 1, 'SAVED', 'REPLAYED' );
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  IF ( l_outcome IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SELECT l_outcome AS outcome, '' AS error, bindingID AS binding_id, selected
    FROM   optimaRunBinding WHERE bindingID = l_binding;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS binding_id, NULL AS selected;
  END IF;
END$$

-- Selects one of a submission's recorded native runs (bindings with select 0) as the run its workflow follows,
-- for a person who may submit for it: the stored operator, or a person of level 3 or above, with the instrument
-- permit and run authority over the workflow (optima_actor_problem), judged for the signed-in person (an
-- acting person set on the connection is not used). Level 0 is refused. p_reason is required,
-- p_evidence is a JSON object or null. Selecting the selected run again is REPLAYED. KEY_CONFLICT: the workflow
-- already follows another run (never replaced here). STATUS_CHANGED: the workflow records another native run.
-- NOT_FOUND: no such submission, or the run is not recorded for it. Returns outcome, error, binding_id, selected.
DROP PROCEDURE IF EXISTS optima_run_bind_select$$
CREATE PROCEDURE optima_run_bind_select( p_person_guid  CHAR(36),
                                         p_credential   VARCHAR(80),
                                         p_operation_id CHAR(36),
                                         p_run_id       INT,
                                         p_reason       VARCHAR(500) CHARACTER SET utf8mb4,
                                         p_evidence     LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth     INT DEFAULT NULL;
  DECLARE l_outcome  VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own      TINYINT DEFAULT 0;
  DECLARE l_actor    INT;
  DECLARE l_op_actor INT DEFAULT NULL;
  DECLARE l_key      CHAR(36) DEFAULT NULL;
  DECLARE l_instr    INT;
  DECLARE l_level    INT;
  DECLARE l_binding  INT DEFAULT NULL;
  DECLARE l_flow     INT DEFAULT NULL;
  DECLARE l_sel      TINYINT DEFAULT NULL;
  DECLARE l_other    INT DEFAULT NULL;
  DECLARE l_runid    INT DEFAULT NULL;
  DECLARE l_found    TINYINT DEFAULT 0;
  DECLARE l_why      VARCHAR(200);
  DECLARE l_now      DATETIME;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, @US3_LAST_ERROR AS error, NULL AS binding_id, NULL AS selected;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  IF ( @@in_transaction = 1 ) THEN
    SELECT 'TRANSACTION_ACTIVE' AS outcome, 'optima_run_bind_select cannot run inside a transaction' AS error,
           NULL AS binding_id, NULL AS selected;
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_actor = @US3_ID;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_operation_id ) OR COALESCE( p_run_id, 0 ) < 1
         OR CHAR_LENGTH( TRIM( COALESCE( p_reason, '' ) ) ) = 0
         OR ( p_evidence IS NOT NULL AND ( JSON_VALID( p_evidence ) = 0 OR JSON_TYPE( p_evidence ) <> 'OBJECT' ) ) ) THEN
      SET @US3_LAST_ERROR = 'a selection names the submission, a native run and a reason, with evidence as a JSON object or null';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );

    START TRANSACTION;
    SET l_own = 1;
    SET l_now = claim_clock_utc();
    SELECT actorID, instrumentID INTO l_op_actor, l_instr
    FROM   optimaOperation WHERE operationID = l_key AND kind = 'submit';
    IF ( l_op_actor IS NULL ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no submission with that operation ID';
      LEAVE body;
    END IF;
    SELECT MAX( autoflowID ) INTO l_flow FROM optimaRunBinding WHERE operationID = l_key AND nativeRunID = p_run_id;
    IF ( l_flow IS NULL ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the native run is not recorded for this submission';
      LEAVE body;
    END IF;

    -- The run lock, as the claims take it, then the run
    SELECT autoflowID INTO l_found FROM autoflowStages WHERE autoflowID = l_flow FOR UPDATE;
    SET l_found = 0;
    SELECT runID, 1 INTO l_runid, l_found FROM autoflow WHERE ID = l_flow FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the run does not exist';
      LEAVE body;
    END IF;
    SET l_level = us3_gmp_stored_level( l_actor );
    IF ( COALESCE( l_level, 0 ) < 1 OR ( l_actor <> l_op_actor AND l_level < 3 ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the submission''s operator or a person of level 3 or above selects its run';
      LEAVE body;
    END IF;
    SET l_why = optima_actor_problem( l_actor, l_instr, l_flow );
    IF ( l_why <> '' ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
      LEAVE body;
    END IF;

    SELECT bindingID, selected INTO l_binding, l_sel
    FROM   optimaRunBinding WHERE operationID = l_key AND nativeRunID = p_run_id FOR UPDATE;
    IF ( l_sel = 1 ) THEN
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;
    SELECT MAX( nativeRunID ) INTO l_other FROM optimaRunBinding WHERE autoflowID = l_flow AND selected = 1;
    IF ( l_other IS NOT NULL ) THEN
      SET l_outcome = 'KEY_CONFLICT';
      SET @US3_LAST_ERROR = CONCAT( 'the run already follows native run ', l_other );
      LEAVE body;
    END IF;
    IF ( l_runid IS NOT NULL AND l_runid <> p_run_id ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the run records native run ', l_runid );
      LEAVE body;
    END IF;
    UPDATE optimaRunBinding
    SET    selected = 1, selectedAt = l_now, selectedBy = l_actor, selectReason = p_reason, selectEvidence = p_evidence
    WHERE  bindingID = l_binding;
    IF ( l_runid IS NULL ) THEN
      UPDATE autoflow SET runID = p_run_id, runStarted = NOW() WHERE ID = l_flow;
    END IF;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  IF ( l_outcome IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SELECT l_outcome AS outcome, '' AS error, bindingID AS binding_id, selected
    FROM   optimaRunBinding WHERE bindingID = l_binding;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS binding_id, NULL AS selected;
  END IF;
END$$

-- Records one attempt to observe an instrument (p_run_id null) or a run over a connection (p_channel db or tls).
-- p_ok 1 stores the snapshot (JSON) as the last success, p_ok 0 needs the reason the service is degraded.
-- Returns outcome, error, last_success_at, degraded_since, degraded_reason.
DROP PROCEDURE IF EXISTS optima_observation_record$$
CREATE PROCEDURE optima_observation_record( p_person_guid   CHAR(36),
                                            p_credential    VARCHAR(80),
                                            p_instrument_id INT,
                                            p_run_id        INT,
                                            p_channel       VARCHAR(8),
                                            p_ok            TINYINT,
                                            p_reason        VARCHAR(500) CHARACTER SET utf8mb4,
                                            p_snapshot      LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_now DATETIME;
  DECLARE l_run INT;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, @US3_LAST_ERROR AS error, NULL AS last_success_at, NULL AS degraded_since, NULL AS degraded_reason;
    LEAVE main;
  END IF;
  IF ( COALESCE( p_channel, '' ) NOT IN ( 'db', 'tls' ) OR COALESCE( p_ok, -1 ) NOT IN ( 0, 1 )
       OR ( p_ok = 0 AND CHAR_LENGTH( TRIM( COALESCE( p_reason, '' ) ) ) = 0 )
       OR ( p_snapshot IS NOT NULL AND JSON_VALID( p_snapshot ) = 0 ) OR COALESCE( p_run_id, 1 ) < 1 ) THEN
    SELECT 'INVALID_PAYLOAD' AS outcome, 'an observation names db or tls, ok 0 with a reason or 1, a positive run and JSON' AS error,
           NULL AS last_success_at, NULL AS degraded_since, NULL AS degraded_reason;
    LEAVE main;
  END IF;
  IF ( NOT EXISTS ( SELECT 1 FROM instrument WHERE instrumentID = p_instrument_id ) ) THEN
    SELECT 'NOT_FOUND' AS outcome, 'the instrument does not exist' AS error,
           NULL AS last_success_at, NULL AS degraded_since, NULL AS degraded_reason;
    LEAVE main;
  END IF;

  SET l_now = claim_clock_utc();
  SET l_run = COALESCE( p_run_id, 0 );
  -- One statement: the attempt, and the success or the degradation it reports
  INSERT INTO optimaObservation ( instrumentID, nativeRunID, channel, lastAttemptAt, lastSuccessAt,
                                  degradedSince, degradedReason, snapshot )
  VALUES ( p_instrument_id, l_run, p_channel, l_now, IF( p_ok = 1, l_now, NULL ),
           IF( p_ok = 1, NULL, l_now ), IF( p_ok = 1, NULL, p_reason ), IF( p_ok = 1, p_snapshot, NULL ) )
  ON DUPLICATE KEY UPDATE
    lastSuccessAt  = IF( p_ok = 1, l_now, lastSuccessAt ),
    snapshot       = IF( p_ok = 1, p_snapshot, snapshot ),
    degradedSince  = IF( p_ok = 1, NULL, COALESCE( degradedSince, l_now ) ),
    degradedReason = IF( p_ok = 1, NULL, p_reason ),
    lastAttemptAt  = l_now;

  SELECT 'SAVED' AS outcome, '' AS error, lastSuccessAt AS last_success_at, degradedSince AS degraded_since,
         degradedReason AS degraded_reason
  FROM   optimaObservation WHERE instrumentID = p_instrument_id AND nativeRunID = l_run AND channel = p_channel;
END$$

-- Publishes a completed acquisition and advances its run to EDITING in one transaction, for the worker that
-- holds the handoff operation's lease. p_payload members, all required: manifest (text), manifest_sha256,
-- converter_version, data_path, corr_radii (YES or NO), exp_aborted (NO or YES), optics_failed (IP, RI or
-- null), status_id (the remote stop's autoflowStatus row, or null). As the desktop's live-update completion, each
-- flag is written only when it applies and stored values stay otherwise: corrRadii NO when corr_radii is NO,
-- expAborted YES when exp_aborted is YES or status_id is given, statusID and opticsFailedType when given.
-- The guard is the desktop's: the run lock, the liveUpdate stage free or held by this worker's claim for the
-- operator, and the run still at LIVE_UPDATE. liveUpdate is then reset to unknown.
-- The manifest is JSON whose files array lists {name, bytes, sha256} in order. Each file must be staged in full
-- by optima_artifact_chunk_put under this lease generation (chunks 0 to n-1 summing to bytes), with no other
-- file staged, and is moved into optimaArtifactFile and optimaArtifactChunk in the same transaction. sha256 is
-- the manifest's: the server cannot hash a file larger than max_allowed_packet, so the importer verifies it.
-- REPLAYED: this operation, or another for the same acquisition, already published the same manifest, and
-- nothing advances again. KEY_CONFLICT: the acquisition was published with a different manifest.
-- IN_USE: another client holds liveUpdate. STATUS_CHANGED: the run moved on (refused and recorded).
DROP PROCEDURE IF EXISTS optima_artifact_publish$$
CREATE PROCEDURE optima_artifact_publish( p_person_guid  CHAR(36),
                                          p_credential   VARCHAR(80),
                                          p_acting_id    INT,
                                          p_worker       CHAR(36),
                                          p_operation_id CHAR(36),
                                          p_generation   INT,
                                          p_payload      LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome   VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own       TINYINT DEFAULT 0;
  DECLARE l_commit    TINYINT DEFAULT 0;
  DECLARE l_show      TINYINT DEFAULT 0;
  DECLARE l_key       CHAR(36) DEFAULT NULL;
  DECLARE l_worker    CHAR(36) DEFAULT NULL;
  DECLARE l_now       DATETIME;
  DECLARE l_found     TINYINT DEFAULT 0;
  DECLARE l_kind      VARCHAR(16);
  DECLARE l_state     VARCHAR(16);
  DECLARE l_instr     INT;
  DECLARE l_run       INT;
  DECLARE l_exprun    INT;
  DECLARE l_actor     INT;
  DECLARE l_manifest  LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_msha      VARCHAR(64);
  DECLARE l_conv      VARCHAR(100) CHARACTER SET utf8mb4;
  DECLARE l_path      VARCHAR(300) CHARACTER SET utf8mb4;
  DECLARE l_radii     VARCHAR(3) CHARACTER SET utf8mb4;
  DECLARE l_aborted   VARCHAR(3) CHARACTER SET utf8mb4;
  DECLARE l_optics    VARCHAR(2) CHARACTER SET utf8mb4 DEFAULT NULL;
  DECLARE l_statusid  INT DEFAULT NULL;
  DECLARE l_binding   INT DEFAULT NULL;
  DECLARE l_expid     INT;
  DECLARE l_bound     INT;
  DECLARE l_rev       BIGINT UNSIGNED;
  DECLARE l_isha      CHAR(64);
  DECLARE l_identity  VARCHAR(191);
  DECLARE l_art       INT DEFAULT NULL;
  DECLARE l_art_sha   CHAR(64);
  DECLARE l_live      TEXT;
  DECLARE l_current   VARCHAR(32);
  DECLARE l_runid     INT;
  DECLARE l_why       VARCHAR(200);
  DECLARE l_prev_act  INT;
  DECLARE l_nfiles    INT DEFAULT 0;
  DECLARE l_i         INT DEFAULT 0;
  DECLARE l_fname     VARCHAR(255);
  DECLARE l_fbytes    BIGINT;
  DECLARE l_fsha      VARCHAR(64);
  DECLARE l_cnt       INT;
  DECLARE l_min       INT;
  DECLARE l_max       INT;
  DECLARE l_sum       BIGINT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_ACTING_ID = l_prev_act;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET l_prev_act = @US3_ACTING_ID;

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_artifact_publish cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;

    IF ( NOT ( p_acting_id <=> @US3_ID OR optima_is_service( @US3_ID ) = 1 ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the operator or the plugin''s service account publishes';
      LEAVE body;
    END IF;

    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( p_acting_id IS NULL OR NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) OR p_generation IS NULL ) THEN
      SET @US3_LAST_ERROR = 'publish needs the acting person, the worker and operation GUIDs and the lease generation';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );
    IF ( p_payload IS NULL OR JSON_VALID( p_payload ) = 0 OR JSON_TYPE( p_payload ) <> 'OBJECT' OR
         JSON_LENGTH( p_payload ) <> 8 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.manifest', '$.manifest_sha256', '$.converter_version', '$.data_path',
                             '$.corr_radii', '$.exp_aborted', '$.optics_failed', '$.status_id' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly manifest, manifest_sha256, converter_version, data_path, corr_radii, exp_aborted, optics_failed and status_id';
      LEAVE body;
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.manifest' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.manifest_sha256' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.converter_version' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.data_path' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.corr_radii' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.exp_aborted' ) ) <> 'STRING' OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.optics_failed' ) ) NOT IN ( 'STRING', 'NULL' ) OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.status_id' ) ) NOT IN ( 'INTEGER', 'NULL' ) ) THEN
      SET @US3_LAST_ERROR = 'manifest, manifest_sha256, converter_version, data_path, corr_radii and exp_aborted are text, optics_failed text or null, status_id an integer or null';
      LEAVE body;
    END IF;
    SET l_manifest = JSON_VALUE( p_payload, '$.manifest' );
    SET l_msha     = LOWER( JSON_VALUE( p_payload, '$.manifest_sha256' ) );
    SET l_conv     = JSON_VALUE( p_payload, '$.converter_version' );
    SET l_path     = JSON_VALUE( p_payload, '$.data_path' );
    SET l_radii    = JSON_VALUE( p_payload, '$.corr_radii' );
    SET l_aborted  = JSON_VALUE( p_payload, '$.exp_aborted' );
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.optics_failed' ) ) = 'STRING' ) THEN
      SET l_optics = JSON_VALUE( p_payload, '$.optics_failed' );
    END IF;
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.status_id' ) ) = 'INTEGER' ) THEN
      SET l_statusid = JSON_VALUE( p_payload, '$.status_id' );
    END IF;
    IF ( CHAR_LENGTH( l_manifest ) = 0 OR SHA2( l_manifest, 256 ) <> l_msha ) THEN
      SET @US3_LAST_ERROR = 'manifest_sha256 is not the SHA-256 of the manifest';
      LEAVE body;
    END IF;
    IF ( CHAR_LENGTH( l_conv ) NOT BETWEEN 1 AND 100
         OR CHAR_LENGTH( JSON_VALUE( p_payload, '$.data_path' ) ) NOT BETWEEN 1 AND 300 ) THEN
      SET @US3_LAST_ERROR = 'converter_version is 1 to 100 characters and data_path 1 to 300';
      LEAVE body;
    END IF;
    IF ( l_radii COLLATE utf8mb4_bin NOT IN ( 'YES', 'NO' ) OR l_aborted COLLATE utf8mb4_bin NOT IN ( 'NO', 'YES' )
         OR ( l_optics IS NOT NULL AND l_optics COLLATE utf8mb4_bin NOT IN ( 'IP', 'RI' ) ) ) THEN
      SET @US3_LAST_ERROR = 'corr_radii is YES or NO, exp_aborted NO or YES, optics_failed IP, RI or null';
      LEAVE body;
    END IF;
    IF ( JSON_VALID( l_manifest ) = 0 OR COALESCE( JSON_TYPE( JSON_EXTRACT( l_manifest, '$.files' ) ), '' ) <> 'ARRAY'
         OR COALESCE( JSON_LENGTH( l_manifest, '$.files' ), 0 ) < 1 ) THEN
      SET @US3_LAST_ERROR = 'the manifest is JSON with a files array';
      LEAVE body;
    END IF;
    SET l_nfiles = JSON_LENGTH( l_manifest, '$.files' );
    WHILE ( l_i < l_nfiles ) DO
      IF ( COALESCE( JSON_TYPE( JSON_EXTRACT( l_manifest, CONCAT( '$.files[', l_i, '].name' ) ) ), '' ) <> 'STRING'
           OR COALESCE( JSON_TYPE( JSON_EXTRACT( l_manifest, CONCAT( '$.files[', l_i, '].bytes' ) ) ), '' ) <> 'INTEGER'
           OR COALESCE( JSON_TYPE( JSON_EXTRACT( l_manifest, CONCAT( '$.files[', l_i, '].sha256' ) ) ), '' ) <> 'STRING'
           OR JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].name' ) ) NOT REGEXP '^[A-Za-z0-9][A-Za-z0-9._-]{0,254}$'
           OR JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].sha256' ) ) NOT REGEXP '^[0-9a-f]{64}$'
           OR JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].bytes' ) ) < 1 ) THEN
        SET @US3_LAST_ERROR = CONCAT( 'manifest file ', l_i, ' needs a plain name, bytes of at least 1 and a lowercase sha256' );
        LEAVE body;
      END IF;
      SET l_i = l_i + 1;
    END WHILE;

    START TRANSACTION;
    SET l_own = 1;

    SELECT kind, state, instrumentID, autoflowID, expectedRunID, actorID, 1
    INTO   l_kind, l_state, l_instr, l_run, l_exprun, l_actor, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 OR l_kind <> 'handoff' ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no handoff with that operation ID';
      LEAVE body;
    END IF;
    IF ( p_acting_id <> l_actor ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: the acting person is not the operation''s operator';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now  = claim_clock_utc();
    SET @US3_ACTING_ID = l_actor;

    -- A repeat of this operation's publication
    SELECT MAX( artifactID ), MAX( manifestSHA256 ) INTO l_art, l_art_sha FROM optimaArtifact WHERE operationID = l_key
    LOCK IN SHARE MODE;
    IF ( l_art IS NOT NULL ) THEN
      SET l_outcome = IF( l_art_sha = l_msha, 'REPLAYED', 'KEY_CONFLICT' );
      SET @US3_LAST_ERROR = IF( l_art_sha = l_msha, '', 'the operation published a different manifest' );
      LEAVE body;
    END IF;

    IF ( optima_lease_held( l_key, l_worker, p_generation ) = 0 ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
      LEAVE body;
    END IF;
    IF ( l_state <> 'PENDING' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state );
      LEAVE body;
    END IF;

    -- The run lock first, as the desktop's liveUpdate claim takes it
    SET l_found = 0;
    SELECT liveUpdate, 1 INTO l_live, l_found FROM autoflowStages WHERE autoflowID = l_run FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the run has no stages row';
      LEAVE body;
    END IF;

    SELECT bindingID, nativeExperimentID, nativeRunID, protocolRevision, inputSHA256
    INTO   l_binding, l_expid, l_bound, l_rev, l_isha
    FROM   optimaRunBinding WHERE autoflowID = l_run AND selected = 1 LOCK IN SHARE MODE;
    IF ( l_binding IS NULL OR NOT ( l_bound <=> l_exprun ) ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = 'the run does not follow the native run the handoff names';
      LEAVE body;
    END IF;

    -- One publication per acquisition, whichever operation asks
    SET l_identity = optima_import_identity( l_instr, l_expid, l_bound );
    SELECT MAX( artifactID ), MAX( manifestSHA256 ) INTO l_art, l_art_sha FROM optimaArtifact WHERE importIdentity = l_identity
    LOCK IN SHARE MODE;
    IF ( l_art IS NOT NULL ) THEN
      IF ( l_art_sha <> l_msha ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the acquisition was published with a different manifest';
        LEAVE body;
      END IF;
      UPDATE optimaOperation
      SET    state = 'DONE', outcome = 'REPLAYED', leaseOwner = NULL, leaseExpiresAt = NULL,
             evidence = JSON_OBJECT( 'published_as', CAST( l_art AS SIGNED ) ), completedAt = l_now, updatedAt = l_now
      WHERE  operationID = l_key;
      DELETE FROM optimaArtifactUpload WHERE operationID = l_key;
      SET l_commit  = 1;
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;

    IF ( NOT ( claim_is_free( l_live ) OR ( claim_is_owned( l_live ) AND claim_owner( l_live ) = l_worker
                                            AND claim_person( l_live ) <=> l_actor ) ) ) THEN
      SET l_outcome = 'IN_USE';
      SET @US3_LAST_ERROR = 'another client is completing the live update of this run';
      LEAVE body;
    END IF;

    SET l_why = optima_actor_problem( l_actor, l_instr, l_run );
    IF ( l_why = '' ) THEN
      CALL autoflow_status_expect( l_run, 'LIVE_UPDATE', l_current );
      IF ( @US3_LAST_ERRNO = @STATUS_CHANGED ) THEN
        SET l_why = CONCAT( 'the run is at ', l_current );
      ELSE
        SELECT runID INTO l_runid FROM autoflow WHERE ID = l_run;
        IF ( NOT ( l_runid <=> l_bound ) ) THEN
          SET l_why = CONCAT( 'the run records native run ', COALESCE( l_runid, 'none' ) );
        END IF;
      END IF;
      SET l_outcome = IF( l_why = '', 'SAVED', 'STATUS_CHANGED' );
      IF ( l_why = '' AND l_statusid IS NOT NULL
           AND NOT EXISTS ( SELECT 1 FROM autoflowStatus WHERE ID = l_statusid AND autoflowID = l_run ) ) THEN
        SET l_outcome = 'INVALID_PAYLOAD';
        SET @US3_LAST_ERROR = 'status_id is not this run''s status record';
        LEAVE body;
      END IF;
    ELSE
      SET l_outcome = 'NOT_PERMITTED';
    END IF;
    IF ( l_why <> '' ) THEN
      UPDATE optimaOperation
      SET    state = 'REFUSED', outcome = l_outcome, leaseOwner = NULL, leaseExpiresAt = NULL,
             evidence = JSON_OBJECT( 'refused', l_why, 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ) ),
             completedAt = l_now, updatedAt = l_now
      WHERE  operationID = l_key;
      DELETE FROM optimaArtifactUpload WHERE operationID = l_key;
      SET l_commit = 1;
      SET @US3_LAST_ERRNO = @OK;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
      LEAVE body;
    END IF;

    -- The staged files must be exactly the manifest's, each complete
    IF ( ( SELECT COUNT( DISTINCT fileName ) FROM optimaArtifactUpload
           WHERE operationID = l_key AND generation = p_generation ) <> l_nfiles ) THEN
      SET l_outcome = 'INVALID_PAYLOAD';
      SET @US3_LAST_ERROR = 'the staged files are not the manifest''s files';
      LEAVE body;
    END IF;
    SET l_i = 0;
    WHILE ( l_i < l_nfiles ) DO
      SET l_fname  = JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].name' ) );
      SET l_fbytes = JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].bytes' ) );
      SELECT COUNT(*), MIN( seq ), MAX( seq ), SUM( LENGTH( chunk ) ) INTO l_cnt, l_min, l_max, l_sum
      FROM   optimaArtifactUpload WHERE operationID = l_key AND generation = p_generation AND fileName = l_fname;
      IF ( l_cnt = 0 OR l_min <> 0 OR l_max <> l_cnt - 1 OR NOT ( l_sum <=> l_fbytes ) ) THEN
        SET l_outcome = 'INVALID_PAYLOAD';
        SET @US3_LAST_ERROR = CONCAT( 'the staged file ', l_fname, ' is not complete' );
        LEAVE body;
      END IF;
      SET l_i = l_i + 1;
    END WHILE;

    INSERT INTO optimaArtifact ( importIdentity, operationID, bindingID, instrumentID, autoflowID, nativeExperimentID,
                                 nativeRunID, protocolRevision, inputSHA256, converterVersion, manifest, manifestSHA256,
                                 dataPath, publishedBy, publishedAt )
    VALUES ( l_identity, l_key, l_binding, l_instr, l_run, l_expid, l_bound, l_rev, l_isha, l_conv, l_manifest, l_msha,
             l_path, l_actor, l_now );
    SET l_art = LAST_INSERT_ID();
    SET l_i = 0;
    WHILE ( l_i < l_nfiles ) DO
      SET l_fname  = JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].name' ) );
      SET l_fbytes = JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].bytes' ) );
      SET l_fsha   = JSON_VALUE( l_manifest, CONCAT( '$.files[', l_i, '].sha256' ) );
      INSERT INTO optimaArtifactChunk ( artifactID, ord, seq, chunk )
      SELECT l_art, l_i, seq, chunk FROM optimaArtifactUpload
      WHERE  operationID = l_key AND generation = p_generation AND fileName = l_fname;
      SET l_cnt = ROW_COUNT();
      INSERT INTO optimaArtifactFile ( artifactID, ord, fileName, bytes, sha256, chunks )
      VALUES ( l_art, l_i, l_fname, l_fbytes, l_fsha, l_cnt );
      SET l_i = l_i + 1;
    END WHILE;
    DELETE FROM optimaArtifactUpload WHERE operationID = l_key;

    -- The desktop's LIVE UPDATE completion in one statement: each flag only when it applies
    UPDATE autoflow
    SET    dataPath = l_path, status = 'EDITING',
           corrRadii = IF( l_radii = 'NO', 'NO', corrRadii ),
           expAborted = IF( l_aborted = 'YES' OR l_statusid IS NOT NULL, 'YES', expAborted ),
           opticsFailedType = COALESCE( l_optics, opticsFailedType ), statusID = COALESCE( l_statusid, statusID )
    WHERE  ID = l_run;
    -- Then the desktop's claim release
    IF ( NOT ( l_live <=> 'unknown' ) ) THEN
      CALL us3_stage_recover_audit( l_run, 'liveUpdate', l_live, 0 );
      UPDATE autoflowStages SET liveUpdate = DEFAULT WHERE autoflowID = l_run;
    END IF;

    UPDATE optimaOperation
    SET    state = 'DONE', outcome = 'SAVED', leaseOwner = NULL, leaseExpiresAt = NULL,
           evidence = JSON_OBJECT( 'artifact_id', CAST( l_art AS SIGNED ) ), completedAt = l_now, updatedAt = l_now
    WHERE  operationID = l_key;
    SET l_commit  = 1;
    SET l_outcome = 'SAVED';
  END body;

  SET @US3_ACTING_ID = l_prev_act;
  IF ( l_commit = 1 ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Ends a handoff whose acquisition cannot be imported (the initial omega2t check failed, or no data) in one
-- transaction: the operation is finished FAILED (outcome BLOCKED) with p_evidence, and the run is removed as the
-- desktop does in that case (delete_autoflow_record_by_id, then delete_autoflow_stages_record). The guard is the
-- publication's: the worker's lease, the run lock, liveUpdate free or held by this worker's claim for the operator,
-- the run still at LIVE_UPDATE and following the native run the handoff names, and nothing published for it.
-- REPLAYED: the operation was already blocked. STATUS_CHANGED or NOT_PERMITTED after the lease check: refused and
-- recorded, the run stays. IN_USE: another client holds liveUpdate. KEY_CONFLICT: the acquisition was published.
DROP PROCEDURE IF EXISTS optima_handoff_block$$
CREATE PROCEDURE optima_handoff_block( p_person_guid  CHAR(36),
                                       p_credential   VARCHAR(80),
                                       p_acting_id    INT,
                                       p_worker       CHAR(36),
                                       p_operation_id CHAR(36),
                                       p_generation   INT,
                                       p_evidence     LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth     INT DEFAULT NULL;
  DECLARE l_outcome  VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own      TINYINT DEFAULT 0;
  DECLARE l_commit   TINYINT DEFAULT 0;
  DECLARE l_show     TINYINT DEFAULT 0;
  DECLARE l_key      CHAR(36) DEFAULT NULL;
  DECLARE l_worker   CHAR(36) DEFAULT NULL;
  DECLARE l_now      DATETIME;
  DECLARE l_found    TINYINT DEFAULT 0;
  DECLARE l_kind     VARCHAR(16);
  DECLARE l_state    VARCHAR(16);
  DECLARE l_result   VARCHAR(32);
  DECLARE l_instr    INT;
  DECLARE l_run      INT;
  DECLARE l_exprun   INT;
  DECLARE l_actor    INT;
  DECLARE l_live     TEXT;
  DECLARE l_binding  INT DEFAULT NULL;
  DECLARE l_expid    INT;
  DECLARE l_bound    INT;
  DECLARE l_current  VARCHAR(32);
  DECLARE l_runid    INT;
  DECLARE l_why      VARCHAR(200);
  DECLARE l_prev_act INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_ACTING_ID = l_prev_act;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET l_prev_act = @US3_ACTING_ID;

  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_handoff_block cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    IF ( NOT ( p_acting_id <=> @US3_ID OR optima_is_service( @US3_ID ) = 1 ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the operator or the plugin''s service account ends a handoff';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( p_acting_id IS NULL OR NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) OR p_generation IS NULL ) THEN
      SET @US3_LAST_ERROR = 'a blocked handoff needs the acting person, the worker and operation GUIDs and the lease generation';
      LEAVE body;
    END IF;
    IF ( p_evidence IS NULL OR JSON_VALID( p_evidence ) = 0 OR JSON_TYPE( p_evidence ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'the evidence is a JSON object';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;

    SELECT kind, state, outcome, instrumentID, autoflowID, expectedRunID, actorID, 1
    INTO   l_kind, l_state, l_result, l_instr, l_run, l_exprun, l_actor, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 OR l_kind <> 'handoff' ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no handoff with that operation ID';
      LEAVE body;
    END IF;
    IF ( p_acting_id <> l_actor ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: the acting person is not the operation''s operator';
      LEAVE body;
    END IF;
    SET l_show = 1;
    SET l_now  = claim_clock_utc();
    SET @US3_ACTING_ID = l_actor;

    IF ( l_state = 'FAILED' AND l_result <=> 'BLOCKED' ) THEN
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;
    IF ( optima_lease_held( l_key, l_worker, p_generation ) = 0 ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
      LEAVE body;
    END IF;
    IF ( l_state <> 'PENDING' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state );
      LEAVE body;
    END IF;

    SET l_found = 0;
    SELECT liveUpdate, 1 INTO l_live, l_found FROM autoflowStages WHERE autoflowID = l_run FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the run has no stages row';
      LEAVE body;
    END IF;

    SELECT bindingID, nativeExperimentID, nativeRunID INTO l_binding, l_expid, l_bound
    FROM   optimaRunBinding WHERE autoflowID = l_run AND selected = 1 LOCK IN SHARE MODE;
    IF ( l_binding IS NULL OR NOT ( l_bound <=> l_exprun ) ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = 'the run does not follow the native run the handoff names';
      LEAVE body;
    END IF;
    IF ( EXISTS ( SELECT 1 FROM optimaArtifact WHERE importIdentity = optima_import_identity( l_instr, l_expid, l_bound )
                  LOCK IN SHARE MODE ) ) THEN
      SET l_outcome = 'KEY_CONFLICT';
      SET @US3_LAST_ERROR = 'the acquisition was published';
      LEAVE body;
    END IF;
    IF ( NOT ( claim_is_free( l_live ) OR ( claim_is_owned( l_live ) AND claim_owner( l_live ) = l_worker
                                            AND claim_person( l_live ) <=> l_actor ) ) ) THEN
      SET l_outcome = 'IN_USE';
      SET @US3_LAST_ERROR = 'another client is completing the live update of this run';
      LEAVE body;
    END IF;

    SET l_why = optima_actor_problem( l_actor, l_instr, l_run );
    IF ( l_why = '' ) THEN
      CALL autoflow_status_expect( l_run, 'LIVE_UPDATE', l_current );
      IF ( @US3_LAST_ERRNO = @STATUS_CHANGED ) THEN
        SET l_why = CONCAT( 'the run is at ', l_current );
      ELSE
        SELECT runID INTO l_runid FROM autoflow WHERE ID = l_run;
        IF ( NOT ( l_runid <=> l_bound ) ) THEN
          SET l_why = CONCAT( 'the run records native run ', COALESCE( l_runid, 'none' ) );
        END IF;
      END IF;
      SET l_outcome = IF( l_why = '', 'SAVED', 'STATUS_CHANGED' );
    ELSE
      SET l_outcome = 'NOT_PERMITTED';
    END IF;
    IF ( l_why = '' AND us3_gmp_run_protected( l_run ) = 1 ) THEN
      SET l_why = 'the records of a run with a GMP report or e-signatures cannot be deleted';
      SET l_outcome = 'NOT_PERMITTED';
    END IF;
    IF ( l_why <> '' ) THEN
      UPDATE optimaOperation
      SET    state = 'REFUSED', outcome = l_outcome, leaseOwner = NULL, leaseExpiresAt = NULL,
             evidence = JSON_OBJECT( 'refused', l_why, 'at', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ),
                                     'blocked', JSON_EXTRACT( p_evidence, '$' ) ),
             completedAt = l_now, updatedAt = l_now
      WHERE  operationID = l_key;
      SET l_commit = 1;
      SET @US3_LAST_ERRNO = @OK;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
      LEAVE body;
    END IF;

    -- The desktop's cleanup of a run that cannot be imported
    DELETE FROM autoflow WHERE ID = l_run;
    DELETE FROM autoflowStages WHERE autoflowID = l_run;

    UPDATE optimaOperation
    SET    state = 'FAILED', outcome = 'BLOCKED', leaseOwner = NULL, leaseExpiresAt = NULL,
           evidence = JSON_OBJECT( 'blocked', JSON_EXTRACT( p_evidence, '$' ), 'run_deleted', CAST( l_run AS SIGNED ) ),
           completedAt = l_now, updatedAt = l_now
    WHERE  operationID = l_key;
    DELETE FROM optimaArtifactUpload WHERE operationID = l_key;
    SET l_commit  = 1;
    SET l_outcome = 'SAVED';
  END body;

  SET @US3_ACTING_ID = l_prev_act;
  IF ( l_commit = 1 ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- Stages one chunk (at most 4 MiB) of a file for the handoff the worker holds. Files are named as in the
-- manifest and their chunks numbered from 0. A repeated chunk replaces the earlier one. Publication checks the
-- staged set against the manifest and moves it. outcome: SAVED, NOT_PERMITTED, NOT_FOUND, INVALID_PAYLOAD,
-- LEASE_NOT_HELD, STATUS_CHANGED.
DROP PROCEDURE IF EXISTS optima_artifact_chunk_put$$
CREATE PROCEDURE optima_artifact_chunk_put( p_person_guid  CHAR(36),
                                            p_credential   VARCHAR(80),
                                            p_acting_id    INT,
                                            p_worker       CHAR(36),
                                            p_operation_id CHAR(36),
                                            p_generation   INT,
                                            p_file_name    VARCHAR(255),
                                            p_seq          INT,
                                            p_chunk        MEDIUMBLOB )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_state   VARCHAR(16);
  DECLARE l_actor   INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 @US3_LAST_ERROR = MESSAGE_TEXT;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, @US3_LAST_ERROR AS error, NULL AS operation_id, NULL AS file_name,
           NULL AS seq, NULL AS bytes;
  END;

  CALL config();
  SET @US3_LAST_ERROR = '';
  IF ( @@in_transaction = 1 ) THEN
    SELECT 'TRANSACTION_ACTIVE' AS outcome, 'optima_artifact_chunk_put cannot run inside a transaction' AS error,
           NULL AS operation_id, NULL AS file_name, NULL AS seq, NULL AS bytes;
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL
         OR NOT ( p_acting_id <=> @US3_ID OR optima_is_service( @US3_ID ) = 1 ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( p_acting_id IS NULL OR NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id )
         OR p_generation IS NULL ) THEN
      SET @US3_LAST_ERROR = 'a chunk needs the acting person, the worker and operation GUIDs and the lease generation';
      LEAVE body;
    END IF;
    IF ( p_file_name IS NULL OR p_file_name NOT REGEXP '^[A-Za-z0-9][A-Za-z0-9._-]{0,254}$'
         OR p_seq IS NULL OR p_seq NOT BETWEEN 0 AND 99999
         OR p_chunk IS NULL OR LENGTH( p_chunk ) NOT BETWEEN 1 AND 4194304 ) THEN
      SET @US3_LAST_ERROR = 'a chunk has a plain file name, a number from 0 and 1 byte to 4 MiB';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );

    START TRANSACTION;
    SET l_own = 1;
    SELECT kind, state, actorID, 1 INTO l_kind, l_state, l_actor, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 OR l_kind <> 'handoff' ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no handoff with that operation ID';
      LEAVE body;
    END IF;
    IF ( p_acting_id <> l_actor ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: the acting person is not the operation''s operator';
      LEAVE body;
    END IF;
    IF ( l_state <> 'PENDING' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the operation is ', l_state );
      LEAVE body;
    END IF;
    IF ( optima_lease_held( l_key, LOWER( p_worker ), p_generation ) = 0 ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
      LEAVE body;
    END IF;
    REPLACE INTO optimaArtifactUpload ( operationID, generation, fileName, seq, chunk, uploadedAt )
    VALUES ( l_key, p_generation, p_file_name, p_seq, p_chunk, claim_clock_utc() );
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  SELECT l_outcome AS outcome, IF( l_outcome = 'SAVED', '', @US3_LAST_ERROR ) AS error,
         IF( l_outcome = 'SAVED', l_key, NULL ) AS operation_id, IF( l_outcome = 'SAVED', p_file_name, NULL ) AS file_name,
         IF( l_outcome = 'SAVED', p_seq, NULL ) AS seq, IF( l_outcome = 'SAVED', LENGTH( p_chunk ), NULL ) AS bytes;
END$$

-- Why the signed-in person may not import a run's published files, as the desktop importer checks: '' when they
-- may. Sets p_outcome to NOT_FOUND (no run or nothing published), STATUS_CHANGED (the run is not at EDITING) or
-- NOT_PERMITTED (not the run's owner, operator or an administrator). The person is the one signed in, not a
-- declared acting person.
DROP PROCEDURE IF EXISTS optima_import_check$$
CREATE PROCEDURE optima_import_check( p_person INT, p_autoflowID INT, OUT p_outcome VARCHAR(32), OUT p_artifact INT )
  READS SQL DATA
BEGIN
  DECLARE l_status VARCHAR(32) DEFAULT NULL;

  SET p_artifact = NULL;
  SET p_outcome  = 'OK';
  SELECT MAX( status ) INTO l_status FROM autoflow WHERE ID = p_autoflowID;
  IF ( l_status IS NULL ) THEN
    SET p_outcome = 'NOT_FOUND';
    SET @US3_LAST_ERROR = 'no such run';
  ELSEIF ( us3_run_authority( p_person, p_autoflowID ) IS NULL ) THEN
    SET p_outcome = 'NOT_PERMITTED';
    SET @US3_LAST_ERROR = 'MySQL: only the run''s owner, its operator or an administrator may import it';
  ELSEIF ( l_status <> 'EDITING' ) THEN
    SET p_outcome = 'STATUS_CHANGED';
    SET @US3_LAST_ERROR = CONCAT( 'the run is at ', l_status, ', not at the import stage' );
  ELSE
    SELECT MAX( artifactID ) INTO p_artifact FROM optimaArtifact WHERE autoflowID = p_autoflowID;
    IF ( p_artifact IS NULL ) THEN
      SET p_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'nothing was published for the run';
    END IF;
  END IF;
END$$

-- Lists the published files of a run for the desktop importer, signed in with its password or session token:
-- one row per file in the manifest's order (file_name, bytes, sha256, chunks), or one row with the refusal.
-- outcome: OK, NOT_FOUND, STATUS_CHANGED, NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_artifact_files$$
CREATE PROCEDURE optima_artifact_files( p_person_guid CHAR(36),
                                        p_credential  VARCHAR(80),
                                        p_autoflow_id INT )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'NOT_PERMITTED';
  DECLARE l_art     INT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth = @OK AND @US3_ID IS NOT NULL ) THEN
    CALL optima_import_check( @US3_ID, p_autoflow_id, l_outcome, l_art );
  END IF;
  IF ( l_outcome = 'OK' ) THEN
    SELECT 'OK' AS outcome, '' AS error, a.artifactID AS artifact_id, a.manifestSHA256 AS manifest_sha256,
           f.ord, f.fileName AS file_name, f.bytes, f.sha256, f.chunks
    FROM   optimaArtifact a JOIN optimaArtifactFile f ON f.artifactID = a.artifactID
    WHERE  a.artifactID = l_art ORDER BY f.ord;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS artifact_id, NULL AS manifest_sha256, NULL AS ord,
           NULL AS file_name, NULL AS bytes, NULL AS sha256, NULL AS chunks;
  END IF;
END$$

-- Reads one chunk (p_seq from 0) of a published file of a run, authorized as optima_artifact_files.
-- outcome: OK, NOT_FOUND (also for an unknown file or chunk), STATUS_CHANGED, NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_artifact_file_read$$
CREATE PROCEDURE optima_artifact_file_read( p_person_guid CHAR(36),
                                            p_credential  VARCHAR(80),
                                            p_autoflow_id INT,
                                            p_file_name   VARCHAR(255),
                                            p_seq         INT )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'NOT_PERMITTED';
  DECLARE l_art     INT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth = @OK AND @US3_ID IS NOT NULL ) THEN
    CALL optima_import_check( @US3_ID, p_autoflow_id, l_outcome, l_art );
  END IF;
  IF ( l_outcome = 'OK' AND NOT EXISTS ( SELECT 1 FROM optimaArtifactFile f JOIN optimaArtifactChunk c
                                                     ON c.artifactID = f.artifactID AND c.ord = f.ord
                                         WHERE f.artifactID = l_art AND f.fileName = p_file_name AND c.seq = p_seq ) ) THEN
    SET l_outcome = 'NOT_FOUND';
    SET @US3_LAST_ERROR = 'no such file or chunk';
  END IF;
  IF ( l_outcome = 'OK' ) THEN
    SELECT 'OK' AS outcome, '' AS error, f.fileName AS file_name, c.seq, f.chunks, f.bytes, f.sha256, c.chunk
    FROM   optimaArtifactFile f JOIN optimaArtifactChunk c ON c.artifactID = f.artifactID AND c.ord = f.ord
    WHERE  f.artifactID = l_art AND f.fileName = p_file_name AND c.seq = p_seq;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS file_name, NULL AS seq, NULL AS chunks,
           NULL AS bytes, NULL AS sha256, NULL AS chunk;
  END IF;
END$$

-- The handoffs ready to claim, oldest first: PENDING with no live lease. Service account only.
-- One row per operation (outcome OK, operation_id), or one row with NOT_PERMITTED and a null operation_id.
DROP PROCEDURE IF EXISTS optima_handoff_pending$$
CREATE PROCEDURE optima_handoff_pending( p_person_guid CHAR(36),
                                         p_credential  VARCHAR(80) )
  READS SQL DATA
BEGIN
  DECLARE l_auth INT DEFAULT NULL;

  CALL config();
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation_id;
  ELSE
    SELECT 'OK' AS outcome, operationID AS operation_id
    FROM   optimaOperation
    WHERE  kind = 'handoff' AND state = 'PENDING'
      AND  ( leaseOwner IS NULL OR leaseExpiresAt <= claim_clock_utc() )
    ORDER BY createdAt, operationID;
  END IF;
END$$

-- What the handoff worker needs to convert a run: the operation, its run's selected binding and the reviewed
-- protocol. protocol_xml is the protocol's current XML, protocol_current_revision its revision now (it differs
-- from protocol_revision when the protocol was edited after review). chromatic_aberration is the instrument's
-- stored chromaticAB text. Service account only.
-- outcome: OK, NOT_PERMITTED, INVALID_PAYLOAD, NOT_FOUND (no handoff, or its run follows no native run).
DROP PROCEDURE IF EXISTS optima_handoff_context$$
CREATE PROCEDURE optima_handoff_context( p_person_guid  CHAR(36),
                                         p_credential   VARCHAR(80),
                                         p_operation_id CHAR(36) )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'OK';
  DECLARE l_key     CHAR(36) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
    SET l_outcome = 'NOT_PERMITTED';
    SET @US3_LAST_ERROR = 'MySQL: only the plugin''s service account reads a handoff';
  ELSEIF ( NOT optima_uuid_ok( p_operation_id ) ) THEN
    SET l_outcome = 'INVALID_PAYLOAD';
    SET @US3_LAST_ERROR = 'the operation ID must be a GUID';
  ELSE
    SET l_key = LOWER( p_operation_id );
    IF ( NOT EXISTS ( SELECT 1 FROM optimaOperation o
                      JOIN optimaRunBinding b ON b.autoflowID = o.autoflowID AND b.selected = 1
                      WHERE o.operationID = l_key AND o.kind = 'handoff' ) ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no handoff with that ID whose run follows a native run';
    END IF;
  END IF;

  IF ( l_outcome = 'OK' ) THEN
    SELECT 'OK' AS outcome, '' AS error, o.operationID AS operation_id, o.actorID AS actor_id, o.autoflowID AS autoflow_id,
           o.instrumentID AS instrument_id, i.name AS instrument_name, o.expectedRunID AS expected_run_id,
           b.nativeExperimentID AS native_experiment_id, b.nativeRunID AS native_run_id,
           r.protocolGUID AS protocol_guid, b.protocolRevision AS protocol_revision, b.inputSHA256 AS input_sha256,
           p.xml AS protocol_xml, p.rowVersion AS protocol_current_revision, o.state, o.attempts,
           optima_handoff_max_attempts() AS max_attempts, i.chromaticAB AS chromatic_aberration,
           DECODE( i.optimaDBpassw, 'secretOptimaDB' ) AS optima_password
    FROM   optimaOperation o
    JOIN   optimaRunBinding b ON b.autoflowID = o.autoflowID AND b.selected = 1
    JOIN   optimaReviewedInput r ON r.inputID = b.inputID
    LEFT JOIN instrument i ON i.instrumentID = o.instrumentID
    LEFT JOIN protocol p ON p.protocolID = r.protocolID
    WHERE  o.operationID = l_key;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS operation_id, NULL AS actor_id, NULL AS autoflow_id,
           NULL AS instrument_id, NULL AS instrument_name, NULL AS expected_run_id, NULL AS native_experiment_id,
           NULL AS native_run_id, NULL AS protocol_guid, NULL AS protocol_revision, NULL AS input_sha256,
           NULL AS protocol_xml, NULL AS protocol_current_revision, NULL AS state, NULL AS attempts, NULL AS max_attempts,
           NULL AS chromatic_aberration, NULL AS optima_password;
  END IF;
END$$

-- The instrument record the connector reaches the Optima with, the password decoded as get_instrument_info_new
-- returns it to the desktop. Only the plugin's service account.
DROP PROCEDURE IF EXISTS optima_instrument_record$$
CREATE PROCEDURE optima_instrument_record( p_person_guid   CHAR(36),
                                           p_credential    VARCHAR(80),
                                           p_instrument_id INT )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'OK';

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
    SET l_outcome = 'NOT_PERMITTED';
    SET @US3_LAST_ERROR = 'MySQL: only the plugin''s service account reads the instrument record';
  ELSEIF ( NOT EXISTS ( SELECT 1 FROM instrument WHERE instrumentID = p_instrument_id ) ) THEN
    SET l_outcome = 'NOT_FOUND';
    SET @US3_LAST_ERROR = 'no instrument with that ID';
  END IF;

  IF ( l_outcome = 'OK' ) THEN
    SELECT 'OK' AS outcome, '' AS error, instrumentID AS instrument_id, name, optimaHost AS optima_host, optimaPort AS optima_port,
           optimaDBname AS optima_database, optimaDBusername AS optima_user,
           DECODE( optimaDBpassw, 'secretOptimaDB' ) AS optima_password, optimaPortMsg AS optima_port_msg
    FROM   instrument
    WHERE  instrumentID = p_instrument_id;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS instrument_id, NULL AS name, NULL AS optima_host,
           NULL AS optima_port, NULL AS optima_database, NULL AS optima_user, NULL AS optima_password, NULL AS optima_port_msg;
  END IF;
END$$

-- The stored operator a service account acts for in a submission's LIMS writes (save_gmp_run_core,
-- access_run_accept_core), or NULL with @US3_LAST_ERROR set: the caller must be a registered service account,
-- and the operation a DISPATCHED submit (or DONE, so a repeat replays) whose native IDs are saved, with an
-- active operator.
DROP FUNCTION IF EXISTS optima_submit_actor$$
CREATE FUNCTION optima_submit_actor( p_caller INT, p_operationID CHAR(36) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_ok    TINYINT DEFAULT 0;
  IF ( optima_is_service( p_caller ) = 0 ) THEN
    SET @US3_LAST_ERROR = 'MySQL: only the plugin''s service account acts for a submission''s operator';
    RETURN NULL;
  END IF;
  SELECT MAX( actorID ), MAX( kind = 'submit' AND state IN ( 'DISPATCHED', 'DONE' ) AND nativeIDs IS NOT NULL )
  INTO   l_actor, l_ok
  FROM   optimaOperation WHERE operationID = LOWER( p_operationID );
  IF ( l_actor IS NULL OR COALESCE( l_ok, 0 ) = 0 ) THEN
    SET @US3_LAST_ERROR = 'MySQL: not a dispatched submission with saved native IDs';
    RETURN NULL;
  END IF;
  IF ( us3_gmp_stored_level( l_actor ) IS NULL ) THEN
    SET @US3_LAST_ERROR = 'MySQL: the operator''s account is not active';
    RETURN NULL;
  END IF;
  RETURN l_actor;
END$$

-- The native ExperimentDefinition ID a submission saved, or NULL
DROP FUNCTION IF EXISTS optima_submit_experiment$$
CREATE FUNCTION optima_submit_experiment( p_operationID CHAR(36) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  RETURN ( SELECT MAX( JSON_VALUE( nativeIDs, '$.experiment_id' ) ) FROM optimaOperation
           WHERE operationID = LOWER( p_operationID ) AND kind = 'submit' );
END$$

-- The protocol a submission's reviewed input names, or NULL
DROP FUNCTION IF EXISTS optima_submit_protocol$$
CREATE FUNCTION optima_submit_protocol( p_operationID CHAR(36) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  RETURN ( SELECT MAX( protocolID ) FROM optimaReviewedInput WHERE operationID = LOWER( p_operationID ) );
END$$

-- The stored reviewed input of a submission (input and input_sha256), with its saved native IDs and state, for
-- the service account or a person who may read the operation (optima_operation_visible). Columns 0 to 7 are
-- outcome, error, input_id, protocol_id, protocol_guid, protocol_revision, input_sha256, input.
-- outcome: OK, NOT_PERMITTED, INVALID_PAYLOAD, NOT_FOUND.
DROP PROCEDURE IF EXISTS optima_reviewed_input_get$$
CREATE PROCEDURE optima_reviewed_input_get( p_person_guid  CHAR(36),
                                            p_credential   VARCHAR(80),
                                            p_operation_id CHAR(36) )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'OK';

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    SET l_outcome = 'NOT_PERMITTED';
  ELSEIF ( NOT optima_uuid_ok( p_operation_id ) ) THEN
    SET l_outcome = 'INVALID_PAYLOAD';
    SET @US3_LAST_ERROR = 'the operation ID must be a GUID';
  ELSEIF ( NOT EXISTS ( SELECT 1 FROM optimaReviewedInput WHERE operationID = LOWER( p_operation_id ) ) ) THEN
    SET l_outcome = 'NOT_FOUND';
    SET @US3_LAST_ERROR = 'no submission with that ID';
  ELSEIF ( NOT EXISTS ( SELECT 1 FROM optimaOperation o WHERE o.operationID = LOWER( p_operation_id )
                        AND optima_operation_visible( us3_gmp_actor(), o.instrumentID, o.autoflowID, o.actorID ) = 1 ) ) THEN
    SET l_outcome = 'NOT_PERMITTED';
    SET @US3_LAST_ERROR = 'MySQL: the operation is not one this person may see';
  END IF;
  SELECT l_outcome AS outcome, IF( l_outcome = 'OK', '', @US3_LAST_ERROR ) AS error,
         r.inputID AS input_id, r.protocolID AS protocol_id, r.protocolGUID AS protocol_guid,
         r.protocolRevision AS protocol_revision, r.inputSHA256 AS input_sha256, r.input,
         o.operationID AS operation_id, o.instrumentID AS instrument_id, o.actorID AS actor_id, o.state,
         o.outcome AS operation_outcome, o.nativeIDs AS native_ids, o.attempts
  FROM   ( SELECT 1 AS one ) x
  LEFT JOIN optimaOperation o ON o.operationID = LOWER( p_operation_id ) AND l_outcome = 'OK'
  LEFT JOIN optimaReviewedInput r ON r.operationID = o.operationID;
END$$

-- The operations the connector may take for an instrument (p_instrument_id, or every instrument when null),
-- oldest first: PENDING submit, stop and skip with no live lease, and a submission to take back (DISPATCHED with
-- no live lease, or UNCERTAIN after its worker's lease expired). optima_operation_claim takes each.
-- Service account only. Rows: outcome, error, operation_id, kind, state, instrument_id. With nothing to take, one OK
-- row with a null operation_id, so a caller always reads an outcome.
DROP PROCEDURE IF EXISTS optima_operation_queue$$
CREATE PROCEDURE optima_operation_queue( p_person_guid   CHAR(36),
                                         p_credential    VARCHAR(80),
                                         p_instrument_id INT )
  READS SQL DATA
BEGIN
  DECLARE l_auth INT DEFAULT NULL;
  DECLARE l_now  DATETIME;

  CALL config();
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  SET l_now = claim_clock_utc();
  IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, 'MySQL: only the plugin''s service account reads the queue' AS error,
           NULL AS operation_id, NULL AS kind, NULL AS state, NULL AS instrument_id;
  ELSE
    SELECT 'OK' AS outcome, '' AS error, o.operationID AS operation_id, o.kind, o.state, o.instrumentID AS instrument_id
    FROM   ( SELECT 1 AS one ) x
    LEFT JOIN optimaOperation o
      ON   ( p_instrument_id IS NULL OR o.instrumentID = p_instrument_id )
      AND  ( ( o.kind IN ( 'submit', 'stop', 'skip' ) AND o.state = 'PENDING'
               AND ( o.leaseOwner IS NULL OR o.leaseExpiresAt <= l_now ) )
             OR ( o.kind = 'submit' AND o.state = 'DISPATCHED' AND ( o.leaseOwner IS NULL OR o.leaseExpiresAt <= l_now ) )
             OR ( o.kind = 'submit' AND o.state = 'UNCERTAIN' AND o.outcome = 'LEASE_EXPIRED' ) )
    ORDER BY o.createdAt, o.operationID;
  END IF;
END$$

-- Saves the native IDs of a DISPATCHED submission before its LIMS write, for the worker holding its lease.
-- p_native is a JSON object with experiment_id (the ExperimentDefinition ID, integer) and marker (text), and any
-- other inserted IDs. The first save stays: the same experiment_id and marker return REPLAYED, others KEY_CONFLICT.
-- Service account only. outcome: SAVED, REPLAYED, KEY_CONFLICT, NOT_PERMITTED, INVALID_PAYLOAD, NOT_FOUND,
-- LEASE_NOT_HELD, STATUS_CHANGED.
DROP PROCEDURE IF EXISTS optima_submission_checkpoint$$
CREATE PROCEDURE optima_submission_checkpoint( p_person_guid  CHAR(36),
                                               p_credential   VARCHAR(80),
                                               p_worker       CHAR(36),
                                               p_operation_id CHAR(36),
                                               p_generation   INT,
                                               p_native       LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_show    TINYINT DEFAULT 0;
  DECLARE l_key     CHAR(36) DEFAULT NULL;
  DECLARE l_worker  CHAR(36) DEFAULT NULL;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_kind    VARCHAR(16);
  DECLARE l_state   VARCHAR(16);
  DECLARE l_old     LONGTEXT CHARACTER SET utf8mb4;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    GET DIAGNOSTICS CONDITION 1 @US3_LAST_ERROR = MESSAGE_TEXT;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    CALL optima_result( 'WRITE_FAILED', NULL, NULL );
  END;

  CALL config();
  SET @US3_LAST_ERROR = '';
  IF ( @@in_transaction = 1 ) THEN
    SET @US3_LAST_ERROR = 'optima_submission_checkpoint cannot run inside a transaction';
    CALL optima_result( 'TRANSACTION_ACTIVE', NULL, NULL );
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( NOT optima_uuid_ok( p_worker ) OR NOT optima_uuid_ok( p_operation_id ) OR p_generation IS NULL
         OR p_native IS NULL OR JSON_VALID( p_native ) = 0 OR JSON_TYPE( p_native ) <> 'OBJECT'
         OR COALESCE( JSON_TYPE( JSON_EXTRACT( p_native, '$.experiment_id' ) ), '' ) <> 'INTEGER'
         OR COALESCE( JSON_TYPE( JSON_EXTRACT( p_native, '$.marker' ) ), '' ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'a checkpoint names the worker, operation and generation, and native IDs with experiment_id and marker';
      LEAVE body;
    END IF;
    SET l_key    = LOWER( p_operation_id );
    SET l_worker = LOWER( p_worker );

    START TRANSACTION;
    SET l_own = 1;
    SELECT kind, state, nativeIDs, 1 INTO l_kind, l_state, l_old, l_found
    FROM   optimaOperation WHERE operationID = l_key FOR UPDATE;
    IF ( l_found = 0 OR l_kind <> 'submit' ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no submission with that ID';
      LEAVE body;
    END IF;
    SET l_show = 1;
    IF ( l_old IS NOT NULL ) THEN
      IF ( JSON_EXTRACT( l_old, '$.experiment_id' ) = JSON_EXTRACT( p_native, '$.experiment_id' )
           AND JSON_VALUE( l_old, '$.marker' ) = JSON_VALUE( p_native, '$.marker' ) ) THEN
        SET l_outcome = 'REPLAYED';
      ELSE
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the submission saved other native IDs';
      END IF;
      LEAVE body;
    END IF;
    IF ( l_state <> 'DISPATCHED' ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the submission is ', l_state );
      LEAVE body;
    END IF;
    IF ( optima_lease_held( l_key, l_worker, p_generation ) = 0 ) THEN
      SET l_outcome = 'LEASE_NOT_HELD';
      SET @US3_LAST_ERROR = 'the worker does not hold a live lease on the operation';
      LEAVE body;
    END IF;
    UPDATE optimaOperation SET nativeIDs = p_native, updatedAt = claim_clock_utc() WHERE operationID = l_key;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  CALL optima_result( l_outcome, IF( l_show = 1, l_key, NULL ), l_worker );
END$$

-- The bindings of runs still at LIVE_UPDATE for an instrument (p_instrument_id, or every instrument when null),
-- for the connector's binder and live feed. A run with no selected binding (waiting 1) still waits for a native
-- run. Service account only. Columns 0 to 17: outcome, error, binding_id, autoflow_id, operation_id,
-- instrument_id, native_experiment_id, native_run_id, selected, actor_id, autoflow_status, run_name,
-- protocol_name, duration_s, run_started, gmp, cellchannels, triples, then waiting. With no binding, one OK row with
-- a null binding_id, so a caller always reads an outcome.
DROP PROCEDURE IF EXISTS optima_run_bindings$$
CREATE PROCEDURE optima_run_bindings( p_person_guid   CHAR(36),
                                      p_credential    VARCHAR(80),
                                      p_instrument_id INT )
  READS SQL DATA
BEGIN
  DECLARE l_auth INT DEFAULT NULL;

  CALL config();
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, 'MySQL: only the plugin''s service account reads the bindings' AS error,
           NULL AS binding_id, NULL AS autoflow_id, NULL AS operation_id, NULL AS instrument_id,
           NULL AS native_experiment_id, NULL AS native_run_id, NULL AS selected, NULL AS actor_id,
           NULL AS autoflow_status, NULL AS run_name, NULL AS protocol_name, NULL AS duration_s, NULL AS run_started,
           NULL AS gmp, NULL AS cellchannels, NULL AS triples, NULL AS waiting;
  ELSE
    SELECT 'OK' AS outcome, '' AS error, b.bindingID AS binding_id, b.autoflowID AS autoflow_id,
           b.operationID AS operation_id, b.instrumentID AS instrument_id, b.nativeExperimentID AS native_experiment_id,
           b.nativeRunID AS native_run_id, COALESCE( b.selected, 0 ) AS selected, o.actorID AS actor_id,
           a.status AS autoflow_status, a.runName AS run_name, a.protName AS protocol_name, a.duration AS duration_s,
           a.runStarted AS run_started, a.gmpRun AS gmp, a.cellChNum AS cellchannels, a.tripleNum AS triples,
           IF( b.bindingID IS NULL, NULL,
               NOT EXISTS ( SELECT 1 FROM optimaRunBinding s WHERE s.autoflowID = b.autoflowID AND s.selected = 1 ) ) AS waiting
    FROM   ( SELECT 1 AS one ) x
    LEFT JOIN ( optimaRunBinding b
                JOIN autoflow a ON a.ID = b.autoflowID
                JOIN optimaOperation o ON o.operationID = b.operationID )
      ON   a.status = 'LIVE_UPDATE' AND ( p_instrument_id IS NULL OR b.instrumentID = p_instrument_id )
    ORDER BY b.autoflowID, b.bindingID;
  END IF;
END$$

-- 1 when p_details has p_key and its value is not the one at p_path in p_doc (compared as exact text)
DROP FUNCTION IF EXISTS optima_detail_differs$$
CREATE FUNCTION optima_detail_differs( p_details LONGTEXT CHARACTER SET utf8mb4, p_key VARCHAR(64),
                                       p_doc LONGTEXT CHARACTER SET utf8mb4, p_path VARCHAR(200) )
  RETURNS TINYINT
  DETERMINISTIC
BEGIN
  DECLARE l_got  VARCHAR(1000);
  DECLARE l_want VARCHAR(1000);
  IF ( JSON_EXTRACT( p_details, CONCAT( '$.', p_key ) ) IS NULL ) THEN
    RETURN 0;
  END IF;
  SET l_got  = JSON_VALUE( p_details, CONCAT( '$.', p_key ) );
  SET l_want = JSON_VALUE( p_doc, p_path );
  RETURN IF( BINARY l_got <=> BINARY l_want, 0, 1 );
END$$

-- The first native detail the connector reports that is not what the reviewed input requires, or ''
DROP FUNCTION IF EXISTS optima_details_mismatch$$
CREATE FUNCTION optima_details_mismatch( p_details LONGTEXT CHARACTER SET utf8mb4,
                                         p_input   LONGTEXT CHARACTER SET utf8mb4, p_instrument INT )
  RETURNS VARCHAR(64)
  DETERMINISTIC
BEGIN
  DECLARE l_instr VARCHAR(32);
  SET l_instr = CAST( p_instrument AS CHAR );
  IF ( JSON_EXTRACT( p_details, '$.instrument_id' ) IS NOT NULL
       AND NOT ( BINARY JSON_VALUE( p_details, '$.instrument_id' ) <=> BINARY l_instr ) ) THEN
    RETURN 'instrument_id';
  END IF;
  IF ( JSON_EXTRACT( p_input, '$.instrument.id' ) IS NOT NULL
       AND NOT ( BINARY JSON_VALUE( p_input, '$.instrument.id' ) <=> BINARY l_instr ) ) THEN
    RETURN 'instrument_id';
  END IF;
  IF ( optima_detail_differs( p_details, 'OptimaName', p_input, '$.gmp_run.run.optimaname' ) = 1
       OR ( JSON_EXTRACT( p_input, '$.instrument.name' ) IS NOT NULL
            AND optima_detail_differs( p_details, 'OptimaName', p_input, '$.instrument.name' ) = 1 ) ) THEN
    RETURN 'OptimaName';
  END IF;
  IF ( optima_detail_differs( p_details, 'experimentName', p_input, '$.gmp_run.run.runname' ) = 1 ) THEN
    RETURN 'experimentName';
  END IF;
  IF ( JSON_EXTRACT( p_input, '$.run.name' ) IS NOT NULL
       AND optima_detail_differs( p_details, 'experimentName', p_input, '$.run.name' ) = 1 ) THEN
    RETURN 'run name';
  END IF;
  IF ( optima_detail_differs( p_details, 'marker', p_input, '$.marker' ) = 1 ) THEN
    RETURN 'marker';
  END IF;
  IF ( optima_detail_differs( p_details, 'label', p_input, '$.gmp_run.run.label' ) = 1 ) THEN
    RETURN 'label';
  END IF;
  IF ( optima_detail_differs( p_details, 'protocolName', p_input, '$.gmp_run.run.protname' ) = 1 ) THEN
    RETURN 'protocolName';
  END IF;
  IF ( optima_detail_differs( p_details, 'CellChNumber', p_input, '$.gmp_run.run.cellchnum' ) = 1 ) THEN
    RETURN 'CellChNumber';
  END IF;
  IF ( optima_detail_differs( p_details, 'TripleNumber', p_input, '$.gmp_run.run.triplenum' ) = 1 ) THEN
    RETURN 'TripleNumber';
  END IF;
  IF ( optima_detail_differs( p_details, 'duration', p_input, '$.gmp_run.run.duration' ) = 1 ) THEN
    RETURN 'duration';
  END IF;
  IF ( optima_detail_differs( p_details, 'expType', p_input, '$.gmp_run.run.exptype' ) = 1 ) THEN
    RETURN 'expType';
  END IF;
  IF ( optima_detail_differs( p_details, 'invID_passed', p_input, '$.gmp_run.run.invid' ) = 1 ) THEN
    RETURN 'invID_passed';
  END IF;
  IF ( optima_detail_differs( p_details, 'operatorID', p_input, '$.gmp_run.run.operatorid' ) = 1 ) THEN
    RETURN 'operatorID';
  END IF;
  IF ( optima_detail_differs( p_details, 'aprofileguid', p_input, '$.gmp_run.run.aprofileguid' ) = 1 ) THEN
    RETURN 'aprofileguid';
  END IF;
  RETURN '';
END$$

-- Creates the LIMS run of a committed submission for its stored operator, without that person's credential.
-- p_experiment_id is the native ExperimentDefinition ID. p_details is the connector's protocol details (an object
-- with experimentName and OptimaName at least). Any detail it reports must match the stored reviewed input, else
-- NATIVE_MISMATCH (optima_details_mismatch): instrument_id, OptimaName, experimentName (the template's runname
-- and run.name), marker, and the template's label, protocol, channels, triples, duration, type, investigator,
-- operator and profile. On first execution the experiment, the details and the GMP log time are saved as the
-- submission's native IDs. The log time is taken then, in the input's gmp_run_log_timezone (a named zone needs
-- the server's time zone tables, without them or a zone the server's own time is used), as MM-dd-yyyy hh:mm:ss,
-- and a replay reuses it. A later call for another experiment is KEY_CONFLICT.
-- The run is the reviewed input's gmp_run (the save_gmp_run payload built at request time) with run.expid set to
-- p_experiment_id and the review log's "timeDate":"{timeDate}" placeholder set to the saved log time, created by
-- save_gmp_run's own implementation (save_gmp_run_core) acting as the operator under a request key derived from
-- the operation, so a repeat returns REPLAYED and the same run. Only a registered service account may call it, for a DISPATCHED (or,
-- to repeat, DONE) submit. Returns outcome, error, autoflow_id, gmp_review_id, status_id.
DROP PROCEDURE IF EXISTS optima_run_create$$
CREATE PROCEDURE optima_run_create( p_person_guid   CHAR(36),
                                    p_credential    VARCHAR(80),
                                    p_operation_id  CHAR(36),
                                    p_experiment_id INT,
                                    p_details       LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth     INT DEFAULT NULL;
  DECLARE l_outcome  VARCHAR(32) DEFAULT 'INVALID_PAYLOAD';
  DECLARE l_key      CHAR(36);
  DECLARE l_state    VARCHAR(16);
  DECLARE l_kind     VARCHAR(16);
  DECLARE l_instr    INT;
  DECLARE l_native   LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_input    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_payload  LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_log      LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_time     VARCHAR(19) CHARACTER SET utf8mb4;
  DECLARE l_rep      VARCHAR(40) CHARACTER SET utf8mb4;
  DECLARE l_zone     VARCHAR(64);
  DECLARE l_now      DATETIME;
  DECLARE l_request  CHAR(36);
  DECLARE l_h        CHAR(64);
  DECLARE l_why      VARCHAR(64) DEFAULT '';
  DECLARE l_run      INT DEFAULT NULL;
  DECLARE l_review   INT DEFAULT NULL;
  DECLARE l_status   INT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERROR = '';
  IF ( @@in_transaction = 1 ) THEN
    SELECT 'TRANSACTION_ACTIVE' AS outcome, 'optima_run_create cannot run inside a transaction' AS error,
           NULL AS autoflow_id, NULL AS gmp_review_id, NULL AS status_id;
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL OR optima_is_service( @US3_ID ) = 0 ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the plugin''s service account creates a submission''s run';
      LEAVE body;
    END IF;
    IF ( NOT optima_uuid_ok( p_operation_id ) OR COALESCE( p_experiment_id, 0 ) < 1
         OR p_details IS NULL OR JSON_VALID( p_details ) = 0 OR JSON_TYPE( p_details ) <> 'OBJECT'
         OR COALESCE( JSON_TYPE( JSON_EXTRACT( p_details, '$.experimentName' ) ), '' ) <> 'STRING'
         OR COALESCE( JSON_TYPE( JSON_EXTRACT( p_details, '$.OptimaName' ) ), '' ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'run creation names the operation GUID, the native experiment ID and details with experimentName and OptimaName';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );
    SELECT o.kind, o.state, o.instrumentID, o.nativeIDs, r.input INTO l_kind, l_state, l_instr, l_native, l_input
    FROM   optimaOperation o LEFT JOIN optimaReviewedInput r ON r.operationID = o.operationID
    WHERE  o.operationID = l_key;
    IF ( l_kind IS NULL OR l_kind <> 'submit' ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no submission with that ID';
      LEAVE body;
    END IF;

    -- The payload template the operator reviewed
    IF ( l_input IS NULL OR JSON_VALID( l_input ) = 0
         OR COALESCE( JSON_TYPE( JSON_EXTRACT( l_input, '$.gmp_run' ) ), '' ) <> 'OBJECT'
         OR COALESCE( JSON_TYPE( JSON_EXTRACT( l_input, '$.gmp_run.run' ) ), '' ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'the reviewed input holds no gmp_run payload template';
      LEAVE body;
    END IF;

    -- What the connector wrote must be what the operator reviewed
    SET l_why = optima_details_mismatch( p_details, l_input, l_instr );
    IF ( l_why <> '' ) THEN
      SET l_outcome = 'NATIVE_MISMATCH';
      SET @US3_LAST_ERROR = CONCAT( 'the native ', l_why, ' is not the one the reviewed input requires' );
      LEAVE body;
    END IF;

    IF ( l_native IS NOT NULL AND JSON_EXTRACT( l_native, '$.experiment_id' ) IS NOT NULL
         AND NOT ( CAST( JSON_VALUE( l_native, '$.experiment_id' ) AS SIGNED ) <=> p_experiment_id ) ) THEN
      SET l_outcome = 'KEY_CONFLICT';
      SET @US3_LAST_ERROR = 'the submission saved another native experiment';
      LEAVE body;
    END IF;

    -- The log time, in the zone the request named
    SET l_zone = JSON_VALUE( l_input, '$.gmp_run_log_timezone' );
    SET l_now  = UTC_TIMESTAMP();
    SET l_time = DATE_FORMAT( COALESCE( IF( l_zone IS NULL OR l_zone = '', NULL, CONVERT_TZ( l_now, '+00:00', l_zone ) ), NOW() ),
                              '%m-%d-%Y %H:%i:%s' );

    -- The native IDs and the GMP log time, saved once
    IF ( l_native IS NULL ) THEN
      UPDATE optimaOperation
      SET    nativeIDs = JSON_SET( p_details, '$.experiment_id', p_experiment_id, '$.gmp_log_time', l_time,
                                   '$.gmp_log_utc', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ) ),
             updatedAt = claim_clock_utc()
      WHERE  operationID = l_key AND nativeIDs IS NULL AND state = 'DISPATCHED';
    ELSEIF ( JSON_EXTRACT( l_native, '$.gmp_log_time' ) IS NULL ) THEN
      UPDATE optimaOperation
      SET    nativeIDs = JSON_SET( nativeIDs, '$.gmp_log_time', l_time, '$.gmp_log_utc', DATE_FORMAT( l_now, '%Y-%m-%d %H:%i:%s' ) ),
             updatedAt = claim_clock_utc()
      WHERE  operationID = l_key AND JSON_EXTRACT( nativeIDs, '$.gmp_log_time' ) IS NULL AND state = 'DISPATCHED';
    END IF;
    SELECT nativeIDs INTO l_native FROM optimaOperation WHERE operationID = l_key;
    IF ( l_native IS NULL OR JSON_EXTRACT( l_native, '$.gmp_log_time' ) IS NULL ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = CONCAT( 'the submission is ', l_state, ', not dispatched' );
      LEAVE body;
    END IF;
    IF ( NOT ( CAST( JSON_VALUE( l_native, '$.experiment_id' ) AS SIGNED ) <=> p_experiment_id ) ) THEN
      SET l_outcome = 'KEY_CONFLICT';
      SET @US3_LAST_ERROR = 'the submission saved another native experiment';
      LEAVE body;
    END IF;
    SET l_time = JSON_VALUE( l_native, '$.gmp_log_time' );

    SET l_payload = JSON_SET( JSON_EXTRACT( l_input, '$.gmp_run' ), '$.run.expid', p_experiment_id );
    IF ( COALESCE( JSON_TYPE( JSON_EXTRACT( l_payload, '$.review.log' ) ), '' ) = 'STRING' ) THEN
      SET l_log = JSON_VALUE( l_payload, '$.review.log' );
      SET l_rep = CONCAT( '"timeDate":"', l_time, '"' );
      SET l_log = REPLACE( l_log, '"timeDate":"{timeDate}"', l_rep );
      SET l_payload = JSON_SET( l_payload, '$.review.log', l_log );
    END IF;
    SET l_h = SHA2( CONCAT( 'optima_run_create', CHAR(10), l_key ), 256 );
    SET l_request = CONCAT( SUBSTRING( l_h, 1, 8 ), '-', SUBSTRING( l_h, 9, 4 ), '-4', SUBSTRING( l_h, 14, 3 ), '-8',
                            SUBSTRING( l_h, 18, 3 ), '-', SUBSTRING( l_h, 21, 12 ) );
    CALL save_gmp_run_core( p_person_guid, p_credential, l_key, 1, l_request, l_payload, l_outcome, l_run, l_review, l_status );
  END body;

  SELECT l_outcome AS outcome, IF( l_outcome IN ( 'SAVED', 'REPLAYED' ), '', @US3_LAST_ERROR ) AS error,
         l_run AS autoflow_id, l_review AS gmp_review_id, l_status AS status_id;
END$$

-- The bindings of one submission, for the plugin's status page: the service account or a person who may read the
-- operation. Rows: outcome, error, binding_id, autoflow_id, instrument_id, native_experiment_id, native_run_id,
-- selected, bound_at, selected_at, selected_by, reason, evidence, or one row with NOT_PERMITTED, INVALID_PAYLOAD or NOT_FOUND. A submission
-- with no binding yet gives one OK row with a null binding_id.
DROP PROCEDURE IF EXISTS optima_submission_bindings$$
CREATE PROCEDURE optima_submission_bindings( p_person_guid  CHAR(36),
                                             p_credential   VARCHAR(80),
                                             p_operation_id CHAR(36) )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'OK';
  DECLARE l_key     CHAR(36) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    SET l_outcome = 'NOT_PERMITTED';
  ELSEIF ( NOT optima_uuid_ok( p_operation_id ) ) THEN
    SET l_outcome = 'INVALID_PAYLOAD';
    SET @US3_LAST_ERROR = 'the operation ID must be a GUID';
  ELSE
    SET l_key = LOWER( p_operation_id );
    IF ( NOT EXISTS ( SELECT 1 FROM optimaOperation WHERE operationID = l_key AND kind = 'submit' ) ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no submission with that ID';
    ELSEIF ( NOT EXISTS ( SELECT 1 FROM optimaOperation o WHERE o.operationID = l_key
                          AND optima_operation_visible( us3_gmp_actor(), o.instrumentID, o.autoflowID, o.actorID ) = 1 ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: the operation is not one this person may see';
    END IF;
  END IF;
  IF ( l_outcome = 'OK' AND EXISTS ( SELECT 1 FROM optimaRunBinding WHERE operationID = l_key ) ) THEN
    SELECT 'OK' AS outcome, '' AS error, bindingID AS binding_id, autoflowID AS autoflow_id, instrumentID AS instrument_id,
           nativeExperimentID AS native_experiment_id, nativeRunID AS native_run_id, COALESCE( selected, 0 ) AS selected,
           boundAt AS bound_at, selectedAt AS selected_at, selectedBy AS selected_by, selectReason AS reason,
           selectEvidence AS evidence
    FROM   optimaRunBinding WHERE operationID = l_key ORDER BY bindingID;
  ELSE
    SELECT l_outcome AS outcome, IF( l_outcome = 'OK', '', @US3_LAST_ERROR ) AS error, NULL AS binding_id,
           NULL AS autoflow_id, NULL AS instrument_id, NULL AS native_experiment_id, NULL AS native_run_id,
           NULL AS selected, NULL AS bound_at, NULL AS selected_at, NULL AS selected_by, NULL AS reason, NULL AS evidence;
  END IF;
END$$

-- Accepts the reviewed protocol of a dispatched submission for its stored operator, as access_run_accept does
-- for the signed-in person (access_run_accept_core). Same caller and operation rules as optima_run_create. Returns
-- access_run_accept's row: status, acceptID.
DROP PROCEDURE IF EXISTS optima_submit_accept_run$$
CREATE PROCEDURE optima_submit_accept_run( p_person_guid     CHAR(36),
                                           p_credential      VARCHAR(80),
                                           p_operation_id    CHAR(36),
                                           p_investigator_id INT,
                                           p_submission_id   VARCHAR(64),
                                           p_digest          CHAR(64) )
  MODIFIES SQL DATA
BEGIN
  CALL config();
  IF ( NOT optima_uuid_ok( p_operation_id ) ) THEN
    SELECT @CONSTRAINT_FAILED AS status, 0 AS acceptID;
  ELSE
    CALL access_run_accept_core( p_person_guid, p_credential, LOWER( p_operation_id ),
                                 optima_submit_protocol( p_operation_id ), p_investigator_id, p_submission_id, p_digest );
  END IF;
END$$

-- Reads a published artifact by import identity (p_import_identity), or the newest one of a run (p_autoflow_id).
-- The acting person must be a service account, an administrator, the publishing operator, the run's owner or
-- operator, or a holder of the instrument permit. outcome is OK, NOT_FOUND, INVALID_PAYLOAD or NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_artifact_get$$
CREATE PROCEDURE optima_artifact_get( p_person_guid     CHAR(36),
                                      p_credential      VARCHAR(80),
                                      p_import_identity VARCHAR(191),
                                      p_autoflow_id     INT )
  READS SQL DATA

main: BEGIN
  DECLARE l_auth  INT DEFAULT NULL;
  DECLARE l_art   INT DEFAULT NULL;
  DECLARE l_instr INT;
  DECLARE l_run   INT;
  DECLARE l_by    INT;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'OK';

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    SET l_outcome = 'NOT_PERMITTED';
  ELSEIF ( ( p_import_identity IS NULL ) = ( p_autoflow_id IS NULL ) ) THEN
    SET l_outcome = 'INVALID_PAYLOAD';
    SET @US3_LAST_ERROR = 'name the import identity or the run';
  ELSE
    IF ( p_import_identity IS NOT NULL ) THEN
      SELECT MAX( artifactID ) INTO l_art FROM optimaArtifact WHERE importIdentity = p_import_identity;
    ELSE
      SELECT MAX( artifactID ) INTO l_art FROM optimaArtifact WHERE autoflowID = p_autoflow_id;
    END IF;
    IF ( l_art IS NULL ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no artifact was published for it';
    ELSE
      SELECT instrumentID, autoflowID, publishedBy INTO l_instr, l_run, l_by FROM optimaArtifact WHERE artifactID = l_art;
      IF ( optima_operation_visible( us3_gmp_actor(), l_instr, l_run, l_by ) = 0 ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'MySQL: the artifact is not one this person may see';
      END IF;
    END IF;
  END IF;

  SELECT l_outcome AS outcome, IF( l_outcome = 'OK', '', @US3_LAST_ERROR ) AS error,
         a.artifactID AS artifact_id, a.importIdentity AS import_identity, a.operationID AS operation_id,
         a.bindingID AS binding_id, a.instrumentID AS instrument_id, a.autoflowID AS autoflow_id,
         a.nativeExperimentID AS native_experiment_id, a.nativeRunID AS native_run_id,
         a.protocolRevision AS protocol_revision, a.inputSHA256 AS input_sha256, a.converterVersion AS converter_version,
         a.manifest, a.manifestSHA256 AS manifest_sha256, a.dataPath AS data_path, a.publishedBy AS published_by,
         a.publishedAt AS published_at
  FROM   ( SELECT 1 AS one ) x
  LEFT JOIN optimaArtifact a ON a.artifactID = l_art AND l_outcome = 'OK';
END$$

-- One operation's row for the read procedures: the operation, its command outcome and in_flight (1 while it holds
-- the instrument's command slot)
DROP PROCEDURE IF EXISTS optima_operation_row$$
CREATE PROCEDURE optima_operation_row( p_outcome VARCHAR(32), p_operationID CHAR(36) )
  READS SQL DATA
BEGIN
  SELECT p_outcome AS outcome, IF( p_outcome = 'OK', '', @US3_LAST_ERROR ) AS error,
         o.operationID AS operation_id, o.kind, o.instrumentID AS instrument_id, o.autoflowID AS autoflow_id,
         o.expectedRunID AS expected_run_id, o.expectedStage AS expected_stage, o.actorID AS actor_id, o.reason,
         o.confirmMethod AS confirm_method, o.state, o.outcome AS operation_outcome, o.evidence,
         o.auditStatusID AS audit_status_id, o.leaseExpiresAt AS lease_expires, o.attempts,
         o.createdAt AS created_at, o.dispatchedAt AS dispatched_at, o.completedAt AS completed_at, o.updatedAt AS updated_at,
         c.requestedAt AS requested_at, c.transport, c.transportAt AS transport_at, c.transportNote AS transport_note,
         c.observed, c.observedAt AS observed_at, c.observedEvidence AS observed_evidence, c.uncertain,
         IF( o.operationID IS NULL, NULL,
             o.kind IN ( 'stop', 'skip' ) AND ( o.state IN ( 'PENDING', 'DISPATCHED' )
                                                OR ( o.state = 'UNCERTAIN' AND c.observed IS NULL ) ) ) AS in_flight
  FROM   ( SELECT 1 AS one ) x
  LEFT JOIN optimaOperation o ON o.operationID = p_operationID
  LEFT JOIN optimaCommandOutcome c ON c.operationID = o.operationID;
END$$

-- Reads one operation. The acting person must be its operator, a service account, an administrator, the run's
-- owner or operator, or a holder of the instrument permit. outcome is OK, NOT_FOUND or NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_operation_get$$
CREATE PROCEDURE optima_operation_get( p_person_guid  CHAR(36),
                                       p_credential   VARCHAR(80),
                                       p_operation_id CHAR(36) )
  READS SQL DATA

main: BEGIN
  DECLARE l_auth  INT DEFAULT NULL;
  DECLARE l_key   CHAR(36);
  DECLARE l_instr INT DEFAULT NULL;
  DECLARE l_run   INT;
  DECLARE l_actor INT;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    CALL optima_operation_row( 'NOT_PERMITTED', NULL );
    LEAVE main;
  END IF;
  IF ( NOT optima_uuid_ok( p_operation_id ) ) THEN
    SET @US3_LAST_ERROR = 'the operation ID must be a GUID';
    CALL optima_operation_row( 'INVALID_PAYLOAD', NULL );
    LEAVE main;
  END IF;
  SET l_key = LOWER( p_operation_id );
  SELECT MAX( instrumentID ), MAX( autoflowID ), MAX( actorID ) INTO l_instr, l_run, l_actor
  FROM   optimaOperation WHERE operationID = l_key;
  IF ( l_instr IS NULL ) THEN
    SET @US3_LAST_ERROR = 'no such operation';
    CALL optima_operation_row( 'NOT_FOUND', NULL );
  ELSEIF ( optima_operation_visible( us3_gmp_actor(), l_instr, l_run, l_actor ) = 0 ) THEN
    SET @US3_LAST_ERROR = 'MySQL: the operation is not one this person may see';
    CALL optima_operation_row( 'NOT_PERMITTED', NULL );
  ELSE
    CALL optima_operation_row( 'OK', l_key );
  END IF;
END$$

-- Reads the command that holds an instrument's slot (p_instrument_id), or for a run (p_autoflow_id) its command
-- in flight, else its newest stop or skip. Either may be null, not both. outcome is OK (operation_id null when
-- there is none), INVALID_PAYLOAD or NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_command_current$$
CREATE PROCEDURE optima_command_current( p_person_guid   CHAR(36),
                                         p_credential    VARCHAR(80),
                                         p_instrument_id INT,
                                         p_autoflow_id   INT )
  READS SQL DATA

main: BEGIN
  DECLARE l_auth  INT DEFAULT NULL;
  DECLARE l_id    CHAR(36) DEFAULT NULL;
  DECLARE l_instr INT;
  DECLARE l_run   INT;
  DECLARE l_actor INT;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    CALL optima_operation_row( 'NOT_PERMITTED', NULL );
    LEAVE main;
  END IF;
  IF ( p_instrument_id IS NULL AND p_autoflow_id IS NULL ) THEN
    SET @US3_LAST_ERROR = 'name the instrument, the run or both';
    CALL optima_operation_row( 'INVALID_PAYLOAD', NULL );
    LEAVE main;
  END IF;

  IF ( p_instrument_id IS NOT NULL ) THEN
    SET l_id = optima_command_in_flight( p_instrument_id, NULL );
  ELSE
    SELECT MIN( o.operationID ) INTO l_id
    FROM   optimaOperation o LEFT JOIN optimaCommandOutcome c ON c.operationID = o.operationID
    WHERE  o.autoflowID = p_autoflow_id AND o.kind IN ( 'stop', 'skip' )
      AND  ( o.state IN ( 'PENDING', 'DISPATCHED' ) OR ( o.state = 'UNCERTAIN' AND c.observed IS NULL ) );
  END IF;
  IF ( l_id IS NULL AND p_autoflow_id IS NOT NULL ) THEN
    SELECT MAX( operationID ) INTO l_id FROM optimaOperation
    WHERE  autoflowID = p_autoflow_id AND kind IN ( 'stop', 'skip' )
      AND  createdAt = ( SELECT MAX( createdAt ) FROM optimaOperation WHERE autoflowID = p_autoflow_id AND kind IN ( 'stop', 'skip' ) );
  END IF;

  IF ( l_id IS NOT NULL ) THEN
    SELECT instrumentID, autoflowID, actorID INTO l_instr, l_run, l_actor FROM optimaOperation WHERE operationID = l_id;
    IF ( optima_operation_visible( us3_gmp_actor(), l_instr, l_run, l_actor ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'MySQL: the operation is not one this person may see';
      CALL optima_operation_row( 'NOT_PERMITTED', NULL );
      LEAVE main;
    END IF;
  ELSEIF ( p_instrument_id IS NOT NULL
           AND optima_operation_visible( us3_gmp_actor(), p_instrument_id, p_autoflow_id, NULL ) = 0 ) THEN
    SET @US3_LAST_ERROR = 'MySQL: the instrument is not one this person may see';
    CALL optima_operation_row( 'NOT_PERMITTED', NULL );
    LEAVE main;
  END IF;
  CALL optima_operation_row( 'OK', l_id );
END$$

-- Writes the GMP audit record of a delivered or uncertainly delivered stop or skip, as the desktop's
-- record_live_update_status does: autoflowStatus.stopOptima or skipOptima and its time, inserted or overwritten
-- by run. The record names the operator stored on the operation (not the caller) in the desktop's JSON shape:
--   {"Person":[{"ID","fname","lname","email","level"}],"Remote Operation":"STOP"|"SKIP","Comment":<reason>,
--    "Operation ID":<id>,"Delivery":"delivered"|"uncertain","Identity Confirmation":<confirm method>}
-- Only a registered service account of the plugin may call it, and it writes once per operation.
-- outcome: SAVED, REPLAYED (already written: the same audit_status_id), NOT_PERMITTED (not a service account),
-- NOT_FOUND (no such operation, run or operator), INVALID_PAYLOAD (not a stop or skip), STATUS_CHANGED (no audit
-- is due: not dispatched, certainly not delivered, or delivery still in progress).
DROP PROCEDURE IF EXISTS optima_command_audit$$
CREATE PROCEDURE optima_command_audit( p_person_guid  CHAR(36),
                                       p_credential   VARCHAR(80),
                                       p_operation_id CHAR(36) )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_auth      INT DEFAULT NULL;
  DECLARE l_outcome   VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own       TINYINT DEFAULT 0;
  DECLARE l_key       CHAR(36) DEFAULT NULL;
  DECLARE l_found     TINYINT DEFAULT 0;
  DECLARE l_kind      VARCHAR(16);
  DECLARE l_run       INT;
  DECLARE l_actor     INT;
  DECLARE l_reason    TEXT CHARACTER SET utf8mb4;
  DECLARE l_confirm   VARCHAR(16);
  DECLARE l_status_id INT DEFAULT NULL;
  DECLARE l_transport VARCHAR(16) DEFAULT NULL;
  DECLARE l_uncertain TINYINT DEFAULT NULL;
  DECLARE l_has_cmd   TINYINT DEFAULT 0;
  DECLARE l_json      LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_prev_act  INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_ACTING_ID = l_prev_act;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, @US3_LAST_ERROR AS error, NULL AS operation_id, NULL AS audit_status_id;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET l_prev_act = @US3_ACTING_ID;

  IF ( @@in_transaction = 1 ) THEN
    SELECT 'TRANSACTION_ACTIVE' AS outcome, 'optima_command_audit cannot run inside a transaction' AS error,
           NULL AS operation_id, NULL AS audit_status_id;
    LEAVE main;
  END IF;

  body: BEGIN
    SET @US3_ID = NULL;
    SET l_auth = verify_user( p_person_guid, p_credential );
    IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    -- The signed-in person, not a declared acting person
    IF ( optima_is_service( @US3_ID ) = 0 ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: only the plugin''s service account writes the command audit';
      LEAVE body;
    END IF;
    IF ( NOT optima_uuid_ok( p_operation_id ) ) THEN
      SET l_outcome = 'INVALID_PAYLOAD';
      SET @US3_LAST_ERROR = 'the operation ID must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_operation_id );

    START TRANSACTION;
    SET l_own = 1;

    SELECT o.kind, o.autoflowID, o.actorID, o.reason, o.confirmMethod, o.auditStatusID,
           c.transport, c.uncertain, c.operationID IS NOT NULL, 1
    INTO   l_kind, l_run, l_actor, l_reason, l_confirm, l_status_id, l_transport, l_uncertain, l_has_cmd, l_found
    FROM   optimaOperation o LEFT JOIN optimaCommandOutcome c ON c.operationID = o.operationID
    WHERE  o.operationID = l_key FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no such operation';
      LEAVE body;
    END IF;
    IF ( l_kind NOT IN ( 'stop', 'skip' ) ) THEN
      SET l_outcome = 'INVALID_PAYLOAD';
      SET @US3_LAST_ERROR = 'only a stop or skip has a command audit';
      LEAVE body;
    END IF;
    IF ( l_status_id IS NOT NULL ) THEN
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;
    IF ( NOT ( l_has_cmd = 1 AND ( COALESCE( l_transport, '' ) IN ( 'DELIVERED', 'UNCERTAIN' )
                                   OR ( l_transport IS NULL AND COALESCE( l_uncertain, 0 ) = 1 ) ) ) ) THEN
      SET l_outcome = 'STATUS_CHANGED';
      SET @US3_LAST_ERROR = 'no audit is due: the command was not delivered or its delivery is still in progress';
      LEAVE body;
    END IF;
    IF ( NOT EXISTS ( SELECT 1 FROM autoflow WHERE ID = l_run ) ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the run no longer exists';
      LEAVE body;
    END IF;

    SELECT JSON_OBJECT( 'Person', JSON_ARRAY( JSON_OBJECT( 'ID', CAST( personID AS CHAR ), 'fname', COALESCE( fname, '' ),
                                                           'lname', COALESCE( lname, '' ), 'email', COALESCE( email, '' ),
                                                           'level', CAST( userlevel AS CHAR ) ) ),
                        'Remote Operation', UPPER( l_kind ), 'Comment', COALESCE( l_reason, '' ),
                        'Operation ID', l_key, 'Delivery', IF( l_transport = 'DELIVERED', 'delivered', 'uncertain' ),
                        'Identity Confirmation', l_confirm )
    INTO   l_json
    FROM   people WHERE personID = l_actor;
    IF ( l_json IS NULL ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the operator no longer exists';
      LEAVE body;
    END IF;

    -- The row is the operator's, as when the desktop writes it
    SET @US3_ACTING_ID = l_actor;
    IF ( l_kind = 'stop' ) THEN
      INSERT INTO autoflowStatus ( autoflowID, stopOptima, stopOptimats ) VALUES ( l_run, l_json, NOW() )
      ON DUPLICATE KEY UPDATE stopOptima = VALUES( stopOptima ), stopOptimats = VALUES( stopOptimats );
    ELSE
      INSERT INTO autoflowStatus ( autoflowID, skipOptima, skipOptimats ) VALUES ( l_run, l_json, NOW() )
      ON DUPLICATE KEY UPDATE skipOptima = VALUES( skipOptima ), skipOptimats = VALUES( skipOptimats );
    END IF;
    SET @US3_ACTING_ID = l_prev_act;
    SELECT ID INTO l_status_id FROM autoflowStatus WHERE autoflowID = l_run;
    UPDATE optimaOperation SET auditStatusID = l_status_id, updatedAt = claim_clock_utc() WHERE operationID = l_key;
    SET l_outcome = 'SAVED';
  END body;

  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  SELECT l_outcome AS outcome, IF( l_outcome IN ( 'SAVED', 'REPLAYED' ), '', @US3_LAST_ERROR ) AS error,
         IF( l_outcome IN ( 'SAVED', 'REPLAYED' ), l_key, NULL ) AS operation_id,
         IF( l_outcome IN ( 'SAVED', 'REPLAYED' ), l_status_id, NULL ) AS audit_status_id;
END$$

-- The operations this database supports for the caller
DROP PROCEDURE IF EXISTS optima_capabilities$$
CREATE PROCEDURE optima_capabilities( p_person_guid CHAR(36),
                                      p_credential  VARCHAR(80) )
  READS SQL DATA

BEGIN
  CALL config();
  IF ( verify_user( p_person_guid, p_credential ) = @OK ) THEN
    SELECT 'OK' AS outcome, 'optima_operation_record' AS operation, 1 AS contract_version
    UNION ALL SELECT 'OK', 'optima_operation_claim', 1
    UNION ALL SELECT 'OK', 'optima_operation_lease', 1
    UNION ALL SELECT 'OK', 'optima_operation_recover', 1
    UNION ALL SELECT 'OK', 'optima_operation_dispatch', 1
    UNION ALL SELECT 'OK', 'optima_command_outcome', 1
    UNION ALL SELECT 'OK', 'optima_operation_finish', 1
    UNION ALL SELECT 'OK', 'optima_operation_reconcile', 1
    UNION ALL SELECT 'OK', 'optima_run_bind', 1
    UNION ALL SELECT 'OK', 'optima_observation_record', 1
    UNION ALL SELECT 'OK', 'optima_artifact_publish', 1
    UNION ALL SELECT 'OK', 'optima_operation_get', 1
    UNION ALL SELECT 'OK', 'optima_command_current', 1
    UNION ALL SELECT 'OK', 'optima_command_audit', 1
    UNION ALL SELECT 'OK', 'optima_handoff_block', 1
    UNION ALL SELECT 'OK', 'optima_artifact_get', 1
    UNION ALL SELECT 'OK', 'optima_artifact_chunk_put', 1
    UNION ALL SELECT 'OK', 'optima_artifact_files', 1
    UNION ALL SELECT 'OK', 'optima_artifact_file_read', 1
    UNION ALL SELECT 'OK', 'optima_handoff_pending', 1
    UNION ALL SELECT 'OK', 'optima_handoff_context', 1
    UNION ALL SELECT 'OK', 'optima_operation_acknowledge', 1
    UNION ALL SELECT 'OK', 'optima_reviewed_input_get', 1
    UNION ALL SELECT 'OK', 'optima_operation_queue', 1
    UNION ALL SELECT 'OK', 'optima_submission_checkpoint', 1
    UNION ALL SELECT 'OK', 'optima_run_bindings', 1
    UNION ALL SELECT 'OK', 'optima_run_create', 1
    UNION ALL SELECT 'OK', 'optima_submission_bindings', 1
    UNION ALL SELECT 'OK', 'optima_run_bind_select', 1
    UNION ALL SELECT 'OK', 'optima_submit_accept_run', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

DELIMITER ;
