--
-- us3_buffer_save_procs.sql
--
-- Atomic buffer save, contract version 1.
--   save_buffer              standalone entry: owns the transaction
--   save_buffer_in_import    entry for a caller that already holds a transaction
--   buffer_save_capabilities supported operation and version pairs
--   buffer_save_core         shared body; not for application grants
-- Buffer components are shared reference data: they are checked, never created or changed.
-- Spectra (extinctionProfile, spectrum) are not touched. Run as us3admin, after us3_buffer_procs.sql
--

DELIMITER $$

-- Shared body of both save entries. p_mode is 'standalone' or 'import'.
-- It verifies the caller itself, so a grant on it would still not skip authentication.
--
-- Returns one row: outcome, buffer_id, buffer_guid, revision. The ID, GUID and revision are
-- NULL unless the outcome is SAVED or REPLAYED. The detail of a refusal is left in @US3_LAST_ERROR.
--   SAVED                  the aggregate was written (in import mode, until the caller commits)
--   REPLAYED               the same request was saved before; the original result is returned
--   TRANSACTION_ACTIVE     standalone entry called inside a transaction; nothing was done
--   TRANSACTION_REQUIRED   import entry called outside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or no authority over the target
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   INVALID_PAYLOAD        malformed request, duplicate or overlapping references, bad values
--   NOT_FOUND              edit target does not exist
--   DUPLICATE_GUID         create with the GUID of an existing buffer
--   STALE_REVISION         the buffer changed since expected_revision
--   KEY_CONFLICT           request key reused with other contents or by another person
--   COMPONENT_NOT_FOUND    a buffer component ID does not exist
--   WRITE_FAILED           a database error; the changes of this save were rolled back
--   TRANSACTION_LOST       import mode only: the database ended the caller's whole transaction
--                          (a deadlock), so the importer must restart the entire import
DROP PROCEDURE IF EXISTS buffer_save_core$$
CREATE PROCEDURE buffer_save_core( p_mode              VARCHAR(10),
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
  DECLARE l_buffer_id    INT DEFAULT NULL;
  DECLARE l_buffer_guid  CHAR(36) DEFAULT NULL;
  DECLARE l_revision     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_owner        INT;
  DECLARE l_fields       LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_comps        LONGTEXT CHARACTER SET utf8mb4;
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
  DECLARE l_cur_rev      BIGINT UNSIGNED;
  DECLARE l_value        DOUBLE;
  DECLARE l_conc         FLOAT;
  DECLARE l_name         VARCHAR(20);
  DECLARE l_path         VARCHAR(30);
  DECLARE l_tok          VARCHAR(60);
  DECLARE l_rec_kind     VARCHAR(64);
  DECLARE l_rec_actor    INT;
  DECLARE l_rec_sha      CHAR(64);
  DECLARE l_rec_receipt  TEXT;
  DECLARE l_intent       VARCHAR(8);
  DECLARE l_t            VARCHAR(40);
  DECLARE l_pending      VARCHAR(32) DEFAULT NULL;
  DECLARE l_pending_msg  VARCHAR(100) DEFAULT NULL;
  DECLARE l_up_count     INT DEFAULT 0;
  DECLARE l_rm_count     INT DEFAULT 0;

  -- Field edits: *_set says whether the payload carries the field
  DECLARE f_desc_set     TINYINT DEFAULT 0;
  DECLARE f_desc         TEXT;
  DECLARE f_comp_set     TINYINT DEFAULT 0;
  DECLARE f_comp         FLOAT;
  DECLARE f_ph_set       TINYINT DEFAULT 0;
  DECLARE f_ph           FLOAT;
  DECLARE f_dens_set     TINYINT DEFAULT 0;
  DECLARE f_dens         FLOAT;
  DECLARE f_visc_set     TINYINT DEFAULT 0;
  DECLARE f_visc         FLOAT;
  DECLARE f_manual_set   TINYINT DEFAULT 0;
  DECLARE f_manual       TINYINT;
  DECLARE f_private_set  TINYINT DEFAULT 0;
  DECLARE f_private      TINYINT;
  DECLARE t_desc         LONGTEXT;
  DECLARE t_comp         VARCHAR(60) DEFAULT '~';
  DECLARE t_ph           VARCHAR(60) DEFAULT '~';
  DECLARE t_dens         VARCHAR(60) DEFAULT '~';
  DECLARE t_visc         VARCHAR(60) DEFAULT '~';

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
    DROP TEMPORARY TABLE IF EXISTS s1_bup;
    DROP TEMPORARY TABLE IF EXISTS s1_brm;
    IF l_sp = 1 THEN
      IF l_errno = 1213 THEN
        SET l_lost = 1;
      ELSE
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
          ROLLBACK TO SAVEPOINT s1_buffer_save;
        END;
      END IF;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS buffer_id,
           NULL AS buffer_guid, NULL AS revision;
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
    SET @US3_LAST_ERROR = 'save_buffer cannot run inside a transaction; use save_buffer_in_import';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS buffer_id, NULL AS buffer_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode = 'import' AND l_in_txn = 0 ) THEN
    SET @US3_LAST_ERROR = 'save_buffer_in_import needs the caller''s open transaction';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_REQUIRED' AS outcome, NULL AS buffer_id, NULL AS buffer_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode NOT IN ( 'standalone', 'import' ) ) THEN
    SET @s1_stage = NULL;
    SELECT 'INVALID_PAYLOAD' AS outcome, NULL AS buffer_id, NULL AS buffer_guid, NULL AS revision;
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
         JSON_CONTAINS_PATH( p_payload, 'all', '$.intent', '$.buffer_guid', '$.owner_id',
                             '$.fields', '$.components' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly intent, buffer_guid, owner_id, fields and components';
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

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.buffer_guid' ) ) <> 'STRING' OR
         JSON_VALUE( p_payload, '$.buffer_guid' ) NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'buffer_guid must be a GUID';
      LEAVE body;
    END IF;
    SET l_buffer_guid = LOWER( JSON_VALUE( p_payload, '$.buffer_guid' ) );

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
    SET f_desc_set    = JSON_CONTAINS_PATH( l_fields, 'one', '$.description' );
    SET f_comp_set    = JSON_CONTAINS_PATH( l_fields, 'one', '$.compressibility' );
    SET f_ph_set      = JSON_CONTAINS_PATH( l_fields, 'one', '$.ph' );
    SET f_dens_set    = JSON_CONTAINS_PATH( l_fields, 'one', '$.density' );
    SET f_visc_set    = JSON_CONTAINS_PATH( l_fields, 'one', '$.viscosity' );
    SET f_manual_set  = JSON_CONTAINS_PATH( l_fields, 'one', '$.manual' );
    SET f_private_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.private' );
    IF ( JSON_LENGTH( l_fields ) <> f_desc_set + f_comp_set + f_ph_set + f_dens_set + f_visc_set +
                                    f_manual_set + f_private_set ) THEN
      SET @US3_LAST_ERROR = 'fields holds an unknown or repeated member';
      LEAVE body;
    END IF;
    IF ( l_create = 1 AND f_desc_set + f_comp_set + f_ph_set + f_dens_set + f_visc_set +
                          f_manual_set + f_private_set <> 7 ) THEN
      SET @US3_LAST_ERROR = 'a create supplies description, compressibility, ph, density, viscosity, manual and private';
      LEAVE body;
    END IF;

    IF ( f_desc_set = 1 ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( l_fields, '$.description' ) ) <> 'STRING' ) THEN
        SET @US3_LAST_ERROR = 'description must be text';
        LEAVE body;
      END IF;
      SET l_text = JSON_VALUE( l_fields, '$.description' );
      IF ( CHAR_LENGTH( TRIM( l_text ) ) = 0 ) THEN
        SET @US3_LAST_ERROR = 'description must not be empty';
        LEAVE body;
      END IF;
      -- The desktop reads this marker as "manual" and strips it; the flag carries that fact
      IF ( LOCATE( '  [M]', l_text ) > 0 ) THEN
        SET @US3_LAST_ERROR = 'description must not carry the legacy manual marker; use manual';
        LEAVE body;
      END IF;
      SET f_desc = l_text;
      SET t_desc = CONCAT( 'S', JSON_QUOTE( l_text ) );
    ELSE
      SET t_desc = '~';
    END IF;

    -- The four numeric properties: decimal text as the shared builder formats it, or null to clear.
    -- They are stored as given; the shared C++ owns how they are derived.
    SET l_i = 0;
    props: WHILE l_i < 4 DO
      SET l_name = ELT( l_i + 1, 'compressibility', 'ph', 'density', 'viscosity' );
      SET l_path = CONCAT( '$.', l_name );
            IF ( JSON_CONTAINS_PATH( l_fields, 'one', l_path ) = 1 ) THEN
        SET l_type = JSON_TYPE( JSON_EXTRACT( l_fields, l_path ) );
        SET l_value = NULL;
        IF ( l_type = 'NULL' ) THEN
          SET l_tok = 'Z';
        ELSEIF ( l_type = 'STRING' AND CHAR_LENGTH( JSON_VALUE( l_fields, l_path ) ) <= 40 AND
                 JSON_VALUE( l_fields, l_path ) REGEXP
                 '^[-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' ) THEN
          SET l_text  = JSON_VALUE( l_fields, l_path );
          SET l_value = l_text + 0e0;
          IF ( ABS( l_value ) > 3.4028234663852886e38 ) THEN
            SET @US3_LAST_ERROR = CONCAT( l_name, ' is beyond the FLOAT range' );
            LEAVE body;
          END IF;
          SET l_tok = CONCAT( 'N', l_text );
        ELSE
          SET @US3_LAST_ERROR = CONCAT( l_name, ' must be decimal text or null' );
          LEAVE body;
        END IF;
        CASE l_i
          WHEN 0 THEN SET f_comp = l_value, t_comp = l_tok;
          WHEN 1 THEN SET f_ph   = l_value, t_ph   = l_tok;
          WHEN 2 THEN SET f_dens = l_value, t_dens = l_tok;
          ELSE        SET f_visc = l_value, t_visc = l_tok;
        END CASE;
      END IF;
      SET l_i = l_i + 1;
    END WHILE props;

    IF ( f_manual_set = 1 ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( l_fields, '$.manual' ) ) <> 'INTEGER' OR
           JSON_VALUE( l_fields, '$.manual' ) NOT IN ( '0', '1' ) ) THEN
        SET @US3_LAST_ERROR = 'manual must be 0 or 1';
        LEAVE body;
      END IF;
      SET f_manual = JSON_VALUE( l_fields, '$.manual' );
    END IF;
    IF ( f_private_set = 1 ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( l_fields, '$.private' ) ) <> 'INTEGER' OR
           JSON_VALUE( l_fields, '$.private' ) NOT IN ( '0', '1' ) ) THEN
        SET @US3_LAST_ERROR = 'private must be 0 or 1';
        LEAVE body;
      END IF;
      SET f_private = JSON_VALUE( l_fields, '$.private' );
    END IF;

    -- components
    SET l_comps = JSON_EXTRACT( p_payload, '$.components' );
    IF ( JSON_TYPE( l_comps ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'components must be an object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( l_comps ) <>
         JSON_CONTAINS_PATH( l_comps, 'one', '$.upsert' ) +
         JSON_CONTAINS_PATH( l_comps, 'one', '$.remove' ) ) THEN
      SET @US3_LAST_ERROR = 'components holds an unknown or repeated member';
      LEAVE body;
    END IF;

    DROP TEMPORARY TABLE IF EXISTS s1_bup;
    DROP TEMPORARY TABLE IF EXISTS s1_brm;
    CREATE TEMPORARY TABLE s1_bup ( component_id INT NOT NULL, conc_txt VARCHAR(40) NOT NULL,
                                    conc_val DOUBLE NOT NULL, PRIMARY KEY ( component_id ) ) ENGINE = MEMORY;
    CREATE TEMPORARY TABLE s1_brm ( component_id INT NOT NULL, PRIMARY KEY ( component_id ) ) ENGINE = MEMORY;

    IF ( JSON_CONTAINS_PATH( l_comps, 'one', '$.upsert' ) = 1 ) THEN
      SET l_arr = JSON_EXTRACT( l_comps, '$.upsert' );
      IF ( JSON_TYPE( l_arr ) <> 'ARRAY' OR JSON_LENGTH( l_arr ) > 500 ) THEN
        SET @US3_LAST_ERROR = 'upsert must be an array of at most 500 entries';
        LEAVE body;
      END IF;
      SET l_n = JSON_LENGTH( l_arr );
      SET l_i = 0;
      WHILE l_i < l_n DO
        SET l_item = JSON_EXTRACT( l_arr, CONCAT( '$[', l_i, ']' ) );
        IF ( JSON_TYPE( l_item ) <> 'OBJECT' OR JSON_LENGTH( l_item ) <> 2 OR
             JSON_CONTAINS_PATH( l_item, 'all', '$.component_id', '$.concentration' ) = 0 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' must hold exactly component_id and concentration' );
          LEAVE body;
        END IF;
        IF ( JSON_TYPE( JSON_EXTRACT( l_item, '$.component_id' ) ) <> 'INTEGER' OR
             JSON_VALUE( l_item, '$.component_id' ) + 0 < 1 OR
             JSON_VALUE( l_item, '$.component_id' ) + 0 > 2147483647 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' component_id must be a component ID' );
          LEAVE body;
        END IF;
        IF ( JSON_TYPE( JSON_EXTRACT( l_item, '$.concentration' ) ) <> 'STRING' OR
             CHAR_LENGTH( JSON_VALUE( l_item, '$.concentration' ) ) > 40 OR
             JSON_VALUE( l_item, '$.concentration' ) NOT REGEXP
             '^([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' concentration must be decimal text' );
          LEAVE body;
        END IF;
        SET l_text  = JSON_VALUE( l_item, '$.concentration' );
        SET l_value = l_text + 0e0;
        IF ( l_value > 3.4028234663852886e38 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' concentration is beyond the FLOAT range' );
          LEAVE body;
        END IF;
        SET l_dup = 0;
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
          INSERT INTO s1_bup ( component_id, conc_txt, conc_val )
          VALUES ( JSON_VALUE( l_item, '$.component_id' ), l_text, l_value );
        END;
        IF ( l_dup = 1 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'upsert entry ', l_i, ' repeats a component' );
          LEAVE body;
        END IF;
        SET l_i = l_i + 1;
      END WHILE;
    END IF;

    IF ( JSON_CONTAINS_PATH( l_comps, 'one', '$.remove' ) = 1 ) THEN
      SET l_arr = JSON_EXTRACT( l_comps, '$.remove' );
      IF ( JSON_TYPE( l_arr ) <> 'ARRAY' OR JSON_LENGTH( l_arr ) > 500 ) THEN
        SET @US3_LAST_ERROR = 'remove must be an array of at most 500 entries';
        LEAVE body;
      END IF;
      SET l_n = JSON_LENGTH( l_arr );
      SET l_i = 0;
      WHILE l_i < l_n DO
        SET l_item = JSON_EXTRACT( l_arr, CONCAT( '$[', l_i, ']' ) );
        IF ( JSON_TYPE( l_item ) <> 'INTEGER' OR JSON_VALUE( l_arr, CONCAT( '$[', l_i, ']' ) ) + 0 < 1 OR
             JSON_VALUE( l_arr, CONCAT( '$[', l_i, ']' ) ) + 0 > 2147483647 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'remove entry ', l_i, ' must be a component ID' );
          LEAVE body;
        END IF;
        SET l_dup = 0;
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
          INSERT INTO s1_brm ( component_id ) VALUES ( JSON_VALUE( l_arr, CONCAT( '$[', l_i, ']' ) ) );
        END;
        IF ( l_dup = 1 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'remove entry ', l_i, ' repeats a component' );
          LEAVE body;
        END IF;
        SET l_i = l_i + 1;
      END WHILE;
    END IF;

    SELECT COUNT(*) INTO l_up_count FROM s1_bup;
    SELECT COUNT(*) INTO l_rm_count FROM s1_brm;

    SELECT COUNT(*) INTO l_count FROM s1_bup u JOIN s1_brm r ON r.component_id = u.component_id;
    IF ( l_count > 0 ) THEN
      SET @US3_LAST_ERROR = 'a component is both upserted and removed';
      LEAVE body;
    END IF;
    IF ( l_create = 1 AND l_rm_count > 0 ) THEN
      SET @US3_LAST_ERROR = 'a create removes nothing';
      LEAVE body;
    END IF;
    IF ( l_create = 0 AND f_desc_set + f_comp_set + f_ph_set + f_dens_set + f_visc_set +
                          f_manual_set + f_private_set = 0 AND l_up_count = 0 AND l_rm_count = 0 ) THEN
      SET @US3_LAST_ERROR = 'the edit changes nothing';
      LEAVE body;
    END IF;

    -- Canonical form of the intent, including the target and the expected revision.
    -- Lists are sorted, so the order a caller lists them in does not matter.
    SET l_canon = CONCAT_WS( '|', 'buffer.save', p_contract_version, l_intent, l_buffer_guid,
                             COALESCE( p_expected_revision, '-' ), l_owner, t_desc, t_comp, t_ph, t_dens, t_visc,
                             IF( f_manual_set = 1,  CONCAT( 'B', f_manual ),  '~' ),
                             IF( f_private_set = 1, CONCAT( 'B', f_private ), '~' ) );
    SET l_sha = SHA2( l_canon, 256 );
    -- The sorted lists are folded in one entry at a time, so the digest covers every entry
    -- whatever the session's group_concat_max_len is
    SET l_last = 0;
    fold_up: LOOP
      SELECT MIN( component_id ) INTO l_id FROM s1_bup WHERE component_id > l_last;
      IF ( l_id IS NULL ) THEN
        LEAVE fold_up;
      END IF;
      SELECT conc_txt INTO l_t FROM s1_bup WHERE component_id = l_id;
      SET l_sha = SHA2( CONCAT( l_sha, '|U|', l_id, '=', l_t ), 256 );
      SET l_last = l_id;
    END LOOP fold_up;
    SET l_last = 0;
    fold_rm: LOOP
      SELECT MIN( component_id ) INTO l_id FROM s1_brm WHERE component_id > l_last;
      IF ( l_id IS NULL ) THEN
        LEAVE fold_rm;
      END IF;
      SET l_sha = SHA2( CONCAT( l_sha, '|R|', l_id ), 256 );
      SET l_last = l_id;
    END LOOP fold_rm;

    -- ---- Resolve references (re-checked under lock below) ----
    -- A refusal here is held back until the request key is claimed: a retry of a request that
    -- already committed must return its original result even if the state has moved on since.
    SET @s1_stage = 'resolve';
    resolve: BEGIN
      SELECT COUNT(*) INTO l_count FROM bufferComponent c JOIN s1_bup u ON u.component_id = c.bufferComponentID;
      IF ( l_count <> l_up_count ) THEN
        SET l_pending = 'COMPONENT_NOT_FOUND';
        SET l_pending_msg = 'a buffer component does not exist';
        LEAVE resolve;
      END IF;

      SELECT COUNT(*) INTO l_count FROM buffer WHERE bufferGUID = l_buffer_guid;
      IF ( l_create = 1 ) THEN
        IF ( l_count > 0 ) THEN
          SET l_pending = 'DUPLICATE_GUID';
          SET l_pending_msg = 'a buffer with this GUID exists';
          LEAVE resolve;
        END IF;
      ELSE
        IF ( l_count = 0 ) THEN
          SET l_pending = 'NOT_FOUND';
          SET l_pending_msg = 'the buffer does not exist';
          LEAVE resolve;
        END IF;
        SELECT bufferID INTO l_buffer_id FROM buffer WHERE bufferGUID = l_buffer_guid;
      END IF;
    END resolve;

    -- ---- The unit of work ----
    SET @s1_stage = 'begin';
    IF ( p_mode = 'standalone' ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT s1_buffer_save;
      SET l_sp = 1;
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @s1_stage = 'claim';
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'buffer.save', '[]', l_actor, l_actor,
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

      IF ( l_rec_kind <> 'buffer.save' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;

      SET l_id = JSON_VALUE( l_rec_receipt, '$.buffer_id' );
      SELECT COUNT(*) INTO l_count FROM buffer WHERE bufferID = l_id;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the saved buffer no longer exists';
        LEAVE body;
      END IF;
      -- Present authority is checked before the earlier result is disclosed
      IF ( verify_buffer_permission( p_personGUID, p_credential, l_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SET l_buffer_id   = l_id;
      SET l_buffer_guid = JSON_VALUE( l_rec_receipt, '$.buffer_guid' );
      SET l_revision    = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome     = 'REPLAYED';
      LEAVE body;
    END IF;

    IF ( l_pending IS NOT NULL ) THEN
      SET l_outcome = l_pending;
      SET @US3_LAST_ERROR = l_pending_msg;
      LEAVE body;
    END IF;

    -- Lock the buffer first, as the solution save and the delete do, then the components
    -- it uses (shared: they are reference data and are never changed here)
    SET @s1_stage = 'lock';
    IF ( l_create = 0 ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   buffer WHERE bufferID = l_buffer_id AND bufferGUID = l_buffer_guid FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the buffer no longer exists';
        LEAVE body;
      END IF;
    ELSE
      SELECT COUNT(*) INTO l_count FROM buffer WHERE bufferGUID = l_buffer_guid FOR UPDATE;
      IF ( l_count > 0 ) THEN
        SET l_outcome = 'DUPLICATE_GUID';
        SET @US3_LAST_ERROR = 'a buffer with this GUID exists';
        LEAVE body;
      END IF;
    END IF;

    SET l_last = 0;
    lock_components: LOOP
      SELECT MIN( component_id ) INTO l_id FROM s1_bup WHERE component_id > l_last;
      IF ( l_id IS NULL ) THEN
        LEAVE lock_components;
      END IF;
      SELECT COUNT(*) INTO l_count FROM bufferComponent WHERE bufferComponentID = l_id LOCK IN SHARE MODE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'COMPONENT_NOT_FOUND';
        SET @US3_LAST_ERROR = 'a buffer component no longer exists';
        LEAVE body;
      END IF;
      SET l_last = l_id;
    END LOOP lock_components;

    -- ---- Authority, after the locks ----
    SET @s1_stage = 'authority';
    IF ( l_create = 1 ) THEN
      SELECT COUNT(*) INTO l_count FROM people WHERE personID = l_owner;
      -- As new_buffer, any verified caller may name any existing person as owner
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'the owner does not exist';
        LEAVE body;
      END IF;
    ELSE
      IF ( verify_buffer_permission( p_personGUID, p_credential, l_buffer_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SELECT COUNT(*) INTO l_count FROM bufferPerson
      WHERE  bufferID = l_buffer_id AND personID = l_owner FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET @US3_LAST_ERROR = 'owner_id is not the buffer''s owner';
        LEAVE body;
      END IF;
      IF ( l_cur_rev <> p_expected_revision ) THEN
        SET l_outcome = 'STALE_REVISION';
        SET @US3_LAST_ERROR = 'the buffer changed since expected_revision';
        LEAVE body;
      END IF;
    END IF;

    -- Removals must name components the buffer holds
    IF ( l_rm_count > 0 ) THEN
      SELECT COUNT(*) INTO l_count FROM s1_brm r JOIN bufferLink l
        ON l.bufferComponentID = r.component_id AND l.bufferID = l_buffer_id;
      IF ( l_count <> l_rm_count ) THEN
        SET @US3_LAST_ERROR = 'a removed component is not in the buffer';
        LEAVE body;
      END IF;
    END IF;

    -- ---- Writes ----
    IF ( l_create = 1 ) THEN
      SET @s1_stage = 'create_root';
      INSERT INTO buffer SET
        bufferGUID      = l_buffer_guid,
        description     = f_desc,
        compressibility = f_comp,
        pH              = f_ph,
        density         = f_dens,
        viscosity       = f_visc,
        manual          = f_manual;
      SET l_buffer_id = LAST_INSERT_ID();

      SET @s1_stage = 'link_owner';
      INSERT INTO bufferPerson SET bufferID = l_buffer_id, personID = l_owner, private = f_private;
    ELSEIF ( f_private_set = 1 ) THEN
      SET @s1_stage = 'set_private';
      UPDATE bufferPerson SET private = f_private
      WHERE  bufferID = l_buffer_id AND NOT ( private <=> f_private );
    END IF;

    SET @s1_stage = 'remove_links';
    DELETE l FROM bufferLink l JOIN s1_brm r ON r.component_id = l.bufferComponentID
    WHERE  l.bufferID = l_buffer_id;

    -- Upserts: a row is written only if it is new or its stored concentration differs
    SET @s1_stage = 'upsert_links';
    SET l_last = 0;
    upserts: LOOP
      SELECT MIN( component_id ) INTO l_id FROM s1_bup WHERE component_id > l_last;
      IF ( l_id IS NULL ) THEN
        LEAVE upserts;
      END IF;
      SELECT conc_val INTO l_value FROM s1_bup WHERE component_id = l_id;
      SET l_conc = l_value;
      SELECT COUNT(*) INTO l_count FROM bufferLink
      WHERE  bufferID = l_buffer_id AND bufferComponentID = l_id FOR UPDATE;
      IF ( l_count = 0 ) THEN
        INSERT INTO bufferLink SET bufferID = l_buffer_id, bufferComponentID = l_id, concentration = l_conc;
      ELSE
        SELECT COUNT(*) INTO l_count FROM bufferLink
        WHERE  bufferID = l_buffer_id AND bufferComponentID = l_id AND concentration <=> l_conc;
        IF ( l_count = 0 ) THEN
          UPDATE bufferLink SET concentration = l_conc
          WHERE  bufferID = l_buffer_id AND bufferComponentID = l_id;
        END IF;
      END IF;
      SET l_last = l_id;
    END LOOP upserts;

    -- One write to the root last: its revision then follows every child change
    SET @s1_stage = 'touch_root';
    UPDATE buffer SET
      description     = IF( f_desc_set   = 1, f_desc,   description     ),
      compressibility = IF( f_comp_set   = 1, f_comp,   compressibility ),
      pH              = IF( f_ph_set     = 1, f_ph,     pH              ),
      density         = IF( f_dens_set   = 1, f_dens,   density         ),
      viscosity       = IF( f_visc_set   = 1, f_visc,   viscosity       ),
      manual          = IF( f_manual_set = 1, f_manual, manual          )
    WHERE bufferID = l_buffer_id;

    SELECT rowVersion INTO l_revision FROM buffer WHERE bufferID = l_buffer_id FOR UPDATE;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'buffer', 'id', l_buffer_id ) ),
      receipt = JSON_OBJECT( 'buffer_id', l_buffer_id, 'buffer_guid', l_buffer_guid,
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
      RELEASE SAVEPOINT s1_buffer_save;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT s1_buffer_save;
      RELEASE SAVEPOINT s1_buffer_save;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  DROP TEMPORARY TABLE IF EXISTS s1_bup;
  DROP TEMPORARY TABLE IF EXISTS s1_brm;
  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_buffer_id   = NULL;
    SET l_buffer_guid = NULL;
    SET l_revision    = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_buffer_id AS buffer_id, l_buffer_guid AS buffer_guid,
         l_revision AS revision;

END$$

-- Saves one buffer, its owner association and component concentrations in one transaction.
-- Refused inside an open transaction; use save_buffer_in_import there.
DROP PROCEDURE IF EXISTS save_buffer$$
CREATE PROCEDURE save_buffer( p_person_guid       CHAR(36),
                              p_credential        VARCHAR(80),
                              p_contract_version  INT UNSIGNED,
                              p_request_key       CHAR(36),
                              p_expected_revision BIGINT UNSIGNED,
                              p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL buffer_save_core( 'standalone', p_person_guid, p_credential, p_contract_version,
                         p_request_key, p_expected_revision, p_payload );
END$$

-- The same save inside the caller's open transaction. It never commits; a SAVED result
-- stands only if the caller commits, and any other outcome means the caller should roll back.
DROP PROCEDURE IF EXISTS save_buffer_in_import$$
CREATE PROCEDURE save_buffer_in_import( p_person_guid       CHAR(36),
                                        p_credential        VARCHAR(80),
                                        p_contract_version  INT UNSIGNED,
                                        p_request_key       CHAR(36),
                                        p_expected_revision BIGINT UNSIGNED,
                                        p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL buffer_save_core( 'import', p_person_guid, p_credential, p_contract_version,
                         p_request_key, p_expected_revision, p_payload );
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS buffer_save_capabilities$$
CREATE PROCEDURE buffer_save_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'save_buffer' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'save_buffer_in_import', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision of one buffer, for the caller to pass as expected_revision. Same access as get_buffer_info.
DROP PROCEDURE IF EXISTS get_buffer_revision$$
CREATE PROCEDURE get_buffer_revision( p_person_guid CHAR(36),
                                     p_credential  VARCHAR(80),
                                     p_buffer_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_allowed    INT DEFAULT 0;
  DECLARE l_private    TINYINT DEFAULT 1;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_user( p_person_guid, p_credential );
  IF ( l_status = @OK AND ( SELECT COUNT(*) FROM buffer WHERE bufferID = p_buffer_id ) > 0 ) THEN
    SELECT private INTO l_private FROM bufferPerson WHERE bufferID = p_buffer_id;
    IF ( verify_buffer_permission( p_person_guid, p_credential, p_buffer_id ) = @OK OR NOT l_private ) THEN
      SET l_allowed = 1;
    END IF;
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSEIF ( ( SELECT COUNT(*) FROM buffer WHERE bufferID = p_buffer_id ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSEIF ( l_allowed = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSE
    SELECT 'OK' AS outcome, rowVersion AS revision FROM buffer WHERE bufferID = p_buffer_id;
  END IF;
END$$

DELIMITER ;
