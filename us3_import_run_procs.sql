--
-- us3_import_run_procs.sql
--
-- Replace a run's data inside the importer's open transaction, contract version 1.
--   replace_run_data_in_import   removes the raw data, edits, models, noise, reports, cell and solution
--                                links of one run so the importer can write the new ones in the same
--                                transaction; it never commits
--   import_run_capabilities      supported operation and version pairs
--   get_run_revision             the stored revision of one run
-- Run as us3admin, after us3_exp_procs.sql, us3_expdata_procs.sql and us3_report_procs.sql
--
-- Its deletes cover the same tables as the rawset level of expdel_core in us3_data_delete_procs.sql, plus the cell and solution links.
--

DELIMITER $$

-- Returns one row: outcome, experiment_id, revision, raw_removed, edits_removed. The last three are
-- NULL unless the outcome is REPLACED. The detail of a refusal is left in @US3_LAST_ERROR.
--   REPLACED               the run's data was removed (until the caller commits); revision is the
--                          experiment's row version after the removal
--   TRANSACTION_REQUIRED   called outside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or no authority over the run (the delete_rawData rule)
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   NOT_FOUND              the experiment does not exist
--   STALE_REVISION         the experiment changed since p_expected_revision (NULL skips the check)
--   WRITE_FAILED           a database error; this call's changes were rolled back to its savepoint
--   TRANSACTION_LOST       the database ended the caller's whole transaction (a deadlock), so the
--                          importer must restart the entire import
DROP PROCEDURE IF EXISTS replace_run_data_in_import$$
CREATE PROCEDURE replace_run_data_in_import( p_person_guid        CHAR(36),
                                             p_credential         VARCHAR(80),
                                             p_contract_version   INT UNSIGNED,
                                             p_experiment_id      INT,
                                             p_expected_revision  BIGINT UNSIGNED )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_sp          TINYINT DEFAULT 0;
  DECLARE l_prev_coord  INT;
  DECLARE l_in_txn      INT;
  DECLARE l_status      INT;
  DECLARE l_found       INT DEFAULT 1;
  DECLARE l_revision    BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_raw         INT DEFAULT NULL;
  DECLARE l_edits       INT DEFAULT NULL;

  -- Any database error: restore the session, then undo this call's writes. A deadlock ended the
  -- whole transaction and its savepoint with it, which the importer must hear as TRANSACTION_LOST.
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_lost  TINYINT DEFAULT 0;
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_COORDINATED = l_prev_coord;
    IF l_sp = 1 THEN
      IF l_errno = 1213 THEN
        SET l_lost = 1;
      ELSE
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
          ROLLBACK TO SAVEPOINT ri_replace_run;
        END;
      END IF;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS experiment_id,
           NULL AS revision, NULL AS raw_removed, NULL AS edits_removed;
  END;

  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT @@in_transaction INTO l_in_txn;
  IF ( l_in_txn = 0 ) THEN
    SET @US3_LAST_ERROR = 'replace_run_data_in_import needs the caller''s open transaction';
    SELECT 'TRANSACTION_REQUIRED' AS outcome, NULL AS experiment_id, NULL AS revision,
           NULL AS raw_removed, NULL AS edits_removed;
    LEAVE main;
  END IF;

  -- lastLogin is not written inside the importer's unit of work
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET @US3_ID = NULL;

  body: BEGIN
    SET l_status = verify_user( p_person_guid, p_credential );
    IF ( l_status <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;

    IF ( p_contract_version IS NULL OR p_contract_version <> 1 ) THEN
      SET l_outcome = 'INCOMPATIBLE_CONTRACT';
      SET @US3_LAST_ERROR = 'unsupported contract version';
      LEAVE body;
    END IF;

    SET l_status = verify_experiment_permission( p_person_guid, p_credential, p_experiment_id );
    IF ( l_status = @NO_EXPERIMENT ) THEN
      SET l_outcome = 'NOT_FOUND';
      LEAVE body;
    ELSEIF ( l_status <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;

    SAVEPOINT ri_replace_run;
    SET l_sp = 1;

    -- The experiment row is the lock every importer of this run takes first
    SELECT rowVersion INTO l_revision FROM experiment WHERE experimentID = p_experiment_id FOR UPDATE;
    IF ( l_found = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'MySQL: the specified experiment does not exist';
      LEAVE body;
    END IF;

    IF ( verify_experiment_permission( p_person_guid, p_credential, p_experiment_id ) <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;

    IF ( p_expected_revision IS NOT NULL AND p_expected_revision <> l_revision ) THEN
      SET l_outcome = 'STALE_REVISION';
      SET @US3_LAST_ERROR = 'the run changed since it was read';
      LEAVE body;
    END IF;

    SELECT COUNT(*) INTO l_raw FROM rawData WHERE experimentID = p_experiment_id;
    SELECT COUNT(*) INTO l_edits FROM editedData
    WHERE  rawDataID IN ( SELECT rawDataID FROM rawData WHERE experimentID = p_experiment_id );

    -- Children before parents, as delete_rawData orders them
    DELETE FROM pcsa_modelrecs
    WHERE  editedDataID IN ( SELECT editedDataID FROM editedData
                             WHERE  rawDataID IN ( SELECT rawDataID FROM rawData WHERE experimentID = p_experiment_id ) );

    CALL delete_report_rows( NULL, p_experiment_id );

    DELETE      noise
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   noise       ON ( noise.modelID        = model.modelID )
    WHERE       rawData.experimentID = p_experiment_id;

    DELETE      model, modelPerson
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   modelPerson ON ( modelPerson.modelID  = model.modelID )
    WHERE       rawData.experimentID = p_experiment_id;

    DELETE      editedData
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    WHERE       rawData.experimentID = p_experiment_id;

    DELETE FROM rawData                  WHERE experimentID = p_experiment_id;
    DELETE FROM experimentSolutionChannel WHERE experimentID = p_experiment_id;
    DELETE FROM cell                     WHERE experimentID = p_experiment_id;

    SELECT rowVersion INTO l_revision FROM experiment WHERE experimentID = p_experiment_id;
    SET l_outcome = 'REPLACED';
  END body;

  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_outcome <> 'REPLACED' ) THEN
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT ri_replace_run;
      RELEASE SAVEPOINT ri_replace_run;
    END IF;
    SELECT l_outcome AS outcome, NULL AS experiment_id, NULL AS revision, NULL AS raw_removed,
           NULL AS edits_removed;
  ELSE
    RELEASE SAVEPOINT ri_replace_run;
    SELECT l_outcome AS outcome, p_experiment_id AS experiment_id, l_revision AS revision,
           l_raw AS raw_removed, l_edits AS edits_removed;
  END IF;
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS import_run_capabilities$$
CREATE PROCEDURE import_run_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'replace_run_data_in_import' AS operation, 1 AS contract_version;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision of one run, for the caller to pass as p_expected_revision. Same access as the run's raw data delete.
DROP PROCEDURE IF EXISTS get_run_revision$$
CREATE PROCEDURE get_run_revision( p_person_guid   CHAR(36),
                                   p_credential    VARCHAR(80),
                                   p_experiment_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_verified   INT;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_verified = verify_user( p_person_guid, p_credential );
  IF ( l_verified = @OK ) THEN
    SET l_status = verify_experiment_permission( p_person_guid, p_credential, p_experiment_id );
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_verified <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSEIF ( l_status = @NO_EXPERIMENT ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSEIF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSE
    SELECT 'OK' AS outcome, rowVersion AS revision FROM experiment WHERE experimentID = p_experiment_id;
  END IF;
END$$

DELIMITER ;
