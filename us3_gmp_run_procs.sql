-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- us3_gmp_run_procs.sql: atomic creation of a GMP run and atomic reset of a failed run, each with a request key.
-- Run as us3admin after us3_autoflow_procs.sql and us3_autoflow_txn_procs.sql. Outcome names are listed in us3_procedures.sql.

DELIMITER $$

-- Creates a run's autoflow, stages, e-signature, status and analysis rows in one transaction; returns outcome, autoflow_id, gmp_review_id, status_id.
-- p_payload members, all required: variant, run, review, status_json, abde_etype, history_id.
DROP PROCEDURE IF EXISTS save_gmp_run$$
CREATE PROCEDURE save_gmp_run( p_person_guid      CHAR(36),
                               p_credential       VARCHAR(80),
                               p_contract_version INT UNSIGNED,
                               p_request_key      CHAR(36),
                               p_payload          LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA
BEGIN
  CALL save_gmp_run_core( p_person_guid, p_credential, NULL, p_contract_version, p_request_key, p_payload,
                          @gr_outcome, @gr_run_id, @gr_review_id, @gr_status_id );
  SELECT @gr_outcome AS outcome, @gr_run_id AS autoflow_id, @gr_review_id AS gmp_review_id, @gr_status_id AS status_id;
END$$

-- save_gmp_run's one implementation. With p_operation_id null the signed-in person acts. Otherwise the caller
-- must be the Optima plugin's service account and the run is created for the stored operator of that dispatched
-- submission (optima_submit_actor), for the native experiment it saved, as optima_run_create does: only the
-- canonical operation ID, contract 1, the request key derived from it and the reviewed payload with the saved
-- experiment and log time are accepted. The result goes to the OUT parameters, for the caller to return.
DROP PROCEDURE IF EXISTS save_gmp_run_core$$
CREATE PROCEDURE save_gmp_run_core( p_person_guid      CHAR(36),
                                    p_credential       VARCHAR(80),
                                    p_operation_id     CHAR(36),
                                    p_contract_version INT UNSIGNED,
                                    p_request_key      CHAR(36),
                                    p_payload          LONGTEXT CHARACTER SET utf8mb4,
                                    OUT p_outcome      VARCHAR(32),
                                    OUT p_run_id       INT,
                                    OUT p_review_id    INT,
                                    OUT p_status_id    INT )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own         TINYINT DEFAULT 0;
  DECLARE l_status      INT;
  DECLARE l_actor       INT;
  DECLARE l_why         VARCHAR(200) DEFAULT '';
  DECLARE l_in_txn      INT;
  DECLARE l_key         CHAR(36);
  DECLARE l_sha         CHAR(64);
  DECLARE l_canon       LONGTEXT;
  DECLARE l_variant     VARCHAR(16) CHARACTER SET utf8mb4;
  DECLARE l_run         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_review      LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_spec        VARCHAR(400) CHARACTER SET utf8mb4;
  DECLARE l_item        VARCHAR(40) CHARACTER SET utf8mb4;
  DECLARE l_name        VARCHAR(24) CHARACTER SET utf8mb4;
  DECLARE l_type        CHAR(1);
  DECLARE l_i           INT;
  DECLARE l_n           INT;
  DECLARE l_count       INT;
  DECLARE l_has_review  TINYINT DEFAULT 0;
  DECLARE l_status_json LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_etype       VARCHAR(8) CHARACTER SET utf8mb4;
  DECLARE l_history_id  INT DEFAULT NULL;
  DECLARE l_run_id      INT DEFAULT NULL;
  DECLARE l_review_id   INT DEFAULT NULL;
  DECLARE l_status_id   INT DEFAULT NULL;
  DECLARE l_dup         TINYINT DEFAULT 0;
  DECLARE l_rec_kind    VARCHAR(64);
  DECLARE l_rec_actor   INT;
  DECLARE l_rec_sha     CHAR(64);
  DECLARE l_rec_receipt TEXT;
  DECLARE l_auto        BIGINT;
  DECLARE l_next        BIGINT;
  DECLARE l_signed      INT;
  DECLARE l_prev_act    INT;
  DECLARE l_op_input    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_op_native   LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_op_payload  LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_op_time     VARCHAR(19) CHARACTER SET utf8mb4;
  DECLARE l_op_key      CHAR(36);
  DECLARE l_op_h        CHAR(64);

  DECLARE f_protname    VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_cellchnum   VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_triplenum   VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_duration    INT;
  DECLARE f_runname     VARCHAR(300) CHARACTER SET utf8mb4;
  DECLARE f_expid       INT;
  DECLARE f_optimaname  VARCHAR(300) CHARACTER SET utf8mb4;
  DECLARE f_invid       INT;
  DECLARE f_label       VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_gmprun      VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_aprofile    VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_operatorid  INT;
  DECLARE f_exptype     VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_datapath    VARCHAR(300) CHARACTER SET utf8mb4;
  DECLARE f_datasource  VARCHAR(80) CHARACTER SET utf8mb4;
  DECLARE f_runstatus   VARCHAR(32) CHARACTER SET utf8mb4;
  DECLARE f_fileprotdev VARCHAR(300) CHARACTER SET utf8mb4;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @gr_stage = NULL;
    SET @US3_ACTING_ID = l_prev_act;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SET p_outcome = 'WRITE_FAILED', p_run_id = NULL, p_review_id = NULL, p_status_id = NULL;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @gr_stage = 'entry';
  SET l_prev_act = @US3_ACTING_ID;

  SELECT @@in_transaction INTO l_in_txn;
  IF ( l_in_txn = 1 ) THEN
    SET @US3_LAST_ERROR = 'save_gmp_run cannot run inside a transaction';
    SET @gr_stage = NULL;
    SET p_outcome = 'TRANSACTION_ACTIVE', p_run_id = NULL, p_review_id = NULL, p_status_id = NULL;
    LEAVE main;
  END IF;

  body: BEGIN
    SET @gr_stage = 'auth';
    SET l_status = verify_user( p_person_guid, p_credential );
    SET l_actor  = @US3_ID;
    SET l_signed = @US3_ID;
    IF ( l_status <> @OK OR l_actor IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    IF ( p_operation_id IS NOT NULL ) THEN
      IF ( NOT ( p_operation_id REGEXP '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
                 AND BINARY p_operation_id = LOWER( p_operation_id ) ) ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'MySQL: the operation ID must be a lowercase GUID';
        LEAVE body;
      END IF;
      SET l_actor = optima_submit_actor( l_signed, p_operation_id );
      IF ( l_actor IS NULL ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      -- The request optima_run_create builds for this operation, and nothing else
      SELECT r.input, o.nativeIDs INTO l_op_input, l_op_native
      FROM   optimaOperation o JOIN optimaReviewedInput r ON r.operationID = o.operationID
      WHERE  o.operationID = p_operation_id;
      SET l_op_time = JSON_VALUE( l_op_native, '$.gmp_log_time' );
      SET l_op_payload = JSON_SET( JSON_EXTRACT( l_op_input, '$.gmp_run' ), '$.run.expid',
                                   CAST( JSON_VALUE( l_op_native, '$.experiment_id' ) AS SIGNED ) );
      IF ( COALESCE( JSON_TYPE( JSON_EXTRACT( l_op_payload, '$.review.log' ) ), '' ) = 'STRING' ) THEN
        SET l_op_payload = JSON_SET( l_op_payload, '$.review.log',
                                     REPLACE( JSON_VALUE( l_op_payload, '$.review.log' ), '"timeDate":"{timeDate}"',
                                              CONCAT( '"timeDate":"', l_op_time, '"' ) ) );
      END IF;
      SET l_op_h   = SHA2( CONCAT( 'optima_run_create', CHAR(10), p_operation_id ), 256 );
      SET l_op_key = CONCAT( SUBSTRING( l_op_h, 1, 8 ), '-', SUBSTRING( l_op_h, 9, 4 ), '-4', SUBSTRING( l_op_h, 14, 3 ), '-8',
                             SUBSTRING( l_op_h, 18, 3 ), '-', SUBSTRING( l_op_h, 21, 12 ) );
      IF ( l_op_time IS NULL OR l_op_payload IS NULL OR NOT ( p_contract_version <=> 1 )
           OR p_request_key IS NULL OR BINARY p_request_key <> l_op_key
           OR p_payload IS NULL OR BINARY p_payload <> l_op_payload ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'MySQL: not the run request of this submission';
        LEAVE body;
      END IF;
    END IF;

    IF ( p_contract_version IS NULL OR p_contract_version <> 1 ) THEN
      SET l_outcome = 'INCOMPATIBLE_CONTRACT';
      SET @US3_LAST_ERROR = 'unsupported contract version';
      LEAVE body;
    END IF;

    -- Validate the request, without reading any state
    SET @gr_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';

    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );

    IF ( p_payload IS NULL OR JSON_VALID( p_payload ) = 0 OR JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( p_payload ) <> 6 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.variant', '$.run', '$.review', '$.status_json',
                             '$.abde_etype', '$.history_id' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly variant, run, review, status_json, abde_etype and history_id';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.variant' ) ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'variant must be instrument, datadisk or protdev';
      LEAVE body;
    END IF;
    SET l_variant = LEFT( JSON_VALUE( p_payload, '$.variant' ), 16 );
    IF ( l_variant NOT IN ( 'instrument', 'datadisk', 'protdev' ) OR JSON_VALUE( p_payload, '$.variant' ) <> l_variant ) THEN
      SET @US3_LAST_ERROR = 'variant must be instrument, datadisk or protdev';
      LEAVE body;
    END IF;

    SET l_spec = CASE l_variant
      WHEN 'instrument' THEN 'protname:S,cellchnum:S,triplenum:S,duration:I,runname:S,expid:I,optimaname:S,invid:I,label:S,gmprun:S,aprofileguid:S,operatorid:I,exptype:S'
      WHEN 'datadisk'   THEN 'protname:S,cellchnum:S,triplenum:S,duration:I,runname:S,invid:I,label:S,gmprun:S,aprofileguid:S,operatorid:I,exptype:S,datapath:S,optimaname:S,datasource:S'
      ELSE                   'protname:S,cellchnum:S,triplenum:S,duration:I,runname:S,expid:I,optimaname:S,invid:I,label:S,aprofileguid:S,operatorid:I,exptype:S,datapath:S,datasource:S,status:S,filenameprotdev:S'
    END;

    SET l_run = JSON_EXTRACT( p_payload, '$.run' );
    IF ( JSON_TYPE( l_run ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'run must be an object';
      LEAVE body;
    END IF;
    SET l_n = 1 + CHAR_LENGTH( l_spec ) - CHAR_LENGTH( REPLACE( l_spec, ',', '' ) );
    IF ( JSON_LENGTH( l_run ) <> l_n ) THEN
      SET @US3_LAST_ERROR = 'run holds an unknown or missing member';
      LEAVE body;
    END IF;
    SET l_canon = CONCAT_WS( '|', 'gmprun.create', p_contract_version, l_variant );
    SET l_i = 1;
    fields: WHILE l_i <= l_n DO
      SET l_item = SUBSTRING_INDEX( SUBSTRING_INDEX( l_spec, ',', l_i ), ',', -1 );
      SET l_name = SUBSTRING_INDEX( l_item, ':', 1 );
      SET l_type = SUBSTRING_INDEX( l_item, ':', -1 );
      IF ( JSON_CONTAINS_PATH( l_run, 'one', CONCAT( '$.', l_name ) ) = 0 OR
           JSON_TYPE( JSON_EXTRACT( l_run, CONCAT( '$.', l_name ) ) ) <>
             IF( l_type = 'I', 'INTEGER', 'STRING' ) ) THEN
        SET @US3_LAST_ERROR = CONCAT( l_name, IF( l_type = 'I', ' must be an integer', ' must be text' ) );
        LEAVE body;
      END IF;
      SET l_canon = CONCAT( l_canon, '|', JSON_EXTRACT( l_run, CONCAT( '$.', l_name ) ) );
      SET l_i = l_i + 1;
    END WHILE fields;

    SET f_protname   = LEFT( JSON_VALUE( l_run, '$.protname' ), 80 );
    SET f_cellchnum  = LEFT( JSON_VALUE( l_run, '$.cellchnum' ), 80 );
    SET f_triplenum  = LEFT( JSON_VALUE( l_run, '$.triplenum' ), 80 );
    SET f_duration   = JSON_VALUE( l_run, '$.duration' );
    SET f_runname    = LEFT( JSON_VALUE( l_run, '$.runname' ), IF( l_variant = 'instrument', 80, 300 ) );
    SET f_expid      = JSON_VALUE( l_run, '$.expid' );
    SET f_optimaname = LEFT( JSON_VALUE( l_run, '$.optimaname' ), 300 );
    SET f_invid      = JSON_VALUE( l_run, '$.invid' );
    SET f_label      = LEFT( JSON_VALUE( l_run, '$.label' ), 80 );
    SET f_gmprun     = LEFT( JSON_VALUE( l_run, '$.gmprun' ), 80 );
    SET f_aprofile   = LEFT( JSON_VALUE( l_run, '$.aprofileguid' ), 80 );
    SET f_operatorid = JSON_VALUE( l_run, '$.operatorid' );
    SET f_exptype    = LEFT( JSON_VALUE( l_run, '$.exptype' ), 80 );
    SET f_datapath   = LEFT( JSON_VALUE( l_run, '$.datapath' ), 300 );
    SET f_datasource = LEFT( JSON_VALUE( l_run, '$.datasource' ), 80 );
    SET f_runstatus  = LEFT( JSON_VALUE( l_run, '$.status' ), 32 );
    SET f_fileprotdev = LEFT( JSON_VALUE( l_run, '$.filenameprotdev' ), 300 );
    IF ( l_variant = 'protdev' ) THEN
      SET f_gmprun = 'YES';
      IF ( f_datapath = '' ) THEN SET f_datapath = NULL; END IF;
      IF ( f_fileprotdev = '' ) THEN SET f_fileprotdev = NULL; END IF;
    END IF;

    IF ( f_exptype COLLATE utf8mb4_bin NOT IN ( 'VELOCITY', 'ABDE', 'VELOCITY-MWL' ) ) THEN
      SET @US3_LAST_ERROR = 'exptype is not one the autoflow table holds';
      LEAVE body;
    END IF;
    IF ( l_variant <> 'protdev' AND f_gmprun COLLATE utf8mb4_bin NOT IN ( 'NO', 'YES' ) ) THEN
      SET @US3_LAST_ERROR = 'gmprun must be NO or YES';
      LEAVE body;
    END IF;
    IF ( l_variant <> 'instrument' AND f_datasource COLLATE utf8mb4_bin NOT IN
         ( 'INSTRUMENT', 'dataDiskAUC', 'dataDiskAUC:Absorbance', 'dataDiskAUC:PseudoAbsorbance' ) ) THEN
      SET @US3_LAST_ERROR = 'datasource is not one the autoflow table holds';
      LEAVE body;
    END IF;
    IF ( l_variant = 'protdev' AND f_runstatus COLLATE utf8mb4_bin NOT IN
         ( 'LIVE_UPDATE', 'EDITING', 'EDIT_DATA', 'ANALYSIS', 'REPORT', 'E-SIGNATURES' ) ) THEN
      SET @US3_LAST_ERROR = 'status is not one the autoflow table holds';
      LEAVE body;
    END IF;

    -- history_id
    IF ( l_variant = 'protdev' ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.history_id' ) ) <> 'INTEGER' ) THEN
        SET @US3_LAST_ERROR = 'history_id must be an integer for a protdev run';
        LEAVE body;
      END IF;
      SET l_history_id = JSON_VALUE( p_payload, '$.history_id' );
    ELSEIF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.history_id' ) ) <> 'NULL' ) THEN
      SET @US3_LAST_ERROR = 'history_id belongs to a protdev run only';
      LEAVE body;
    END IF;
    SET l_canon = CONCAT( l_canon, '|', COALESCE( l_history_id, '~' ) );

    -- review, status_json, abde_etype
    SET l_review = JSON_EXTRACT( p_payload, '$.review' );
    IF ( JSON_TYPE( l_review ) = 'OBJECT' ) THEN
      SET l_has_review = 1;
      IF ( JSON_LENGTH( l_review ) <> 6 OR
           JSON_CONTAINS_PATH( l_review, 'all', '$.name', '$.operators', '$.reviewers', '$.approvers', '$.smes', '$.log' ) = 0 ) THEN
        SET @US3_LAST_ERROR = 'review must hold exactly name, operators, reviewers, approvers, smes and log';
        LEAVE body;
      END IF;
      SET l_i = 0;
      WHILE l_i < 6 DO
        SET l_name = ELT( l_i + 1, 'name', 'operators', 'reviewers', 'approvers', 'smes', 'log' );
        IF ( JSON_TYPE( JSON_EXTRACT( l_review, CONCAT( '$.', l_name ) ) ) <> 'STRING' ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'review ', l_name, ' must be text' );
          LEAVE body;
        END IF;
        SET l_canon = CONCAT( l_canon, '|', JSON_EXTRACT( l_review, CONCAT( '$.', l_name ) ) );
        SET l_i = l_i + 1;
      END WHILE;
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.status_json' ) ) <> 'STRING' ) THEN
        SET @US3_LAST_ERROR = 'status_json must be text when there is a review';
        LEAVE body;
      END IF;
      SET l_status_json = JSON_VALUE( p_payload, '$.status_json' );
      SET l_canon = CONCAT( l_canon, '|', JSON_EXTRACT( p_payload, '$.status_json' ) );
    ELSEIF ( JSON_TYPE( l_review ) = 'NULL' ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.status_json' ) ) <> 'NULL' ) THEN
        SET @US3_LAST_ERROR = 'status_json needs a review';
        LEAVE body;
      END IF;
      SET l_canon = CONCAT( l_canon, '|~' );
    ELSE
      SET @US3_LAST_ERROR = 'review must be an object or null';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.abde_etype' ) ) = 'NULL' ) THEN
      SET l_etype = NULL;
    ELSEIF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.abde_etype' ) ) = 'STRING' AND
             JSON_VALUE( p_payload, '$.abde_etype' ) COLLATE utf8mb4_bin IN ( 'SWL', 'MWL' ) ) THEN
      SET l_etype = JSON_VALUE( p_payload, '$.abde_etype' );
    ELSE
      SET @US3_LAST_ERROR = 'abde_etype must be SWL, MWL or null';
      LEAVE body;
    END IF;
    IF ( l_has_review = 1 AND f_exptype = 'ABDE' AND l_etype IS NULL ) THEN
      SET @US3_LAST_ERROR = 'an ABDE run with a review needs abde_etype';
      LEAVE body;
    END IF;
    SET l_canon = CONCAT( l_canon, '|', COALESCE( l_etype, '~' ) );
    SET l_sha = SHA2( l_canon, 256 );

    -- For a submission: the instrument variant, for the native experiment it saved
    IF ( p_operation_id IS NOT NULL
         AND ( l_variant <> 'instrument' OR NOT ( f_expid <=> optima_submit_experiment( p_operation_id ) ) ) ) THEN
      SET @US3_LAST_ERROR = 'a submission''s run is an instrument run for the native experiment it saved';
      LEAVE body;
    END IF;

    -- The counter is raised outside the unit of work (ALTER TABLE commits)
    SET @gr_stage = 'counter';
    SELECT `AUTO_INCREMENT` INTO l_auto FROM information_schema.TABLES
    WHERE  TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'autoflow';
    SELECT GREATEST( COALESCE( MAX( ID ) + 1, 1 ), COALESCE( l_auto, 1 ) ) INTO l_next FROM autoflowHistory;
    IF ( l_next > COALESCE( l_auto, 1 ) ) THEN
      SET @gr_sql = CONCAT( 'ALTER TABLE autoflow AUTO_INCREMENT = ', l_next );
      PREPARE gr_st FROM @gr_sql;
      EXECUTE gr_st;
      DEALLOCATE PREPARE gr_st;
    END IF;

    -- The unit of work
    SET @gr_stage = 'begin';
    START TRANSACTION;
    SET l_own = 1;
    IF ( p_operation_id IS NOT NULL ) THEN
      SET @US3_ACTING_ID = l_actor;    -- the rows are the operator's
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @gr_stage = 'claim';
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'gmprun.create', '[]', l_actor, l_signed,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      SET @gr_stage = 'replay';
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;

      IF ( l_rec_kind <> 'gmprun.create' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;
      SET l_run_id    = JSON_VALUE( l_rec_receipt, '$.autoflow_id' );
      SET l_review_id = JSON_VALUE( l_rec_receipt, '$.gmp_review_id' );
      SET l_status_id = JSON_VALUE( l_rec_receipt, '$.status_id' );
      SET l_outcome   = 'REPLAYED';
      LEAVE body;
    END IF;

    -- Whose run it may be, as add_autoflow_record requires
    IF ( p_operation_id IS NULL AND verify_owner_permission( p_person_guid, p_credential, f_invid, NULL ) <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    -- The same rule for the stored operator: the investigator, an instrument permit holder or an administrator
    IF ( p_operation_id IS NOT NULL
         AND NOT ( f_invid <=> l_actor
                   OR EXISTS ( SELECT 1 FROM permits WHERE personID = l_actor AND instrumentID IS NOT NULL )
                   OR COALESCE( ( SELECT userlevel FROM people WHERE personID = l_actor ), 0 ) >= @US3_ADMIN ) ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: you may not save a record for another investigator';
      LEAVE body;
    END IF;

    -- The signers named in the review must each be able to hold their role, as new_gmp_review_record requires
    IF ( l_has_review = 1 ) THEN
      SET l_why = us3_gmp_lists_problem( JSON_VALUE( l_review, '$.operators' ), JSON_VALUE( l_review, '$.reviewers' ),
                                         JSON_VALUE( l_review, '$.approvers' ) );
      IF ( l_why <> '' ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );
        LEAVE body;
      END IF;
    END IF;

    -- Writes
    SET @gr_stage = 'parent';
    IF ( l_variant = 'protdev' ) THEN
      SELECT COUNT(*) INTO l_count FROM autoflowHistory WHERE ID = l_history_id FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the parent run does not exist';
        LEAVE body;
      END IF;
    END IF;

    SET @gr_stage = 'autoflow';
    IF ( l_variant = 'instrument' ) THEN
      INSERT INTO autoflow SET
        protname = f_protname, cellChNum = f_cellchnum, tripleNum = f_triplenum, duration = f_duration,
        runName = f_runname, expID = f_expid, optimaName = f_optimaname, invID = f_invid, label = f_label,
        created = NOW(), gmpRun = f_gmprun, aprofileGUID = f_aprofile, operatorID = f_operatorid,
        expType = f_exptype;
    ELSEIF ( l_variant = 'datadisk' ) THEN
      INSERT INTO autoflow SET
        protname = f_protname, cellChNum = f_cellchnum, tripleNum = f_triplenum, duration = f_duration,
        runName = f_runname, invID = f_invid, label = f_label, created = NOW(), gmpRun = f_gmprun,
        aprofileGUID = f_aprofile, operatorID = f_operatorid, expType = f_exptype, dataPath = f_datapath,
        status = 'EDITING', corrRadii = 'NO', optimaName = f_optimaname, dataSource = f_datasource;
    ELSE
      INSERT INTO autoflow SET
        protname = f_protname, cellChNum = f_cellchnum, tripleNum = f_triplenum, duration = f_duration,
        runName = f_runname, expID = f_expid, optimaName = f_optimaname, invID = f_invid, created = NOW(),
        label = f_label, gmpRun = 'YES', aprofileGUID = f_aprofile, operatorID = f_operatorid,
        devRecord = 'YES', expType = f_exptype, dataPath = f_datapath, dataSource = f_datasource,
        status = f_runstatus, filenameProtDevDataDisk = f_fileprotdev;
    END IF;
    SET l_run_id = LAST_INSERT_ID();

    SET @gr_stage = 'stages';
    INSERT INTO autoflowStages SET autoflowID = l_run_id;

    IF ( l_variant = 'protdev' ) THEN
      SET @gr_stage = 'parent_mark';
      UPDATE autoflowHistory SET devRecord = 'Processed' WHERE ID = l_history_id;
    END IF;

    IF ( l_has_review = 1 ) THEN
      SET @gr_stage = 'review';
      INSERT INTO autoflowGMPReportEsign SET
        autoflowID          = l_run_id,
        autoflowName        = JSON_VALUE( l_review, '$.name' ),
        operatorListJson    = JSON_VALUE( l_review, '$.operators' ),
        reviewersListJson   = JSON_VALUE( l_review, '$.reviewers' ),
        approversListJson   = JSON_VALUE( l_review, '$.approvers' ),
        smeListJson         = JSON_VALUE( l_review, '$.smes' ),
        createUpdateLogJson = JSON_VALUE( l_review, '$.log' );
      SET l_review_id = LAST_INSERT_ID();

      SET @gr_stage = 'review_link';
      UPDATE autoflow SET gmpReviewID = l_review_id WHERE ID = l_run_id;

      SET @gr_stage = 'status';
      INSERT INTO autoflowStatus SET
        autoflowID      = l_run_id,
        createdGMPrun   = l_status_json,
        createdGMPrunts = NOW();
      SET l_status_id = LAST_INSERT_ID();

      SET @gr_stage = 'status_link';
      UPDATE autoflow SET statusID = l_status_id WHERE ID = l_run_id;

      IF ( f_exptype = 'ABDE' ) THEN
        SET @gr_stage = 'abde';
        INSERT INTO autoflowAnalysisABDE SET autoflowID = l_run_id, etype = l_etype;
        INSERT INTO autoflowAnalysisABDEStages SET autoflowID = l_run_id;
      ELSEIF ( f_exptype = 'VELOCITY-MWL' ) THEN
        SET @gr_stage = 'velmwl';
        INSERT INTO autoflowAnalysisVelMwl SET
          autoflowID = l_run_id, channelDecisions = JSON_OBJECT(), channelDecisionsTs = NOW();
        INSERT INTO autoflowAnalysisVelMwlStages SET autoflowID = l_run_id;
      END IF;
    END IF;

    SET @gr_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'gmpRun', 'id', CAST( l_run_id AS SIGNED ) ) ),
      receipt = JSON_OBJECT( 'autoflow_id', CAST( l_run_id AS SIGNED ), 'gmp_review_id', CAST( l_review_id AS SIGNED ), 'status_id', CAST( l_status_id AS SIGNED ) )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  SET @gr_stage = 'finish';
  SET @US3_ACTING_ID = l_prev_act;
  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  SET @gr_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_run_id    = NULL;
    SET l_review_id = NULL;
    SET l_status_id = NULL;
  END IF;
  SET p_outcome = l_outcome, p_run_id = l_run_id, p_review_id = l_review_id, p_status_id = l_status_id;
END$$

-- Resets a failed run to LIVE_UPDATE in one transaction; returns outcome, autoflow_id, current_status. STATUS_CHANGED: not at expected_status.
-- p_payload members, all required: autoflow_id, intensity_id, status_id, failed_id, analysis_ids, report_ids, expected_status.
DROP PROCEDURE IF EXISTS reset_gmp_run$$
CREATE PROCEDURE reset_gmp_run( p_person_guid      CHAR(36),
                                p_credential       VARCHAR(80),
                                p_contract_version INT UNSIGNED,
                                p_request_key      CHAR(36),
                                p_payload          LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own         TINYINT DEFAULT 0;
  DECLARE l_status      INT;
  DECLARE l_actor       INT;
  DECLARE l_why         VARCHAR(200) DEFAULT '';
  DECLARE l_in_txn      INT;
  DECLARE l_key         CHAR(36);
  DECLARE l_sha         CHAR(64);
  DECLARE l_canon       LONGTEXT;
  DECLARE l_run_id      INT DEFAULT NULL;
  DECLARE l_current     VARCHAR(32) CHARACTER SET utf8mb4 DEFAULT NULL;
  DECLARE l_expected    VARCHAR(32) CHARACTER SET utf8mb4 DEFAULT NULL;
  DECLARE l_intensity   INT DEFAULT NULL;
  DECLARE l_statusrec   INT DEFAULT NULL;
  DECLARE l_failed      INT DEFAULT NULL;
  DECLARE l_analyses    LONGTEXT;
  DECLARE l_reports     LONGTEXT;
  DECLARE l_i           INT;
  DECLARE l_n           INT;
  DECLARE l_id          INT;
  DECLARE l_count       INT;
  DECLARE l_name        VARCHAR(16) CHARACTER SET utf8mb4;
  DECLARE l_dup         TINYINT DEFAULT 0;
  DECLARE l_rec_kind    VARCHAR(64);
  DECLARE l_rec_actor   INT;
  DECLARE l_rec_sha     CHAR(64);
  DECLARE l_rec_receipt TEXT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @gr_stage = NULL;
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT 'WRITE_FAILED' AS outcome, NULL AS autoflow_id, NULL AS current_status;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @gr_stage = 'entry';

  SELECT @@in_transaction INTO l_in_txn;
  IF ( l_in_txn = 1 ) THEN
    SET @US3_LAST_ERROR = 'reset_gmp_run cannot run inside a transaction';
    SET @gr_stage = NULL;
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS autoflow_id, NULL AS current_status;
    LEAVE main;
  END IF;

  body: BEGIN
    SET @gr_stage = 'auth';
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

    SET @gr_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';

    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );

    IF ( p_payload IS NULL OR JSON_VALID( p_payload ) = 0 OR JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( p_payload ) <> 7 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.autoflow_id', '$.intensity_id', '$.status_id', '$.failed_id',
                             '$.analysis_ids', '$.report_ids', '$.expected_status' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly autoflow_id, intensity_id, status_id, failed_id, analysis_ids, report_ids and expected_status';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.autoflow_id' ) ) <> 'INTEGER' ) THEN
      SET @US3_LAST_ERROR = 'autoflow_id must be an integer';
      LEAVE body;
    END IF;
    SET l_run_id = JSON_VALUE( p_payload, '$.autoflow_id' );
    IF ( l_run_id < 1 ) THEN
      SET @US3_LAST_ERROR = 'autoflow_id must be a run ID';
      LEAVE body;
    END IF;

    SET l_i = 0;
    WHILE l_i < 3 DO
      SET l_name = ELT( l_i + 1, 'intensity_id', 'status_id', 'failed_id' );
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, CONCAT( '$.', l_name ) ) ) NOT IN ( 'INTEGER', 'NULL' ) ) THEN
        SET @US3_LAST_ERROR = CONCAT( l_name, ' must be an integer or null' );
        LEAVE body;
      END IF;
      SET l_i = l_i + 1;
    END WHILE;
    SET l_intensity = JSON_VALUE( p_payload, '$.intensity_id' );
    SET l_statusrec = JSON_VALUE( p_payload, '$.status_id' );
    SET l_failed    = JSON_VALUE( p_payload, '$.failed_id' );

    SET l_analyses = JSON_EXTRACT( p_payload, '$.analysis_ids' );
    SET l_reports  = JSON_EXTRACT( p_payload, '$.report_ids' );
    IF ( JSON_TYPE( l_analyses ) <> 'ARRAY' OR JSON_TYPE( l_reports ) <> 'ARRAY' ) THEN
      SET @US3_LAST_ERROR = 'analysis_ids and report_ids must be arrays';
      LEAVE body;
    END IF;
    SET l_i = 0;
    WHILE l_i < JSON_LENGTH( l_analyses ) DO
      IF ( JSON_TYPE( JSON_EXTRACT( l_analyses, CONCAT( '$[', l_i, ']' ) ) ) <> 'INTEGER' ) THEN
        SET @US3_LAST_ERROR = 'analysis_ids must hold integers';
        LEAVE body;
      END IF;
      SET l_i = l_i + 1;
    END WHILE;
    SET l_i = 0;
    WHILE l_i < JSON_LENGTH( l_reports ) DO
      IF ( JSON_TYPE( JSON_EXTRACT( l_reports, CONCAT( '$[', l_i, ']' ) ) ) <> 'INTEGER' ) THEN
        SET @US3_LAST_ERROR = 'report_ids must hold integers';
        LEAVE body;
      END IF;
      SET l_i = l_i + 1;
    END WHILE;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.expected_status' ) ) = 'STRING' ) THEN
      SET l_expected = LEFT( JSON_VALUE( p_payload, '$.expected_status' ), 32 );
    ELSEIF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.expected_status' ) ) <> 'NULL' ) THEN
      SET @US3_LAST_ERROR = 'expected_status must be text or null';
      LEAVE body;
    END IF;

    SET l_canon = CONCAT_WS( '|', 'gmprun.reset', p_contract_version, l_run_id, COALESCE( l_intensity, '~' ),
                             COALESCE( l_statusrec, '~' ), COALESCE( l_failed, '~' ), l_analyses, l_reports,
                             COALESCE( l_expected, '~' ) );
    SET l_sha = SHA2( l_canon, 256 );

    -- The unit of work
    SET @gr_stage = 'begin';
    START TRANSACTION;
    SET l_own = 1;

    SET @gr_stage = 'claim';
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'gmprun.reset', '[]', l_actor, l_actor,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      SET @gr_stage = 'replay';
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;

      IF ( l_rec_kind <> 'gmprun.reset' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;
      SET l_current = JSON_VALUE( l_rec_receipt, '$.current_status' );
      SET l_outcome = 'REPLAYED';
      LEAVE body;
    END IF;

    -- Lock the run, and compare its status when the caller named one
    SET @gr_stage = 'lock';
    SELECT COUNT(*) INTO l_count FROM autoflow WHERE ID = l_run_id;
    IF ( l_count = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the run does not exist';
      LEAVE body;
    END IF;
    IF ( l_expected IS NULL ) THEN
      SELECT status INTO l_current FROM autoflow WHERE ID = l_run_id FOR UPDATE;
    ELSE
      CALL autoflow_status_expect( l_run_id, l_expected, l_current );
      IF ( @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD ) THEN
        SET l_outcome = 'NOT_FOUND';
        LEAVE body;
      ELSEIF ( @US3_LAST_ERRNO = @STATUS_CHANGED ) THEN
        SET l_outcome = 'STATUS_CHANGED';
        LEAVE body;
      END IF;
    END IF;

    -- The authority of autoflow_stages_revert and of the deletes below, read again under the lock
    SET @gr_stage = 'authority';
    IF ( us3_stage_reset_guard( p_person_guid, p_credential, l_run_id ) <> @OK
         OR us3_delete_guard( p_person_guid, p_credential, l_run_id, 'other' ) <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    CALL us3_stage_recover_audit( l_run_id, 'liveUpdate,import,editing',
                                  ( SELECT CONCAT_WS( ',', liveUpdate, `import`, editing ) FROM autoflowStages WHERE autoflowID = l_run_id ), 1 );

    -- Writes, in the order of the separate procedures
    SET @gr_stage = 'stages';
    UPDATE autoflowStages SET liveUpdate = DEFAULT, import = DEFAULT, editing = DEFAULT
    WHERE  autoflowID = l_run_id;

    SET @gr_stage = 'intensity';
    IF ( l_intensity IS NOT NULL ) THEN
      DELETE FROM autoflowIntensity WHERE ID = l_intensity AND autoflowID = l_run_id;
    END IF;

    SET @gr_stage = 'status';
    IF ( l_statusrec IS NOT NULL ) THEN
      DELETE FROM autoflowStatus WHERE ID = l_statusrec AND autoflowID = l_run_id;
    END IF;

    SET @gr_stage = 'failed';
    IF ( l_failed IS NOT NULL ) THEN
      DELETE FROM autoflowFailed WHERE ID = l_failed AND autoflowID = l_run_id;
    END IF;

    SET @gr_stage = 'analysis';
    SET l_i = 0;
    SET l_n = JSON_LENGTH( l_analyses );
    WHILE l_i < l_n DO
      SET l_id = JSON_VALUE( l_analyses, CONCAT( '$[', l_i, ']' ) );
      UPDATE autoflowAnalysis
      SET    status = 'CANCELED', statusMsg = 'Canceled for Failed run, top-level'
      WHERE  requestID = l_id AND autoflowID = l_run_id;
      SET l_i = l_i + 1;
    END WHILE;

    SET @gr_stage = 'analysis_history';
    DELETE FROM autoflowAnalysisHistory WHERE autoflowID = l_run_id;

    SET @gr_stage = 'model_links';
    DELETE FROM autoflowModelsLink WHERE autoflowID = l_run_id;

    SET @gr_stage = 'history';
    DELETE FROM autoflowHistory WHERE ID = l_run_id;

    SET @gr_stage = 'run';
    UPDATE autoflow
    SET    dataPath = DEFAULT, filename = DEFAULT, analysisIDs = DEFAULT, intensityID = DEFAULT,
           statusID = DEFAULT, failedID = DEFAULT, status = 'LIVE_UPDATE'
    WHERE  ID = l_run_id;
    SET l_current = 'LIVE_UPDATE';

    SET @gr_stage = 'reports';
    SET l_i = 0;
    SET l_n = JSON_LENGTH( l_reports );
    WHILE l_i < l_n DO
      SET l_id = JSON_VALUE( l_reports, CONCAT( '$[', l_i, ']' ) );
      UPDATE autoflowReport SET tripleDropped = 'none' WHERE reportID = l_id;
      SET l_i = l_i + 1;
    END WHILE;
    DELETE FROM autoflowReportRunState WHERE autoflowID = l_run_id;

    SET @gr_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'gmpRun', 'id', CAST( l_run_id AS SIGNED ) ) ),
      receipt = JSON_OBJECT( 'autoflow_id', CAST( l_run_id AS SIGNED ), 'current_status', l_current )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  SET @gr_stage = 'finish';
  IF ( l_outcome = 'SAVED' ) THEN
    COMMIT;
  ELSEIF ( l_own = 1 ) THEN
    ROLLBACK;
  END IF;
  SET @gr_stage = NULL;

  IF ( l_outcome IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SELECT l_outcome AS outcome, l_run_id AS autoflow_id, l_current AS current_status;
  ELSEIF ( l_outcome = 'STATUS_CHANGED' ) THEN
    SELECT l_outcome AS outcome, l_run_id AS autoflow_id, l_current AS current_status;
  ELSE
    SELECT l_outcome AS outcome, NULL AS autoflow_id, NULL AS current_status;
  END IF;
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS gmp_run_capabilities$$
CREATE PROCEDURE gmp_run_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'save_gmp_run' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'reset_gmp_run', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

DELIMITER ;
