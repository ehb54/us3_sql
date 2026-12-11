--
-- us3_solution_save_procs.sql
--
-- Atomic solution save, contract version 1.
--   save_solution              standalone entry: owns the transaction
--   save_solution_in_import    entry for a caller that already holds a transaction
--   solution_save_capabilities supported operation and version pairs
--   solution_save_core         shared body; not for application grants
-- Run as us3admin, after us3_solution_procs.sql
--

DELIMITER $$

-- Shared body of both save entries. p_mode is 'standalone' or 'import'.
-- It verifies the caller itself, so a grant on it would still not skip authentication.
--
-- Returns one row: outcome, solution_id, solution_guid, revision. The ID, GUID and
-- revision are NULL unless the outcome is SAVED or REPLAYED. The detail of a refusal
-- is left in @US3_LAST_ERROR.
--   SAVED                  the aggregate was written (in import mode, until the caller commits)
--   REPLAYED               the same request was saved before; the original result is returned
--   TRANSACTION_ACTIVE     standalone entry called inside a transaction; nothing was done
--   TRANSACTION_REQUIRED   import entry called outside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or no authority over the target
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   INVALID_PAYLOAD        malformed request, duplicate or overlapping references, bad values
--   NOT_FOUND              edit target does not exist
--   DUPLICATE_GUID         create with the GUID of an existing solution
--   STALE_REVISION         the solution changed since expected_revision
--   KEY_CONFLICT           request key reused with other contents or by another person
--   CONSTITUENT_NOT_FOUND  buffer or analyte does not exist (or is ambiguous)
--   CONSTITUENT_NOT_PERMITTED  the caller may not use the buffer or analyte
--   WRITE_FAILED           a database error; the changes of this save were rolled back
--   TRANSACTION_LOST       import mode only: the database ended the caller's whole transaction
--                          (a deadlock), so the importer must restart the entire import
DROP PROCEDURE IF EXISTS solution_save_core$$
CREATE PROCEDURE solution_save_core( p_mode             VARCHAR(10),
                                     p_personGUID       CHAR(36),
                                     p_credential       VARCHAR(80),
                                     p_contract_version INT UNSIGNED,
                                     p_request_key      CHAR(36),
                                     p_expected_revision BIGINT UNSIGNED,
                                     p_payload          LONGTEXT CHARACTER SET utf8mb4 )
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
  DECLARE l_solution_id  INT DEFAULT NULL;
  DECLARE l_solution_guid CHAR(36) DEFAULT NULL;
  DECLARE l_revision     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_owner        INT;
  DECLARE l_fields       LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_cons         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_arr          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_item         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_text         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_type         VARCHAR(16);
  DECLARE l_n            INT;
  DECLARE l_i            INT;
  DECLARE l_count        INT;
  DECLARE l_dup          TINYINT DEFAULT 0;
  DECLARE l_last         INT;
  DECLARE l_id           INT;
  DECLARE l_guid         CHAR(36);
  DECLARE l_cur_buf      INT;
  DECLARE l_cur_rev      BIGINT UNSIGNED;
  DECLARE l_buffer_guid  CHAR(36) DEFAULT NULL;
  DECLARE l_buffer_id    INT DEFAULT NULL;
  DECLARE l_amount       FLOAT;
  DECLARE l_value        DOUBLE;
  DECLARE l_rec_kind     VARCHAR(64);
  DECLARE l_rec_actor    INT;
  DECLARE l_rec_sha      CHAR(64);
  DECLARE l_rec_receipt  TEXT;

  -- Field edits: *_set says whether the payload carries the field
  DECLARE f_desc_set     TINYINT DEFAULT 0;
  DECLARE f_desc         VARCHAR(80);
  DECLARE f_vbar_set     TINYINT DEFAULT 0;
  DECLARE f_vbar         DOUBLE;
  DECLARE f_temp_set     TINYINT DEFAULT 0;
  DECLARE f_temp         FLOAT;
  DECLARE f_notes_set    TINYINT DEFAULT 0;
  DECLARE f_notes        LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_intent       VARCHAR(8);
  DECLARE l_last_g       CHAR(36);
  DECLARE l_g            CHAR(36);
  DECLARE l_t            VARCHAR(40);
  DECLARE l_pending      VARCHAR(32) DEFAULT NULL;
  DECLARE l_pending_msg  VARCHAR(100) DEFAULT NULL;
  DECLARE l_up_count     INT DEFAULT 0;
  DECLARE l_rm_count     INT DEFAULT 0;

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
    DROP TEMPORARY TABLE IF EXISTS s1_up;
    DROP TEMPORARY TABLE IF EXISTS s1_rm;
    IF l_sp = 1 THEN
      IF l_errno = 1213 THEN
        SET l_lost = 1;
      ELSE
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
          ROLLBACK TO SAVEPOINT s1_solution_save;
        END;
      END IF;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS solution_id,
           NULL AS solution_guid, NULL AS revision;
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
    SET @US3_LAST_ERROR = 'save_solution cannot run inside a transaction; use save_solution_in_import';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS solution_id, NULL AS solution_guid,
           NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode = 'import' AND l_in_txn = 0 ) THEN
    SET @US3_LAST_ERROR = 'save_solution_in_import needs the caller''s open transaction';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_REQUIRED' AS outcome, NULL AS solution_id, NULL AS solution_guid,
           NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode NOT IN ( 'standalone', 'import' ) ) THEN
    SET @s1_stage = NULL;
    SELECT 'INVALID_PAYLOAD' AS outcome, NULL AS solution_id, NULL AS solution_guid,
           NULL AS revision;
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

    -- Exactly the five known members: any other member, or a repeated one, changes the count
    IF ( JSON_LENGTH( p_payload ) <> 5 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.intent', '$.solution_guid', '$.owner_id',
                             '$.fields', '$.constituents' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly intent, solution_guid, owner_id, fields and constituents';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.intent' ) ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'intent must be create or edit';
      LEAVE body;
    END IF;
    SET l_intent = LEFT( JSON_VALUE( p_payload, '$.intent' ), 8 );
    IF ( l_intent NOT IN ( 'create', 'edit' ) OR JSON_VALUE( p_payload, '$.intent' ) COLLATE utf8mb4_bin <> l_intent ) THEN
      SET @US3_LAST_ERROR = 'intent must be create or edit';
      LEAVE body;
    END IF;
    SET l_create = ( l_intent = 'create' );

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.solution_guid' ) ) <> 'STRING' OR
         JSON_VALUE( p_payload, '$.solution_guid' ) NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'solution_guid must be a GUID';
      LEAVE body;
    END IF;
    SET l_solution_guid = LOWER( JSON_VALUE( p_payload, '$.solution_guid' ) );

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

    -- fields
    SET l_fields = JSON_EXTRACT( p_payload, '$.fields' );
    IF ( JSON_TYPE( l_fields ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'fields must be an object';
      LEAVE body;
    END IF;
    SET f_desc_set  = JSON_CONTAINS_PATH( l_fields, 'one', '$.description' );
    SET f_vbar_set  = JSON_CONTAINS_PATH( l_fields, 'one', '$.common_vbar20' );
    SET f_temp_set  = JSON_CONTAINS_PATH( l_fields, 'one', '$.storage_temp' );
    SET f_notes_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.notes' );
    IF ( JSON_LENGTH( l_fields ) <> f_desc_set + f_vbar_set + f_temp_set + f_notes_set ) THEN
      SET @US3_LAST_ERROR = 'fields holds an unknown or repeated member';
      LEAVE body;
    END IF;
    IF ( l_create = 1 AND f_desc_set + f_vbar_set + f_temp_set + f_notes_set <> 4 ) THEN
      SET @US3_LAST_ERROR = 'a create supplies description, common_vbar20, storage_temp and notes';
      LEAVE body;
    END IF;

    IF ( f_desc_set = 1 ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( l_fields, '$.description' ) ) <> 'STRING' ) THEN
        SET @US3_LAST_ERROR = 'description must be text';
        LEAVE body;
      END IF;
      SET l_text = JSON_VALUE( l_fields, '$.description' );
      IF ( CHAR_LENGTH( TRIM( l_text ) ) = 0 OR CHAR_LENGTH( l_text ) > 80 ) THEN
        SET @US3_LAST_ERROR = 'description must be 1 to 80 characters';
        LEAVE body;
      END IF;
      SET f_desc = l_text;
    END IF;

    IF ( f_vbar_set = 1 ) THEN
      SET l_type = JSON_TYPE( JSON_EXTRACT( l_fields, '$.common_vbar20' ) );
      IF ( l_type NOT IN ( 'INTEGER', 'DOUBLE' ) ) THEN
        SET @US3_LAST_ERROR = 'common_vbar20 must be a number';
        LEAVE body;
      END IF;
      SET f_vbar = JSON_VALUE( l_fields, '$.common_vbar20' ) + 0e0;
      IF ( f_vbar < 0 ) THEN
        SET @US3_LAST_ERROR = 'common_vbar20 must not be negative';
        LEAVE body;
      END IF;
    END IF;

    IF ( f_temp_set = 1 ) THEN
      SET l_type = JSON_TYPE( JSON_EXTRACT( l_fields, '$.storage_temp' ) );
      IF ( l_type = 'NULL' ) THEN
        SET f_temp = NULL;
      ELSEIF ( l_type IN ( 'INTEGER', 'DOUBLE' ) ) THEN
        SET l_value = JSON_VALUE( l_fields, '$.storage_temp' ) + 0e0;
        IF ( ABS( l_value ) > 3e38 ) THEN
          SET @US3_LAST_ERROR = 'storage_temp is out of range';
          LEAVE body;
        END IF;
        SET f_temp = l_value;
      ELSE
        SET @US3_LAST_ERROR = 'storage_temp must be a number or null';
        LEAVE body;
      END IF;
    END IF;

    IF ( f_notes_set = 1 ) THEN
      SET l_type = JSON_TYPE( JSON_EXTRACT( l_fields, '$.notes' ) );
      IF ( l_type = 'NULL' ) THEN
        SET f_notes = NULL;
      ELSEIF ( l_type = 'STRING' ) THEN
        SET f_notes = JSON_VALUE( l_fields, '$.notes' );
        IF ( LENGTH( f_notes ) > 60000 ) THEN
          SET @US3_LAST_ERROR = 'notes is too long';
          LEAVE body;
        END IF;
      ELSE
        SET @US3_LAST_ERROR = 'notes must be text or null';
        LEAVE body;
      END IF;
    END IF;

    -- constituents
    SET l_cons = JSON_EXTRACT( p_payload, '$.constituents' );
    IF ( JSON_TYPE( l_cons ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'constituents must be an object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( l_cons ) <>
         JSON_CONTAINS_PATH( l_cons, 'one', '$.buffer_guid' ) +
         JSON_CONTAINS_PATH( l_cons, 'one', '$.upsert' ) +
         JSON_CONTAINS_PATH( l_cons, 'one', '$.remove' ) ) THEN
      SET @US3_LAST_ERROR = 'constituents holds an unknown or repeated member';
      LEAVE body;
    END IF;

    IF ( JSON_CONTAINS_PATH( l_cons, 'one', '$.buffer_guid' ) = 1 ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( l_cons, '$.buffer_guid' ) ) <> 'STRING' OR
           JSON_VALUE( l_cons, '$.buffer_guid' ) NOT REGEXP
           '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
        SET @US3_LAST_ERROR = 'buffer_guid must be a GUID';
        LEAVE body;
      END IF;
      SET l_buffer_guid = LOWER( JSON_VALUE( l_cons, '$.buffer_guid' ) );
    ELSEIF ( l_create = 1 ) THEN
      SET @US3_LAST_ERROR = 'a create needs buffer_guid';
      LEAVE body;
    END IF;

    DROP TEMPORARY TABLE IF EXISTS s1_up;
    DROP TEMPORARY TABLE IF EXISTS s1_rm;
    CREATE TEMPORARY TABLE s1_up ( guid CHAR(36) NOT NULL, amount_txt VARCHAR(40) NOT NULL,
                                   amount_val DOUBLE NOT NULL, analyte_id INT NULL,
                                   PRIMARY KEY ( guid ) ) ENGINE = MEMORY;
    CREATE TEMPORARY TABLE s1_rm ( guid CHAR(36) NOT NULL, analyte_id INT NULL,
                                   PRIMARY KEY ( guid ) ) ENGINE = MEMORY;

    IF ( JSON_CONTAINS_PATH( l_cons, 'one', '$.upsert' ) = 1 ) THEN
      SET l_arr = JSON_EXTRACT( l_cons, '$.upsert' );
      IF ( JSON_TYPE( l_arr ) <> 'ARRAY' OR JSON_LENGTH( l_arr ) > 500 ) THEN
        SET @US3_LAST_ERROR = 'upsert must be an array of at most 500 entries';
        LEAVE body;
      END IF;
      SET l_n = JSON_LENGTH( l_arr );
      SET l_i = 0;
      WHILE l_i < l_n DO
        SET l_item = JSON_EXTRACT( l_arr, CONCAT( '$[', l_i, ']' ) );
        IF ( JSON_TYPE( l_item ) <> 'OBJECT' OR JSON_LENGTH( l_item ) <> 2 OR
             JSON_CONTAINS_PATH( l_item, 'all', '$.analyte_guid', '$.amount' ) = 0 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' must hold exactly analyte_guid and amount' );
          LEAVE body;
        END IF;
        IF ( JSON_TYPE( JSON_EXTRACT( l_item, '$.analyte_guid' ) ) <> 'STRING' OR
             JSON_VALUE( l_item, '$.analyte_guid' ) NOT REGEXP
             '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' analyte_guid must be a GUID' );
          LEAVE body;
        END IF;
        -- An amount is decimal text, as the shared builder formats it
        IF ( JSON_TYPE( JSON_EXTRACT( l_item, '$.amount' ) ) <> 'STRING' OR
             JSON_VALUE( l_item, '$.amount' ) NOT REGEXP '^([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' amount must be decimal text' );
          LEAVE body;
        END IF;
        SET l_text  = JSON_VALUE( l_item, '$.amount' );
        SET l_value = l_text + 0e0;
        -- Zero is kept: the desktop amount control starts at 0 and saves it as entered
        IF ( l_value < 0 OR l_value > 1e9 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' amount must be from 0 to 1e9' );
          LEAVE body;
        END IF;
        SET l_dup = 0;
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
          INSERT INTO s1_up ( guid, amount_txt, amount_val )
          VALUES ( LOWER( JSON_VALUE( l_item, '$.analyte_guid' ) ), l_text, l_value );
        END;
        IF ( l_dup = 1 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' repeats an analyte' );
          LEAVE body;
        END IF;
        SET l_i = l_i + 1;
      END WHILE;
    END IF;

    IF ( JSON_CONTAINS_PATH( l_cons, 'one', '$.remove' ) = 1 ) THEN
      SET l_arr = JSON_EXTRACT( l_cons, '$.remove' );
      IF ( JSON_TYPE( l_arr ) <> 'ARRAY' OR JSON_LENGTH( l_arr ) > 500 ) THEN
        SET @US3_LAST_ERROR = 'remove must be an array of at most 500 entries';
        LEAVE body;
      END IF;
      SET l_n = JSON_LENGTH( l_arr );
      SET l_i = 0;
      WHILE l_i < l_n DO
        SET l_item = JSON_EXTRACT( l_arr, CONCAT( '$[', l_i, ']' ) );
        IF ( JSON_TYPE( l_item ) <> 'STRING' OR
             JSON_VALUE( l_arr, CONCAT( '$[', l_i, ']' ) ) NOT REGEXP
             '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'remove entry ', l_i, ' must be a GUID' );
          LEAVE body;
        END IF;
        SET l_dup = 0;
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
          INSERT INTO s1_rm ( guid )
          VALUES ( LOWER( JSON_VALUE( l_arr, CONCAT( '$[', l_i, ']' ) ) ) );
        END;
        IF ( l_dup = 1 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'remove entry ', l_i, ' repeats an analyte' );
          LEAVE body;
        END IF;
        SET l_i = l_i + 1;
      END WHILE;
    END IF;

    SELECT COUNT(*) INTO l_up_count FROM s1_up;
    SELECT COUNT(*) INTO l_rm_count FROM s1_rm;

    SELECT COUNT(*) INTO l_count FROM s1_up u JOIN s1_rm r ON r.guid = u.guid;
    IF ( l_count > 0 ) THEN
      SET @US3_LAST_ERROR = 'an analyte is both upserted and removed';
      LEAVE body;
    END IF;
    IF ( l_create = 1 AND l_rm_count > 0 ) THEN
      SET @US3_LAST_ERROR = 'a create removes nothing';
      LEAVE body;
    END IF;
    IF ( l_create = 0 AND f_desc_set + f_vbar_set + f_temp_set + f_notes_set = 0 AND
         l_buffer_guid IS NULL AND l_up_count = 0 AND l_rm_count = 0 ) THEN
      SET @US3_LAST_ERROR = 'the edit changes nothing';
      LEAVE body;
    END IF;

    -- Canonical form of the intent, including the target and the expected revision.
    -- Arrays are sorted, so the order a caller lists them in does not matter.
    SET l_canon = CONCAT_WS( '|', 'solution.save', p_contract_version, l_intent, l_solution_guid,
                             COALESCE( p_expected_revision, '-' ), l_owner,
                             IF( f_desc_set = 1,  CONCAT( 'S', JSON_QUOTE( f_desc ) ), '~' ),
                             IF( f_vbar_set = 1,  CONCAT( 'N', f_vbar ), '~' ),
                             IF( f_temp_set = 1,  IF( f_temp IS NULL, 'Z', CONCAT( 'N', f_temp ) ), '~' ),
                             IF( f_notes_set = 1, IF( f_notes IS NULL, 'Z', CONCAT( 'S', JSON_QUOTE( f_notes ) ) ), '~' ),
                             COALESCE( l_buffer_guid, '~' ) );
    SET l_sha = SHA2( l_canon, 256 );
    -- The sorted lists are folded in one entry at a time, so the digest covers every entry
    -- whatever the session's group_concat_max_len is
    SET l_last_g = '';
    fold_up: LOOP
      SELECT MIN( guid ) INTO l_g FROM s1_up WHERE guid > l_last_g;
      IF ( l_g IS NULL ) THEN
        LEAVE fold_up;
      END IF;
      SELECT amount_txt INTO l_t FROM s1_up WHERE guid = l_g;
      SET l_sha = SHA2( CONCAT( l_sha, '|U|', l_g, '=', l_t ), 256 );
      SET l_last_g = l_g;
    END LOOP fold_up;
    SET l_last_g = '';
    fold_rm: LOOP
      SELECT MIN( guid ) INTO l_g FROM s1_rm WHERE guid > l_last_g;
      IF ( l_g IS NULL ) THEN
        LEAVE fold_rm;
      END IF;
      SET l_sha = SHA2( CONCAT( l_sha, '|R|', l_g ), 256 );
      SET l_last_g = l_g;
    END LOOP fold_rm;

    -- ---- Resolve references (re-checked under lock below) ----
    -- A refusal here is held back until the request key is claimed: a retry of a request that
    -- already committed must return its original result even if the state has moved on since.
    SET @s1_stage = 'resolve';
    resolve: BEGIN
      IF ( l_buffer_guid IS NOT NULL ) THEN
        SELECT COUNT(*) INTO l_count FROM buffer WHERE bufferGUID = l_buffer_guid;
        IF ( l_count <> 1 ) THEN
          SET l_pending = 'CONSTITUENT_NOT_FOUND';
          SET l_pending_msg = 'the buffer does not exist';
          LEAVE resolve;
        END IF;
        SELECT bufferID INTO l_buffer_id FROM buffer WHERE bufferGUID = l_buffer_guid;
      END IF;

      UPDATE s1_up u SET u.analyte_id = ( SELECT MIN( a.analyteID ) FROM analyte a WHERE a.analyteGUID = u.guid );
      SELECT COUNT(*) INTO l_count FROM s1_up WHERE analyte_id IS NULL;
      IF ( l_count > 0 ) THEN
        SET l_pending = 'CONSTITUENT_NOT_FOUND';
        SET l_pending_msg = 'an analyte does not exist';
        LEAVE resolve;
      END IF;

      SELECT COUNT(*) INTO l_count FROM solution WHERE solutionGUID = l_solution_guid;
      IF ( l_create = 1 ) THEN
        IF ( l_count > 0 ) THEN
          SET l_pending = 'DUPLICATE_GUID';
          SET l_pending_msg = 'a solution with this GUID exists';
          LEAVE resolve;
        END IF;
      ELSE
        IF ( l_count = 0 ) THEN
          SET l_pending = 'NOT_FOUND';
          SET l_pending_msg = 'the solution does not exist';
          LEAVE resolve;
        END IF;
        SELECT solutionID INTO l_solution_id FROM solution WHERE solutionGUID = l_solution_guid;
      END IF;
    END resolve;

    -- ---- The unit of work ----
    SET @s1_stage = 'begin';
    IF ( p_mode = 'standalone' ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT s1_solution_save;
      SET l_sp = 1;
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @s1_stage = 'claim';
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'solution.save', '[]', l_actor, l_actor,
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

      IF ( l_rec_kind <> 'solution.save' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;

      SET l_id = JSON_VALUE( l_rec_receipt, '$.solution_id' );
      SELECT COUNT(*) INTO l_count FROM solution WHERE solutionID = l_id;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the saved solution no longer exists';
        LEAVE body;
      END IF;
      -- Present authority is checked before the earlier result is disclosed
      IF ( verify_solution_permission( p_personGUID, p_credential, l_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SET l_solution_id   = l_id;
      SET l_solution_guid = JSON_VALUE( l_rec_receipt, '$.solution_guid' );
      SET l_revision      = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome       = 'REPLAYED';
      LEAVE body;
    END IF;

    IF ( l_pending IS NOT NULL ) THEN
      SET l_outcome = l_pending;
      SET @US3_LAST_ERROR = l_pending_msg;
      LEAVE body;
    END IF;

    -- Lock the constituents, buffer first, then analytes by ID, then the solution:
    -- the order of the row-version manifest. Delete routines take the same locks.
    SET @s1_stage = 'lock';
    IF ( l_buffer_id IS NOT NULL ) THEN
      SELECT COUNT(*) INTO l_count FROM buffer
      WHERE  bufferID = l_buffer_id AND bufferGUID = l_buffer_guid FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'CONSTITUENT_NOT_FOUND';
        SET @US3_LAST_ERROR = 'the buffer no longer exists';
        LEAVE body;
      END IF;
    END IF;

    SET l_last = 0;
    lock_analytes: LOOP
      SELECT MIN( analyte_id ) INTO l_id FROM s1_up WHERE analyte_id > l_last;
      IF ( l_id IS NULL ) THEN
        LEAVE lock_analytes;
      END IF;
      SELECT guid INTO l_guid FROM s1_up WHERE analyte_id = l_id;
      SELECT COUNT(*) INTO l_count FROM analyte
      WHERE  analyteID = l_id AND analyteGUID = l_guid FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'CONSTITUENT_NOT_FOUND';
        SET @US3_LAST_ERROR = 'an analyte no longer exists';
        LEAVE body;
      END IF;
      SET l_last = l_id;
    END LOOP lock_analytes;

    IF ( l_create = 0 ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   solution WHERE solutionID = l_solution_id AND solutionGUID = l_solution_guid FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the solution no longer exists';
        LEAVE body;
      END IF;
    ELSE
      SELECT COUNT(*) INTO l_count FROM solution WHERE solutionGUID = l_solution_guid FOR UPDATE;
      IF ( l_count > 0 ) THEN
        SET l_outcome = 'DUPLICATE_GUID';
        SET @US3_LAST_ERROR = 'a solution with this GUID exists';
        LEAVE body;
      END IF;
    END IF;

    -- ---- Authority, after the locks ----
    SET @s1_stage = 'authority';
    IF ( l_create = 1 ) THEN
      SELECT COUNT(*) INTO l_count FROM people WHERE personID = l_owner;
      -- As new_solution, any verified caller may name any existing person as owner
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'the owner does not exist';
        LEAVE body;
      END IF;
    ELSE
      IF ( verify_solution_permission( p_personGUID, p_credential, l_solution_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SELECT COUNT(*) INTO l_count FROM solutionPerson
      WHERE  solutionID = l_solution_id AND personID = l_owner FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET @US3_LAST_ERROR = 'owner_id is not the solution''s owner';
        LEAVE body;
      END IF;
      IF ( l_cur_rev <> p_expected_revision ) THEN
        SET l_outcome = 'STALE_REVISION';
        SET @US3_LAST_ERROR = 'the solution changed since expected_revision';
        LEAVE body;
      END IF;
    END IF;

    IF ( l_buffer_id IS NOT NULL ) THEN
      SELECT COUNT(*) INTO l_count FROM bufferPerson WHERE bufferID = l_buffer_id AND private = 0;
      IF ( l_count = 0 AND verify_buffer_permission( p_personGUID, p_credential, l_buffer_id ) <> @OK ) THEN
        SET l_outcome = 'CONSTITUENT_NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'you may not use this buffer';
        LEAVE body;
      END IF;
    END IF;

    SET l_last = 0;
    check_analytes: LOOP
      SELECT MIN( analyte_id ) INTO l_id FROM s1_up WHERE analyte_id > l_last;
      IF ( l_id IS NULL ) THEN
        LEAVE check_analytes;
      END IF;
      IF ( verify_analyte_permission( p_personGUID, p_credential, l_id ) <> @OK ) THEN
        SET l_outcome = 'CONSTITUENT_NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'you may not use an analyte';
        LEAVE body;
      END IF;
      SET l_last = l_id;
    END LOOP check_analytes;

    -- Removals must name analytes the solution holds
    IF ( l_rm_count > 0 ) THEN
      UPDATE s1_rm r SET r.analyte_id =
        ( SELECT MIN( sa.analyteID ) FROM solutionAnalyte sa JOIN analyte a ON a.analyteID = sa.analyteID
          WHERE  sa.solutionID = l_solution_id AND a.analyteGUID = r.guid );
      SELECT COUNT(*) INTO l_count FROM s1_rm WHERE analyte_id IS NULL;
      IF ( l_count > 0 ) THEN
        SET @US3_LAST_ERROR = 'a removed analyte is not in the solution';
        LEAVE body;
      END IF;
    END IF;

    -- ---- Writes ----
    IF ( l_create = 1 ) THEN
      SET @s1_stage = 'create_root';
      INSERT INTO solution SET
        solutionGUID = l_solution_guid,
        description  = f_desc,
        commonVbar20 = f_vbar,
        storageTemp  = f_temp,
        notes        = f_notes;
      SET l_solution_id = LAST_INSERT_ID();

      SET @s1_stage = 'link_owner';
      INSERT INTO solutionPerson SET solutionID = l_solution_id, personID = l_owner;

      SET @s1_stage = 'link_buffer';
      INSERT INTO solutionBuffer SET solutionID = l_solution_id, bufferID = l_buffer_id;
    ELSEIF ( l_buffer_id IS NOT NULL ) THEN
      SET @s1_stage = 'link_buffer';
      SET l_cur_buf = NULL;
      SELECT MIN( bufferID ) INTO l_cur_buf FROM solutionBuffer WHERE solutionID = l_solution_id FOR UPDATE;
      IF ( l_cur_buf IS NULL ) THEN
        INSERT INTO solutionBuffer SET solutionID = l_solution_id, bufferID = l_buffer_id;
      ELSEIF ( l_cur_buf <> l_buffer_id ) THEN
        UPDATE solutionBuffer SET bufferID = l_buffer_id WHERE solutionID = l_solution_id;
      END IF;
    END IF;

    SET @s1_stage = 'remove_analytes';
    DELETE sa FROM solutionAnalyte sa JOIN s1_rm r ON r.analyte_id = sa.analyteID
    WHERE  sa.solutionID = l_solution_id;

    -- Upserts: a row is written only if it is new or its stored amount differs
    SET @s1_stage = 'upsert_analytes';
    SET l_last = 0;
    upserts: LOOP
      SELECT MIN( analyte_id ) INTO l_id FROM s1_up WHERE analyte_id > l_last;
      IF ( l_id IS NULL ) THEN
        LEAVE upserts;
      END IF;
      SELECT amount_val INTO l_value FROM s1_up WHERE analyte_id = l_id;
      SET l_amount = l_value;
      SELECT COUNT(*) INTO l_count FROM solutionAnalyte
      WHERE  solutionID = l_solution_id AND analyteID = l_id FOR UPDATE;
      IF ( l_count = 0 ) THEN
        INSERT INTO solutionAnalyte SET solutionID = l_solution_id, analyteID = l_id, amount = l_amount;
      ELSE
        SELECT COUNT(*) INTO l_count FROM solutionAnalyte
        WHERE  solutionID = l_solution_id AND analyteID = l_id AND amount <=> l_amount;
        IF ( l_count = 0 ) THEN
          UPDATE solutionAnalyte SET amount = l_amount
          WHERE  solutionID = l_solution_id AND analyteID = l_id;
        END IF;
      END IF;
      SET l_last = l_id;
    END LOOP upserts;

    -- One write to the root last: its revision then follows every child change
    SET @s1_stage = 'touch_root';
    UPDATE solution SET
      description  = IF( f_desc_set  = 1, f_desc,  description  ),
      commonVbar20 = IF( f_vbar_set  = 1, f_vbar,  commonVbar20 ),
      storageTemp  = IF( f_temp_set  = 1, f_temp,  storageTemp  ),
      notes        = IF( f_notes_set = 1, f_notes, notes        )
    WHERE solutionID = l_solution_id;

    SELECT rowVersion INTO l_revision FROM solution WHERE solutionID = l_solution_id FOR UPDATE;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'solution', 'id', l_solution_id ) ),
      receipt = JSON_OBJECT( 'solution_id', l_solution_id, 'solution_guid', l_solution_guid,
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
      RELEASE SAVEPOINT s1_solution_save;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT s1_solution_save;
      RELEASE SAVEPOINT s1_solution_save;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  DROP TEMPORARY TABLE IF EXISTS s1_up;
  DROP TEMPORARY TABLE IF EXISTS s1_rm;
  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_solution_id   = NULL;
    SET l_solution_guid = NULL;
    SET l_revision      = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_solution_id AS solution_id, l_solution_guid AS solution_guid,
         l_revision AS revision;

END$$

-- Saves one solution, its owner, buffer and analyte amounts in one transaction.
-- Refused inside an open transaction; use save_solution_in_import there.
DROP PROCEDURE IF EXISTS save_solution$$
CREATE PROCEDURE save_solution( p_person_guid       CHAR(36),
                                p_credential        VARCHAR(80),
                                p_contract_version  INT UNSIGNED,
                                p_request_key       CHAR(36),
                                p_expected_revision BIGINT UNSIGNED,
                                p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL solution_save_core( 'standalone', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_payload );
END$$

-- The same save inside the caller's open transaction. It never commits; a SAVED result
-- stands only if the caller commits, and any other outcome means the caller should roll back.
DROP PROCEDURE IF EXISTS save_solution_in_import$$
CREATE PROCEDURE save_solution_in_import( p_person_guid       CHAR(36),
                                          p_credential        VARCHAR(80),
                                          p_contract_version  INT UNSIGNED,
                                          p_request_key       CHAR(36),
                                          p_expected_revision BIGINT UNSIGNED,
                                          p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL solution_save_core( 'import', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_payload );
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS solution_save_capabilities$$
CREATE PROCEDURE solution_save_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'save_solution' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'save_solution_in_import', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision and owner of one solution, for the caller to pass as expected_revision. Same access as get_solution.
DROP PROCEDURE IF EXISTS get_solution_revision$$
CREATE PROCEDURE get_solution_revision( p_person_guid CHAR(36),
                                     p_credential  VARCHAR(80),
                                     p_solution_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_allowed    INT DEFAULT 0;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_user( p_person_guid, p_credential );
  IF ( l_status = @OK AND ( SELECT COUNT(*) FROM solution WHERE solutionID = p_solution_id ) > 0 ) THEN
    IF ( verify_solution_permission( p_person_guid, p_credential, p_solution_id ) = @OK ) THEN
      SET l_allowed = 1;
    END IF;
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision, NULL AS ownerID;
  ELSEIF ( ( SELECT COUNT(*) FROM solution WHERE solutionID = p_solution_id ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision, NULL AS ownerID;
  ELSEIF ( l_allowed = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision, NULL AS ownerID;
  ELSE
    SELECT 'OK' AS outcome, rowVersion AS revision,
           ( SELECT MIN( personID ) FROM solutionPerson WHERE solutionID = p_solution_id ) AS ownerID
      FROM solution WHERE solutionID = p_solution_id;
  END IF;
END$$

DELIMITER ;
