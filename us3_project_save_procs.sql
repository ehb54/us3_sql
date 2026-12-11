--
-- us3_project_save_procs.sql
--
-- Atomic project save, contract version 1.
--   save_project              standalone entry: owns the transaction
--   save_project_in_import    entry for a caller that already holds a transaction
--   project_save_capabilities supported operation and version pairs
--   project_save_core         shared body; not for application grants
-- The aggregate is the project row and its owner link. Experiments reference a project from
-- their own side and are never read or changed here; imageProject has no writer and is not touched.
-- Run as us3admin, after us3_proj_procs.sql
--

DELIMITER $$

-- Shared body of both save entries. p_mode is 'standalone' or 'import'.
-- It verifies the caller itself, so a grant on it would still not skip authentication.
--
-- Returns one row: outcome, project_id, project_guid, revision. The ID, GUID and revision are
-- NULL unless the outcome is SAVED or REPLAYED. The detail of a refusal is left in @US3_LAST_ERROR.
--   SAVED                  the aggregate was written (in import mode, until the caller commits)
--   REPLAYED               the same request was saved before; the original result is returned
--   TRANSACTION_ACTIVE     standalone entry called inside a transaction; nothing was done
--   TRANSACTION_REQUIRED   import entry called outside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or no authority over the target
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   INVALID_PAYLOAD        malformed request, bad values
--   NOT_FOUND              edit target does not exist
--   DUPLICATE_GUID         create with the GUID of an existing project
--   STALE_REVISION         the project changed since expected_revision
--   KEY_CONFLICT           request key reused with other contents or by another person
--   WRITE_FAILED           a database error; the changes of this save were rolled back
--   TRANSACTION_LOST       import mode only: the database ended the caller's whole transaction
--                          (a deadlock), so the importer must restart the entire import
DROP PROCEDURE IF EXISTS project_save_core$$
CREATE PROCEDURE project_save_core( p_mode              VARCHAR(10),
                                    p_personGUID        CHAR(36),
                                    p_credential        VARCHAR(80),
                                    p_contract_version  INT UNSIGNED,
                                    p_request_key       CHAR(36),
                                    p_expected_revision BIGINT UNSIGNED,
                                    p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome      VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own          TINYINT DEFAULT 0;      -- this call began the transaction
  DECLARE l_sp           TINYINT DEFAULT 0;      -- this call set its savepoint
  DECLARE l_prev_coord   INT;
  DECLARE l_prev_acting  INT;
  DECLARE l_actor        INT;
  DECLARE l_status       INT;
  DECLARE l_in_txn       INT;
  DECLARE l_create       TINYINT;
  DECLARE l_key          CHAR(36);
  DECLARE l_sha          CHAR(64);
  DECLARE l_canon        LONGTEXT;
  DECLARE l_project_id   INT DEFAULT NULL;
  DECLARE l_project_guid CHAR(36) DEFAULT NULL;
  DECLARE l_revision     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_owner        INT;
  DECLARE l_fields       LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_text         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_type         VARCHAR(16);
  DECLARE l_i            INT;
  DECLARE l_count        INT;
  DECLARE l_id           INT;
  DECLARE l_cur_rev      BIGINT UNSIGNED;
  DECLARE l_name         VARCHAR(20);
  DECLARE l_rec_kind     VARCHAR(64);
  DECLARE l_rec_actor    INT;
  DECLARE l_rec_sha      CHAR(64);
  DECLARE l_rec_receipt  TEXT;
  DECLARE l_intent       VARCHAR(8);
  DECLARE l_pending      VARCHAR(32) DEFAULT NULL;
  DECLARE l_pending_msg  VARCHAR(100) DEFAULT NULL;
  DECLARE l_dup          TINYINT DEFAULT 0;

  -- Field edits: f_*_set says whether the payload carries the field; t_* is its digest token
  DECLARE f_goals_set TINYINT DEFAULT 0;
  DECLARE f_goals TEXT;
  DECLARE t_goals LONGTEXT DEFAULT '~';
  DECLARE f_mol_set TINYINT DEFAULT 0;
  DECLARE f_mol TEXT;
  DECLARE t_mol LONGTEXT DEFAULT '~';
  DECLARE f_pur_set TINYINT DEFAULT 0;
  DECLARE f_pur TEXT;
  DECLARE t_pur LONGTEXT DEFAULT '~';
  DECLARE f_exp_set TINYINT DEFAULT 0;
  DECLARE f_exp TEXT;
  DECLARE t_exp LONGTEXT DEFAULT '~';
  DECLARE f_bufc_set TINYINT DEFAULT 0;
  DECLARE f_bufc TEXT;
  DECLARE t_bufc LONGTEXT DEFAULT '~';
  DECLARE f_salt_set TINYINT DEFAULT 0;
  DECLARE f_salt TEXT;
  DECLARE t_salt LONGTEXT DEFAULT '~';
  DECLARE f_auc_set TINYINT DEFAULT 0;
  DECLARE f_auc TEXT;
  DECLARE t_auc LONGTEXT DEFAULT '~';
  DECLARE f_design_set TINYINT DEFAULT 0;
  DECLARE f_design TEXT;
  DECLARE t_design LONGTEXT DEFAULT '~';
  DECLARE f_notes_set TINYINT DEFAULT 0;
  DECLARE f_notes TEXT;
  DECLARE t_notes LONGTEXT DEFAULT '~';
  DECLARE f_desc_set TINYINT DEFAULT 0;
  DECLARE f_desc TEXT;
  DECLARE t_desc LONGTEXT DEFAULT '~';
  DECLARE f_status_set TINYINT DEFAULT 0;
  DECLARE f_status TEXT;
  DECLARE t_status LONGTEXT DEFAULT '~';

  -- Any database error: restore the session, then undo this call's writes and report it.
  -- A caller's own transaction is rolled back only as far as this call's savepoint. If InnoDB
  -- already ended the whole transaction (a deadlock), the savepoint is gone: the outcome is
  -- TRANSACTION_LOST and the importer must restart the entire import.
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_lost  TINYINT DEFAULT 0;
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_COORDINATED = l_prev_coord;
    SET @US3_ACTING_ID = l_prev_acting;
    SET @s1_verified_actor = NULL;
    SET @s1_stage = NULL;
    IF l_sp = 1 THEN
      IF l_errno = 1213 THEN
        SET l_lost = 1;
      ELSE
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
          ROLLBACK TO SAVEPOINT s1_project_save;
        END;
      END IF;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS project_id,
           NULL AS project_guid, NULL AS revision;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  -- Observation-only mirrors for tests; they carry no authority
  SET @s1_verified_actor = NULL;
  SET @s1_stage = 'entry';

  -- Transaction mode comes first, before any statement that could write or commit
  SELECT @@in_transaction INTO l_in_txn;
  IF ( p_mode = 'standalone' AND l_in_txn = 1 ) THEN
    SET @US3_LAST_ERROR = 'save_project cannot run inside a transaction; use save_project_in_import';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS project_id, NULL AS project_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode = 'import' AND l_in_txn = 0 ) THEN
    SET @US3_LAST_ERROR = 'save_project_in_import needs the caller''s open transaction';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_REQUIRED' AS outcome, NULL AS project_id, NULL AS project_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode NOT IN ( 'standalone', 'import' ) ) THEN
    SET @s1_stage = NULL;
    SELECT 'INVALID_PAYLOAD' AS outcome, NULL AS project_id, NULL AS project_guid, NULL AS revision;
    LEAVE main;
  END IF;

  -- From here on, lastLogin is not written (it would lock the person row inside the unit
  -- of work), and the session cannot supply the attributed person
  SET l_prev_coord  = @US3_COORDINATED;
  SET l_prev_acting = @US3_ACTING_ID;
  SET @US3_COORDINATED = 1;
  SET @US3_ACTING_ID = NULL;
  SET @US3_ID = NULL;

  body: BEGIN
    SET @s1_stage = 'auth';
    SET l_status = verify_user( p_personGUID, p_credential );
    SET l_actor  = @US3_ID;
    IF ( l_status <> @OK OR l_actor IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET @s1_verified_actor = l_actor;

    IF ( p_contract_version IS NULL OR p_contract_version <> 1 ) THEN
      SET l_outcome = 'INCOMPATIBLE_CONTRACT';
      SET @US3_LAST_ERROR = 'unsupported contract version';
      LEAVE body;
    END IF;

    -- ---- Validate the request, without reading any state ----
    SET @s1_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';

    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );

    IF ( p_payload IS NULL ) THEN
      SET @US3_LAST_ERROR = 'payload is missing';
      LEAVE body;
    END IF;
    IF ( JSON_VALID( p_payload ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload is not valid JSON';
      LEAVE body;
    END IF;
    IF ( JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;

    -- Exactly the four known members: any other member, or a repeated one, changes the count
    IF ( JSON_LENGTH( p_payload ) <> 4 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.intent', '$.project_guid', '$.owner_id', '$.fields' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly intent, project_guid, owner_id and fields';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.intent' ) ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'intent must be create or edit';
      LEAVE body;
    END IF;
    SET l_intent = LEFT( JSON_VALUE( p_payload, '$.intent' ), 8 );
    IF ( l_intent NOT IN ( 'create', 'edit' ) OR JSON_VALUE( p_payload, '$.intent' ) <> l_intent ) THEN
      SET @US3_LAST_ERROR = 'intent must be create or edit';
      LEAVE body;
    END IF;
    SET l_create = ( l_intent = 'create' );

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.project_guid' ) ) <> 'STRING' OR
         JSON_VALUE( p_payload, '$.project_guid' ) NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'project_guid must be a GUID';
      LEAVE body;
    END IF;
    SET l_project_guid = LOWER( JSON_VALUE( p_payload, '$.project_guid' ) );

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.owner_id' ) ) <> 'INTEGER' ) THEN
      SET @US3_LAST_ERROR = 'owner_id must be an integer';
      LEAVE body;
    END IF;
    SET l_owner = JSON_VALUE( p_payload, '$.owner_id' );
    IF ( l_owner IS NULL OR l_owner < 1 ) THEN
      SET @US3_LAST_ERROR = 'owner_id must be a person ID';
      LEAVE body;
    END IF;

    IF ( l_create = 1 AND p_expected_revision IS NOT NULL ) THEN
      SET @US3_LAST_ERROR = 'a create carries no expected_revision';
      LEAVE body;
    ELSEIF ( l_create = 0 AND p_expected_revision IS NULL ) THEN
      SET @US3_LAST_ERROR = 'an edit needs expected_revision';
      LEAVE body;
    END IF;

    -- fields: text as given, no trimming; the columns allow empty text
    SET l_fields = JSON_EXTRACT( p_payload, '$.fields' );
    IF ( JSON_TYPE( l_fields ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'fields must be an object';
      LEAVE body;
    END IF;

    SET l_i = 0;
    props: WHILE l_i < 11 DO
      SET l_name = ELT( l_i + 1, 'goals', 'molecules', 'purity', 'expense', 'buffer_components', 'salt_information', 'auc_questions', 'exp_design', 'notes', 'description', 'status' );
      IF ( JSON_CONTAINS_PATH( l_fields, 'one', CONCAT( '$.', l_name ) ) = 1 ) THEN
        IF ( JSON_TYPE( JSON_EXTRACT( l_fields, CONCAT( '$.', l_name ) ) ) <> 'STRING' ) THEN
          SET @US3_LAST_ERROR = CONCAT( l_name, ' must be text' );
          LEAVE body;
        END IF;
        SET l_text = JSON_VALUE( l_fields, CONCAT( '$.', l_name ) );
        IF ( l_name = 'purity' AND CHAR_LENGTH( l_text ) > 10 ) THEN
          SET @US3_LAST_ERROR = 'purity holds at most 10 characters';
          LEAVE body;
        ELSEIF ( l_name = 'status' AND l_text COLLATE utf8mb4_bin NOT IN ( 'submitted', 'designed', 'scheduled', 'uploaded',
                                                              'anlyzed', 'invoiced', 'paid', 'other' ) ) THEN
          SET @US3_LAST_ERROR = 'status is not one the project table holds';
          LEAVE body;
        ELSEIF ( CHAR_LENGTH( l_text ) > 65535 ) THEN
          SET @US3_LAST_ERROR = CONCAT( l_name, ' is longer than the column' );
          LEAVE body;
        END IF;
        CASE l_i
          WHEN 0 THEN SET f_goals = l_text, f_goals_set = 1, t_goals = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 1 THEN SET f_mol = l_text, f_mol_set = 1, t_mol = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 2 THEN SET f_pur = l_text, f_pur_set = 1, t_pur = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 3 THEN SET f_exp = l_text, f_exp_set = 1, t_exp = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 4 THEN SET f_bufc = l_text, f_bufc_set = 1, t_bufc = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 5 THEN SET f_salt = l_text, f_salt_set = 1, t_salt = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 6 THEN SET f_auc = l_text, f_auc_set = 1, t_auc = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 7 THEN SET f_design = l_text, f_design_set = 1, t_design = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 8 THEN SET f_notes = l_text, f_notes_set = 1, t_notes = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 9 THEN SET f_desc = l_text, f_desc_set = 1, t_desc = CONCAT( 'S', JSON_QUOTE( l_text ) );
          ELSE        SET f_status = l_text, f_status_set = 1, t_status = CONCAT( 'S', JSON_QUOTE( l_text ) );
        END CASE;
      END IF;
      SET l_i = l_i + 1;
    END WHILE props;

    IF ( JSON_LENGTH( l_fields ) <> ( f_goals_set + f_mol_set + f_pur_set + f_exp_set + f_bufc_set + f_salt_set + f_auc_set + f_design_set + f_notes_set + f_desc_set + f_status_set ) ) THEN
      SET @US3_LAST_ERROR = 'fields holds an unknown or repeated member';
      LEAVE body;
    END IF;
    IF ( l_create = 1 AND ( f_goals_set + f_mol_set + f_pur_set + f_exp_set + f_bufc_set + f_salt_set + f_auc_set + f_design_set + f_notes_set + f_desc_set + f_status_set ) <> 11 ) THEN
      SET @US3_LAST_ERROR = 'a create supplies every field';
      LEAVE body;
    END IF;
    IF ( l_create = 0 AND ( f_goals_set + f_mol_set + f_pur_set + f_exp_set + f_bufc_set + f_salt_set + f_auc_set + f_design_set + f_notes_set + f_desc_set + f_status_set ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'the edit changes nothing';
      LEAVE body;
    END IF;

    -- Canonical form of the intent, including the target and the expected revision
    SET l_canon = CONCAT_WS( '|', 'project.save', p_contract_version, l_intent, l_project_guid,
                             COALESCE( p_expected_revision, '-' ), l_owner, t_goals, t_mol, t_pur, t_exp, t_bufc, t_salt, t_auc, t_design, t_notes, t_desc, t_status );
    SET l_sha = SHA2( l_canon, 256 );

    -- ---- Resolve references (re-checked under lock below) ----
    -- A refusal here is held back until the request key is claimed: a retry of a request that
    -- already committed must return its original result even if the state has moved on since.
    SET @s1_stage = 'resolve';
    resolve: BEGIN
      SELECT COUNT(*) INTO l_count FROM project WHERE projectGUID = l_project_guid;
      IF ( l_create = 1 ) THEN
        IF ( l_count > 0 ) THEN
          SET l_pending = 'DUPLICATE_GUID';
          SET l_pending_msg = 'a project with this GUID exists';
          LEAVE resolve;
        END IF;
      ELSE
        IF ( l_count = 0 ) THEN
          SET l_pending = 'NOT_FOUND';
          SET l_pending_msg = 'the project does not exist';
          LEAVE resolve;
        END IF;
        SELECT projectID INTO l_project_id FROM project WHERE projectGUID = l_project_guid;
      END IF;
    END resolve;

    -- ---- The unit of work ----
    SET @s1_stage = 'begin';
    IF ( p_mode = 'standalone' ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT s1_project_save;
      SET l_sp = 1;
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @s1_stage = 'claim';
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'project.save', '[]', l_actor, l_actor,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      -- A committed earlier request. Read it fresh, whatever this transaction's snapshot.
      SET @s1_stage = 'replay';
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;

      IF ( l_rec_kind <> 'project.save' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;

      SET l_id = JSON_VALUE( l_rec_receipt, '$.project_id' );
      SELECT COUNT(*) INTO l_count FROM project WHERE projectID = l_id;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the saved project no longer exists';
        LEAVE body;
      END IF;
      -- Present authority is checked before the earlier result is disclosed
      IF ( verify_project_permission( p_personGUID, p_credential, l_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SET l_project_id   = l_id;
      SET l_project_guid = JSON_VALUE( l_rec_receipt, '$.project_guid' );
      SET l_revision     = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome      = 'REPLAYED';
      LEAVE body;
    END IF;

    IF ( l_pending IS NOT NULL ) THEN
      SET l_outcome = l_pending;
      SET @US3_LAST_ERROR = l_pending_msg;
      LEAVE body;
    END IF;

    -- Lock the project first, as the delete does
    SET @s1_stage = 'lock';
    IF ( l_create = 0 ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   project WHERE projectID = l_project_id AND projectGUID = l_project_guid FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the project no longer exists';
        LEAVE body;
      END IF;
    ELSE
      SELECT COUNT(*) INTO l_count FROM project WHERE projectGUID = l_project_guid FOR UPDATE;
      IF ( l_count > 0 ) THEN
        SET l_outcome = 'DUPLICATE_GUID';
        SET @US3_LAST_ERROR = 'a project with this GUID exists';
        LEAVE body;
      END IF;
    END IF;

    -- ---- Authority, after the locks ----
    SET @s1_stage = 'authority';
    IF ( l_create = 1 ) THEN
      SELECT COUNT(*) INTO l_count FROM people WHERE personID = l_owner;
      IF ( l_count = 0 OR verify_owner_permission( p_personGUID, p_credential, l_owner, NULL ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'you may not create a project for this owner';
        LEAVE body;
      END IF;
    ELSE
      IF ( verify_project_permission( p_personGUID, p_credential, l_project_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SELECT COUNT(*) INTO l_count FROM projectPerson
      WHERE  projectID = l_project_id AND personID = l_owner FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET @US3_LAST_ERROR = 'owner_id is not linked to the project';
        LEAVE body;
      END IF;
      IF ( l_cur_rev <> p_expected_revision ) THEN
        SET l_outcome = 'STALE_REVISION';
        SET @US3_LAST_ERROR = 'the project changed since expected_revision';
        LEAVE body;
      END IF;
    END IF;

    -- ---- Writes ----
    IF ( l_create = 1 ) THEN
      SET @s1_stage = 'create_root';
      INSERT INTO project SET
        projectGUID = l_project_guid,
        goals = f_goals,
        molecules = f_mol,
        purity = f_pur,
        expense = f_exp,
        bufferComponents = f_bufc,
        saltInformation = f_salt,
        AUC_questions = f_auc,
        expDesign = f_design,
        notes = f_notes,
        description = f_desc,
        status = f_status;
      SET l_project_id = LAST_INSERT_ID();

      SET @s1_stage = 'link_owner';
      INSERT INTO projectPerson SET projectID = l_project_id, personID = l_owner;
    END IF;

    -- One write to the root last: its revision then follows every change
    SET @s1_stage = 'touch_root';
    UPDATE project SET
      goals = IF( f_goals_set = 1, f_goals, goals ),
      molecules = IF( f_mol_set = 1, f_mol, molecules ),
      purity = IF( f_pur_set = 1, f_pur, purity ),
      expense = IF( f_exp_set = 1, f_exp, expense ),
      bufferComponents = IF( f_bufc_set = 1, f_bufc, bufferComponents ),
      saltInformation = IF( f_salt_set = 1, f_salt, saltInformation ),
      AUC_questions = IF( f_auc_set = 1, f_auc, AUC_questions ),
      expDesign = IF( f_design_set = 1, f_design, expDesign ),
      notes = IF( f_notes_set = 1, f_notes, notes ),
      description = IF( f_desc_set = 1, f_desc, description ),
      status = IF( f_status_set = 1, f_status, status )
    WHERE projectID = l_project_id;

    SELECT rowVersion INTO l_revision FROM project WHERE projectID = l_project_id FOR UPDATE;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'project', 'id', l_project_id ) ),
      receipt = JSON_OBJECT( 'project_id', l_project_id, 'project_guid', l_project_guid,
                             'revision', l_revision )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  -- ---- Finish: commit what this call owns, or undo it ----
  SET @s1_stage = 'finish';
  IF ( l_outcome = 'SAVED' ) THEN
    IF ( l_own = 1 ) THEN
      COMMIT;
    ELSEIF ( l_sp = 1 ) THEN
      RELEASE SAVEPOINT s1_project_save;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT s1_project_save;
      RELEASE SAVEPOINT s1_project_save;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_project_id   = NULL;
    SET l_project_guid = NULL;
    SET l_revision     = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_project_id AS project_id, l_project_guid AS project_guid,
         l_revision AS revision;

END$$

-- Saves one project and its owner association in one transaction.
-- Refused inside an open transaction; use save_project_in_import there.
DROP PROCEDURE IF EXISTS save_project$$
CREATE PROCEDURE save_project( p_person_guid       CHAR(36),
                               p_credential        VARCHAR(80),
                               p_contract_version  INT UNSIGNED,
                               p_request_key       CHAR(36),
                               p_expected_revision BIGINT UNSIGNED,
                               p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL project_save_core( 'standalone', p_person_guid, p_credential, p_contract_version,
                          p_request_key, p_expected_revision, p_payload );
END$$

-- The same save inside the caller's open transaction. It never commits; a SAVED result
-- stands only if the caller commits, and any other outcome means the caller should roll back.
DROP PROCEDURE IF EXISTS save_project_in_import$$
CREATE PROCEDURE save_project_in_import( p_person_guid       CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_expected_revision BIGINT UNSIGNED,
                                         p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL project_save_core( 'import', p_person_guid, p_credential, p_contract_version,
                          p_request_key, p_expected_revision, p_payload );
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS project_save_capabilities$$
CREATE PROCEDURE project_save_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'save_project' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'save_project_in_import', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision of one project, for the caller to pass as expected_revision. Same access as get_project_info.
DROP PROCEDURE IF EXISTS get_project_revision$$
CREATE PROCEDURE get_project_revision( p_person_guid CHAR(36),
                                     p_credential  VARCHAR(80),
                                     p_project_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_allowed    INT DEFAULT 0;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_user( p_person_guid, p_credential );
  IF ( l_status = @OK AND ( SELECT COUNT(*) FROM project WHERE projectID = p_project_id ) > 0 ) THEN
    IF ( verify_project_permission( p_person_guid, p_credential, p_project_id ) = @OK ) THEN
      SET l_allowed = 1;
    END IF;
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSEIF ( ( SELECT COUNT(*) FROM project WHERE projectID = p_project_id ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSEIF ( l_allowed = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSE
    SELECT 'OK' AS outcome, rowVersion AS revision FROM project WHERE projectID = p_project_id;
  END IF;
END$$

DELIMITER ;
