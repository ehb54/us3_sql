-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- us3_gmp_fitmen_procs.sql: the writes of a manual GMP FITMEN decision, for one coordinated unit of work.
-- Run as us3admin after us3_gmp_run_procs.sql.
--
-- These procedures never start, commit or roll back a transaction, and run only when the caller
-- declares a coordinated unit of work (@US3_COORDINATED = 1), which holds the locks and commits.
-- The authority is the run guard ('run': the run's owner, operator or an administrator) judged on
-- the acting person (us3_gmp_actor), so a service login at analyst level can write for an analyst.

DELIMITER $$

-- The guard of the FITMEN writers: a coordinated caller, a live analysis request of a GMP run that
-- exists, and the run guard on the acting person. Sets @US3_LAST_ERRNO and @US3_LAST_ERROR.
DROP FUNCTION IF EXISTS gmp_fitmen_guard$$
CREATE FUNCTION gmp_fitmen_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_requestID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_run INT DEFAULT NULL;
  DECLARE l_gmp VARCHAR(3) DEFAULT NULL;
  DECLARE l_status INT;

  CALL config();
  IF ( COALESCE( @US3_COORDINATED, 0 ) <> 1 OR @@in_transaction = 0 ) THEN
    RETURN us3_gmp_refuse( 'FITMEN writes run only inside a coordinated unit of work' );
  END IF;

  SET l_status = verify_user( p_personGUID, p_password );
  IF ( l_status <> @OK ) THEN
    RETURN l_status;
  END IF;

  SELECT MAX( autoflowID ) INTO l_run FROM autoflowAnalysis WHERE requestID = p_requestID;
  IF ( l_run IS NULL ) THEN
    SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
    SET @US3_LAST_ERROR = 'MySQL: no live analysis request with that ID';
    RETURN @NO_AUTOFLOW_RECORD;
  END IF;

  SELECT MAX( gmpRun ) INTO l_gmp FROM autoflow WHERE ID = l_run;
  IF ( l_gmp IS NULL ) THEN
    SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
    SET @US3_LAST_ERROR = 'MySQL: the analysis request has no live run';
    RETURN @NO_AUTOFLOW_RECORD;
  END IF;
  IF ( l_gmp <> 'YES' ) THEN
    RETURN us3_gmp_refuse( 'the run is not a GMP run' );
  END IF;

  RETURN us3_run_guard( p_personGUID, p_password, l_run, 'run' );
END$$

-- 1 when the edit profile belongs to the request's run and channel: its label is the request's
-- filename, and the cell and channel in its filename (<run>.<label>.<type>.<cell>.<channel>.<wl>.xml)
-- are those of the request's triple (<cell>.<channel>.<wl or Interference>)
DROP FUNCTION IF EXISTS gmp_fitmen_edit_in_request$$
CREATE FUNCTION gmp_fitmen_edit_in_request( p_requestID INT, p_editedDataID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS (
    SELECT 1
    FROM   editedData e
    JOIN   autoflowAnalysis a ON a.requestID = p_requestID
    WHERE  e.editedDataID = p_editedDataID
      AND  e.label = a.filename
      AND  SUBSTRING_INDEX( SUBSTRING_INDEX( e.filename, '.', -4 ), '.', 1 ) = SUBSTRING_INDEX( a.tripleName, '.', 1 )
      AND  SUBSTRING_INDEX( SUBSTRING_INDEX( e.filename, '.', -3 ), '.', 1 )
           = SUBSTRING_INDEX( SUBSTRING_INDEX( a.tripleName, '.', 2 ), '.', -1 ) );
END$$

-- 1 when the edit profile is the request's own triple: in its channel, with the request's wavelength
-- (660 in the filename for an Interference triple)
DROP FUNCTION IF EXISTS gmp_fitmen_edit_of_triple$$
CREATE FUNCTION gmp_fitmen_edit_of_triple( p_requestID INT, p_editedDataID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN gmp_fitmen_edit_in_request( p_requestID, p_editedDataID ) = 1 AND EXISTS (
    SELECT 1
    FROM   editedData e
    JOIN   autoflowAnalysis a ON a.requestID = p_requestID
    WHERE  e.editedDataID = p_editedDataID
      AND  SUBSTRING_INDEX( SUBSTRING_INDEX( e.filename, '.', -2 ), '.', 1 )
           = IF( SUBSTRING_INDEX( a.tripleName, '.', -1 ) = 'Interference', '660', SUBSTRING_INDEX( a.tripleName, '.', -1 ) ) );
END$$

-- Writes a FITMEN decision's edit profile: upload_editData's checksum and update, under the FITMEN guard,
-- for an edit profile of the request's run and channel
DROP PROCEDURE IF EXISTS fitmen_update_editData$$
CREATE PROCEDURE fitmen_update_editData( p_personGUID   CHAR(36),
                                         p_password     VARCHAR(80),
                                         p_requestID    INT,
                                         p_editedDataID INT,
                                         p_data         LONGBLOB,
                                         p_checksum     CHAR(33) )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( gmp_fitmen_guard( p_personGUID, p_password, p_requestID ) = @OK ) THEN
    IF ( MD5( p_data ) <> p_checksum ) THEN
      SET @US3_LAST_ERRNO = @BAD_CHECKSUM;
      SET @US3_LAST_ERROR = 'MySQL: Transmission error, bad checksum';

    ELSEIF ( NOT EXISTS ( SELECT 1 FROM editedData WHERE editedDataID = p_editedDataID ) ) THEN
      SET @US3_LAST_ERRNO = @NO_EDITDATA;
      SET @US3_LAST_ERROR = 'MySQL: No edit profile with that ID exists';

    ELSEIF ( gmp_fitmen_edit_in_request( p_requestID, p_editedDataID ) = 0 ) THEN
      SET @US3_LAST_ERRNO = us3_gmp_refuse( 'the edit profile does not belong to the analysis request''s run and channel' );

    ELSE
      UPDATE editedData SET data = p_data WHERE editedDataID = p_editedDataID;

    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Deletes a fit-meniscus model the FITMEN decision does not keep, with its noises: delete_model's
-- writes under the FITMEN guard, for a model of the request's own edit profile whose description
-- marks it as a fit-meniscus model of the request's run. Refused, as delete_model is, for an
-- experiment bound to an accepted run.
DROP PROCEDURE IF EXISTS fitmen_delete_model$$
CREATE PROCEDURE fitmen_delete_model( p_personGUID CHAR(36),
                                      p_password   VARCHAR(80),
                                      p_requestID  INT,
                                      p_modelID    INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_edit       INT DEFAULT NULL;
  DECLARE l_descr      TEXT DEFAULT NULL;
  DECLARE l_filename   VARCHAR(300) DEFAULT NULL;
  DECLARE l_experiment INT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( gmp_fitmen_guard( p_personGUID, p_password, p_requestID ) = @OK ) THEN
    SELECT MAX( editedDataID ), MAX( description ) INTO l_edit, l_descr FROM model WHERE modelID = p_modelID;
    SELECT MAX( filename ) INTO l_filename FROM autoflowAnalysis WHERE requestID = p_requestID;
    SET l_experiment = us3_model_experiment( p_modelID );

    IF ( l_edit IS NULL ) THEN
      SET @US3_LAST_ERRNO = @NO_MODEL;
      SET @US3_LAST_ERROR = 'MySQL: No model with that ID exists';

    ELSEIF ( gmp_fitmen_edit_of_triple( p_requestID, l_edit ) = 0 OR
             l_descr NOT LIKE CONCAT( REPLACE( REPLACE( l_filename, '%', '\\%' ), '_', '\\_' ), '%2DSA%FM%' ) ) THEN
      SET @US3_LAST_ERRNO = us3_gmp_refuse( 'the model is not a fit-meniscus model of the analysis request' );

    ELSEIF ( l_experiment IS NOT NULL AND us3_experiment_bound( l_experiment ) = 1 ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: this record belongs to an experiment bound to an accepted run and cannot be deleted';

    ELSE
      DELETE FROM noise WHERE modelID = p_modelID;
      DELETE FROM modelPerson WHERE modelID = p_modelID;
      DELETE FROM model WHERE modelID = p_modelID;

    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Marks the request's FITMEN stage done: 'unknown' becomes 'STARTED', the value a completed desktop
-- FITMEN leaves, under the FITMEN guard. Any other value is refused with the claim outcome it is.
DROP PROCEDURE IF EXISTS fitmen_complete_stage$$
CREATE PROCEDURE fitmen_complete_stage( p_personGUID CHAR(36),
                                        p_password   VARCHAR(80),
                                        p_requestID  INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_found INT DEFAULT 0;
  DECLARE l_value TEXT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( gmp_fitmen_guard( p_personGUID, p_password, p_requestID ) = @OK ) THEN
    SELECT COUNT(*), MAX( analysisFitmen ) INTO l_found, l_value
    FROM   autoflowAnalysisStages WHERE requestID = p_requestID FOR UPDATE;

    IF ( l_found = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: the analysis request has no stages row';

    ELSEIF ( claim_is_free( l_value ) = 0 ) THEN
      IF ( claim_is_owned( l_value ) = 0 ) THEN
        SET @US3_LAST_ERRNO = @CLAIM_LEGACY;
        SET @US3_LAST_ERROR = 'MySQL: the FITMEN stage was already started or completed';
      ELSEIF ( claim_is_expired( l_value ) = 1 ) THEN
        SET @US3_LAST_ERRNO = @CLAIM_EXPIRED;
        SET @US3_LAST_ERROR = 'MySQL: the FITMEN stage is held by an expired claim';
      ELSE
        SET @US3_LAST_ERRNO = @CLAIM_BUSY;
        SET @US3_LAST_ERROR = 'MySQL: the FITMEN stage is held by another session';
      END IF;

    ELSE
      UPDATE autoflowAnalysisStages SET analysisFitmen = 'STARTED' WHERE requestID = p_requestID;

    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Capabilities: the FITMEN operation and contract version this database supports for the caller
DROP PROCEDURE IF EXISTS gmp_fitmen_capabilities$$
CREATE PROCEDURE gmp_fitmen_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'fitmen_complete' AS operation, 1 AS contract_version;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;

END$$

DELIMITER ;
