-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- us3_model_save_procs.sql: atomic save of a model (with its owner link) and of a noise file, their revision reads and capabilities entry.
-- Run as us3admin after us3_model_procs.sql and us3_noise_procs.sql. Outcome names are listed in us3_procedures.sql.
-- A noise file is saved under its model's row: the model's revision is the noise file's revision.

DELIMITER $$

-- Shared body of save_model and save_noise (p_kind is 'model' or 'noise'); it verifies the caller itself and refuses any other kind.
-- Joins an open transaction through a savepoint and never commits it.
-- Returns outcome, model_id or noise_id, the GUID, revision (the model's, after the write).
-- Lock order: model row, then the noise row.
DROP PROCEDURE IF EXISTS model_save_core$$
CREATE PROCEDURE model_save_core( p_kind             VARCHAR(10),
                                  p_personGUID       CHAR(36),
                                  p_credential       VARCHAR(80),
                                  p_contract_version INT UNSIGNED,
                                  p_request_key      CHAR(36),
                                  p_expected_revision BIGINT UNSIGNED,
                                  p_payload          LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome      VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own          TINYINT DEFAULT 0;
  DECLARE l_sp           TINYINT DEFAULT 0;
  DECLARE l_prev_coord   INT;
  DECLARE l_prev_acting  INT;
  DECLARE l_actor        INT;
  DECLARE l_status       INT;
  DECLARE l_create       TINYINT;
  DECLARE l_intent       VARCHAR(8);
  DECLARE l_key          CHAR(36);
  DECLARE l_sha          CHAR(64);
  DECLARE l_kind         VARCHAR(32);
  DECLARE l_guid         CHAR(36) DEFAULT NULL;
  DECLARE l_id           INT DEFAULT NULL;
  DECLARE l_revision     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_cur_rev      BIGINT UNSIGNED;
  DECLARE l_count        INT;
  DECLARE l_text         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_desc         TEXT CHARACTER SET utf8mb4;
  DECLARE l_xml          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_variance     DOUBLE;
  DECLARE l_meniscus     DOUBLE;
  DECLARE l_variance_txt VARCHAR(64);
  DECLARE l_meniscus_txt VARCHAR(64);
  DECLARE l_edit_guid    VARCHAR(64);
  DECLARE l_edit_id      INT;
  DECLARE l_edit_in      INT;
  DECLARE l_rec_edit     INT DEFAULT NULL;
  DECLARE l_owner        INT;
  DECLARE l_noise_type   VARCHAR(16);
  DECLARE l_model_id     INT DEFAULT 0;
  DECLARE l_model_guid   CHAR(36);
  DECLARE l_model_in     INT;
  DECLARE l_model_guid_in VARCHAR(64);
  DECLARE l_gcount       INT;
  DECLARE l_icount       INT;
  DECLARE l_noise_model  INT;
  DECLARE l_dup          TINYINT DEFAULT 0;
  DECLARE l_rec_kind     VARCHAR(64);
  DECLARE l_rec_actor    INT;
  DECLARE l_rec_sha      CHAR(64);
  DECLARE l_rec_receipt  TEXT;

  -- On a database error, undo this call's writes to its savepoint; after a deadlock the transaction is gone (TRANSACTION_LOST).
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
    IF l_errno = 1213 THEN
      SET l_lost = 1;
    ELSEIF l_sp = 1 THEN
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
        ROLLBACK TO SAVEPOINT s1_model_save;
      END;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    IF p_kind = 'model' THEN
      SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS model_id, NULL AS model_guid, NULL AS revision;
    ELSE
      SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS noise_id, NULL AS noise_guid, NULL AS revision;
    END IF;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  -- Observation-only mirrors for tests; they carry no authority
  SET @s1_verified_actor = NULL;
  SET @s1_stage = 'entry';

  -- No lastLogin write (it would lock the person row inside the unit of work), and the session
  -- cannot supply the attributed person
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

    -- Validate the request, without reading any state
    SET @s1_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';
    SET l_kind = CONCAT( p_kind, '.save' );

    IF ( p_kind IS NULL OR BINARY p_kind NOT IN ( 'model', 'noise' ) ) THEN
      SET @US3_LAST_ERROR = 'unknown record type';
      LEAVE body;
    END IF;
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

    IF ( JSON_CONTAINS_PATH( p_payload, 'all', '$.intent' ) = 0 OR
         JSON_TYPE( JSON_EXTRACT( p_payload, '$.intent' ) ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'intent must be create or edit';
      LEAVE body;
    END IF;
    SET l_intent = LEFT( JSON_VALUE( p_payload, '$.intent' ), 8 );
    IF ( l_intent NOT IN ( 'create', 'edit' ) OR JSON_VALUE( p_payload, '$.intent' ) COLLATE utf8mb4_bin <> l_intent ) THEN
      SET @US3_LAST_ERROR = 'intent must be create or edit';
      LEAVE body;
    END IF;
    SET l_create = ( l_intent = 'create' );

    IF ( l_create = 1 AND p_expected_revision IS NOT NULL ) THEN
      SET @US3_LAST_ERROR = 'a create carries no expected_revision';
      LEAVE body;
    ELSEIF ( l_create = 0 AND p_expected_revision IS NULL ) THEN
      SET @US3_LAST_ERROR = 'an edit needs expected_revision';
      LEAVE body;
    END IF;

    -- Exactly the known members: any other member, or a repeated one, changes the count
    IF ( p_kind = 'model' ) THEN
      IF ( l_create = 1 AND ( JSON_LENGTH( p_payload ) <> 8 OR
           JSON_CONTAINS_PATH( p_payload, 'all', '$.intent', '$.model_guid', '$.owner_id', '$.edit_guid',
                               '$.description', '$.xml', '$.variance', '$.meniscus' ) = 0 ) ) THEN
        SET @US3_LAST_ERROR = 'a model create holds exactly intent, model_guid, owner_id, edit_guid, description, xml, variance and meniscus';
        LEAVE body;
      ELSEIF ( l_create = 0 AND ( JSON_LENGTH( p_payload ) <> 7 OR
           JSON_CONTAINS_PATH( p_payload, 'all', '$.intent', '$.model_guid', '$.edit_guid',
                               '$.description', '$.xml', '$.variance', '$.meniscus' ) = 0 ) ) THEN
        SET @US3_LAST_ERROR = 'a model edit holds exactly intent, model_guid, edit_guid, description, xml, variance and meniscus';
        LEAVE body;
      END IF;
    ELSE
      IF ( JSON_LENGTH( p_payload ) <> 8 OR
           JSON_CONTAINS_PATH( p_payload, 'all', '$.intent', '$.noise_guid', '$.model_id', '$.model_guid', '$.edit_id',
                               '$.noise_type', '$.description', '$.xml' ) = 0 ) THEN
        SET @US3_LAST_ERROR = 'payload must hold exactly intent, noise_guid, model_id, model_guid, edit_id, noise_type, description and xml';
        LEAVE body;
      END IF;
    END IF;

    SET l_text = CONCAT( '$.', p_kind, '_guid' );
    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, l_text ) ) <> 'STRING' OR
         JSON_VALUE( p_payload, l_text ) NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = CONCAT( p_kind, '_guid must be a GUID' );
      LEAVE body;
    END IF;
    SET l_guid = LOWER( JSON_VALUE( p_payload, l_text ) );

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.description' ) ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'description must be text';
      LEAVE body;
    END IF;
    SET l_desc = JSON_VALUE( p_payload, '$.description' );
    IF ( CHAR_LENGTH( l_desc ) > 160 ) THEN
      SET @US3_LAST_ERROR = 'description holds at most 160 characters';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.xml' ) ) <> 'STRING' ) THEN
      SET @US3_LAST_ERROR = 'xml must be text';
      LEAVE body;
    END IF;
    SET l_xml = JSON_VALUE( p_payload, '$.xml' );

    IF ( p_kind = 'model' ) THEN
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.edit_guid' ) ) <> 'STRING' ) THEN
        SET @US3_LAST_ERROR = 'edit_guid must be text';
        LEAVE body;
      END IF;
      SET l_edit_guid = JSON_VALUE( p_payload, '$.edit_guid' );
      IF ( CHAR_LENGTH( l_edit_guid ) > 36 ) THEN
        SET @US3_LAST_ERROR = 'edit_guid holds at most 36 characters';
        LEAVE body;
      END IF;
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.variance' ) ) NOT IN ( 'INTEGER', 'DOUBLE' ) OR
           JSON_TYPE( JSON_EXTRACT( p_payload, '$.meniscus' ) ) NOT IN ( 'INTEGER', 'DOUBLE' ) ) THEN
        SET @US3_LAST_ERROR = 'variance and meniscus must be numbers';
        LEAVE body;
      END IF;
      SET l_variance_txt = JSON_EXTRACT( p_payload, '$.variance' );
      SET l_meniscus_txt = JSON_EXTRACT( p_payload, '$.meniscus' );
      SET l_variance = l_variance_txt;
      SET l_meniscus = l_meniscus_txt;
      IF ( l_create = 1 ) THEN
        IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.owner_id' ) ) <> 'INTEGER' ) THEN
          SET @US3_LAST_ERROR = 'owner_id must be an integer';
          LEAVE body;
        END IF;
        SET l_owner = JSON_VALUE( p_payload, '$.owner_id' );
        IF ( l_owner IS NULL OR l_owner < 1 ) THEN
          SET @US3_LAST_ERROR = 'owner_id must be a person ID';
          LEAVE body;
        END IF;
      END IF;
      SET l_sha = SHA2( CONCAT_WS( '|', l_kind, p_contract_version, l_intent, l_guid, COALESCE( p_expected_revision, '-' ),
                                   COALESCE( l_owner, '-' ), JSON_QUOTE( l_edit_guid ), JSON_QUOTE( l_desc ),
                                   SHA2( l_xml, 256 ), l_variance_txt, l_meniscus_txt ), 256 );
    ELSE
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.model_id' ) ) <> 'INTEGER' OR
           JSON_TYPE( JSON_EXTRACT( p_payload, '$.edit_id' ) ) <> 'INTEGER' ) THEN
        SET @US3_LAST_ERROR = 'model_id and edit_id must be integers';
        LEAVE body;
      END IF;
      SET l_model_in = JSON_VALUE( p_payload, '$.model_id' );
      SET l_edit_in  = JSON_VALUE( p_payload, '$.edit_id' );
      IF ( l_model_in < 0 OR l_edit_in < 0 ) THEN
        SET @US3_LAST_ERROR = 'model_id and edit_id cannot be negative';
        LEAVE body;
      END IF;
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.model_guid' ) ) <> 'STRING' ) THEN
        SET @US3_LAST_ERROR = 'model_guid must be text';
        LEAVE body;
      END IF;
      SET l_model_guid_in = JSON_VALUE( p_payload, '$.model_guid' );
      IF ( CHAR_LENGTH( l_model_guid_in ) > 36 ) THEN
        SET @US3_LAST_ERROR = 'model_guid holds at most 36 characters';
        LEAVE body;
      END IF;
      IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.noise_type' ) ) <> 'STRING' OR
           JSON_VALUE( p_payload, '$.noise_type' ) COLLATE utf8mb4_bin NOT IN ( 'ri_noise', 'ti_noise' ) ) THEN
        SET @US3_LAST_ERROR = 'noise_type must be ri_noise or ti_noise';
        LEAVE body;
      END IF;
      SET l_noise_type = JSON_VALUE( p_payload, '$.noise_type' );
      SET l_sha = SHA2( CONCAT_WS( '|', l_kind, p_contract_version, l_intent, l_guid, COALESCE( p_expected_revision, '-' ),
                                   l_model_in, JSON_QUOTE( l_model_guid_in ), l_edit_in, l_noise_type, JSON_QUOTE( l_desc ),
                                   SHA2( l_xml, 256 ) ), 256 );
    END IF;

    -- Resolve references (re-checked under lock below), the way new_noise, update_noise and update_model do
    SET @s1_stage = 'resolve';
    IF ( p_kind = 'model' ) THEN
      SELECT COUNT(*), MAX( modelID ) INTO l_count, l_id FROM model WHERE modelGUID = l_guid;
      SET l_model_id = IF( l_count > 0, l_id, 0 );
      SET l_id = NULL;
    ELSE
      SELECT COUNT(*) INTO l_gcount FROM model WHERE modelGUID = l_model_guid_in;
      SELECT COUNT(*) INTO l_icount FROM model WHERE modelID = l_model_in;
      IF ( l_gcount = 1 ) THEN
        SELECT modelID, modelGUID INTO l_model_id, l_model_guid FROM model WHERE modelGUID = l_model_guid_in LIMIT 1;
      ELSEIF ( l_icount = 1 ) THEN
        SELECT modelID, modelGUID INTO l_model_id, l_model_guid FROM model WHERE modelID = l_model_in;
      ELSE
        SET l_model_id = 0;
      END IF;
    END IF;

    -- The unit of work
    SET @s1_stage = 'begin';
    IF ( @@in_transaction = 0 ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT s1_model_save;
      SET l_sp = 1;
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @s1_stage = 'claim';
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, l_kind, '[]', l_actor, l_actor,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      -- A committed earlier request. Read it fresh, whatever this transaction's snapshot.
      SET @s1_stage = 'replay';
      SET l_dup = 0;
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;

      IF ( l_rec_kind <> l_kind OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;

      SET l_id = JSON_VALUE( l_rec_receipt, '$.id' );
      IF ( p_kind = 'model' ) THEN
        SELECT COUNT(*) INTO l_count FROM model WHERE modelID = l_id;
        SET l_status = verify_model_permission( p_personGUID, p_credential, l_id );
      ELSE
        SELECT COUNT(*) INTO l_count FROM noise WHERE noiseID = l_id;
        SET l_status = verify_noise_permission( p_personGUID, p_credential, l_id );
      END IF;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the saved record no longer exists';
        LEAVE body;
      END IF;
      -- Present authority is checked before the earlier result is disclosed
      IF ( l_status <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SET l_guid     = JSON_VALUE( l_rec_receipt, '$.guid' );
      SET l_revision = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome  = 'REPLAYED';
      LEAVE body;
    END IF;

    -- Authority, as the legacy procedures check it. Only an administrator is told that a record does not exist;
    -- nothing is locked before this check.
    SET @s1_stage = 'authority';
    IF ( p_kind = 'model' AND l_create = 1 ) THEN
      -- new_model checks the caller and the GUID format only; the owner must be a person
      SELECT COUNT(*) INTO l_count FROM people WHERE personID = l_owner;
      IF ( l_count = 0 ) THEN
        SET @US3_LAST_ERROR = 'owner_id is not a person';
        LEAVE body;
      END IF;
      -- new_model also needs the write permission on the experiment of the edit it names
      SELECT COUNT(*), MAX( editedDataID ) INTO l_count, l_edit_id FROM editedData WHERE editGUID = l_edit_guid;
      IF ( l_count = 0 ) THEN
        SET l_edit_id = 1;
      END IF;
      IF ( us3_bound_write_ok( p_personGUID, p_credential, us3_edit_experiment( l_edit_id ) ) = 0 ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
    ELSE
      SET l_status = verify_model_permission( p_personGUID, p_credential, l_model_id );
      IF ( l_status = @NO_MODEL AND verify_userlevel( p_personGUID, p_credential, @US3_ADMIN ) = @OK ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the model does not exist';
        LEAVE body;
      ELSEIF ( l_status <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;

      IF ( p_kind = 'model' ) THEN
        -- update_model: the edit it names, else the stored one, and the model itself, must not be bound to an accepted run
        SELECT COUNT(*) INTO l_count FROM editedData WHERE editGUID = l_edit_guid;
        IF ( l_count = 0 ) THEN
          SELECT editedDataID INTO l_edit_id FROM model WHERE modelID = l_model_id;
        ELSE
          SELECT editedDataID INTO l_edit_id FROM editedData WHERE editGUID = l_edit_guid LIMIT 1;
        END IF;
        -- The stored edit is read here, not through us3_model_experiment, which would share-lock the model row before it is locked
        SELECT editedDataID INTO l_rec_edit FROM model WHERE modelID = l_model_id;
        IF ( us3_bound_write_ok( p_personGUID, p_credential, us3_edit_experiment( l_rec_edit ) ) = 0 OR
             us3_bound_write_ok( p_personGUID, p_credential, us3_edit_experiment( l_edit_id ) ) = 0 ) THEN
          SET l_outcome = 'NOT_PERMITTED';
          LEAVE body;
        END IF;
      ELSE
        -- new_noise and update_noise: an edit of another person's experiment is refused, not replaced by the unassigned edit
        IF ( verify_editData_permission( p_personGUID, p_credential, l_edit_in ) = @OK ) THEN
          SET l_edit_id = l_edit_in;
        ELSEIF ( @US3_LAST_ERRNO = @NOTPERMITTED ) THEN
          SET l_outcome = 'NOT_PERMITTED';
          LEAVE body;
        ELSE
          SET l_edit_id = 1;
        END IF;
        -- The edit and the model must not be bound to an accepted run, nor, on an edit, the noise file
        SELECT editedDataID INTO l_rec_edit FROM model WHERE modelID = l_model_id;
        IF ( us3_bound_write_ok( p_personGUID, p_credential, us3_edit_experiment( l_edit_id ) ) = 0 OR
             us3_bound_write_ok( p_personGUID, p_credential, us3_edit_experiment( l_rec_edit ) ) = 0 ) THEN
          SET l_outcome = 'NOT_PERMITTED';
          LEAVE body;
        END IF;
        IF ( l_create = 0 ) THEN
          SELECT COUNT(*), MAX( noiseID ), MAX( editedDataID ) INTO l_count, l_id, l_rec_edit FROM noise WHERE noiseGUID = l_guid;
          IF ( l_count > 0 AND
               ( verify_noise_permission( p_personGUID, p_credential, l_id ) <> @OK OR
                 us3_bound_write_ok( p_personGUID, p_credential, us3_edit_experiment( l_rec_edit ) ) = 0 ) ) THEN
            SET l_outcome = 'NOT_PERMITTED';
            LEAVE body;
          END IF;
          SET l_id = NULL;
        END IF;
      END IF;
    END IF;

    -- Lock the model, then check the revision
    SET @s1_stage = 'lock';
    IF ( l_model_id > 0 ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   model WHERE modelID = l_model_id FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the model no longer exists';
        LEAVE body;
      END IF;
    END IF;

    IF ( p_kind = 'noise' AND l_create = 0 ) THEN
      SELECT COUNT(*), MAX( noiseID ), MAX( modelID ) INTO l_count, l_id, l_noise_model
      FROM   noise WHERE noiseGUID = l_guid FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the noise file does not exist';
        LEAVE body;
      END IF;
      IF ( l_noise_model <> l_model_id ) THEN
        SET @US3_LAST_ERROR = 'an edit cannot move a noise file to another model';
        LEAVE body;
      END IF;
    END IF;

    IF ( l_create = 0 AND l_cur_rev <> p_expected_revision ) THEN
      SET l_outcome = 'STALE_REVISION';
      SET @US3_LAST_ERROR = 'the record changed since expected_revision';
      LEAVE body;
    END IF;

    -- Writes: the same column rules as new_model, update_model, new_noise and update_noise
    IF ( p_kind = 'model' ) THEN
      SELECT COUNT(*), MAX( editedDataID ) INTO l_count, l_edit_id FROM editedData WHERE editGUID = l_edit_guid;
      IF ( l_count = 0 ) THEN
        IF ( l_create = 1 ) THEN
          SET l_edit_id = 1;
        ELSE
          SELECT editedDataID INTO l_edit_id FROM model WHERE modelID = l_model_id;
        END IF;
      ELSE
        SELECT editedDataID INTO l_edit_id FROM editedData WHERE editGUID = l_edit_guid LIMIT 1;
      END IF;

      IF ( l_create = 1 ) THEN
        SET @s1_stage = 'create_root';
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
          INSERT INTO model SET
            editedDataID = l_edit_id,
            modelGUID    = l_guid,
            description  = l_desc,
            xml          = l_xml,
            variance     = l_variance,
            meniscus     = l_meniscus,
            lastUpdated  = NOW();
        END;
        IF ( l_dup = 1 ) THEN
          SET l_outcome = 'DUPLICATE_GUID';
          SET @US3_LAST_ERROR = 'a model with this GUID exists';
          LEAVE body;
        END IF;
        SET l_model_id = LAST_INSERT_ID();

        SET @s1_stage = 'link_owner';
        INSERT INTO modelPerson SET modelID = l_model_id, personID = l_owner;
      ELSE
        SET @s1_stage = 'update_root';
        UPDATE model SET
          editedDataID = l_edit_id,
          description  = l_desc,
          xml          = l_xml,
          variance     = l_variance,
          meniscus     = l_meniscus,
          lastUpdated  = NOW()
        WHERE modelID = l_model_id;
      END IF;
      SET l_id = l_model_id;
    ELSE
      -- l_edit_id was settled with the authority checks above
      IF ( l_create = 1 ) THEN
        SET @s1_stage = 'create_noise';
        BEGIN
          DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
          INSERT INTO noise SET
            noiseGUID    = l_guid,
            editedDataID = l_edit_id,
            modelID      = l_model_id,
            modelGUID    = l_model_guid,
            noiseType    = l_noise_type,
            description  = l_desc,
            xml          = l_xml,
            timeEntered  = NOW();
        END;
        IF ( l_dup = 1 ) THEN
          SET l_outcome = 'DUPLICATE_GUID';
          SET @US3_LAST_ERROR = 'a noise file with this GUID exists';
          LEAVE body;
        END IF;
        SET l_id = LAST_INSERT_ID();
      ELSE
        SET @s1_stage = 'update_noise';
        UPDATE noise SET
          editedDataID = l_edit_id,
          noiseType    = l_noise_type,
          description  = l_desc,
          xml          = l_xml,
          timeEntered  = NOW()
        WHERE noiseID = l_id;
      END IF;
    END IF;

    -- One write to the model row last: its revision then follows every change; lastUpdated is kept
    SET @s1_stage = 'touch_root';
    UPDATE model SET lastUpdated = lastUpdated WHERE modelID = l_model_id;
    SELECT rowVersion INTO l_revision FROM model WHERE modelID = l_model_id FOR UPDATE;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'model', 'id', CAST( l_model_id AS SIGNED ) ) ),
      receipt = JSON_OBJECT( 'id', CAST( l_id AS SIGNED ), 'guid', l_guid, 'revision', CAST( l_revision AS UNSIGNED ) )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  -- Finish: commit what this call owns, or undo it
  SET @s1_stage = 'finish';
  IF ( l_outcome IN ( 'SAVED', 'REPLAYED' ) ) THEN
    IF ( l_own = 1 ) THEN
      COMMIT;
    ELSEIF ( l_sp = 1 ) THEN
      RELEASE SAVEPOINT s1_model_save;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT s1_model_save;
      RELEASE SAVEPOINT s1_model_save;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_id       = NULL;
    SET l_guid     = NULL;
    SET l_revision = NULL;
  END IF;
  IF ( p_kind = 'model' ) THEN
    SELECT l_outcome AS outcome, l_id AS model_id, l_guid AS model_guid, l_revision AS revision;
  ELSE
    SELECT l_outcome AS outcome, l_id AS noise_id, l_guid AS noise_guid, l_revision AS revision;
  END IF;

END$$

-- Saves one model and its owner link in one transaction.
DROP PROCEDURE IF EXISTS save_model$$
CREATE PROCEDURE save_model( p_person_guid       CHAR(36),
                             p_credential        VARCHAR(80),
                             p_contract_version  INT UNSIGNED,
                             p_request_key       CHAR(36),
                             p_expected_revision BIGINT UNSIGNED,
                             p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL model_save_core( 'model', p_person_guid, p_credential, p_contract_version,
                        p_request_key, p_expected_revision, p_payload );
END$$

-- Saves one noise file under its model in one transaction.
DROP PROCEDURE IF EXISTS save_noise$$
CREATE PROCEDURE save_noise( p_person_guid       CHAR(36),
                             p_credential        VARCHAR(80),
                             p_contract_version  INT UNSIGNED,
                             p_request_key       CHAR(36),
                             p_expected_revision BIGINT UNSIGNED,
                             p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL model_save_core( 'noise', p_person_guid, p_credential, p_contract_version,
                        p_request_key, p_expected_revision, p_payload );
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS model_save_capabilities$$
CREATE PROCEDURE model_save_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'save_model' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'save_noise', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision of one model, for the caller to pass as expected_revision. Same access as get_model_info.
DROP PROCEDURE IF EXISTS get_model_revision$$
CREATE PROCEDURE get_model_revision( p_person_guid CHAR(36),
                                     p_credential  VARCHAR(80),
                                     p_model_id    INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_allowed    INT DEFAULT 0;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_user( p_person_guid, p_credential );
  IF ( l_status = @OK AND ( SELECT COUNT(*) FROM model WHERE modelID = p_model_id ) > 0 ) THEN
    IF ( verify_model_permission( p_person_guid, p_credential, p_model_id ) = @OK ) THEN
      SET l_allowed = 1;
    END IF;
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSEIF ( ( SELECT COUNT(*) FROM model WHERE modelID = p_model_id ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSEIF ( l_allowed = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSE
    SELECT 'OK' AS outcome, rowVersion AS revision FROM model WHERE modelID = p_model_id;
  END IF;
END$$

-- The revision to pass for one noise file: its model's, or its own when the model is gone. Same access as get_noise_info.
DROP PROCEDURE IF EXISTS get_noise_revision$$
CREATE PROCEDURE get_noise_revision( p_person_guid CHAR(36),
                                     p_credential  VARCHAR(80),
                                     p_noise_id    INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_allowed    INT DEFAULT 0;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_user( p_person_guid, p_credential );
  IF ( l_status = @OK AND ( SELECT COUNT(*) FROM noise WHERE noiseID = p_noise_id ) > 0 ) THEN
    IF ( verify_noise_permission( p_person_guid, p_credential, p_noise_id ) = @OK ) THEN
      SET l_allowed = 1;
    END IF;
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSEIF ( ( SELECT COUNT(*) FROM noise WHERE noiseID = p_noise_id ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSEIF ( l_allowed = 0 ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSE
    SELECT 'OK' AS outcome, COALESCE( m.rowVersion, n.rowVersion ) AS revision
    FROM   noise n LEFT JOIN model m ON m.modelID = n.modelID
    WHERE  n.noiseID = p_noise_id;
  END IF;
END$$

DELIMITER ;
