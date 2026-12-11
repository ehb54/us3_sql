--
-- us3_exp_procs.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
--   These are procedures related to the experiment
-- Run as us3admin
--

DELIMITER $$

-- Verifies that the user has permission to view or modify
--  the specified experiment
DROP FUNCTION IF EXISTS verify_experiment_permission$$
CREATE FUNCTION verify_experiment_permission( p_personGUID   CHAR(36),
                                              p_password     VARCHAR(80),
                                              p_experimentID INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_experiments INT;
  DECLARE count_permissions INT;
  DECLARE status            INT;

  CALL config();
  SET status   = @ERROR;
  SET @US3_LAST_ERROR = 'MySQL: error verifying experiment permission';

  SELECT COUNT(*)
  INTO   count_experiments
  FROM   experiment
  WHERE  experimentID = p_experimentID;

  -- Take the caller from p_personGUID, which verify_user checks below.
  --  @US3_ID is not set yet, and the session could have set it to anything
  SELECT COUNT(*)
  INTO   count_permissions
  FROM   experimentPerson
  WHERE  experimentID = p_experimentID
  AND    personID = ( SELECT personID FROM people
                      WHERE  personGUID = p_personGUID );

  IF ( p_experimentID = 1 ) THEN    -- The magic ID that anyone can use temporarily
    SET count_experiments = 1;
    SET count_permissions = 1;
  END IF;

  IF ( count_experiments = 0 ) THEN
    SET @US3_LAST_ERRNO = @NO_EXPERIMENT;
    SET @US3_LAST_ERROR = 'MySQL: the specified experiment does not exist';

    SET status = @NO_EXPERIMENT;

  ELSEIF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';

    SET status = @OK;

  ELSEIF ( ( verify_user( p_personGUID, p_password ) = @OK ) &&
           ( count_permissions > 0                         ) ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';

    SET status = @OK;

  ELSE
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: you do not have permission to view or modify this experiment';

    SET status = @NOTPERMITTED;

  END IF;

  RETURN( status );

END$$

-- Verifies that the user may write to the experiment. An experiment with no run import binding is checked
--  exactly as verify_experiment_permission does. A bound experiment (a delegated accepted run) is writable
--  by an administrator as before, and otherwise only by the delegate while the binding is open.
DROP FUNCTION IF EXISTS verify_experiment_write_permission$$
CREATE FUNCTION verify_experiment_write_permission( p_personGUID   CHAR(36),
                                                    p_password     VARCHAR(80),
                                                    p_experimentID INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_person INT DEFAULT NULL;

  CALL config();

  IF ( NOT EXISTS ( SELECT 1 FROM access_run_import WHERE experimentID = p_experimentID ) ) THEN
    RETURN( verify_experiment_permission( p_personGUID, p_password, p_experimentID ) );
  END IF;

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    RETURN( verify_experiment_permission( p_personGUID, p_password, p_experimentID ) );
  END IF;

  SELECT personID INTO l_person FROM people WHERE personGUID = p_personGUID;

  IF ( verify_user( p_personGUID, p_password ) = @OK &&
       access_run_import_open( l_person, p_experimentID ) = 1 ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';
    RETURN( @OK );
  END IF;

  SET @US3_LAST_ERRNO = @NOTPERMITTED;
  SET @US3_LAST_ERROR = 'MySQL: the delegated run is not open to you for writing';
  RETURN( @NOTPERMITTED );

END$$

-- Whether the experiment is bound to an accepted delegated run
DROP FUNCTION IF EXISTS us3_experiment_bound$$
CREATE FUNCTION us3_experiment_bound( p_experimentID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM access_run_import WHERE experimentID = p_experimentID );
END$$

-- The experiment an edit profile, a model, a noise file or a model record belongs to, or NULL
DROP FUNCTION IF EXISTS us3_edit_experiment$$
CREATE FUNCTION us3_edit_experiment( p_editedDataID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN ( SELECT r.experimentID FROM editedData e JOIN rawData r ON r.rawDataID = e.rawDataID
           WHERE  e.editedDataID = p_editedDataID );
END$$

DROP FUNCTION IF EXISTS us3_model_experiment$$
CREATE FUNCTION us3_model_experiment( p_modelID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN ( SELECT us3_edit_experiment( editedDataID ) FROM model WHERE modelID = p_modelID );
END$$

DROP FUNCTION IF EXISTS us3_noise_experiment$$
CREATE FUNCTION us3_noise_experiment( p_noiseID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN ( SELECT us3_edit_experiment( editedDataID ) FROM noise WHERE noiseID = p_noiseID );
END$$

DROP FUNCTION IF EXISTS us3_mrecs_experiment$$
CREATE FUNCTION us3_mrecs_experiment( p_mrecsID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN ( SELECT us3_edit_experiment( editedDataID ) FROM pcsa_modelrecs WHERE mrecsID = p_mrecsID );
END$$

-- The gate every analysis writer applies to the experiment it attaches a record to. No experiment, or one not
--  bound to a delegated run: passes as before. A bound experiment: the caller must hold the write permission.
DROP FUNCTION IF EXISTS us3_bound_write_ok$$
CREATE FUNCTION us3_bound_write_ok( p_personGUID   CHAR(36),
                                    p_password     VARCHAR(80),
                                    p_experimentID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  IF ( p_experimentID IS NULL OR us3_experiment_bound( p_experimentID ) = 0 ) THEN
    RETURN 1;
  END IF;

  RETURN ( verify_experiment_write_permission( p_personGUID, p_password, p_experimentID ) = @OK );
END$$

-- Verifies that the user may delete experiment data. The write permission applies, and an experiment bound to
--  an accepted delegated run is never deleted through a data procedure, not even by its owner.
DROP FUNCTION IF EXISTS verify_experiment_delete_permission$$
CREATE FUNCTION verify_experiment_delete_permission( p_personGUID   CHAR(36),
                                                     p_password     VARCHAR(80),
                                                     p_experimentID INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  CALL config();
  SET l_status = verify_experiment_write_permission( p_personGUID, p_password, p_experimentID );

  IF ( l_status = @OK AND us3_experiment_bound( p_experimentID ) = 1 ) THEN
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: this experiment is bound to an accepted run and cannot be deleted';
    RETURN( @NOTPERMITTED );
  END IF;

  RETURN( l_status );
END$$

-- What exists for an experiment that a delete or discard touches, as a JSON object of counts
DROP FUNCTION IF EXISTS us3_experiment_derived$$
CREATE FUNCTION us3_experiment_derived( p_experimentID INT )
  RETURNS LONGTEXT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN JSON_OBJECT(
    'rawData',               ( SELECT COUNT(*) FROM rawData WHERE experimentID = p_experimentID ),
    'editedData',            ( SELECT COUNT(*) FROM editedData e JOIN rawData r ON r.rawDataID = e.rawDataID
                               WHERE r.experimentID = p_experimentID ),
    'model',                 ( SELECT COUNT(*) FROM model m JOIN editedData e ON e.editedDataID = m.editedDataID
                               JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = p_experimentID ),
    'modelPerson',           ( SELECT COUNT(*) FROM modelPerson mp JOIN model m ON m.modelID = mp.modelID
                               JOIN editedData e ON e.editedDataID = m.editedDataID
                               JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = p_experimentID ),
    'noise',                 ( SELECT COUNT(*) FROM noise n JOIN editedData e ON e.editedDataID = n.editedDataID
                               JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = p_experimentID ),
    'pcsa_modelrecs',        ( SELECT COUNT(*) FROM pcsa_modelrecs c JOIN editedData e ON e.editedDataID = c.editedDataID
                               JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = p_experimentID ),
    'report',                ( SELECT COUNT(*) FROM report WHERE experimentID = p_experimentID ),
    'reportDocument',        ( SELECT COUNT(*) FROM reportDocument d JOIN editedData e ON e.editedDataID = d.editedDataID
                               JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = p_experimentID ),
    'HPCAnalysisRequest',    ( SELECT COUNT(*) FROM HPCAnalysisRequest WHERE experimentID = p_experimentID ),
    'HPCDataset',            ( SELECT COUNT(*) FROM HPCDataset h JOIN HPCAnalysisRequest q
                               ON q.HPCAnalysisRequestID = h.HPCAnalysisRequestID WHERE q.experimentID = p_experimentID ),
    'HPCRequestData',        ( SELECT COUNT(*) FROM HPCRequestData d JOIN HPCDataset h ON h.HPCDatasetID = d.HPCDatasetID
                               JOIN HPCAnalysisRequest q ON q.HPCAnalysisRequestID = h.HPCAnalysisRequestID
                               WHERE q.experimentID = p_experimentID ),
    'opticalSystemSetting',  ( SELECT COUNT(*) FROM opticalSystemSetting o JOIN rawData r ON r.rawDataID = o.rawDataID
                               WHERE r.experimentID = p_experimentID ),
    'experimentProtocol',    ( SELECT COUNT(*) FROM experimentProtocol WHERE experimentID = p_experimentID ),
    'autoflow',              ( SELECT COUNT(*) FROM autoflow a JOIN experiment x
                               ON CONVERT( a.runName USING utf8 ) = CONVERT( x.runID USING utf8 )
                               WHERE x.experimentID = p_experimentID ) );
END$$

-- The derived records that stop a bound run from being discarded: everything made from the imported data
DROP FUNCTION IF EXISTS us3_experiment_derived_count$$
CREATE FUNCTION us3_experiment_derived_count( p_experimentID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_json LONGTEXT;
  SET l_json = us3_experiment_derived( p_experimentID );
  RETURN JSON_VALUE( l_json, '$.editedData' ) + JSON_VALUE( l_json, '$.model' ) + JSON_VALUE( l_json, '$.noise' )
       + JSON_VALUE( l_json, '$.pcsa_modelrecs' ) + JSON_VALUE( l_json, '$.report' )
       + JSON_VALUE( l_json, '$.reportDocument' ) + JSON_VALUE( l_json, '$.HPCAnalysisRequest' );
END$$

-- Impact preview for a delete of an experiment's data: what delete_rawData, delete_experiment and
--  clear_data_for_experiment would remove or touch. Needs the write permission.
DROP PROCEDURE IF EXISTS experiment_delete_impact$$
CREATE PROCEDURE experiment_delete_impact ( p_personGUID   CHAR(36),
                                            p_password     VARCHAR(80),
                                            p_experimentID INT )
  READS SQL DATA

BEGIN
  DECLARE l_json LONGTEXT;
  DECLARE l_bound TINYINT;

  CALL config();

  IF ( verify_experiment_write_permission( p_personGUID, p_password, p_experimentID ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
  ELSE
    SET l_json  = us3_experiment_derived( p_experimentID );
    SET l_bound = us3_experiment_bound( p_experimentID );
    SELECT @OK AS status, l_bound AS bound_run;
    SELECT 'rawData' AS item, JSON_VALUE( l_json, '$.rawData' ) + 0 AS item_count
    UNION ALL SELECT 'editedData',           JSON_VALUE( l_json, '$.editedData' ) + 0
    UNION ALL SELECT 'model',                JSON_VALUE( l_json, '$.model' ) + 0
    UNION ALL SELECT 'modelPerson',          JSON_VALUE( l_json, '$.modelPerson' ) + 0
    UNION ALL SELECT 'noise',                JSON_VALUE( l_json, '$.noise' ) + 0
    UNION ALL SELECT 'pcsa_modelrecs',       JSON_VALUE( l_json, '$.pcsa_modelrecs' ) + 0
    UNION ALL SELECT 'report',               JSON_VALUE( l_json, '$.report' ) + 0
    UNION ALL SELECT 'reportDocument',       JSON_VALUE( l_json, '$.reportDocument' ) + 0
    UNION ALL SELECT 'HPCAnalysisRequest',   JSON_VALUE( l_json, '$.HPCAnalysisRequest' ) + 0
    UNION ALL SELECT 'HPCDataset',           JSON_VALUE( l_json, '$.HPCDataset' ) + 0
    UNION ALL SELECT 'HPCRequestData',       JSON_VALUE( l_json, '$.HPCRequestData' ) + 0
    UNION ALL SELECT 'opticalSystemSetting', JSON_VALUE( l_json, '$.opticalSystemSetting' ) + 0
    UNION ALL SELECT 'experimentProtocol',   JSON_VALUE( l_json, '$.experimentProtocol' ) + 0
    UNION ALL SELECT 'autoflow',             JSON_VALUE( l_json, '$.autoflow' ) + 0;
  END IF;
END$$

-- The operation and contract version pairs of the delete preview this database supports for the caller,
--  in the form the *_save_capabilities procedures answer
DROP PROCEDURE IF EXISTS delete_impact_capabilities$$
CREATE PROCEDURE delete_impact_capabilities ( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'delete_impact' AS operation, 1 AS contract_version;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- Writes the one audit row of a delete of experiment data, with what existed before it
DROP PROCEDURE IF EXISTS us3_experiment_delete_audit$$
CREATE PROCEDURE us3_experiment_delete_audit( p_personGUID CHAR(36), p_experimentID INT, p_procedure VARCHAR(40) )
  MODIFIES SQL DATA

BEGIN
  CALL us3_access_audit( 'EXPERIMENT_DATA_DELETE',
                         ( SELECT personID FROM people WHERE personGUID = p_personGUID ),
                         'experiment', p_experimentID, us3_experiment_derived( p_experimentID ),
                         JSON_OBJECT( 'procedure', p_procedure ), NULL );
END$$

-- Discards a run that was imported for a delegated, accepted run and has no derived data. The delegate or the
--  investigator may do it. The imported rows, the import record and the experiment go, the run reservation is
--  released, and the audit row keeps the import record. A new import for the acceptance is possible again.
DROP PROCEDURE IF EXISTS access_run_discard$$
CREATE PROCEDURE access_run_discard( p_personGUID CHAR(36), p_password VARCHAR(80), p_acceptID INT )
  MODIFIES SQL DATA

access_run_discard: BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_x      INT DEFAULT NULL;
  DECLARE l_imp    INT DEFAULT NULL;
  DECLARE l_by     INT DEFAULT NULL;
  DECLARE l_inv    INT DEFAULT NULL;
  DECLARE l_prot   INT DEFAULT NULL;
  DECLARE l_runID  VARCHAR(255) DEFAULT NULL;
  DECLARE l_old    LONGTEXT;

  CALL config();
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
    LEAVE access_run_discard;
  END IF;
  SET l_actor = @US3_ID;

  SELECT i.importID, i.experimentID, a.accepted_by, a.investigatorID, a.protocolID
  INTO   l_imp, l_x, l_by, l_inv, l_prot
  FROM   access_run_import i JOIN access_accepted_run a ON a.acceptID = i.acceptID
  WHERE  i.acceptID = p_acceptID;

  IF ( l_imp IS NULL OR ( l_actor <> l_by AND l_actor <> l_inv ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_run_discard;
  END IF;

  IF ( us3_experiment_derived_count( l_x ) > 0 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_run_discard;
  END IF;

  SELECT runID INTO l_runID FROM experiment WHERE experimentID = l_x;
  SET l_old = JSON_OBJECT( 'importID', l_imp, 'acceptID', p_acceptID, 'experimentID', l_x, 'runID', l_runID,
                           'derived', us3_experiment_derived( l_x ) );

  DELETE o FROM opticalSystemSetting o JOIN rawData r ON r.rawDataID = o.rawDataID WHERE r.experimentID = l_x;
  DELETE FROM rawData WHERE experimentID = l_x;
  CALL release_run_reservations( l_x, l_runID );
  DELETE FROM experimentPerson WHERE experimentID = l_x;
  DELETE FROM speedstep WHERE experimentID = l_x;
  DELETE FROM timestate WHERE experimentID = l_x;
  DELETE FROM experimentProtocol WHERE experimentID = l_x;
  DELETE FROM experiment WHERE experimentID = l_x;
  DELETE FROM access_run_import WHERE importID = l_imp;

  CALL us3_access_audit( 'RUN_DISCARD', l_actor, 'protocol', l_prot, l_old, NULL, NULL );
  SELECT @OK AS status;
END$$

-- Read-only report for the upgrade: databases where the placeholder IDs 1 hold real records
DROP PROCEDURE IF EXISTS access_sentinel_check$$
CREATE PROCEDURE access_sentinel_check()
  READS SQL DATA

BEGIN
  SELECT 'experiment 1 is a real experiment' AS finding, COUNT(*) AS item_count
  FROM   experiment WHERE experimentID = 1
  UNION ALL
  SELECT 'experiment 1 has linked people', COUNT(*) FROM experimentPerson WHERE experimentID = 1
  UNION ALL
  SELECT 'editedData 1 is attached to raw data', COUNT(*) FROM editedData WHERE editedDataID = 1 AND rawDataID IS NOT NULL
  UNION ALL
  SELECT 'records linked to editedData 1 (models, noise, model records)',
         ( SELECT COUNT(*) FROM model WHERE editedDataID = 1 )
       + ( SELECT COUNT(*) FROM noise WHERE editedDataID = 1 )
       + ( SELECT COUNT(*) FROM pcsa_modelrecs WHERE editedDataID = 1 );
END$$

-- Verifies that the operator has permission to operate the instrument,
--  and that the instrument is in the right lab
DROP FUNCTION IF EXISTS verify_operator_permission$$
CREATE FUNCTION verify_operator_permission( p_personGUID   CHAR(36),
                                            p_password     VARCHAR(80),
                                            p_labID        INT,
                                            p_instrumentID INT,
                                            p_operatorID   INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_instruments INT;
  DECLARE count_labs        INT;

  CALL config();
  SET @US3_LAST_ERRNO = @ERROR;
  SET @US3_LAST_ERROR = 'MySQL: error verifying operator permission';

  -- Check permits for this instrument and this operator
  SELECT COUNT(*)
  INTO   count_instruments
  FROM   permits
  WHERE  personID     = p_operatorID 
  AND    instrumentID = p_instrumentID;

  -- Check location of instrument
  SELECT COUNT(*)
  INTO   count_labs
  FROM   instrument
  WHERE  instrumentID = p_instrumentID
  AND    labID        = p_labID;
 
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: you do not have permission to use this instrument';

  ELSEIF ( count_labs < 1 ) THEN
    SET @US3_LAST_ERRNO = @BADLABLOCATION;
    SET @US3_LAST_ERROR = 'MySQL: that instrument is not located in that lab';

  ELSEIF ( count_instruments < 1 ) THEN
    SET @US3_LAST_ERRNO = @BADOPERATOR;
    SET @US3_LAST_ERROR = 'MySQL: operator is not permitted to work on this instrument';

  ELSE
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';

  END IF;

  RETURN( @US3_LAST_ERRNO );

END$$

-- Returns the count of experiments associated with p_ID
--  If p_ID = 0, retrieves count of all experiments in db
--  Regular user can only get count of his own experiments
DROP FUNCTION IF EXISTS count_experiments$$
CREATE FUNCTION count_experiments( p_personGUID   CHAR(36),
                                   p_password     VARCHAR(80),
                                   p_ID           INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  
  DECLARE count_experiments INT;

  CALL config();
  SET count_experiments = 0;

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    -- This is an admin; he can get more info
    IF ( p_ID > 0 ) THEN
      SELECT COUNT(*)
      INTO   count_experiments
      FROM   experimentPerson
      WHERE  personID = p_ID;

    ELSE
      SELECT COUNT(*)
      INTO   count_experiments
      FROM   experimentPerson;

    END IF;

  ELSEIF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( (p_ID != 0) && (p_ID != @US3_ID) ) THEN
      -- Uh oh, can't do that
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: you do not have permission to view those experiments';
     
    ELSE
      -- This person is asking about his own experiments
      -- Ignore p_experimentID and return user's own
      SELECT COUNT(*)
      INTO   count_experiments
      FROM   experimentPerson
      WHERE  personID = @US3_ID;

    END IF;
    
  END IF;

  RETURN( count_experiments );

END$$

-- INSERTs a new experiment with the specified information
-- Run ID reservations: one row per investigator and run ID they have used.
-- Releases an experiment's run ID for each of its investigators that no other
-- of their experiments still uses.
DROP PROCEDURE IF EXISTS release_run_reservations$$
CREATE PROCEDURE release_run_reservations ( p_experimentID INT,
                                            p_runID        VARCHAR(255) )
  MODIFIES SQL DATA

BEGIN
  DELETE r
  FROM   experimentRunReservation r
  JOIN   experimentPerson ep ON ( ep.personID = r.personID AND ep.experimentID = p_experimentID )
  WHERE  r.runID = p_runID
  AND    NOT EXISTS ( SELECT 1
                      FROM   experimentPerson ep2
                      JOIN   experiment e2 ON ( e2.experimentID = ep2.experimentID )
                      WHERE  ep2.personID = r.personID
                      AND    e2.runID = p_runID
                      AND    e2.experimentID <> p_experimentID );

END$$

DROP PROCEDURE IF EXISTS new_experiment$$
CREATE PROCEDURE new_experiment ( p_personGUID   CHAR(36),
                                  p_password     VARCHAR(80),
                                  p_expGUID      CHAR(36),
                                  p_projectID    INT,
                                  p_runID        VARCHAR(255),
                                  p_labID        INT,
                                  p_instrumentID INT,
                                  p_operatorID   INT,
                                  p_rotorID      INT,
                                  p_calibrationID INT,
                                  p_type         VARCHAR(30),
                                  p_runType      ENUM( 'RA', 'RI', 'IP', 'FI', 'WA', 'WI' ),
                                  p_RIProfile    LONGTEXT,
                                  p_runTemp      FLOAT,
                                  p_label        VARCHAR(80),
                                  p_comment      TEXT,
                                  p_centrifugeProtocol TEXT,
                                  p_ownerID      INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_experimentID INT;
  DECLARE l_count_runID  INT;
  DECLARE duplicate_key  TINYINT DEFAULT 0;

  DECLARE l_reserved     TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  -- Any other error ends the call: a reservation it made is released first, so an
  -- autocommitted save that failed does not keep the run ID
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF ( l_reserved = 1 ) THEN
      DELETE FROM experimentRunReservation WHERE personID = p_ownerID AND runID = p_runID;
    END IF;
    RESIGNAL;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;
 
  IF ( ( verify_user( p_personGUID, p_password ) = @OK           )   &&
       ( verify_operator_permission( p_personGUID, p_password, 
          p_labID, p_instrumentID, p_operatorID ) = @OK          )   &&
       ( check_GUID( p_personGUID, p_password, p_expGUID ) = @OK )   &&
       ( verify_owner_permission( p_personGUID, p_password, p_ownerID, NULL ) = @OK ) ) THEN
    -- Can't have duplicate run ID's for this investigator
    SELECT COUNT(*)
    INTO   l_count_runID
    FROM   experimentPerson p, experiment e
    WHERE  p.experimentID = e.experimentID
    AND e.runID = p_runID
    AND    p.personID = p_ownerID;

    IF ( l_count_runID = 0 ) THEN
      -- The reservation's unique key serializes concurrent creates of one run ID
      INSERT INTO experimentRunReservation SET
        personID = p_ownerID,
        runID    = p_runID;

      IF ( duplicate_key = 1 ) THEN
        SET l_count_runID = 1;
      ELSE
        SET l_reserved = 1;
      END IF;

    END IF;

    IF ( l_count_runID > 0 ) THEN
      SET @US3_LAST_ERRNO = @DUPFIELD;
      SET @US3_LAST_ERROR = "MySQL: Duplicate runID in experiment table";

    ELSE
      IF ( p_runType != 'RI' ) THEN
        SET p_RIProfile = '';
      END IF;

      INSERT INTO experiment SET
        projectID          = p_projectID,
        experimentGUID     = p_expGUID,
        runID              = p_runID,
        labID              = p_labID,
        instrumentID       = p_instrumentID,
        operatorID         = p_operatorID,
        rotorID            = p_rotorID,
        rotorCalibrationID = p_calibrationID,
        type               = p_type,
        runType            = p_runType,
        RIProfile          = p_RIProfile,
        runTemp            = p_runTemp,
        label              = p_label,
        comment            = p_comment,
        centrifugeProtocol = p_centrifugeProtocol,
        dateBegin          = NOW(),
        dateUpdated        = NOW() ;
  
      IF ( duplicate_key = 1 ) THEN
        SET @US3_LAST_ERRNO = @INSERTDUP;
        SET @US3_LAST_ERROR = "MySQL: Duplicate entry for experimentGUID field";

        DELETE FROM experimentRunReservation
        WHERE  personID = p_ownerID AND runID = p_runID;

      ELSE
        SET @LAST_INSERT_ID  = LAST_INSERT_ID();
    
        INSERT INTO experimentPerson SET
          experimentID = @LAST_INSERT_ID,
          personID     = p_ownerID;

      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs an existing experiment with the specified information
DROP PROCEDURE IF EXISTS update_experiment$$
CREATE PROCEDURE update_experiment ( p_personGUID   CHAR(36),
                                     p_password     VARCHAR(80),
                                     p_experimentID INT,
                                     p_expGUID      CHAR(36),
                                     p_projectID    INT,
                                     p_runID        VARCHAR(255),
                                     p_labID        INT,
                                     p_instrumentID INT,
                                     p_operatorID   INT,
                                     p_rotorID      INT,
                                     p_calibrationID INT,
                                     p_type         VARCHAR(30),
                                     p_runType      ENUM( 'RA', 'RI', 'IP', 'FI', 'WA', 'WI' ),
                                     p_RIProfile    LONGTEXT,
                                     p_runTemp      FLOAT,
                                     p_label        VARCHAR(80),
                                     p_comment      TEXT,
                                     p_centrifugeProtocol TEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_count_runID  INT;
  DECLARE l_expGUID      CHAR(36);
  DECLARE l_oldRunID     VARCHAR(80);
  DECLARE l_renamed      TINYINT DEFAULT 0;
  DECLARE duplicate_key  TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  -- Any other error ends the call: the new run ID it reserved is released first
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF ( l_renamed = 1 ) THEN
      CALL release_run_reservations( p_experimentID, p_runID );
    END IF;
    RESIGNAL;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( ( verify_experiment_write_permission( p_personGUID, p_password, p_experimentID ) = @OK ) &&
       ( verify_operator_permission( p_personGUID, p_password, 
          p_labID, p_instrumentID, p_operatorID ) = @OK )                                 &&
       ( check_GUID( p_personGUID, p_password, p_expGUID ) = @OK ) ) THEN
    -- Let's make sure we don't result in a duplicate run ID's for this investigator
    --  through renaming or some such
    SELECT COUNT(*)
    INTO   l_count_runID
    FROM   experimentPerson p, experiment e
    WHERE  p.experimentID = e.experimentID
    AND    e.runID = p_runID
    AND e.experimentID != p_experimentID
    AND    p.personID IN ( SELECT personID FROM experimentPerson WHERE experimentID = p_experimentID );

    -- A changed run ID is reserved for each investigator before the rename
    SELECT runID
    INTO   l_oldRunID
    FROM   experiment
    WHERE  experimentID = p_experimentID
    FOR UPDATE;

    IF ( l_count_runID = 0 AND NOT ( l_oldRunID = p_runID ) ) THEN
      SET l_renamed = 1;
      INSERT INTO experimentRunReservation ( personID, runID )
        SELECT personID, p_runID
        FROM   experimentPerson
        WHERE  experimentID = p_experimentID;

      IF ( duplicate_key = 1 ) THEN
        SET l_count_runID = 1;
      END IF;

    END IF;

    IF ( l_count_runID > 0 ) THEN
      SET @US3_LAST_ERRNO = @DUPFIELD;
      SET @US3_LAST_ERROR = "MySQL: Duplicate runID in experiment table";

    ELSE
      -- Keep MySQL from having trouble with duplicate GUID's
      SELECT experimentGUID
      INTO   l_expGUID
      FROM   experiment
      WHERE  experimentID = p_experimentID;

      IF ( p_runType != 'RI' ) THEN
        SET p_RIProfile = '';
      END IF;

      IF ( STRCMP( l_expGUID, p_expGUID ) = 0 ) THEN
        UPDATE experiment SET
          -- don't update experimentGUID here
          projectID          = p_projectID,
          runID              = p_runID,
          labID              = p_labID,
          instrumentID       = p_instrumentID,
          operatorID         = p_operatorID,
          rotorID            = p_rotorID,
          rotorCalibrationID = p_calibrationID,
          type               = p_type,
          runType            = p_runType,
          RIProfile          = p_RIProfile,
          runTemp            = p_runTemp,
          label              = p_label,
          comment            = p_comment,
          centrifugeProtocol = p_centrifugeProtocol,
          dateUpdated        = NOW()
        WHERE experimentID   = p_experimentID;

      ELSE
        UPDATE experiment SET
          experimentGUID     = p_expGUID,
          projectID          = p_projectID,
          runID              = p_runID,
          labID              = p_labID,
          instrumentID       = p_instrumentID,
          operatorID         = p_operatorID,
          rotorID            = p_rotorID,
          rotorCalibrationID = p_calibrationID,
          type               = p_type,
          runType            = p_runType,
          RIProfile          = p_RIProfile,
          runTemp            = p_runTemp,
          label              = p_label,
          comment            = p_comment,
          centrifugeProtocol = p_centrifugeProtocol,
          dateUpdated        = NOW()
        WHERE experimentID   = p_experimentID;

        IF ( duplicate_key = 1 ) THEN
          SET @US3_LAST_ERRNO = @INSERTDUP;
          SET @US3_LAST_ERROR = "MySQL: Duplicate entry for experimentGUID field";
    
        END IF;

      END IF;

      IF ( l_renamed = 1 AND @US3_LAST_ERRNO = @OK ) THEN
        CALL release_run_reservations( p_experimentID, l_oldRunID );
      ELSEIF ( l_renamed = 1 ) THEN
        CALL release_run_reservations( p_experimentID, p_runID );
      END IF;

    END IF;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Returns the experimentID, runID, and type of all experiments associated with p_ID
--  If p_ID = 0, retrieves information about all experiments in db
--  Regular user can only get info about his own experiments
DROP PROCEDURE IF EXISTS get_experiment_desc$$
CREATE PROCEDURE get_experiment_desc ( p_personGUID CHAR(36),
                                       p_password   VARCHAR(80),
                                       p_ID         INT )
  READS SQL DATA

BEGIN

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    -- This is an admin; he can get more info
    IF ( count_experiments( p_personGUID, p_password, p_ID ) < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
   
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;
  
      IF ( p_ID > 0 ) THEN
        SELECT   e.experimentID, runID, type, runType, label,
                 timestamp2UTC( dateUpdated ) AS UTC_dateUpdated
        FROM     experiment e, experimentPerson p
        WHERE    e.experimentID = p.experimentID
        AND      p.personID = p_ID
        ORDER BY runID;
   
      ELSE
        SELECT   e.experimentID, runID, type, runType, label,
                 timestamp2UTC( dateUpdated ) AS UTC_dateUpdated
        FROM     experiment e, experimentPerson p
        WHERE    e.experimentID = p.experimentID
        ORDER BY runID;

      END IF;

    END IF;

  ELSEIF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( (p_ID != 0) && (p_ID != @US3_ID) ) THEN
      -- Uh oh, can't do that
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: you do not have permission to view this experiment';
     
      SELECT @US3_LAST_ERRNO AS status;

    ELSEIF ( count_experiments( p_personGUID, p_password, @US3_ID ) < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
   
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      -- Ok, user wants his own info
      SELECT @OK AS status;

      SELECT   e.experimentID, runID, type, runType
      FROM     experiment e, experimentPerson p
      WHERE    e.experimentID = p.experimentID
      AND      p.personID = @US3_ID
      ORDER BY runID;

    END IF;

  END IF;

END$$

-- Returns a more complete list of information about one experiment
DROP PROCEDURE IF EXISTS get_experiment_info$$
CREATE PROCEDURE get_experiment_info ( p_personGUID   CHAR(36),
                                       p_password     VARCHAR(80),
                                       p_experimentID INT )
  READS SQL DATA

BEGIN
  DECLARE count_experiments INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_experiments
  FROM       experiment
  WHERE      experimentID = p_experimentID;

  IF ( verify_experiment_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    IF ( count_experiments = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   experimentGUID, projectID, runID, labID, instrumentID, 
               operatorID, rotorID, rotorCalibrationID, type, runTemp, label, comment, 
               centrifugeProtocol, timestamp2UTC( dateUpdated ) AS UTC_dateUpdated, 
               personID, runType, RIProfile
      FROM     experiment e, experimentPerson ep
      WHERE    e.experimentID = ep.experimentID
      AND      e.experimentID = p_experimentID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- Returns a more complete list of information about one experiment
-- Differs from previous procedure by searching by runID and personID
DROP PROCEDURE IF EXISTS get_experiment_info_by_runID$$
CREATE PROCEDURE get_experiment_info_by_runID ( p_personGUID CHAR(36),
                                                p_password   VARCHAR(80),
                                                p_runID      VARCHAR(255),
                                                p_ID         INT )
  READS SQL DATA

BEGIN
  DECLARE count_experiments INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    -- This is an admin; he can get more info
    SELECT COUNT(*)
    INTO   count_experiments
    FROM   experiment exp, experimentPerson ep
    WHERE  exp.experimentID = ep.experimentID
    AND    ep.personID      = p_ID
    AND    runID            = p_runID;

    -- In this particular case, setting p_ID = 0 isn't particularly useful
    --  and can lead to confusion, so let's trap it
    IF ( p_ID = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_PERSON;
      SET @US3_LAST_ERROR = 'MySQL: No user with that ID exists';

      SELECT @US3_LAST_ERRNO AS status;

    ELSEIF ( count_experiments = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT projectID, ep.experimentID, experimentGUID, labID, instrumentID, 
             operatorID, rotorID, rotorCalibrationID, type, runTemp, label, comment, 
             centrifugeProtocol, timestamp2UTC( dateUpdated ) AS UTC_dateUpdated, 
             personID, runType, RIProfile
      FROM   experiment exp, experimentPerson ep
      WHERE  exp.experimentID   = ep.experimentID
      AND    ep.personID        = p_ID
      AND    runID              = p_runID;

    END IF;

  ELSEIF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT COUNT(*)
    INTO   count_experiments
    FROM   experiment exp, experimentPerson ep
    WHERE  exp.experimentID = ep.experimentID
    AND    ep.personID      = @US3_ID
    AND    runID            = p_runID;

    IF ( count_experiments = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT projectID, ep.experimentID, experimentGUID, labID, instrumentID, 
             operatorID, rotorID, rotorCalibrationID, type, runTemp, label, comment, 
             centrifugeProtocol, timestamp2UTC( dateUpdated ) AS UTC_dateUpdated, 
             personID, runType, RIProfile
      FROM   experiment exp, experimentPerson ep
      WHERE  exp.experimentID   = ep.experimentID
      AND    ep.personID        = @US3_ID
      AND    runID              = p_runID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- [OLD - where prot_DEV starts from 4. EDIT ] CLEAR edit profiles, models, noises and reports for rawdata accosiated with expID
DROP PROCEDURE IF EXISTS clear_data_for_experiment_old$$
CREATE PROCEDURE clear_data_for_experiment_old ( p_personGUID   CHAR(36),
                                     	   p_password     VARCHAR(80),
                                     	   p_experimentID INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_reportID  INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET l_reportID = 0;
  
  IF ( verify_experiment_delete_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    CALL us3_experiment_delete_audit( p_personGUID, p_experimentID, 'clear_data_for_experiment_old' );


    -- Make sure records match if they have related tables or not
    -- Have to do it in a couple of stages because of the constraints
    DELETE      noise
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   noise       ON ( noise.modelID        = model.modelID )
    WHERE       rawData.experimentID = p_experimentID;

    DELETE      model, modelPerson
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   modelPerson ON ( modelPerson.modelID  = model.modelID )
    WHERE       rawData.experimentID = p_experimentID;

    -- Delete any associated reports
    SELECT reportID INTO l_reportID
    FROM   report
    WHERE  experimentID = p_experimentID;

    IF ( l_reportID > 0 ) THEN
       CALL delete_report( p_personGUID, p_password, l_reportID );
    END IF;

    DELETE      editedData
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    WHERE       rawData.experimentID = p_experimentID;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- CLEAR edit profiles, models, noises, reports & rawData accosiated with expID for ProtoDev()
DROP PROCEDURE IF EXISTS clear_data_for_experiment$$
CREATE PROCEDURE clear_data_for_experiment ( p_personGUID   CHAR(36),
                                     	   p_password     VARCHAR(80),
                                     	   p_experimentID INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_reportID  INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET l_reportID = 0;
  
  IF ( verify_experiment_delete_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    CALL us3_experiment_delete_audit( p_personGUID, p_experimentID, 'clear_data_for_experiment' );


    -- Make sure records match if they have related tables or not
    -- Have to do it in a couple of stages because of the constraints
    DELETE      noise
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   noise       ON ( noise.modelID        = model.modelID )
    WHERE       rawData.experimentID = p_experimentID;

    DELETE      model, modelPerson
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   modelPerson ON ( modelPerson.modelID  = model.modelID )
    WHERE       rawData.experimentID = p_experimentID;

    -- Delete any associated reports
    CALL delete_report_rows( NULL, p_experimentID );

    DELETE      editedData
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    WHERE       rawData.experimentID = p_experimentID;

    DELETE FROM rawData
    WHERE       experimentID = p_experimentID;

    CALL release_run_reservations( p_experimentID,
                                   ( SELECT runID FROM experiment WHERE experimentID = p_experimentID ) );

    DELETE FROM experimentPerson
    WHERE experimentID = p_experimentID;

    DELETE FROM speedstep
    WHERE experimentID = p_experimentID;

    DELETE FROM timestate
    WHERE experimentID = p_experimentID;

    DELETE FROM experiment
    WHERE experimentID = p_experimentID;   

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- DELETEs an experiment, plus information in related tables
DROP PROCEDURE IF EXISTS delete_experiment$$
CREATE PROCEDURE delete_experiment ( p_personGUID   CHAR(36),
                                     p_password     VARCHAR(80),
                                     p_experimentID INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE no_more_requestIDs TINYINT DEFAULT 0;
  DECLARE l_requestID INT;
  DECLARE l_reportID  INT;

  -- Cursor for iterating through HPC requestID's
  DECLARE request_csr CURSOR FOR
    SELECT HPCAnalysisRequestID FROM HPCAnalysisRequest
    WHERE  experimentID = p_experimentID;

  DECLARE CONTINUE HANDLER FOR NOT FOUND 
    SET no_more_requestIDs = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET no_more_requestIDs = 0;

  IF ( verify_experiment_delete_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    CALL us3_experiment_delete_audit( p_personGUID, p_experimentID, 'delete_experiment' );


    -- Make sure records match if they have related tables or not
    -- Have to do it in a couple of stages because of the constraints
    DELETE      noise
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   noise       ON ( noise.modelID        = model.modelID )
    WHERE       rawData.experimentID = p_experimentID;

    DELETE      model, modelPerson
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    LEFT JOIN   model       ON ( model.editedDataID   = editedData.editedDataID )
    LEFT JOIN   modelPerson ON ( modelPerson.modelID  = model.modelID )
    WHERE       rawData.experimentID = p_experimentID;

    -- Delete all the HPC info
    --  Commented out for now, to retain for data mining, etc.
    -- OPEN request_csr;
    -- request_loop:REPEAT
    --   FETCH request_csr INTO l_requestID;
    --   IF ( no_more_requestIDs = 0 ) THEN
    --     CALL delete_HPCRequest( p_personGUID, p_password, l_requestID );
    --   END IF;
    -- UNTIL no_more_requestIDs
    -- END REPEAT request_loop;
    -- CLOSE request_csr;
    -- SET no_more_requestIDs = 0;

    -- Delete any associated reports
    CALL delete_report_rows( NULL, p_experimentID );

    DELETE      editedData
    FROM        rawData
    LEFT JOIN   editedData  ON ( editedData.rawDataID = rawData.rawDataID )
    WHERE       rawData.experimentID = p_experimentID;

    DELETE FROM rawData
    WHERE       experimentID = p_experimentID;

    CALL release_run_reservations( p_experimentID,
                                   ( SELECT runID FROM experiment WHERE experimentID = p_experimentID ) );

    DELETE FROM experimentPerson
    WHERE experimentID = p_experimentID;

    DELETE FROM speedstep
    WHERE experimentID = p_experimentID;

    DELETE FROM timestate
    WHERE experimentID = p_experimentID;

    DELETE FROM experiment
    WHERE experimentID = p_experimentID;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- DELETEs an HPC request, plus information in related tables
DROP PROCEDURE IF EXISTS delete_HPCRequest$$
CREATE PROCEDURE delete_HPCRequest ( p_personGUID   CHAR(36),
                                     p_password     VARCHAR(80),
                                     p_requestID    INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_investigatorGUID CHAR(36);
  DECLARE l_method           ENUM('2DSA','2DSA_MW','GA','GA_MW','GA_SC','DMGA','PCSA');
  DECLARE l_allowed          TINYINT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  -- First find out the investigatorGUID, so we can see if this is the user's own data
  SELECT    investigatorGUID
  INTO      l_investigatorGUID
  FROM      HPCAnalysisRequest
  WHERE     HPCAnalysisRequestID = p_requestID;

  -- Then get the method, so we can later delete appropriate settings table
  SELECT    method
  INTO      l_method
  FROM      HPCAnalysisRequest
  WHERE     HPCAnalysisRequestID = p_requestID;

  -- Either we're an admin or we're a regular user but it's our own analysis
  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) ||
       ( ( verify_user( p_personGUID, p_password ) = @OK ) &&
         ( l_investigatorGUID = p_personGUID )           )              ) THEN
    SET l_allowed = 1;
  END IF;

  -- A request the dispatcher has not finished with is kept
  IF ( l_allowed = 1 AND EXISTS ( SELECT 1 FROM dispatch_request
                                  WHERE  HPCAnalysisRequestID = p_requestID
                                  AND    state NOT IN ( 'CLOSED', 'FAILED', 'EXPIRED', 'CANCELLED' ) ) ) THEN
    SET l_allowed = 0;
  END IF;

  IF ( l_allowed = 1 ) THEN
  
    -- Make sure records match if they have related tables or not
    -- Have to do it in a couple of stages because of the constraints
    DELETE      HPCAnalysisResultData, noise
    FROM        HPCAnalysisResult
    LEFT JOIN   HPCAnalysisResultData
      ON        ( HPCAnalysisResult.HPCAnalysisResultID = HPCAnalysisResultData.HPCAnalysisResultID )
    LEFT JOIN   noise
      ON        ( HPCAnalysisResultData.resultID = noise.noiseID )
    WHERE       HPCAnalysisResultData.HPCAnalysisResultType = 'noise'
    AND         HPCAnalysisResult.HPCAnalysisRequestID = p_requestID;

    DELETE      HPCAnalysisResultData, model, modelPerson
    FROM        HPCAnalysisResult
    LEFT JOIN   HPCAnalysisResultData
      ON        ( HPCAnalysisResult.HPCAnalysisResultID = HPCAnalysisResultData.HPCAnalysisResultID )
    LEFT JOIN   model       ON ( HPCAnalysisResultData.resultID = model.modelID )
    LEFT JOIN   modelPerson ON ( model.modelID  = modelPerson.modelID )
    WHERE       HPCAnalysisResultData.HPCAnalysisResultType = 'model'
    AND         HPCAnalysisResult.HPCAnalysisRequestID = p_requestID;

    DELETE FROM HPCAnalysisResult
    WHERE       HPCAnalysisResult.HPCAnalysisRequestID = p_requestID;

    DELETE      HPCDataset, HPCRequestData
    FROM        HPCAnalysisRequest
    LEFT JOIN   HPCDataset
      ON        ( HPCAnalysisRequest.HPCAnalysisRequestID = HPCDataset.HPCAnalysisRequestID )
    LEFT JOIN   HPCRequestData
      ON        ( HPCDataset.HPCDatasetID = HPCDataset.HPCDatasetID )
    WHERE       HPCAnalysisRequest.HPCAnalysisRequestID = p_requestID;

    IF ( l_method = '2DSA' ) THEN
      DELETE FROM 2DSA_Settings
      WHERE       HPCAnalysisRequestID = p_requestID;
  
    ELSEIF ( l_method = '2DSA_MW' ) THEN
      DELETE FROM 2DSA_MW_Settings
      WHERE       HPCAnalysisRequestID = p_requestID;
  
    ELSEIF ( l_method = 'GA_MW' ) THEN
      DELETE FROM GA_MW_Settings
      WHERE       HPCAnalysisRequestID = p_requestID;
  
    ELSEIF ( l_method = 'GA_SC' ) THEN
      DELETE FROM GA_SC_Settings
      WHERE       HPCAnalysisRequestID = p_requestID;
  
    ELSEIF ( l_method = 'GA' ) THEN
      DELETE      GA_Settings, HPCSoluteData
      FROM        GA_Settings
      LEFT JOIN   HPCSoluteData
        ON        ( GA_Settings.GA_SettingsID = HPCSoluteData.GA_SettingsID )
      WHERE       HPCAnalysisRequestID = p_requestID;

    ELSEIF ( l_method = 'DMGA' ) THEN
      DELETE FROM DMGA_Settings
      WHERE       HPCAnalysisRequestID = p_requestID;
  
    ELSEIF ( l_method = 'PCSA' ) THEN
      DELETE FROM PCSA_Settings
      WHERE       HPCAnalysisRequestID = p_requestID;
  
    END IF;

    -- Finally, the parent HPC table
    DELETE FROM HPCAnalysisRequest
    WHERE       HPCAnalysisRequestID = p_requestID;

  ELSE

    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: you do not have permission to delete this analysis';

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- HPC jobs and dispatch: who a job's people are, and who may view, cancel, submit and be dispatched.
-- Pages and the dispatch worker ask these routines instead of applying their own rules. A decision uses the
-- person's effective level (groups included) read now, never a level the caller carries.


-- The level a person works at, or NULL when there is no such person
DROP FUNCTION IF EXISTS us3_person_authority$$
CREATE FUNCTION us3_person_authority( p_personID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_base INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_base = NULL;

  SELECT userlevel INTO l_base FROM people WHERE personID = p_personID;
  IF ( l_base IS NULL ) THEN
    RETURN NULL;
  END IF;
  RETURN us3_effective_level( p_personID, l_base );
END$$

-- What the dispatch worker rechecks for a request's submitter. No row when the person does not exist.
DROP PROCEDURE IF EXISTS dispatch_person_authority$$
CREATE PROCEDURE dispatch_person_authority( p_personID INT )
  READS SQL DATA

BEGIN
  SELECT us3_person_authority( personID ) AS effective_level, activated, account_enabled, clusterAuthorizations
  FROM   people
  WHERE  personID = p_personID;
END$$

-- How a person takes part in a job, by id: 'submitter', 'investigator' or NULL. The HPC request names its
-- people by GUID and the dispatch request by id; either or both may be given.
DROP FUNCTION IF EXISTS us3_job_participant$$
CREATE FUNCTION us3_job_participant( p_personID INT, p_HPCAnalysisRequestID INT, p_dispatchRequestID INT )
  RETURNS VARCHAR(12)
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_guid CHAR(36) DEFAULT NULL;
  DECLARE l_sub  INT DEFAULT 0;
  DECLARE l_inv  INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_guid = l_guid;

  IF ( p_personID IS NULL ) THEN
    RETURN NULL;
  END IF;
  SELECT personGUID INTO l_guid FROM people WHERE personID = p_personID;

  IF ( p_HPCAnalysisRequestID IS NOT NULL AND l_guid IS NOT NULL AND l_guid <> '' ) THEN
    SELECT COUNT(*) INTO l_sub FROM HPCAnalysisRequest
    WHERE  HPCAnalysisRequestID = p_HPCAnalysisRequestID AND submitterGUID = l_guid;
    SELECT COUNT(*) INTO l_inv FROM HPCAnalysisRequest
    WHERE  HPCAnalysisRequestID = p_HPCAnalysisRequestID AND investigatorGUID = l_guid;
  END IF;
  IF ( p_dispatchRequestID IS NOT NULL ) THEN
    SELECT l_sub + COUNT(*) INTO l_sub FROM dispatch_request
    WHERE  dispatchRequestID = p_dispatchRequestID AND submitterID = p_personID;
    SELECT l_inv + COUNT(*) INTO l_inv FROM dispatch_request
    WHERE  dispatchRequestID = p_dispatchRequestID AND investigatorID = p_personID;
  END IF;

  IF ( l_sub > 0 ) THEN
    RETURN 'submitter';
  END IF;
  IF ( l_inv > 0 ) THEN
    RETURN 'investigator';
  END IF;
  RETURN NULL;
END$$

-- Whether the signed-in person may cancel a job of this instance. Give the HPC request, the dispatch
-- request or both. One rule for every page:
--   level 2 cancels a job they submitted or are the investigator of (by id, never by email);
--   level 3, 4 and 5 cancel any job of this instance; levels 0 and 1 never.
-- A job of another instance is never cancelled, whatever the level: the decision is made in the instance
-- database the job belongs to.
-- A dispatch request that is finished or already being cancelled is refused. The result is the status,
-- the scope ('own' or 'instance'), the person's part in the job and, for a refusal, the reason.
-- p_audit = 1 records the decision (use it when the page is about to act); 0 only answers.
DROP PROCEDURE IF EXISTS job_cancel_decision$$
CREATE PROCEDURE job_cancel_decision( p_token VARCHAR(128), p_HPCAnalysisRequestID INT, p_dispatchRequestID INT,
                                      p_audit TINYINT )
  MODIFIES SQL DATA

job_cancel_decision: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_part  VARCHAR(12) DEFAULT NULL;
  DECLARE l_scope VARCHAR(8) DEFAULT NULL;
  DECLARE l_state VARCHAR(24) DEFAULT NULL;
  DECLARE l_canc  INT DEFAULT 0;
  DECLARE l_link  INT DEFAULT NULL;
  DECLARE l_n     INT DEFAULT 0;
  DECLARE l_target VARCHAR(64);
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_state = l_state;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'no_session' AS reason;
    LEAVE job_cancel_decision;
  END IF;
  SET l_level = us3_person_authority( l_actor );
  IF ( l_level IS NULL OR l_level < 2 OR l_level > 5 ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'level' AS reason;
    LEAVE job_cancel_decision;
  END IF;

  -- The job must be one of this instance
  IF ( p_HPCAnalysisRequestID IS NULL AND p_dispatchRequestID IS NULL ) THEN
    SELECT @NOROWS AS status, NULL AS scope, NULL AS part, 'not_found' AS reason;
    LEAVE job_cancel_decision;
  END IF;
  IF ( p_HPCAnalysisRequestID IS NOT NULL ) THEN
    SELECT COUNT(*) INTO l_n FROM HPCAnalysisRequest WHERE HPCAnalysisRequestID = p_HPCAnalysisRequestID;
    IF ( l_n = 0 ) THEN
      SELECT @NOROWS AS status, NULL AS scope, NULL AS part, 'not_found' AS reason;
      LEAVE job_cancel_decision;
    END IF;
  END IF;
  IF ( p_dispatchRequestID IS NOT NULL ) THEN
    SELECT state, cancelRequested, HPCAnalysisRequestID INTO l_state, l_canc, l_link
    FROM   dispatch_request WHERE dispatchRequestID = p_dispatchRequestID;
    IF ( l_state IS NULL
         OR ( p_HPCAnalysisRequestID IS NOT NULL AND ( l_link IS NULL OR l_link <> p_HPCAnalysisRequestID ) ) ) THEN
      SELECT @NOROWS AS status, NULL AS scope, NULL AS part, 'not_found' AS reason;
      LEAVE job_cancel_decision;
    END IF;
    IF ( l_state IN ( 'CLOSED', 'FAILED', 'EXPIRED', 'CANCELLED' ) ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'finished' AS reason;
      LEAVE job_cancel_decision;
    END IF;
    IF ( l_canc <> 0 ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'already_cancelling' AS reason;
      LEAVE job_cancel_decision;
    END IF;
  END IF;

  SET l_part = us3_job_participant( l_actor, p_HPCAnalysisRequestID, p_dispatchRequestID );
  IF ( l_level = 2 ) THEN
    IF ( l_part IS NULL ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'not_participant' AS reason;
      LEAVE job_cancel_decision;
    END IF;
    SET l_scope = 'own';
  ELSE
    SET l_scope = 'instance';
  END IF;

  IF ( p_audit = 1 ) THEN
    SET l_target = CONCAT_WS( ',', IF( p_HPCAnalysisRequestID IS NULL, NULL, CONCAT( 'hpc:', p_HPCAnalysisRequestID ) ),
                                   IF( p_dispatchRequestID IS NULL, NULL, CONCAT( 'dispatch:', p_dispatchRequestID ) ) );
    CALL us3_access_audit( 'JOB_CANCEL_DECISION', l_actor, 'job', l_target, NULL,
                           JSON_OBJECT( 'level', l_level, 'scope', l_scope, 'part', l_part ), NULL );
  END IF;
  SELECT @OK AS status, l_scope AS scope, l_part AS part, NULL AS reason;
END$$

-- The jobs the signed-in person may list: 'own' (jobs they submitted or are investigator of), 'instance'
-- (every job of this instance, level 3 and 4) or 'host' (level 5: this instance, and others where the host
-- is multi-tenant). Levels 0 and 1 have none. This is for listing only; no job outside this instance is cancelled.
DROP PROCEDURE IF EXISTS job_view_scope$$
CREATE PROCEDURE job_view_scope( p_token VARCHAR(128) )
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SET l_level = us3_person_authority( l_actor );
  END IF;
  IF ( l_level IS NULL OR l_level < 2 OR l_level > 5 ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS personID;
  ELSE
    SELECT @OK AS status, CASE l_level WHEN 2 THEN 'own' WHEN 5 THEN 'host' ELSE 'instance' END AS scope,
           l_actor AS personID;
  END IF;
END$$

-- Whether the signed-in person may submit an analysis for an investigator's data. Returns the actor to
-- record as the submitter. Levels 2 to 5 only. The investigator is the person themselves, someone who
-- shares with them (permits), or any investigator for level 3 and above; the experiment, when given,
-- must belong to the investigator.
DROP PROCEDURE IF EXISTS job_submit_authorize$$
CREATE PROCEDURE job_submit_authorize( p_token VARCHAR(128), p_investigatorID INT, p_experimentID INT )
  READS SQL DATA

job_submit_authorize: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_n     INT DEFAULT 0;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SET l_level = us3_person_authority( l_actor );
  END IF;
  IF ( l_level IS NULL OR l_level < 2 OR l_level > 5 ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS submitterID, NULL AS effective_level, 'level' AS reason;
    LEAVE job_submit_authorize;
  END IF;

  SELECT COUNT(*) INTO l_n FROM people WHERE personID = p_investigatorID;
  IF ( l_n = 0 ) THEN
    SELECT @NOROWS AS status, NULL AS submitterID, NULL AS effective_level, 'investigator' AS reason;
    LEAVE job_submit_authorize;
  END IF;

  IF ( l_actor <> p_investigatorID AND l_level < 3 ) THEN
    SELECT COUNT(*) INTO l_n FROM permits WHERE personID = p_investigatorID AND collaboratorID = l_actor;
    IF ( l_n = 0 ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS submitterID, NULL AS effective_level, 'investigator' AS reason;
      LEAVE job_submit_authorize;
    END IF;
  END IF;

  IF ( p_experimentID IS NOT NULL ) THEN
    SELECT COUNT(*) INTO l_n FROM experimentPerson WHERE experimentID = p_experimentID AND personID = p_investigatorID;
    IF ( l_n = 0 ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS submitterID, NULL AS effective_level, 'experiment' AS reason;
      LEAVE job_submit_authorize;
    END IF;
  END IF;

  SELECT @OK AS status, l_actor AS submitterID, l_level AS effective_level, NULL AS reason;
END$$

-- adds a new cell table record, relating an experiment to the cell and centerpiece info
DROP PROCEDURE IF EXISTS new_cell_experiment$$
CREATE PROCEDURE new_cell_experiment ( p_personGUID   CHAR(36),
                                       p_password     VARCHAR(80),
                                       p_cellGUID     CHAR(36),
                                       p_name         TEXT,
                                       p_holeNumber   INT(11),
                                       p_abstractCenterpieceID INT,
                                       p_experimentID INT )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_experiment_write_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    INSERT INTO cell SET
      cellGUID     = p_cellGUID,
      name         = p_name,
      holeNumber   = p_holeNumber,
      experimentID = p_experimentID,
      -- A centerpiece the database does not know is stored as unknown
      abstractCenterpieceID = ( SELECT abstractCenterpieceID FROM abstractCenterpiece
                                WHERE  abstractCenterpieceID = p_abstractCenterpieceID ),
      dateUpdated  = NOW();

  END IF;


  SELECT @US3_LAST_ERRNO AS status;

END$$

-- SELECTs all cell table records relating to an experiment
DROP PROCEDURE IF EXISTS all_cell_experiments$$
CREATE PROCEDURE all_cell_experiments ( p_personGUID   CHAR(36),
                                        p_password     VARCHAR(80),
                                        p_experimentID INT )
  READS SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_experiment_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    SELECT @OK AS status;

    SELECT   cellID, cellGUID, name, holeNumber, abstractCenterpieceID
    FROM     cell
    WHERE    experimentID = p_experimentID
    ORDER BY dateUpdated DESC;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- DELETEs all cell table records associated with an experiment
DROP PROCEDURE IF EXISTS delete_cell_experiments$$
CREATE PROCEDURE delete_cell_experiments ( p_personGUID   CHAR(36),
                                           p_password     VARCHAR(80),
                                           p_experimentID INT )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_experiment_delete_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    DELETE FROM cell
    WHERE experimentID = p_experimentID;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- adds a new speedstep table record, relating an experiment to the speedstep
DROP PROCEDURE IF EXISTS new_speedstep$$
CREATE PROCEDURE new_speedstep ( p_personGUID   CHAR(36),
                                 p_password     VARCHAR(80),
                                 p_experimentID INT(11),
                                 p_scans        INT(11),
                                 p_durationhrs  INT(11),
                                 p_durationmins DOUBLE,
                                 p_delayhrs     INT(11),
                                 p_delaymins    DOUBLE,
                                 p_rotorspeed   INT(11),
                                 p_acceleration INT(11),
                                 p_accelerflag  TINYINT(1),
                                 p_w2tfirst     FLOAT,
                                 p_w2tlast      FLOAT,
                                 p_timefirst    INT(11),
                                 p_timelast     INT(11),
                                 p_setspeed     INT(11),
                                 p_avgspeed     FLOAT,
                                 p_speedsdev    FLOAT )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_experiment_write_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    INSERT INTO speedstep SET
      experimentID = p_experimentID,
      scans        = p_scans,
      durationhrs  = p_durationhrs,
      durationmins = p_durationmins,
      delayhrs     = p_delayhrs,
      delaymins    = p_delaymins,
      rotorspeed   = p_rotorspeed,
      acceleration = p_acceleration,
      accelerflag  = p_accelerflag,
      w2tfirst     = p_w2tfirst,
      w2tlast      = p_w2tlast,
      timefirst    = p_timefirst,
      timelast     = p_timelast,
      setspeed     = p_setspeed,
      avgspeed     = p_avgspeed,
      speedsdev    = p_speedsdev;

  END IF;


  SELECT @US3_LAST_ERRNO AS status;

END$$

-- SELECTs all speedstep table records relating to an experiment
DROP PROCEDURE IF EXISTS all_speedsteps$$
CREATE PROCEDURE all_speedsteps ( p_personGUID   CHAR(36),
                                  p_password     VARCHAR(80),
                                  p_experimentID INT )
  READS SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_experiment_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    SELECT @OK AS status;

    SELECT   speedstepID, scans, durationhrs, durationmins, delayhrs, delaymins,
             rotorspeed, acceleration, accelerflag, w2tfirst, w2tlast, timefirst, timelast,
             setspeed, avgspeed, speedsdev
    FROM     speedstep
    WHERE    experimentID = p_experimentID
    ORDER BY speedstepID;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- DELETEs all speedstep table records associated with an experiment
DROP PROCEDURE IF EXISTS delete_speedsteps$$
CREATE PROCEDURE delete_speedsteps ( p_personGUID   CHAR(36),
                                     p_password     VARCHAR(80),
                                     p_experimentID INT )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_experiment_delete_permission( p_personGUID, p_password, p_experimentID ) = @OK ) THEN
    DELETE FROM speedstep
    WHERE experimentID = p_experimentID;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

