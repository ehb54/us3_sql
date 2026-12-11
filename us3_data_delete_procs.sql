--
-- us3_data_delete_procs.sql
--
-- Atomic deletes of experiment data.
--   expdel_core                the shared body of every delete below; not for application grants
--   delete_experiment, clear_data_for_experiment, delete_rawData, delete_editedData
--                              (legacy names and signatures, in us3_exp_procs.sql and us3_expdata_procs.sql)
--                              call the core without the use check
--   delete_rawData_record      one raw record and what hangs under it; refuses data a GMP run needs
--   delete_editedData_checked  one edit and what hangs under it; refuses data a GMP run needs
--   data_delete_capabilities   which of these this database offers
-- Run as us3admin, after us3_autoflow_procs.sql
--

DELIMITER $$

-- Shared body. p_level is 'experiment' (also the clear call: the experiment and everything under it),
-- 'rawset' (all raw data of an experiment), 'raw' (one raw record) or 'edit' (one edit).
-- p_enforce = 1 refuses data that a GMP (autoflow) run needs. p_expected, when not NULL, is the
-- row version the caller read; a different stored version refuses with STALE_REVISION.
-- The result is left in @US3_LAST_ERRNO and @US3_LAST_ERROR; the callers select it.
-- Locks are taken in the order experiment, raw data, edit, report; model and noise rows are locked
-- only by the deletes that remove them. Two deletes and the atomic saves cannot wait on each other in a cycle. Outside a transaction this routine owns its own;
-- inside one it joins it with a savepoint, so its own failure leaves the caller's earlier work alone.
DROP PROCEDURE IF EXISTS expdel_core$$
CREATE PROCEDURE expdel_core( p_personGUID CHAR(36),
                              p_password   VARCHAR(80),
                              p_level      VARCHAR(10),
                              p_id         INT,
                              p_enforce    TINYINT,
                              p_expected   BIGINT UNSIGNED )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_own          TINYINT DEFAULT 0;
  DECLARE l_sp           TINYINT DEFAULT 0;
  DECLARE l_go           TINYINT DEFAULT 1;
  DECLARE l_status       INT;
  DECLARE l_experimentID INT DEFAULT NULL;
  DECLARE l_rawDataID    INT DEFAULT NULL;
  DECLARE l_present      INT DEFAULT 0;
  DECLARE l_count        INT DEFAULT 0;
  DECLARE l_version      BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_runID        VARCHAR(80) DEFAULT NULL;
  DECLARE l_template     VARCHAR(300);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO;
    IF l_sp = 1 AND l_errno <> 1213 THEN
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION BEGIN END;
        ROLLBACK TO SAVEPOINT expdel_sp;
      END;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    RESIGNAL;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  -- Who may do this, decided as the legacy procedures did (an unlocked read)
  IF ( p_level = 'edit' ) THEN
    IF ( p_id = 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_EDITDATA;
      SET @US3_LAST_ERROR = 'MySQL: the unassigned edit record cannot be deleted';
      SET l_go = 0;
    ELSE
      SET l_status = verify_editData_permission( p_personGUID, p_password, p_id );
      IF ( l_status <> @OK ) THEN
        SET l_go = 0;
      ELSE
        SELECT MAX( rawDataID ) INTO l_rawDataID FROM editedData WHERE editedDataID = p_id;
        SELECT MAX( experimentID ) INTO l_experimentID FROM rawData WHERE rawDataID = l_rawDataID;
      END IF;
    END IF;

  ELSEIF ( p_level = 'raw' ) THEN
    SELECT MAX( experimentID ) INTO l_experimentID FROM rawData WHERE rawDataID = p_id;
    IF ( l_experimentID IS NULL ) THEN
      IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
        SET @US3_LAST_ERRNO = @NO_RAWDATA;
        SET @US3_LAST_ERROR = 'MySQL: the specified raw data record does not exist';
      END IF;
      SET l_go = 0;
    ELSEIF ( verify_experiment_permission( p_personGUID, p_password, l_experimentID ) <> @OK ) THEN
      SET l_go = 0;
    END IF;

  ELSE
    SET l_experimentID = p_id;
    IF ( verify_experiment_permission( p_personGUID, p_password, l_experimentID ) <> @OK ) THEN
      SET l_go = 0;
    END IF;
  END IF;

  IF ( l_go = 1 ) THEN

    IF ( @@in_transaction = 0 ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT expdel_sp;
      SET l_sp = 1;
    END IF;

    -- Lock, in order: experiment, raw data, edits, reports
    SELECT COUNT(*), MAX( runID ), MAX( rowVersion ) INTO l_present, l_runID, l_version
    FROM   experiment
    WHERE  experimentID = l_experimentID
    FOR UPDATE;

    IF ( p_level = 'raw' ) THEN
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_version
      FROM   rawData
      WHERE  rawDataID = p_id AND experimentID = l_experimentID
      FOR UPDATE;
      SET l_rawDataID = p_id;
      IF ( l_count = 0 ) THEN
        SET l_present = 0;
      END IF;

    ELSEIF ( p_level = 'edit' ) THEN
      SELECT COUNT(*) INTO l_count
      FROM   rawData
      WHERE  rawDataID = l_rawDataID AND experimentID = l_experimentID
      FOR UPDATE;
      SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_version
      FROM   editedData
      WHERE  editedDataID = p_id AND rawDataID = l_rawDataID
      FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_present = 0;
      END IF;

    ELSE
      SELECT COUNT(*) INTO l_count
      FROM   rawData
      WHERE  experimentID = l_experimentID
      FOR UPDATE;
    END IF;

    IF ( p_level IN ( 'experiment', 'rawset', 'raw' ) ) THEN
      SELECT COUNT(*) INTO l_count
      FROM   rawData
      JOIN   editedData ON ( editedData.rawDataID = rawData.rawDataID )
      WHERE  rawData.experimentID = l_experimentID
      AND    ( p_level <> 'raw' OR rawData.rawDataID = p_id )
      FOR UPDATE;
    END IF;

    IF ( p_level IN ( 'experiment', 'rawset' ) ) THEN
      SELECT COUNT(*) INTO l_count
      FROM   report
      WHERE  experimentID = l_experimentID
      FOR UPDATE;
    END IF;

    -- The same permission, read again under the locks
    IF ( l_present = 0 ) THEN
      IF ( p_level = 'raw' ) THEN
        SET @US3_LAST_ERRNO = @NO_RAWDATA;
        SET @US3_LAST_ERROR = 'MySQL: the specified raw data record does not exist';
      ELSEIF ( p_level = 'edit' ) THEN
        SET @US3_LAST_ERRNO = @NO_EDITDATA;
        SET @US3_LAST_ERROR = 'MySQL: the specified edit profile does not exist';
      ELSE
        SET @US3_LAST_ERRNO = @NO_EXPERIMENT;
        SET @US3_LAST_ERROR = 'MySQL: the specified experiment does not exist';
      END IF;
      SET l_go = 0;

    ELSEIF ( verify_experiment_permission( p_personGUID, p_password, l_experimentID ) <> @OK ) THEN
      SET l_go = 0;

    ELSEIF ( p_expected IS NOT NULL AND p_level IN ( 'raw', 'edit', 'experiment' ) AND l_version <> p_expected ) THEN
      SET @US3_LAST_ERRNO = @STALE_REVISION;
      SET @US3_LAST_ERROR = 'The record changed since it was read';
      SET l_go = 0;
    END IF;

    -- The rotor calibration check every experiment delete caller already made on its own
    IF ( l_go = 1 AND p_level = 'experiment' ) THEN
      SELECT COUNT(*) INTO l_count
      FROM   rotorCalibration
      WHERE  calibrationExperimentID = l_experimentID
      FOR UPDATE;
      IF ( l_count > 0 ) THEN
        SET @US3_LAST_ERRNO = @CALIB_IN_USE;
        SET @US3_LAST_ERROR = 'Cannot delete an experiment that is associated with a rotor calibration';
        SET l_go = 0;
      END IF;
    END IF;

    -- What the GMP framework needs, as the Manage Data tool refuses it
    IF ( l_go = 1 AND p_enforce = 1 ) THEN
      SET l_template = CONCAT( '%', l_runID, '%' );

      SELECT COUNT(*) INTO l_count
      FROM   autoflow
      WHERE  filename LIKE l_template
      LOCK IN SHARE MODE;
      SELECT l_count + COUNT(*) INTO l_count
      FROM   autoflowHistory
      WHERE  filename LIKE l_template
      LOCK IN SHARE MODE;

      IF ( l_count > 0 ) THEN
        SET @US3_LAST_ERRNO = @DATA_IN_USE;
        SET @US3_LAST_ERROR = CONCAT( 'The data of run ', l_runID, ' is required by the GMP framework' );
        SET l_go = 0;

      ELSE
        SELECT COUNT(*) INTO l_count
        FROM   editedData e
        JOIN   model m ON ( m.editedDataID = e.editedDataID )
        JOIN   autoflowModelsLink l
        WHERE  ( ( p_level = 'edit' AND e.editedDataID = p_id )
              OR ( p_level = 'raw'  AND e.rawDataID    = p_id ) )
        AND    ( JSON_SEARCH( l.modelsDesc, 'one', CAST( m.modelID AS CHAR ), NULL, '$."2DSA_IT"[*].modelID' ) IS NOT NULL
              OR JSON_SEARCH( l.modelsDesc, 'one', CAST( m.modelID AS CHAR ), NULL, '$."2DSA_MC"[*].modelID' ) IS NOT NULL
              OR JSON_SEARCH( l.modelsDesc, 'one', CAST( m.modelID AS CHAR ), NULL, '$."PCSA"[*].modelID'    ) IS NOT NULL )
        LOCK IN SHARE MODE;

        IF ( l_count > 0 ) THEN
          SET @US3_LAST_ERRNO = @DATA_IN_USE;
          SET @US3_LAST_ERROR = 'A model of this data was produced within the GMP framework';
          SET l_go = 0;
        END IF;
      END IF;
    END IF;

    IF ( l_go = 1 ) THEN

      IF ( p_level IN ( 'experiment', 'rawset' ) ) THEN
        -- Make sure records match if they have related tables or not
        -- Have to do it in a couple of stages because of the constraints
        DELETE      noise
        FROM        rawData
        LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
        LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
        LEFT JOIN   noise       ON ( noise.modelID        = model.modelID )
        WHERE       rawData.experimentID = l_experimentID;

        DELETE      model, modelPerson
        FROM        rawData
        LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
        LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
        LEFT JOIN   modelPerson ON ( modelPerson.modelID  = model.modelID )
        WHERE       rawData.experimentID = l_experimentID;

        CALL delete_report_rows( NULL, l_experimentID );

        DELETE      editedData
        FROM        rawData
        LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
        WHERE       rawData.experimentID = l_experimentID;

        DELETE FROM rawData
        WHERE       experimentID = l_experimentID;

        IF ( p_level = 'experiment' ) THEN
          CALL release_run_reservations( l_experimentID, l_runID );

          DELETE FROM experimentPerson
          WHERE experimentID = l_experimentID;

          DELETE FROM speedstep
          WHERE experimentID = l_experimentID;

          DELETE FROM timestate
          WHERE experimentID = l_experimentID;

          DELETE FROM experiment
          WHERE experimentID = l_experimentID;
        END IF;

      ELSE
        -- One edit, or every edit of one raw record
        DELETE      reportDocument, documentLink
        FROM        reportDocument
        LEFT JOIN   documentLink ON ( documentLink.reportDocumentID = reportDocument.reportDocumentID )
        WHERE       reportDocument.editedDataID IN
                    ( SELECT editedDataID FROM editedData
                      WHERE ( p_level = 'edit' AND editedDataID = p_id )
                         OR ( p_level = 'raw'  AND rawDataID    = p_id ) );

        DELETE      model, noise, modelPerson, pcsa_modelrecs
        FROM        editedData
        LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
        LEFT JOIN   noise       ON ( noise.modelID        = model.modelID )
        LEFT JOIN   modelPerson ON ( modelPerson.modelID  = model.modelID )
        LEFT JOIN   pcsa_modelrecs ON ( pcsa_modelrecs.editedDataID = editedData.editedDataID )
        WHERE       ( p_level = 'edit' AND editedData.editedDataID = p_id )
        OR          ( p_level = 'raw'  AND editedData.rawDataID    = p_id );

        IF ( p_level = 'edit' ) THEN
          DELETE FROM editedData
          WHERE  editedDataID = p_id;
        ELSE
          DELETE FROM editedData
          WHERE  rawDataID = p_id;

          DELETE FROM rawData
          WHERE  rawDataID = p_id;
        END IF;
      END IF;

    END IF;

    IF ( l_own = 1 ) THEN
      COMMIT;
      SET l_own = 0;
    END IF;

  END IF;

END$$

-- DELETEs one raw data record, its edits and what hangs under them; refuses data the GMP framework needs.
-- p_expected_version is the rowVersion the caller read, or NULL to skip the stale check.
DROP PROCEDURE IF EXISTS delete_rawData_record$$
CREATE PROCEDURE delete_rawData_record ( p_personGUID       CHAR(36),
                                         p_password         VARCHAR(80),
                                         p_rawDataID        INT,
                                         p_expected_version BIGINT UNSIGNED )
  MODIFIES SQL DATA

BEGIN
  CALL expdel_core( p_personGUID, p_password, 'raw', p_rawDataID, 1, p_expected_version );
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- DELETEs one edit and what hangs under it; refuses data the GMP framework needs.
DROP PROCEDURE IF EXISTS delete_editedData_checked$$
CREATE PROCEDURE delete_editedData_checked ( p_personGUID       CHAR(36),
                                             p_password         VARCHAR(80),
                                             p_editedDataID     INT,
                                             p_expected_version BIGINT UNSIGNED )
  MODIFIES SQL DATA

BEGIN
  CALL expdel_core( p_personGUID, p_password, 'edit', p_editedDataID, 1, p_expected_version );
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- The operations this database offers to the caller. atomic_deletes says the four legacy deletes
-- run in one transaction.
DROP PROCEDURE IF EXISTS data_delete_capabilities$$
CREATE PROCEDURE data_delete_capabilities( p_person_guid CHAR(36),
                                           p_credential  VARCHAR(80) )
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  CALL config();
  SET l_status = verify_user( p_person_guid, p_credential );

  IF ( l_status = @OK ) THEN
    SELECT 'OK' AS outcome, 'atomic_deletes' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'delete_rawData_record', 1
    UNION ALL
    SELECT 'OK', 'delete_editedData_checked', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$
