--
-- us3_analyte_save_procs.sql
--
-- Atomic analyte save, contract version 1.
--   save_analyte             standalone entry: owns the transaction
--   save_analyte_in_import   entry for a caller that already holds a transaction
--   analyte_save_capabilities supported operation and version pairs
--   analyte_save_core        shared body; not for application grants
-- The aggregate is the analyte row (including its nucleotide columns), its owner link and its
-- extinction profile, the three things the desktop writes in one analyte save.
-- The legacy spectrum table and imageAnalyte are not written by the desktop and are not touched.
-- Run as us3admin, after us3_analyte_procs.sql
--

DELIMITER $$

-- Shared body of both save entries. p_mode is 'standalone' or 'import'.
-- It verifies the caller itself, so a grant on it would still not skip authentication.
--
-- Returns one row: outcome, analyte_id, analyte_guid, revision. The ID, GUID and revision are
-- NULL unless the outcome is SAVED or REPLAYED. The detail of a refusal is left in @US3_LAST_ERROR.
--   SAVED                  the aggregate was written (in import mode, until the caller commits)
--   REPLAYED               the same request was saved before; the original result is returned
--   TRANSACTION_ACTIVE     standalone entry called inside a transaction; nothing was done
--   TRANSACTION_REQUIRED   import entry called outside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or no authority over the target
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   INVALID_PAYLOAD        malformed request, duplicate wavelengths, values the columns cannot hold
--   NOT_FOUND              edit target does not exist
--   DUPLICATE_GUID         create with the GUID of an existing analyte
--   STALE_REVISION         the analyte changed since expected_revision
--   KEY_CONFLICT           request key reused with other contents or by another person
--   WRITE_FAILED           a database error; the changes of this save were rolled back
--   TRANSACTION_LOST       import mode only: the database ended the caller's whole transaction
--                          (a deadlock), so the importer must restart the entire import
DROP PROCEDURE IF EXISTS analyte_save_core$$
CREATE PROCEDURE analyte_save_core( p_mode              VARCHAR(10),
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
  DECLARE l_analyte_id   INT DEFAULT NULL;
  DECLARE l_analyte_guid CHAR(36) DEFAULT NULL;
  DECLARE l_revision     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_owner        INT;
  DECLARE l_fields       LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_ext          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_item         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_text         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_xml          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_type         VARCHAR(16);
  DECLARE l_n            INT;
  DECLARE l_i            INT;
  DECLARE l_count        INT;
  DECLARE l_dup          TINYINT DEFAULT 0;
  DECLARE l_bad          TINYINT DEFAULT 0;
  DECLARE l_id           INT;
  DECLARE l_pid          INT;
  DECLARE l_cur_rev      BIGINT UNSIGNED;
  DECLARE l_value        DOUBLE;
  DECLARE l_wl           DOUBLE;
  DECLARE l_last_wl      DOUBLE;
  DECLARE l_name         VARCHAR(20);
  DECLARE l_path         VARCHAR(40);
  DECLARE l_tok          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_rec_kind     VARCHAR(64);
  DECLARE l_rec_actor    INT;
  DECLARE l_rec_sha      CHAR(64);
  DECLARE l_rec_receipt  TEXT;
  DECLARE l_intent       VARCHAR(8);
  DECLARE l_t            VARCHAR(40);
  DECLARE l_t2           VARCHAR(40);
  DECLARE l_pending      VARCHAR(32) DEFAULT NULL;
  DECLARE l_pending_msg  VARCHAR(100) DEFAULT NULL;
  DECLARE l_ex_count     INT DEFAULT 0;
  DECLARE l_ex_set       TINYINT DEFAULT 0;

  -- Field edits: *_set says whether the payload carries the field
  DECLARE f_type_set     TINYINT DEFAULT 0;
  DECLARE f_type         VARCHAR(16);
  DECLARE f_seq_set      TINYINT DEFAULT 0;
  DECLARE f_seq          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE f_desc_set     TINYINT DEFAULT 0;
  DECLARE f_desc         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE f_spec_set     TINYINT DEFAULT 0;
  DECLARE f_spec         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE f_vbar_set     TINYINT DEFAULT 0;
  DECLARE f_vbar         FLOAT;
  DECLARE f_mw_set       TINYINT DEFAULT 0;
  DECLARE f_mw           FLOAT;
  DECLARE f_na_set       TINYINT DEFAULT 0;
  DECLARE f_na           DOUBLE;
  DECLARE f_k_set        TINYINT DEFAULT 0;
  DECLARE f_k            DOUBLE;
  DECLARE f_li_set       TINYINT DEFAULT 0;
  DECLARE f_li           DOUBLE;
  DECLARE f_mg_set       TINYINT DEFAULT 0;
  DECLARE f_mg           DOUBLE;
  DECLARE f_ca_set       TINYINT DEFAULT 0;
  DECLARE f_ca           DOUBLE;
  DECLARE f_grad_set     TINYINT DEFAULT 0;
  DECLARE f_grad         TINYINT;
  DECLARE f_ds_set       TINYINT DEFAULT 0;
  DECLARE f_ds           TINYINT;
  DECLARE f_comp_set     TINYINT DEFAULT 0;
  DECLARE f_comp         TINYINT;
  DECLARE f_3p_set       TINYINT DEFAULT 0;
  DECLARE f_3p           TINYINT;
  DECLARE f_5p_set       TINYINT DEFAULT 0;
  DECLARE f_5p           TINYINT;
  -- Canonical tokens: '~' not carried, 'Z' null, 'S' text, 'N' decimal text, 'B' flag
  DECLARE t_type         LONGTEXT CHARACTER SET utf8mb4 DEFAULT '~';
  DECLARE t_seq          LONGTEXT CHARACTER SET utf8mb4 DEFAULT '~';
  DECLARE t_desc         LONGTEXT CHARACTER SET utf8mb4 DEFAULT '~';
  DECLARE t_spec         LONGTEXT CHARACTER SET utf8mb4 DEFAULT '~';
  DECLARE t_vbar         VARCHAR(60) DEFAULT '~';
  DECLARE t_mw           VARCHAR(60) DEFAULT '~';
  DECLARE t_na           VARCHAR(60) DEFAULT '~';
  DECLARE t_k            VARCHAR(60) DEFAULT '~';
  DECLARE t_li           VARCHAR(60) DEFAULT '~';
  DECLARE t_mg           VARCHAR(60) DEFAULT '~';
  DECLARE t_ca           VARCHAR(60) DEFAULT '~';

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
    DROP TEMPORARY TABLE IF EXISTS s1_aex;
    IF l_sp = 1 THEN
      IF l_errno = 1213 THEN
        SET l_lost = 1;
      ELSE
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
          ROLLBACK TO SAVEPOINT s1_analyte_save;
        END;
      END IF;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS analyte_id,
           NULL AS analyte_guid, NULL AS revision;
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
    SET @US3_LAST_ERROR = 'save_analyte cannot run inside a transaction; use save_analyte_in_import';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS analyte_id, NULL AS analyte_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode = 'import' AND l_in_txn = 0 ) THEN
    SET @US3_LAST_ERROR = 'save_analyte_in_import needs the caller''s open transaction';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_REQUIRED' AS outcome, NULL AS analyte_id, NULL AS analyte_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode NOT IN ( 'standalone', 'import' ) ) THEN
    SET @s1_stage = NULL;
    SELECT 'INVALID_PAYLOAD' AS outcome, NULL AS analyte_id, NULL AS analyte_guid, NULL AS revision;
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
         JSON_CONTAINS_PATH( p_payload, 'all', '$.intent', '$.analyte_guid', '$.owner_id',
                             '$.fields', '$.extinction' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly intent, analyte_guid, owner_id, fields and extinction';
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

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.analyte_guid' ) ) <> 'STRING' OR
         JSON_VALUE( p_payload, '$.analyte_guid' ) NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'analyte_guid must be a GUID';
      LEAVE body;
    END IF;
    SET l_analyte_guid = LOWER( JSON_VALUE( p_payload, '$.analyte_guid' ) );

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
    SET f_type_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.type' );
    SET f_seq_set  = JSON_CONTAINS_PATH( l_fields, 'one', '$.sequence' );
    SET f_desc_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.description' );
    SET f_spec_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.spectrum' );
    SET f_vbar_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.vbar' );
    SET f_mw_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.molecular_weight' );
    SET f_na_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.sodium' );
    SET f_k_set    = JSON_CONTAINS_PATH( l_fields, 'one', '$.potassium' );
    SET f_li_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.lithium' );
    SET f_mg_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.magnesium' );
    SET f_ca_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.calcium' );
    SET f_grad_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.gradient_forming' );
    SET f_ds_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.double_stranded' );
    SET f_comp_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.complement' );
    SET f_3p_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.three_prime' );
    SET f_5p_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.five_prime' );
    SET l_count = f_type_set + f_seq_set + f_desc_set + f_spec_set + f_vbar_set + f_mw_set + f_na_set + f_k_set +
                  f_li_set + f_mg_set + f_ca_set + f_grad_set + f_ds_set + f_comp_set + f_3p_set + f_5p_set;
    IF ( JSON_LENGTH( l_fields ) <> l_count ) THEN
      SET @US3_LAST_ERROR = 'fields holds an unknown or repeated member';
      LEAVE body;
    END IF;
    -- The desktop supplies these six on every save; the nucleotide columns and spectrum are optional
    IF ( l_create = 1 AND f_type_set + f_seq_set + f_desc_set + f_vbar_set + f_mw_set + f_grad_set <> 6 ) THEN
      SET @US3_LAST_ERROR = 'a create supplies type, sequence, description, vbar, molecular_weight and gradient_forming';
      LEAVE body;
    END IF;

    -- Text columns: a string or null, at most what a TEXT column holds (65535 bytes)
    SET l_i = 0;
    texts: WHILE l_i < 4 DO
      SET l_name = ELT( l_i + 1, 'sequence', 'description', 'spectrum', 'type' );
      SET l_path = CONCAT( '$.', l_name );
      IF ( JSON_CONTAINS_PATH( l_fields, 'one', l_path ) = 1 ) THEN
        SET l_type = JSON_TYPE( JSON_EXTRACT( l_fields, l_path ) );
        IF ( l_i = 3 ) THEN
          IF ( l_type <> 'STRING' OR JSON_VALUE( l_fields, l_path ) COLLATE utf8mb4_bin
               NOT IN ( 'DNA', 'RNA', 'Protein', 'Other' ) ) THEN
            SET @US3_LAST_ERROR = 'type must be DNA, RNA, Protein or Other';
            LEAVE body;
          END IF;
          SET f_type = JSON_VALUE( l_fields, l_path );
          SET t_type = CONCAT( 'S', JSON_QUOTE( f_type ) );
        ELSE
          IF ( l_type = 'NULL' ) THEN
            SET l_text = NULL;
            SET l_tok  = 'Z';
          ELSEIF ( l_type = 'STRING' ) THEN
            SET l_text = JSON_VALUE( l_fields, l_path );
            IF ( OCTET_LENGTH( l_text ) > 65535 ) THEN
              SET @US3_LAST_ERROR = CONCAT( l_name, ' is longer than a TEXT column holds' );
              LEAVE body;
            END IF;
            SET l_tok = CONCAT( 'S', JSON_QUOTE( l_text ) );
          ELSE
            SET @US3_LAST_ERROR = CONCAT( l_name, ' must be text or null' );
            LEAVE body;
          END IF;
          CASE l_i
            WHEN 0 THEN SET f_seq  = l_text, t_seq  = l_tok;
            WHEN 1 THEN SET f_desc = l_text, t_desc = l_tok;
            ELSE        SET f_spec = l_text, t_spec = l_tok;
          END CASE;
        END IF;
      END IF;
      SET l_i = l_i + 1;
    END WHILE texts;

    -- Numeric columns: decimal text as the shared builder formats it, or null to clear.
    -- Stored as given; the column type is the only limit. Indexes 0 and 1 are FLOAT, the rest DOUBLE.
    SET l_i = 0;
    props: WHILE l_i < 7 DO
      SET l_name = ELT( l_i + 1, 'vbar', 'molecular_weight', 'sodium', 'potassium', 'lithium', 'magnesium', 'calcium' );
      SET l_path = CONCAT( '$.', l_name );
      IF ( JSON_CONTAINS_PATH( l_fields, 'one', l_path ) = 1 ) THEN
        SET l_type = JSON_TYPE( JSON_EXTRACT( l_fields, l_path ) );
        SET l_value = NULL;
        IF ( l_type = 'NULL' ) THEN
          SET l_t = 'Z';
        ELSEIF ( l_type = 'STRING' AND CHAR_LENGTH( JSON_VALUE( l_fields, l_path ) ) <= 40 AND
                 JSON_VALUE( l_fields, l_path ) REGEXP
                 '^[-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' ) THEN
          SET l_text  = JSON_VALUE( l_fields, l_path );
          SET l_bad   = 0;
          BEGIN
            DECLARE CONTINUE HANDLER FOR 1292, 1264 SET l_bad = 1;
            SET l_value = l_text + 0e0;
          END;
          IF ( l_bad = 1 OR ( l_i < 2 AND ABS( l_value ) > 3.4028234663852886e38 ) OR
               ( l_i >= 2 AND ABS( l_value ) >= 1.7976931348623157e308 ) ) THEN
            SET @US3_LAST_ERROR = CONCAT( l_name, IF( l_i < 2, ' is beyond the FLOAT range', ' is beyond the DOUBLE range' ) );
            LEAVE body;
          END IF;
          SET l_t = CONCAT( 'N', l_text );
        ELSE
          SET @US3_LAST_ERROR = CONCAT( l_name, ' must be decimal text or null' );
          LEAVE body;
        END IF;
        CASE l_i
          WHEN 0 THEN SET f_vbar = l_value, t_vbar = l_t;
          WHEN 1 THEN SET f_mw   = l_value, t_mw   = l_t;
          WHEN 2 THEN SET f_na   = l_value, t_na   = l_t;
          WHEN 3 THEN SET f_k    = l_value, t_k    = l_t;
          WHEN 4 THEN SET f_li   = l_value, t_li   = l_t;
          WHEN 5 THEN SET f_mg   = l_value, t_mg   = l_t;
          ELSE        SET f_ca   = l_value, t_ca   = l_t;
        END CASE;
      END IF;
      SET l_i = l_i + 1;
    END WHILE props;

    -- Flags: 0 or 1
    SET l_i = 0;
    flags: WHILE l_i < 5 DO
      SET l_name = ELT( l_i + 1, 'gradient_forming', 'double_stranded', 'complement', 'three_prime', 'five_prime' );
      SET l_path = CONCAT( '$.', l_name );
      IF ( JSON_CONTAINS_PATH( l_fields, 'one', l_path ) = 1 ) THEN
        IF ( JSON_TYPE( JSON_EXTRACT( l_fields, l_path ) ) <> 'INTEGER' OR
             JSON_VALUE( l_fields, l_path ) NOT IN ( '0', '1' ) ) THEN
          SET @US3_LAST_ERROR = CONCAT( l_name, ' must be 0 or 1' );
          LEAVE body;
        END IF;
        CASE l_i
          WHEN 0 THEN SET f_grad = JSON_VALUE( l_fields, l_path );
          WHEN 1 THEN SET f_ds   = JSON_VALUE( l_fields, l_path );
          WHEN 2 THEN SET f_comp = JSON_VALUE( l_fields, l_path );
          WHEN 3 THEN SET f_3p   = JSON_VALUE( l_fields, l_path );
          ELSE        SET f_5p   = JSON_VALUE( l_fields, l_path );
        END CASE;
      END IF;
      SET l_i = l_i + 1;
    END WHILE flags;

    -- extinction: null leaves the stored profile alone; otherwise the whole profile is replaced by
    -- the listed wavelength and value pairs, as the desktop replaces it. Valid for any analyte type.
    DROP TEMPORARY TABLE IF EXISTS s1_aex;
    CREATE TEMPORARY TABLE s1_aex ( wl DOUBLE NOT NULL, wl_txt VARCHAR(40) NOT NULL, val_txt VARCHAR(40) NOT NULL,
                                    PRIMARY KEY ( wl ) ) ENGINE = MEMORY;

    SET l_ext = JSON_EXTRACT( p_payload, '$.extinction' );
    IF ( JSON_TYPE( l_ext ) <> 'NULL' ) THEN
      SET l_ex_set = 1;
      IF ( JSON_TYPE( l_ext ) <> 'ARRAY' OR JSON_LENGTH( l_ext ) < 1 ) THEN
        SET @US3_LAST_ERROR = 'extinction must be null or a non-empty array of wavelength and value pairs';
        LEAVE body;
      END IF;
      SET l_n = JSON_LENGTH( l_ext );
      SET l_i = 0;
      WHILE l_i < l_n DO
        SET l_item = JSON_EXTRACT( l_ext, CONCAT( '$[', l_i, ']' ) );
        IF ( JSON_TYPE( l_item ) <> 'OBJECT' OR JSON_LENGTH( l_item ) <> 2 OR
             JSON_CONTAINS_PATH( l_item, 'all', '$.wavelength', '$.value' ) = 0 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'extinction entry ', l_i, ' must hold exactly wavelength and value' );
          LEAVE body;
        END IF;
        IF ( JSON_TYPE( JSON_EXTRACT( l_item, '$.wavelength' ) ) <> 'STRING' OR
             CHAR_LENGTH( JSON_VALUE( l_item, '$.wavelength' ) ) > 40 OR
             JSON_VALUE( l_item, '$.wavelength' ) NOT REGEXP
             '^[-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' OR
             JSON_TYPE( JSON_EXTRACT( l_item, '$.value' ) ) <> 'STRING' OR
             CHAR_LENGTH( JSON_VALUE( l_item, '$.value' ) ) > 40 OR
             JSON_VALUE( l_item, '$.value' ) NOT REGEXP
             '^[-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'extinction entry ', l_i, ' wavelength and value must be decimal text' );
          LEAVE body;
        END IF;
        SET l_t  = JSON_VALUE( l_item, '$.wavelength' );
        SET l_t2 = JSON_VALUE( l_item, '$.value' );
        SET l_bad = 0;
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1292, 1264 SET l_bad = 1;
          SET l_wl    = l_t + 0e0;
          SET l_value = l_t2 + 0e0;
        END;
        IF ( l_bad = 1 OR ABS( l_wl ) >= 1.7976931348623157e308 OR ABS( l_value ) >= 1.7976931348623157e308 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'extinction entry ', l_i, ' is beyond the DOUBLE range' );
          LEAVE body;
        END IF;
        SET l_dup = 0;
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
          INSERT INTO s1_aex ( wl, wl_txt, val_txt ) VALUES ( l_wl, l_t, l_t2 );
        END;
        IF ( l_dup = 1 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'extinction entry ', l_i, ' repeats a wavelength' );
          LEAVE body;
        END IF;
        SET l_i = l_i + 1;
      END WHILE;
    END IF;
    SELECT COUNT(*) INTO l_ex_count FROM s1_aex;

    IF ( l_create = 0 AND l_count = 0 AND l_ex_set = 0 ) THEN
      SET @US3_LAST_ERROR = 'the edit changes nothing';
      LEAVE body;
    END IF;

    -- Canonical form of the intent, including the target and the expected revision.
    -- The extinction pairs are sorted, so the order a caller lists them in does not matter.
    SET l_canon = CONCAT_WS( '|', 'analyte.save', p_contract_version, l_intent, l_analyte_guid,
                             COALESCE( p_expected_revision, '-' ), l_owner, t_type, t_seq, t_desc, t_spec,
                             t_vbar, t_mw, t_na, t_k, t_li, t_mg, t_ca,
                             IF( f_grad_set = 1, CONCAT( 'B', f_grad ), '~' ),
                             IF( f_ds_set   = 1, CONCAT( 'B', f_ds   ), '~' ),
                             IF( f_comp_set = 1, CONCAT( 'B', f_comp ), '~' ),
                             IF( f_3p_set   = 1, CONCAT( 'B', f_3p   ), '~' ),
                             IF( f_5p_set   = 1, CONCAT( 'B', f_5p   ), '~' ),
                             IF( l_ex_set = 1, 'X', '~' ) );
    SET l_sha = SHA2( l_canon, 256 );
    -- The sorted pairs are folded in one entry at a time, so the digest covers every entry
    -- whatever the session's group_concat_max_len is
    SET l_last_wl = -1.7976931348623157e308;
    fold_ex: LOOP
      SELECT MIN( wl ) INTO l_wl FROM s1_aex WHERE wl > l_last_wl;
      IF ( l_wl IS NULL ) THEN
        LEAVE fold_ex;
      END IF;
      SELECT wl_txt, val_txt INTO l_t, l_t2 FROM s1_aex WHERE wl = l_wl;
      SET l_sha = SHA2( CONCAT( l_sha, '|E|', l_t, '=', l_t2 ), 256 );
      SET l_last_wl = l_wl;
    END LOOP fold_ex;

    -- ---- Resolve references (re-checked under lock below) ----
    -- A refusal here is held back until the request key is claimed: a retry of a request that
    -- already committed must return its original result even if the state has moved on since.
    SET @s1_stage = 'resolve';
    resolve: BEGIN
      SELECT COUNT(*) INTO l_count FROM analyte WHERE analyteGUID = l_analyte_guid;
      IF ( l_create = 1 ) THEN
        IF ( l_count > 0 ) THEN
          SET l_pending = 'DUPLICATE_GUID';
          SET l_pending_msg = 'an analyte with this GUID exists';
          LEAVE resolve;
        END IF;
      ELSE
        IF ( l_count = 0 ) THEN
          SET l_pending = 'NOT_FOUND';
          SET l_pending_msg = 'the analyte does not exist';
          LEAVE resolve;
        END IF;
        SELECT analyteID INTO l_analyte_id FROM analyte WHERE analyteGUID = l_analyte_guid;
      END IF;
    END resolve;

    -- ---- The unit of work ----
    SET @s1_stage = 'begin';
    IF ( p_mode = 'standalone' ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT s1_analyte_save;
      SET l_sp = 1;
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @s1_stage = 'claim';
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'analyte.save', '[]', l_actor, l_actor,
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

      IF ( l_rec_kind <> 'analyte.save' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;

      SET l_id = JSON_VALUE( l_rec_receipt, '$.analyte_id' );
      SELECT COUNT(*) INTO l_count FROM analyte WHERE analyteID = l_id;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the saved analyte no longer exists';
        LEAVE body;
      END IF;
      -- Present authority is checked before the earlier result is disclosed
      IF ( verify_analyte_permission( p_personGUID, p_credential, l_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SET l_analyte_id   = l_id;
      SET l_analyte_guid = JSON_VALUE( l_rec_receipt, '$.analyte_guid' );
      SET l_revision     = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome      = 'REPLAYED';
      LEAVE body;
    END IF;

    IF ( l_pending IS NOT NULL ) THEN
      SET l_outcome = l_pending;
      SET @US3_LAST_ERROR = l_pending_msg;
      LEAVE body;
    END IF;

    -- Lock the analyte first, as the solution save and the delete do (buffer, analytes, solution)
    SET @s1_stage = 'lock';
    IF ( l_create = 0 ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   analyte WHERE analyteID = l_analyte_id AND analyteGUID = l_analyte_guid FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the analyte no longer exists';
        LEAVE body;
      END IF;
    ELSE
      SELECT COUNT(*) INTO l_count FROM analyte WHERE analyteGUID = l_analyte_guid FOR UPDATE;
      IF ( l_count > 0 ) THEN
        SET l_outcome = 'DUPLICATE_GUID';
        SET @US3_LAST_ERROR = 'an analyte with this GUID exists';
        LEAVE body;
      END IF;
    END IF;

    -- ---- Authority, after the lock ----
    SET @s1_stage = 'authority';
    IF ( l_create = 1 ) THEN
      SELECT COUNT(*) INTO l_count FROM people WHERE personID = l_owner;
      -- As new_analyte, any verified caller may name any existing person as owner
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'the owner does not exist';
        LEAVE body;
      END IF;
    ELSE
      IF ( verify_analyte_permission( p_personGUID, p_credential, l_analyte_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SELECT COUNT(*) INTO l_count FROM analytePerson
      WHERE  analyteID = l_analyte_id AND personID = l_owner FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET @US3_LAST_ERROR = 'owner_id is not the analyte''s owner';
        LEAVE body;
      END IF;
      IF ( l_cur_rev <> p_expected_revision ) THEN
        SET l_outcome = 'STALE_REVISION';
        SET @US3_LAST_ERROR = 'the analyte changed since expected_revision';
        LEAVE body;
      END IF;
    END IF;

    -- ---- Writes ----
    -- Columns the payload does not carry on a create take the table's defaults, as new_analyte leaves them
    IF ( l_create = 1 ) THEN
      SET @s1_stage = 'create_root';
      INSERT INTO analyte SET
        analyteGUID     = l_analyte_guid,
        type            = f_type,
        sequence        = f_seq,
        vbar            = f_vbar,
        description     = f_desc,
        spectrum        = IF( f_spec_set = 1, f_spec, NULL ),
        molecularWeight = f_mw,
        gradientForming = f_grad,
        doubleStranded  = IF( f_ds_set   = 1, f_ds,   0   ),
        complement      = IF( f_comp_set = 1, f_comp, 0   ),
        _3prime         = IF( f_3p_set   = 1, f_3p,   0   ),
        _5prime         = IF( f_5p_set   = 1, f_5p,   0   ),
        sodium          = IF( f_na_set   = 1, f_na,   0.0 ),
        potassium       = IF( f_k_set    = 1, f_k,    0.0 ),
        lithium         = IF( f_li_set   = 1, f_li,   0.0 ),
        magnesium       = IF( f_mg_set   = 1, f_mg,   0.0 ),
        calcium         = IF( f_ca_set   = 1, f_ca,   0.0 );
      SET l_analyte_id = LAST_INSERT_ID();

      SET @s1_stage = 'link_owner';
      INSERT INTO analytePerson SET analyteID = l_analyte_id, personID = l_owner;
    END IF;

    -- The extinction profile is created or replaced; a stored row whose text is already the new one is not rewritten
    IF ( l_ex_set = 1 ) THEN
      SET @s1_stage = 'extinction';
      SET l_xml = CONCAT( '<?xml version="1.0"?>', CHAR( 10 ), '<!DOCTYPE US_EProfile>', CHAR( 10 ),
                          '<EProfileData version="1.0">', CHAR( 10 ),
                          '    <extinctionProfile componentID="', l_analyte_id,
                          '" componentType="Analyte" valueType="molarExtinction">', CHAR( 10 ) );
      SET l_last_wl = -1.7976931348623157e308;
      build_xml: LOOP
        SELECT MIN( wl ) INTO l_wl FROM s1_aex WHERE wl > l_last_wl;
        IF ( l_wl IS NULL ) THEN
          LEAVE build_xml;
        END IF;
        SELECT wl_txt, val_txt INTO l_t, l_t2 FROM s1_aex WHERE wl = l_wl;
        SET l_xml = CONCAT( l_xml, '        <extinction wavelength="', l_t, '" value="', l_t2, '"/>', CHAR( 10 ) );
        SET l_last_wl = l_wl;
      END LOOP build_xml;
      SET l_xml = CONCAT( l_xml, '    </extinctionProfile>', CHAR( 10 ), '</EProfileData>', CHAR( 10 ) );

      SELECT COUNT(*), MIN( profileID ) INTO l_count, l_pid
      FROM   extinctionProfile
      WHERE  componentID = l_analyte_id AND componentType = 'Analyte' FOR UPDATE;
      IF ( l_count = 0 ) THEN
        INSERT INTO extinctionProfile SET componentID = l_analyte_id, componentType = 'Analyte',
                                          valueType = 'molarExtinction', xml = l_xml;
      ELSE
        SELECT COUNT(*) INTO l_count FROM extinctionProfile
        WHERE  profileID = l_pid AND valueType = 'molarExtinction' AND xml <=> l_xml;
        IF ( l_count = 0 ) THEN
          UPDATE extinctionProfile SET valueType = 'molarExtinction', xml = l_xml WHERE profileID = l_pid;
        END IF;
      END IF;
    END IF;

    -- One write to the root last: its revision then follows every child change
    SET @s1_stage = 'touch_root';
    UPDATE analyte SET
      type            = IF( f_type_set = 1, f_type, type            ),
      sequence        = IF( f_seq_set  = 1, f_seq,  sequence        ),
      vbar            = IF( f_vbar_set = 1, f_vbar, vbar            ),
      description     = IF( f_desc_set = 1, f_desc, description     ),
      spectrum        = IF( f_spec_set = 1, f_spec, spectrum        ),
      molecularWeight = IF( f_mw_set   = 1, f_mw,   molecularWeight ),
      gradientForming = IF( f_grad_set = 1, f_grad, gradientForming ),
      doubleStranded  = IF( f_ds_set   = 1, f_ds,   doubleStranded  ),
      complement      = IF( f_comp_set = 1, f_comp, complement      ),
      _3prime         = IF( f_3p_set   = 1, f_3p,   _3prime         ),
      _5prime         = IF( f_5p_set   = 1, f_5p,   _5prime         ),
      sodium          = IF( f_na_set   = 1, f_na,   sodium          ),
      potassium       = IF( f_k_set    = 1, f_k,    potassium       ),
      lithium         = IF( f_li_set   = 1, f_li,   lithium         ),
      magnesium       = IF( f_mg_set   = 1, f_mg,   magnesium       ),
      calcium         = IF( f_ca_set   = 1, f_ca,   calcium         )
    WHERE analyteID = l_analyte_id;

    SELECT rowVersion INTO l_revision FROM analyte WHERE analyteID = l_analyte_id FOR UPDATE;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'analyte', 'id', l_analyte_id ) ),
      receipt = JSON_OBJECT( 'analyte_id', l_analyte_id, 'analyte_guid', l_analyte_guid,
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
      RELEASE SAVEPOINT s1_analyte_save;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT s1_analyte_save;
      RELEASE SAVEPOINT s1_analyte_save;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  DROP TEMPORARY TABLE IF EXISTS s1_aex;
  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_analyte_id   = NULL;
    SET l_analyte_guid = NULL;
    SET l_revision     = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_analyte_id AS analyte_id, l_analyte_guid AS analyte_guid,
         l_revision AS revision;

END$$

-- Saves one analyte, its owner association and extinction profile in one transaction.
-- Refused inside an open transaction; use save_analyte_in_import there.
DROP PROCEDURE IF EXISTS save_analyte$$
CREATE PROCEDURE save_analyte( p_person_guid       CHAR(36),
                               p_credential        VARCHAR(80),
                               p_contract_version  INT UNSIGNED,
                               p_request_key       CHAR(36),
                               p_expected_revision BIGINT UNSIGNED,
                               p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL analyte_save_core( 'standalone', p_person_guid, p_credential, p_contract_version,
                          p_request_key, p_expected_revision, p_payload );
END$$

-- The same save inside the caller's open transaction. It never commits; a SAVED result
-- stands only if the caller commits, and any other outcome means the caller should roll back.
DROP PROCEDURE IF EXISTS save_analyte_in_import$$
CREATE PROCEDURE save_analyte_in_import( p_person_guid       CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_expected_revision BIGINT UNSIGNED,
                                         p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL analyte_save_core( 'import', p_person_guid, p_credential, p_contract_version,
                          p_request_key, p_expected_revision, p_payload );
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS analyte_save_capabilities$$
CREATE PROCEDURE analyte_save_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'save_analyte' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'save_analyte_in_import', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision of one analyte, for the caller to pass as expected_revision. Same access as get_analyte_info.
DROP PROCEDURE IF EXISTS get_analyte_revision$$
CREATE PROCEDURE get_analyte_revision( p_person_guid CHAR(36),
                                     p_credential  VARCHAR(80),
                                     p_analyte_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_allowed    INT DEFAULT 0;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_user( p_person_guid, p_credential );
  IF ( l_status = @OK AND ( SELECT COUNT(*) FROM analyte WHERE analyteID = p_analyte_id ) > 0 ) THEN
    IF ( verify_analyte_permission( p_person_guid, p_credential, p_analyte_id ) = @OK ) THEN
      SET l_allowed = 1;
    END IF;
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSEIF ( ( SELECT COUNT(*) FROM analyte WHERE analyteID = p_analyte_id ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSEIF ( l_allowed = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSE
    SELECT 'OK' AS outcome, rowVersion AS revision FROM analyte WHERE analyteID = p_analyte_id;
  END IF;
END$$

DELIMITER ;
