-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_autoflow_txn_procs.sql
--
-- Versions of GMP run procedures for use inside a caller's transaction.
-- They never start, commit or roll back a transaction, declare no handlers,
-- and return their status after their writes. The procedures they replace stay
-- unchanged for programs that have not moved to coordinated writes.
--
-- The *_from procedures change autoflow.status only when the run is at the
-- status the caller expects to move from. Otherwise they return
-- @STATUS_CHANGED and the run's current status, and change nothing.
--

DELIMITER $$

-- Locks the run's autoflow row and compares its status. Sets @US3_LAST_ERRNO.
DROP PROCEDURE IF EXISTS autoflow_status_expect$$
CREATE PROCEDURE autoflow_status_expect( p_autoflowID INT, p_fromStatus VARCHAR(32),
                                         OUT p_current VARCHAR(32) )
  READS SQL DATA
BEGIN
  DECLARE l_found TINYINT DEFAULT 0;

  SET p_current = NULL;
  SELECT status, 1 INTO p_current, l_found
  FROM   autoflow WHERE ID = p_autoflowID FOR UPDATE;

  IF ( l_found = 0 ) THEN
    SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

  ELSEIF ( NOT ( p_current <=> p_fromStatus ) ) THEN
    SET @US3_LAST_ERRNO = @STATUS_CHANGED;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: the run is at ', COALESCE( p_current, 'NULL' ),
                                  ', not ', COALESCE( p_fromStatus, 'NULL' ) );

  END IF;
END$$

-- LIVE_UPDATE to EDITING, with the data path
DROP PROCEDURE IF EXISTS update_autoflow_at_live_update_from$$
CREATE PROCEDURE update_autoflow_at_live_update_from( p_personGUID CHAR(36), p_password VARCHAR(80),
                                                      p_autoflowID INT, p_curDir VARCHAR(300),
                                                      p_fromStatus VARCHAR(32) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_current VARCHAR(32) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'EDITING' ) = @OK ) THEN
    CALL autoflow_status_expect( p_autoflowID, p_fromStatus, l_current );
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      UPDATE autoflow SET dataPath = p_curDir, status = 'EDITING' WHERE ID = p_autoflowID;
      SET l_current = 'EDITING';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error, l_current AS currentStatus;
END$$

-- To EDIT_DATA after import, with the file name and the intensity and status records
DROP PROCEDURE IF EXISTS update_autoflow_at_lims_import_from$$
CREATE PROCEDURE update_autoflow_at_lims_import_from( p_personGUID CHAR(36), p_password VARCHAR(80),
                                                      p_filename VARCHAR(300), p_intensityID INT,
                                                      p_statusID INT, p_autoflowID INT,
                                                      p_fromStatus VARCHAR(32) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_current VARCHAR(32) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'EDIT_DATA' ) = @OK ) THEN
    CALL autoflow_status_expect( p_autoflowID, p_fromStatus, l_current );
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      UPDATE autoflow
      SET    filename = p_filename, status = 'EDIT_DATA', intensityID = p_intensityID, statusID = p_statusID
      WHERE  ID = p_autoflowID;
      SET l_current = 'EDIT_DATA';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error, l_current AS currentStatus;
END$$

-- To EDIT_DATA after a data-disk import, as update_autoflow_at_lims_import_dataDisk
DROP PROCEDURE IF EXISTS update_autoflow_at_lims_import_dataDisk_from$$
CREATE PROCEDURE update_autoflow_at_lims_import_dataDisk_from( p_personGUID CHAR(36), p_password VARCHAR(80),
                                                               p_filename VARCHAR(300), p_intensityID INT,
                                                               p_statusID INT, p_autoflowID INT,
                                                               p_fromStatus VARCHAR(32) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_current VARCHAR(32) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'EDIT_DATA' ) = @OK ) THEN
    CALL autoflow_status_expect( p_autoflowID, p_fromStatus, l_current );
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      UPDATE autoflow
      SET    filename = p_filename, filenameProtDevDataDisk = p_filename, status = 'EDIT_DATA',
             intensityID = p_intensityID, statusID = p_statusID
      WHERE  ID = p_autoflowID;
      SET l_current = 'EDIT_DATA';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error, l_current AS currentStatus;
END$$

-- To ANALYSIS after editing, with the analysis request IDs
DROP PROCEDURE IF EXISTS update_autoflow_at_edit_data_from$$
CREATE PROCEDURE update_autoflow_at_edit_data_from( p_personGUID CHAR(36), p_password VARCHAR(80),
                                                    p_analysisIDs TEXT, p_autoflowID INT,
                                                    p_fromStatus VARCHAR(32) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_current VARCHAR(32) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'ANALYSIS' ) = @OK ) THEN
    CALL autoflow_status_expect( p_autoflowID, p_fromStatus, l_current );
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      UPDATE autoflow SET status = 'ANALYSIS', analysisIDs = p_analysisIDs WHERE ID = p_autoflowID;
      SET l_current = 'ANALYSIS';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error, l_current AS currentStatus;
END$$

-- To REPORT after analysis
DROP PROCEDURE IF EXISTS update_autoflow_at_analysis_from$$
CREATE PROCEDURE update_autoflow_at_analysis_from( p_personGUID CHAR(36), p_password VARCHAR(80),
                                                   p_autoflowID INT, p_fromStatus VARCHAR(32) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_current VARCHAR(32) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'REPORT' ) = @OK ) THEN
    CALL autoflow_status_expect( p_autoflowID, p_fromStatus, l_current );
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      UPDATE autoflow SET status = 'REPORT' WHERE ID = p_autoflowID;
      SET l_current = 'REPORT';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error, l_current AS currentStatus;
END$$

-- To E-SIGNATURES after report generation
DROP PROCEDURE IF EXISTS update_autoflow_at_report_from$$
CREATE PROCEDURE update_autoflow_at_report_from( p_personGUID CHAR(36), p_password VARCHAR(80),
                                                 p_autoflowID INT, p_fromStatus VARCHAR(32) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_current VARCHAR(32) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'E-SIGNATURES' ) = @OK ) THEN
    CALL autoflow_status_expect( p_autoflowID, p_fromStatus, l_current );
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      UPDATE autoflow SET status = 'E-SIGNATURES' WHERE ID = p_autoflowID;
      SET l_current = 'E-SIGNATURES';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error, l_current AS currentStatus;
END$$

-- Back to LIVE_UPDATE, clearing what later stages set, as update_autoflow_at_reset_live_update
DROP PROCEDURE IF EXISTS update_autoflow_at_reset_live_update_from$$
CREATE PROCEDURE update_autoflow_at_reset_live_update_from( p_personGUID CHAR(36), p_password VARCHAR(80),
                                                            p_ID INT, p_fromStatus VARCHAR(32) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_current VARCHAR(32) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_stage_reset_guard( p_personGUID, p_password, p_ID ) = @OK ) THEN
    CALL autoflow_status_expect( p_ID, p_fromStatus, l_current );
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      CALL us3_stage_recover_audit( p_ID, 'status', l_current, 1 );
      UPDATE autoflow
      SET    dataPath = DEFAULT, filename = DEFAULT, analysisIDs = DEFAULT, intensityID = DEFAULT,
             statusID = DEFAULT, failedID = DEFAULT, status = 'LIVE_UPDATE'
      WHERE  ID = p_ID;
      SET l_current = 'LIVE_UPDATE';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error, l_current AS currentStatus;
END$$

-- VEL-MWL channel decisions. Each locks the run's autoflowAnalysisVelMwl row,
-- creating it when missing, as the procedures they replace do.

DROP PROCEDURE IF EXISTS velmwl_row_for_update$$
CREATE PROCEDURE velmwl_row_for_update( p_autoflowID INT, p_create TINYINT, OUT p_found TINYINT )
  MODIFIES SQL DATA
BEGIN
  SET p_found = 0;
  SELECT 1 INTO p_found FROM autoflowAnalysisVelMwl WHERE autoflowID = p_autoflowID FOR UPDATE;

  IF ( p_found = 0 AND p_create ) THEN
    INSERT INTO autoflowAnalysisVelMwl SET
      autoflowID         = p_autoflowID,
      channelDecisions   = JSON_OBJECT(),
      channelDecisionsTs = NOW();
    SET p_found = 1;
  END IF;
END$$

DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_decision_in_txn$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_decision_in_txn(
                   p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT,
                   p_channel VARCHAR(20), p_decision VARCHAR(20), p_decisionByID INT,
                   p_decisionByName VARCHAR(160), p_filename VARCHAR(255) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_found            TINYINT DEFAULT 0;
  DECLARE json_path          VARCHAR(64);
  DECLARE decision_json_path VARCHAR(80);
  DECLARE existing_decision  VARCHAR(20) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET json_path          = CONCAT( '$."', p_channel, '"' );
  SET decision_json_path = CONCAT( json_path, '."decision"' );

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    CALL velmwl_row_for_update( p_autoflowID, 1, l_found );

    SELECT JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, decision_json_path ) )
    INTO   existing_decision
    FROM   autoflowAnalysisVelMwl WHERE autoflowID = p_autoflowID;

    IF ( existing_decision IS NULL ) THEN
      UPDATE autoflowAnalysisVelMwl
      SET    channelDecisions   = JSON_SET( COALESCE( channelDecisions, JSON_OBJECT() ), json_path,
                                            JSON_OBJECT( 'decision',       p_decision,
                                                         'decisionByID',   CAST( p_decisionByID AS SIGNED ),
                                                         'decisionByName', p_decisionByName,
                                                         'decisionTs',     NOW(),
                                                         'filename',       p_filename,
                                                         'prepDone',       IF( p_decision = 'Accepted', 0, 1 ) ) ),
             channelDecisionsTs = NOW()
      WHERE  autoflowID = p_autoflowID;
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

  SELECT   ( existing_decision IS NULL )                                                            AS newly_recorded,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, decision_json_path ) )                      AS recorded_decision,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."decisionByID"' ) ) )  AS recorded_decisionByID,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."decisionByName"' ) ) )AS recorded_decisionByName,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."decisionTs"' ) ) )    AS recorded_decisionTs,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."filename"' ) ) )      AS recorded_filename
  FROM     autoflowAnalysisVelMwl
  WHERE    autoflowID = p_autoflowID AND @US3_LAST_ERRNO = @OK;
END$$

DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_filename_in_txn$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_filename_in_txn(
                   p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT,
                   p_channel VARCHAR(20), p_filename VARCHAR(255) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_found TINYINT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    CALL velmwl_row_for_update( p_autoflowID, 1, l_found );
    UPDATE autoflowAnalysisVelMwl
    SET    channelDecisions   = JSON_SET( COALESCE( channelDecisions, JSON_OBJECT() ),
                                          CONCAT( '$."', p_channel, '"."filename"' ), p_filename ),
           channelDecisionsTs = NOW()
    WHERE  autoflowID = p_autoflowID;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;
END$$

DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_2dsaModel_in_txn$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_2dsaModel_in_txn(
                   p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT,
                   p_channel VARCHAR(20), p_species VARCHAR(20), p_modelGUID CHAR(36) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_found         TINYINT DEFAULT 0;
  DECLARE json_path       VARCHAR(96);
  DECLARE models_path     VARCHAR(64);
  DECLARE existing_modelG CHAR(36) DEFAULT NULL;
  DECLARE new_decisions   LONGTEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET json_path   = CONCAT( '$."', p_channel, '"."models"."', p_species, '"' );
  SET models_path = CONCAT( '$."', p_channel, '"."models"' );

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    CALL velmwl_row_for_update( p_autoflowID, 1, l_found );

    SELECT channelDecisions, JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, json_path ) )
    INTO   new_decisions, existing_modelG
    FROM   autoflowAnalysisVelMwl WHERE autoflowID = p_autoflowID;

    IF ( new_decisions IS NULL ) THEN
      SET new_decisions = JSON_OBJECT();
    END IF;

    IF ( existing_modelG IS NULL ) THEN
      IF ( JSON_CONTAINS_PATH( new_decisions, 'one', models_path ) = 0 ) THEN
        SET new_decisions = JSON_SET( new_decisions, models_path, JSON_OBJECT() );
      END IF;
      SET new_decisions = JSON_SET( new_decisions, json_path, p_modelGUID );

      UPDATE autoflowAnalysisVelMwl
      SET    channelDecisions = new_decisions, channelDecisionsTs = NOW()
      WHERE  autoflowID = p_autoflowID;
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

  SELECT   ( existing_modelG IS NULL )                                AS newly_recorded,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, json_path ) ) AS recorded_modelGUID
  FROM     autoflowAnalysisVelMwl
  WHERE    autoflowID = p_autoflowID AND @US3_LAST_ERRNO = @OK;
END$$

DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_prepDone_in_txn$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_prepDone_in_txn(
                   p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_channel VARCHAR(20) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_found TINYINT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    CALL velmwl_row_for_update( p_autoflowID, 0, l_found );
    IF ( l_found ) THEN
      UPDATE autoflowAnalysisVelMwl
      SET    channelDecisions   = JSON_SET( COALESCE( channelDecisions, JSON_OBJECT() ),
                                            CONCAT( '$."', p_channel, '"."prepDone"' ), 1 ),
             channelDecisionsTs = NOW()
      WHERE  autoflowID = p_autoflowID;
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;
END$$

DROP PROCEDURE IF EXISTS reset_autoflowAnalysisVelMwl_channel_incomplete_in_txn$$
CREATE PROCEDURE reset_autoflowAnalysisVelMwl_channel_incomplete_in_txn(
                   p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_channel VARCHAR(20) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_found    TINYINT DEFAULT 0;
  DECLARE decision_v VARCHAR(20) DEFAULT NULL;
  DECLARE prep_v     VARCHAR(8)  DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    CALL velmwl_row_for_update( p_autoflowID, 0, l_found );
    IF ( l_found ) THEN
      SELECT JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( '$."', p_channel, '"."decision"' ) ) ),
             JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( '$."', p_channel, '"."prepDone"' ) ) )
      INTO   decision_v, prep_v
      FROM   autoflowAnalysisVelMwl WHERE autoflowID = p_autoflowID;

      IF ( decision_v = 'Accepted' AND prep_v = '0' ) THEN
        UPDATE autoflowAnalysisVelMwl
        SET    channelDecisions   = JSON_REMOVE( channelDecisions, CONCAT( '$."', p_channel, '"' ) ),
               channelDecisionsTs = NOW()
        WHERE  autoflowID = p_autoflowID;
      END IF;
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;
END$$

DELIMITER ;
