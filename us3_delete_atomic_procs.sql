-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- us3_delete_atomic_procs.sql: atomic delete of a solution, buffer, analyte, model, noise file or project, with a request key and the revision the caller read.
-- Run as us3admin after us3_solution_procs.sql and the save procedures. Outcome names are listed in us3_procedures.sql.

DELIMITER $$

-- Verifies the caller itself and refuses any kind other than the six the entries pass.
-- Returns outcome, target_id, revision (the revision the deleted row had).
-- Lock order: buffer row, analyte rows by ID, solution row, link rows, in-use reference rows (a model's GMP link rows too), protocols (share), spectrum and profile rows.
-- A model and a noise file lock the model row, then the noise rows. A noise file's revision is its model's.
-- A project locks its row, then its experiment rows, then its owner links.
DROP PROCEDURE IF EXISTS delete_atomic_core$$
CREATE PROCEDURE delete_atomic_core( p_kind             VARCHAR(10),
                                     p_person_guid      CHAR(36),
                                     p_credential       VARCHAR(80),
                                     p_contract_version INT UNSIGNED,
                                     p_request_key      CHAR(36),
                                     p_expected_revision BIGINT UNSIGNED,
                                     p_id               INT )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own         TINYINT DEFAULT 0;
  DECLARE l_sp          TINYINT DEFAULT 0;
  DECLARE l_prev_coord  INT;
  DECLARE l_prev_acting INT;
  DECLARE l_actor       INT;
  DECLARE l_status      INT;
  DECLARE l_key         CHAR(36);
  DECLARE l_sha         CHAR(64);
  DECLARE l_count       INT;
  DECLARE l_uses        INT;
  DECLARE l_dup         TINYINT DEFAULT 0;
  DECLARE l_cur_rev     BIGINT UNSIGNED;
  DECLARE l_revision    BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_target      INT DEFAULT NULL;
  DECLARE l_model       INT DEFAULT NULL;
  DECLARE l_model2      INT DEFAULT NULL;
  DECLARE l_desc        TEXT;
  DECLARE l_kind        VARCHAR(32);
  DECLARE l_rec_kind    VARCHAR(64);
  DECLARE l_rec_actor   INT;
  DECLARE l_rec_sha     CHAR(64);
  DECLARE l_rec_receipt TEXT;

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
        ROLLBACK TO SAVEPOINT s1_delete;
      END;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS target_id, NULL AS revision;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @s1_verified_actor = NULL;
  SET @s1_stage = 'entry';

  SET l_kind = CONCAT( p_kind, '.delete' );

  -- No lastLogin write (it would lock the person row inside the unit of work), and the session
  -- cannot supply the attributed person
  SET l_prev_coord  = @US3_COORDINATED;
  SET l_prev_acting = @US3_ACTING_ID;
  SET @US3_COORDINATED = 1;
  SET @US3_ACTING_ID = NULL;
  SET @US3_ID = NULL;

  body: BEGIN
    SET @s1_stage = 'auth';
    SET l_status = verify_user( p_person_guid, p_credential );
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

    SET @s1_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( p_kind IS NULL OR BINARY p_kind NOT IN ( 'solution', 'buffer', 'analyte', 'model', 'noise', 'project' ) ) THEN
      SET @US3_LAST_ERROR = 'unknown record type';
      LEAVE body;
    END IF;
    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );
    IF ( p_expected_revision IS NULL ) THEN
      SET @US3_LAST_ERROR = 'a delete needs expected_revision';
      LEAVE body;
    END IF;
    IF ( p_id IS NULL OR p_id < 1 ) THEN
      SET @US3_LAST_ERROR = 'the record ID must be positive';
      LEAVE body;
    END IF;

    SET l_sha = SHA2( CONCAT_WS( '|', l_kind, p_contract_version, p_id, p_expected_revision ), 256 );

    -- The unit of work
    SET @s1_stage = 'begin';
    IF ( @@in_transaction = 0 ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT s1_delete;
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
      SET l_target   = JSON_VALUE( l_rec_receipt, '$.id' );
      SET l_revision = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome  = 'REPLAYED';
      LEAVE body;
    END IF;

    -- Authority first, then lock the record and check revision and use
    -- Only an administrator is told that a record does not exist; nothing is locked before this check.
    SET @s1_stage = 'authority';
    IF ( p_kind = 'solution' ) THEN
      SET l_status = verify_solution_permission( p_person_guid, p_credential, p_id );
    ELSEIF ( p_kind = 'buffer' ) THEN
      SET l_status = verify_buffer_permission( p_person_guid, p_credential, p_id );
    ELSEIF ( p_kind = 'project' ) THEN
      SET l_status = verify_project_permission( p_person_guid, p_credential, p_id );
    ELSEIF ( p_kind = 'analyte' ) THEN
      SET l_status = verify_analyte_permission( p_person_guid, p_credential, p_id );
    ELSEIF ( p_kind = 'model' ) THEN
      SET l_status = verify_model_permission( p_person_guid, p_credential, p_id );
    ELSE
      SET l_status = verify_noise_permission( p_person_guid, p_credential, p_id );
    END IF;
    IF ( l_status IN ( @NO_SOLUTION, @NO_BUFFER, @NO_ANALYTE, @NO_MODEL, @NO_NOISE, @NO_PROJECT ) AND
         verify_userlevel( p_person_guid, p_credential, @US3_ADMIN ) = @OK ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the record does not exist';
      LEAVE body;
    ELSEIF ( l_status <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;

    SET @s1_stage = 'lock';
    IF ( p_kind = 'solution' ) THEN
      CALL lock_solution_constituents( p_id, 0 );
      SELECT COUNT(*), MAX( rowVersion ), MAX( description ) INTO l_count, l_cur_rev, l_desc
      FROM   solution WHERE solutionID = p_id FOR UPDATE;
      -- A link added since the first read is locked now, out of order; a deadlock there is TRANSACTION_LOST
      CALL lock_solution_constituents( p_id, 1 );
    ELSEIF ( p_kind = 'buffer' ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   buffer WHERE bufferID = p_id FOR UPDATE;
    ELSEIF ( p_kind = 'project' ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   project WHERE projectID = p_id FOR UPDATE;
    ELSEIF ( p_kind = 'analyte' ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   analyte WHERE analyteID = p_id FOR UPDATE;
    ELSEIF ( p_kind = 'model' ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
      FROM   model WHERE modelID = p_id FOR UPDATE;
      SELECT COUNT(*) INTO l_uses FROM noise WHERE modelID = p_id FOR UPDATE;
    ELSE
      -- The model is found without a lock, locked first, and the noise row is then re-read under lock
      SELECT COUNT(*), MAX( modelID ) INTO l_count, l_model FROM noise WHERE noiseID = p_id;
      IF ( l_count > 0 ) THEN
        SELECT COUNT(*), MAX( rowVersion ) INTO l_uses, l_cur_rev FROM model WHERE modelID = l_model FOR UPDATE;
        SELECT COUNT(*), MAX( modelID ), MAX( rowVersion ) INTO l_count, l_model2, l_revision
        FROM   noise WHERE noiseID = p_id FOR UPDATE;
        IF ( l_count > 0 AND l_model2 <> l_model ) THEN
          SET l_outcome = 'STALE_REVISION';
          SET @US3_LAST_ERROR = 'the noise file changed since expected_revision';
          SET l_revision = NULL;
          LEAVE body;
        END IF;
        IF ( l_uses = 0 ) THEN
          SET l_cur_rev = l_revision;
        END IF;
        SET l_revision = NULL;
      END IF;
    END IF;
    IF ( l_count = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the record does not exist';
      LEAVE body;
    END IF;

    IF ( l_cur_rev <> p_expected_revision ) THEN
      SET l_outcome = 'STALE_REVISION';
      SET @US3_LAST_ERROR = 'the record changed since expected_revision';
      LEAVE body;
    END IF;

    -- The rows that could make the record in use are read under lock, so a link added by another
    -- session either waits for this delete (and then fails its own foreign key) or is seen here
    SET @s1_stage = 'uses';
    IF ( p_kind = 'solution' ) THEN
      SELECT COUNT(*) INTO l_count FROM solutionBuffer   WHERE solutionID = p_id FOR UPDATE;
      SELECT COUNT(*) INTO l_count FROM solutionAnalyte  WHERE solutionID = p_id FOR UPDATE;
      SELECT COUNT(*) INTO l_count FROM solutionPerson   WHERE solutionID = p_id FOR UPDATE;
      SELECT COUNT(*) INTO l_uses  FROM experimentSolutionChannel WHERE solutionID = p_id FOR UPDATE;
      -- Protocols name a solution by its description
      SELECT COUNT(*) INTO l_count FROM protocol
      WHERE  solution1 = l_desc OR solution2 = l_desc LOCK IN SHARE MODE;
      SET l_uses = l_uses + l_count;
      IF ( l_uses > 0 ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERRNO = @SOLUTION_IN_USE;
        SET @US3_LAST_ERROR = 'The solution is in use in an experiment or protocol';
        LEAVE body;
      END IF;
    ELSEIF ( p_kind = 'buffer' ) THEN
      SELECT COUNT(*) INTO l_uses FROM solutionBuffer WHERE bufferID = p_id FOR UPDATE;
      IF ( l_uses > 0 ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERRNO = @BUFFER_IN_USE;
        SET @US3_LAST_ERROR = 'The buffer is in use in a solution';
        LEAVE body;
      END IF;
    ELSEIF ( p_kind = 'project' ) THEN
      SELECT COUNT(*) INTO l_uses FROM experiment WHERE projectID = p_id FOR UPDATE;
      IF ( l_uses > 0 ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERRNO = @PROJECT_IN_USE;
        SET @US3_LAST_ERROR = CONCAT( 'The project is in use by ', l_uses, ' experiment(s)' );
        LEAVE body;
      END IF;
    ELSEIF ( p_kind = 'analyte' ) THEN
      SELECT COUNT(*) INTO l_uses FROM solutionAnalyte WHERE analyteID = p_id FOR UPDATE;
      IF ( l_uses > 0 ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERRNO = @ANALYTE_IN_USE;
        SET @US3_LAST_ERROR = 'The analyte is in use in a solution';
        LEAVE body;
      END IF;
    ELSEIF ( p_kind = 'model' ) THEN
      -- A GMP run's analysis link names its models by ID
      SELECT COUNT(*) INTO l_uses FROM autoflowModelsLink
      WHERE  JSON_SEARCH( modelsDesc, 'one', CAST( p_id AS CHAR ), NULL, '$."2DSA_IT"[*].modelID' ) IS NOT NULL
         OR  JSON_SEARCH( modelsDesc, 'one', CAST( p_id AS CHAR ), NULL, '$."2DSA_MC"[*].modelID' ) IS NOT NULL
         OR  JSON_SEARCH( modelsDesc, 'one', CAST( p_id AS CHAR ), NULL, '$."PCSA"[*].modelID'    ) IS NOT NULL
      LOCK IN SHARE MODE;
      IF ( l_uses > 0 ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERRNO = @DATA_IN_USE;
        SET @US3_LAST_ERROR = 'The model was produced within the GMP framework';
        LEAVE body;
      END IF;
    END IF;
    -- A noise file is deleted whatever names it, as delete_noise does

    -- Writes: the dependent rows, then the record
    SET @s1_stage = 'delete';
    IF ( p_kind = 'solution' ) THEN
      DELETE FROM solutionBuffer  WHERE solutionID = p_id;
      DELETE FROM solutionAnalyte WHERE solutionID = p_id;
      DELETE FROM solutionPerson  WHERE solutionID = p_id;
      DELETE FROM extinctionProfile WHERE componentID = p_id AND componentType = 'Sample';
      DELETE FROM solution        WHERE solutionID = p_id;
    ELSEIF ( p_kind = 'buffer' ) THEN
      DELETE FROM bufferLink      WHERE bufferID = p_id;
      DELETE FROM bufferPerson    WHERE bufferID = p_id;
      DELETE FROM extinctionProfile WHERE componentID = p_id AND componentType = 'Buffer';
      DELETE FROM spectrum          WHERE componentID = p_id AND componentType = 'Buffer';
      DELETE FROM buffer          WHERE bufferID = p_id;
    ELSEIF ( p_kind = 'project' ) THEN
      SELECT COUNT(*) INTO l_count FROM projectPerson WHERE projectID = p_id FOR UPDATE;
      DELETE FROM projectPerson   WHERE projectID = p_id;
      DELETE FROM project         WHERE projectID = p_id;
    ELSEIF ( p_kind = 'analyte' ) THEN
      DELETE FROM analytePerson   WHERE analyteID = p_id;
      DELETE FROM extinctionProfile WHERE componentID = p_id AND componentType = 'Analyte';
      DELETE FROM spectrum          WHERE componentID = p_id AND componentType = 'Analyte';
      DELETE FROM analyte         WHERE analyteID = p_id;
    ELSEIF ( p_kind = 'model' ) THEN
      DELETE FROM noise           WHERE modelID = p_id;
      DELETE FROM modelPerson     WHERE modelID = p_id;
      DELETE FROM model           WHERE modelID = p_id;
    ELSE
      DELETE FROM noise           WHERE noiseID = p_id;
      -- The model's revision follows its noise files; lastUpdated is kept
      UPDATE model SET lastUpdated = lastUpdated WHERE modelID = l_model;
    END IF;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', IF( p_kind = 'noise', 'model', p_kind ), 'id', IF( p_kind = 'noise', COALESCE( l_model, p_id ), p_id ) ) ),
      receipt = JSON_OBJECT( 'id', CAST( p_id AS SIGNED ), 'revision', CAST( l_cur_rev AS UNSIGNED ) )
    WHERE operationID = l_key;

    SET l_target   = p_id;
    SET l_revision = l_cur_rev;
    SET l_outcome  = 'DELETED';
  END body;

  -- Finish: commit what this call owns, or undo it
  SET @s1_stage = 'finish';
  IF ( l_outcome IN ( 'DELETED', 'REPLAYED' ) ) THEN
    IF ( l_own = 1 ) THEN
      COMMIT;
    ELSEIF ( l_sp = 1 ) THEN
      RELEASE SAVEPOINT s1_delete;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT s1_delete;
      RELEASE SAVEPOINT s1_delete;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'DELETED', 'REPLAYED' ) ) THEN
    SET l_target   = NULL;
    SET l_revision = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_target AS target_id, l_revision AS revision;

END$$

-- Deletes one solution and its buffer, analyte and owner links in one transaction
DROP PROCEDURE IF EXISTS delete_solution_atomic$$
CREATE PROCEDURE delete_solution_atomic( p_person_guid       CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_expected_revision BIGINT UNSIGNED,
                                         p_solution_id       INT )
  MODIFIES SQL DATA

BEGIN
  CALL delete_atomic_core( 'solution', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_solution_id );
END$$

-- Deletes one buffer with its component links, owner link, extinction profile and spectrum rows
DROP PROCEDURE IF EXISTS delete_buffer_atomic$$
CREATE PROCEDURE delete_buffer_atomic( p_person_guid       CHAR(36),
                                       p_credential        VARCHAR(80),
                                       p_contract_version  INT UNSIGNED,
                                       p_request_key       CHAR(36),
                                       p_expected_revision BIGINT UNSIGNED,
                                       p_buffer_id         INT )
  MODIFIES SQL DATA

BEGIN
  CALL delete_atomic_core( 'buffer', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_buffer_id );
END$$

-- Deletes one analyte with its owner link, extinction profile and spectrum rows
DROP PROCEDURE IF EXISTS delete_analyte_atomic$$
CREATE PROCEDURE delete_analyte_atomic( p_person_guid       CHAR(36),
                                        p_credential        VARCHAR(80),
                                        p_contract_version  INT UNSIGNED,
                                        p_request_key       CHAR(36),
                                        p_expected_revision BIGINT UNSIGNED,
                                        p_analyte_id        INT )
  MODIFIES SQL DATA

BEGIN
  CALL delete_atomic_core( 'analyte', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_analyte_id );
END$$

-- Deletes one model with its noise files and owner link
DROP PROCEDURE IF EXISTS delete_model_atomic$$
CREATE PROCEDURE delete_model_atomic( p_person_guid       CHAR(36),
                                      p_credential        VARCHAR(80),
                                      p_contract_version  INT UNSIGNED,
                                      p_request_key       CHAR(36),
                                      p_expected_revision BIGINT UNSIGNED,
                                      p_model_id          INT )
  MODIFIES SQL DATA

BEGIN
  CALL delete_atomic_core( 'model', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_model_id );
END$$

-- Deletes one noise file; the revision is its model's
DROP PROCEDURE IF EXISTS delete_noise_atomic$$
CREATE PROCEDURE delete_noise_atomic( p_person_guid       CHAR(36),
                                      p_credential        VARCHAR(80),
                                      p_contract_version  INT UNSIGNED,
                                      p_request_key       CHAR(36),
                                      p_expected_revision BIGINT UNSIGNED,
                                      p_noise_id          INT )
  MODIFIES SQL DATA

BEGIN
  CALL delete_atomic_core( 'noise', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_noise_id );
END$$

-- Deletes one project with its owner links; refused while an experiment is linked to it
DROP PROCEDURE IF EXISTS delete_project_atomic$$
CREATE PROCEDURE delete_project_atomic( p_person_guid       CHAR(36),
                                        p_credential        VARCHAR(80),
                                        p_contract_version  INT UNSIGNED,
                                        p_request_key       CHAR(36),
                                        p_expected_revision BIGINT UNSIGNED,
                                        p_project_id        INT )
  MODIFIES SQL DATA

BEGIN
  CALL delete_atomic_core( 'project', p_person_guid, p_credential, p_contract_version,
                           p_request_key, p_expected_revision, p_project_id );
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS delete_atomic_capabilities$$
CREATE PROCEDURE delete_atomic_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'delete_solution_atomic' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'delete_buffer_atomic', 1
    UNION ALL
    SELECT 'OK', 'delete_analyte_atomic', 1
    UNION ALL
    SELECT 'OK', 'delete_model_atomic', 1
    UNION ALL
    SELECT 'OK', 'delete_noise_atomic', 1
    UNION ALL
    SELECT 'OK', 'delete_project_atomic', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

DELIMITER ;
