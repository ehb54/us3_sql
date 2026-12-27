-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_autoflow_procs.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
--   These are related to various tables pertaining to autoflow
-- Run as root
--

DELIMITER $$

--
-- Autoflow procedures
--


-- check if run [filename] is required by GMP (autoflow, autoflowHistory tables)
DROP FUNCTION IF EXISTS check_filename_for_autoflow$$
CREATE FUNCTION check_filename_for_autoflow ( p_personGUID  CHAR(36),
                                   	      p_password    VARCHAR(80),
					      p_filename    varchar(300) )
  RETURNS INT
  READS SQL DATA					      
  
BEGIN
  DECLARE count_runs   INT;
  DECLARE count_runs_h INT;
  DECLARE f_template   VARCHAR(300);

  SET count_runs = 0;
  SET count_runs_h = 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET f_template = CONCAT('%', p_filename, '%');

  SELECT COUNT(*) INTO count_runs 
  FROM autoflow 
  WHERE filename like f_template;

  SELECT COUNT(*) INTO count_runs_h
  FROM autoflowHistory
  WHERE filename like f_template;


  RETURN( count_runs + count_runs_h );

END$$



-- Returns the count of autoflow records in db
DROP FUNCTION IF EXISTS count_autoflow_records$$
CREATE FUNCTION count_autoflow_records ( p_personGUID CHAR(36),
                                       p_password   VARCHAR(80) )
                                       
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_records INT;

  CALL config();
  SET count_records = 0;

       
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_records
    FROM      autoflow
    WHERE     devRecord = "NO";
    
  END IF;

  RETURN( count_records );

END$$

-- Returns the count of autoflow DEV records in db
DROP FUNCTION IF EXISTS count_autoflow_dev_records$$
CREATE FUNCTION count_autoflow_dev_records ( p_personGUID CHAR(36),
                                   	     p_password   VARCHAR(80) )
                                       
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_records INT;

  CALL config();
  SET count_records = 0;

       
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_records
    FROM      autoflow
    WHERE     devRecord = "YES";
    
  END IF;

  RETURN( count_records );

END$$


-- Returns the count of editedData profiles for a givel label ---
DROP FUNCTION IF EXISTS count_editprofiles$$
CREATE FUNCTION count_editprofiles ( p_personGUID CHAR(36),
                                     p_password   VARCHAR(80),
				     p_label      VARCHAR(80) )
                                       
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_records INT;

  CALL config();
  SET count_records = 0;

       
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_records
    FROM      editedData
    WHERE     label = p_label;
    
  END IF;

  RETURN( count_records );

END$$





-- adds autoflow record
DROP PROCEDURE IF EXISTS add_autoflow_record$$
CREATE PROCEDURE add_autoflow_record ( p_personGUID  CHAR(36),
                                     p_password      VARCHAR(80),
                                     p_protname      VARCHAR(80),
                                     p_cellchnum     VARCHAR(80),
                                     p_triplenum     VARCHAR(80),
				     p_duration      INT,
				     p_runname       VARCHAR(80),
				     p_expid         INT,
				     p_optimaname    VARCHAR(300),
				     p_invID         INT,
				     p_label         VARCHAR(80),
				     p_gmprun        VARCHAR(80),
				     p_aprofileguid  VARCHAR(80),
                                     p_operatorID    INT,
				     p_expType       VARCHAR(80) )
                                    
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_owner_permission( p_personGUID, p_password, p_invID, NULL ) = @OK ) THEN
    INSERT INTO autoflow SET
      protname          = p_protname,
      cellChNum         = p_cellchnum,
      tripleNum         = p_triplenum,
      duration          = p_duration,
      runName           = p_runname,
      expID             = p_expid,
      optimaName        = p_optimaname,
      invID             = p_invID,
      label		= p_label,
      created           = NOW(),
      gmpRun            = p_gmprun,
      aprofileGUID      = p_aprofileguid,
      operatorID        = p_operatorID,
      expType           = p_expType;

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- adds autoflow record for data disk
DROP PROCEDURE IF EXISTS add_autoflow_record_datadisk$$
CREATE PROCEDURE add_autoflow_record_datadisk  ( p_personGUID  CHAR(36),
                                     	       p_password      VARCHAR(80),
                                     	       p_protname      VARCHAR(80),
                                     	       p_cellchnum     VARCHAR(80),
                                     	       p_triplenum     VARCHAR(80),
				     	       p_duration      INT,
				     	       p_runname       VARCHAR(80),
				     	       p_invID         INT,
				     	       p_label         VARCHAR(80),
				     	       p_gmprun        VARCHAR(80),
				     	       p_aprofileguid  VARCHAR(80),
                                     	       p_operatorID    INT,
				     	       p_expType       VARCHAR(80),
					       p_dataPath      VARCHAR(300),
					       p_optimaname    VARCHAR(300),
					       p_dataSource    VARCHAR(80)  )
                                    
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_owner_permission( p_personGUID, p_password, p_invID, NULL ) = @OK ) THEN
    INSERT INTO autoflow SET
      protname          = p_protname,
      cellChNum         = p_cellchnum,
      tripleNum         = p_triplenum,
      duration          = p_duration,
      runName           = p_runname,
      invID             = p_invID,
      label		= p_label,
      created           = NOW(),
      gmpRun            = p_gmprun,
      aprofileGUID      = p_aprofileguid,
      operatorID        = p_operatorID,
      expType           = p_expType,
      dataPath          = p_dataPath,
      status            = 'EDITING',
      corrRadii         = 'NO',
      optimaName        = p_optimaname,
      dataSource        = p_dataSource;

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- adds autoflow record for ProtDev
DROP PROCEDURE IF EXISTS add_autoflow_record_dev$$
CREATE PROCEDURE add_autoflow_record_dev ( p_personGUID  CHAR(36),
                                     	  p_password      VARCHAR(80),
                                     	  p_protname      VARCHAR(80),
                                     	  p_cellchnum     VARCHAR(80),
                                     	  p_triplenum     VARCHAR(80),
				     	  p_duration      INT,
				     	  p_runname       VARCHAR(80),
				     	  p_expid         INT,
					  p_optimaname    VARCHAR(300),
					  p_invID         INT,
					  p_label         VARCHAR(80),
					  p_aprofileguid  VARCHAR(80),
					  p_operatorID    INT,
					  p_expType       TEXT,
					  p_dataPath      VARCHAR(300),
					  p_dataSource    TEXT,
					  p_status	  TEXT,
					  p_filenameProtDev VARCHAR(300) )
					                                      
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF (p_dataPath = '') THEN SET p_dataPath = NULL; END IF;
  IF (p_filenameProtDev = '') THEN SET p_filenameProtDev = NULL; END IF;
  
  IF ( verify_owner_permission( p_personGUID, p_password, p_invID, NULL ) = @OK ) THEN
    INSERT INTO autoflow SET
      protname          = p_protname,
      cellChNum         = p_cellchnum,
      tripleNum         = p_triplenum,
      duration          = p_duration,
      runName           = p_runname,
      expID             = p_expid,
      optimaName        = p_optimaname,
      invID             = p_invID,
      created           = NOW(),
      label		= p_label,
      gmpRun            = 'YES',
      aprofileGUID      = p_aprofileguid,
      operatorID        = p_operatorID,
      devRecord         = 'YES',
      expType           = p_expType,
      dataPath          = p_dataPath,
      dataSource        = p_dataSource,
      status            = p_status,
      filenameProtDevDataDisk = p_filenameProtDev;
      
    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Mark DEV autoflowHistory record as 'Processed'
DROP PROCEDURE IF EXISTS mark_autoflowHistoryDevRun_Processed$$
CREATE PROCEDURE mark_autoflowHistoryDevRun_Processed ( p_personGUID  CHAR(36),
                                     	  	      p_password      VARCHAR(80),
                                     	  	      p_ID            INT )
                                    
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowHistory
  WHERE      ID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSEIF ( us3_gmp_dev_refused( p_ID ) = 1 ) THEN
      SET @US3_LAST_ERRNO = @DATA_IN_USE;
      SET @US3_LAST_ERROR = 'A development run cannot be made from a signed run';

    ELSE
      UPDATE   autoflowHistory
      SET      devRecord = 'Processed'
      WHERE    ID = p_ID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- adds autoflow record for ProtDev [OLD - when starting from 4. EDIT]
DROP PROCEDURE IF EXISTS add_autoflow_record_dev_old$$
CREATE PROCEDURE add_autoflow_record_dev_old ( p_personGUID  CHAR(36),
                                     	 p_password      VARCHAR(80),
                                     	 p_protname      VARCHAR(80),
                                     	 p_cellchnum     VARCHAR(80),
                                     	 p_triplenum     VARCHAR(80),
				     	 p_duration      INT,
				     	 p_runname       VARCHAR(80),
				     	 p_expid         INT,
					 p_runID         INT,
					 p_dataPath      VARCHAR(300),
					 p_optimaname    VARCHAR(300),
					 p_runStarted    TEXT,
					 p_invID         INT,
					 p_correctRadii  TEXT,
					 p_aborted       TEXT,
					 p_label         VARCHAR(80),
					 p_filename      VARCHAR(300),
				     	 p_aprofileguid  VARCHAR(80),
					 p_operatorID    INT )
                                    
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_owner_permission( p_personGUID, p_password, p_invID, NULL ) = @OK ) THEN
    INSERT INTO autoflow SET
      protname          = p_protname,
      cellChNum         = p_cellchnum,
      tripleNum         = p_triplenum,
      duration          = p_duration,
      runName           = p_runname,
      expID             = p_expid,
      runID             = p_runID,
      status            = 'EDIT_DATA',
      dataPath          = p_dataPath,
      optimaName        = p_optimaname,
      runStarted        = p_runStarted,
      invID             = p_invID,
      created           = NOW(),
      corrRadii         = p_correctRadii,
      expAborted        = p_aborted,
      label		= p_label,
      gmpRun            = 'NO',
      filename          = p_filename,
      aprofileGUID      = p_aprofileguid,
      operatorID        = p_operatorID,
      devRecord         = 'YES';

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- adds autoflowHistory record
DROP PROCEDURE IF EXISTS new_autoflow_history_record$$
CREATE PROCEDURE new_autoflow_history_record ( p_personGUID  CHAR(36),
                                     p_password      VARCHAR(80),
                                     p_ID            INT )
                                    
  MODIFIES SQL DATA

BEGIN
  DECLARE copied INT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( us3_run_guard( p_personGUID, p_password, p_ID, 'run' ) = @OK ) THEN
    -- Explicit columns: the row-version columns are the history row's own
    INSERT INTO autoflowHistory ( ID, protName, cellChNum, tripleNum, duration, runName, expID,
                                  runID, status, dataPath, optimaName, runStarted, invID,
                                  created, corrRadii, expAborted, label, gmpRun, filename,
                                  aprofileGUID, analysisIDs, intensityID, operatorID, statusID,
                                  failedID, devRecord, gmpReviewID, expType, dataSource,
                                  opticsFailedType, filenameProtDevDataDisk )
      SELECT ID, protName, cellChNum, tripleNum, duration, runName, expID,
             runID, status, dataPath, optimaName, runStarted, invID,
             created, corrRadii, expAborted, label, gmpRun, filename,
             aprofileGUID, analysisIDs, intensityID, operatorID, statusID,
             failedID, devRecord, gmpReviewID, expType, dataSource,
             opticsFailedType, filenameProtDevDataDisk
      FROM   autoflow WHERE ID = p_ID;
    SET copied = ROW_COUNT();
    
    SET @LAST_INSERT_ID = LAST_INSERT_ID();

    -- The run's stages row stays for the run's whole life as its run lock.
    -- A run in history has finished reporting.
    IF ( copied = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no autoflow record was copied to history';

    ELSE
      INSERT INTO autoflowStages ( autoflowID, reporting ) VALUES ( p_ID, 'COMPLETED' )
        ON DUPLICATE KEY UPDATE reporting = 'COMPLETED';
    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- adds autoflowStages record
DROP PROCEDURE IF EXISTS add_autoflow_stages_record$$
CREATE PROCEDURE add_autoflow_stages_record ( p_personGUID  CHAR(36),
                                            p_password      VARCHAR(80),
                                            p_id      INT )

  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( us3_run_guard( p_personGUID, p_password, p_id, 'run' ) = @OK ) THEN
    INSERT INTO autoflowStages SET
      autoflowID        = p_id;

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$






-- DELETE  autoflow record ( when Optima run aborted manually )
DROP PROCEDURE IF EXISTS delete_autoflow_record$$
CREATE PROCEDURE delete_autoflow_record ( p_personGUID    CHAR(36),
                                     	p_password      VARCHAR(80),
                			p_runID         INT,
                                        p_optima        VARCHAR(300) )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;	
  
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_delete_guard( p_personGUID, p_password, us3_run_id( p_runID, p_optima ), 'move' ) = @OK ) THEN
    
    -- Find out if record exists for associated runID 
    SELECT COUNT(*) INTO count_records 
    FROM autoflow 
    WHERE runID = p_runID AND optimaName = p_optima;

    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'Record cannot be deleted as it does not exist for current experiment run';   

    ELSE
      DELETE FROM autoflow
      WHERE runID = p_runID AND optimaName = p_optima;
    
    END IF;  

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$




-- DELETE  autoflow record by ID 
DROP PROCEDURE IF EXISTS delete_autoflow_record_by_id$$
CREATE PROCEDURE delete_autoflow_record_by_id ( p_personGUID    CHAR(36),
                                     	      p_password      VARCHAR(80),
                			      p_ID            INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;	
  DECLARE count_records_stages INT;	

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_delete_guard( p_personGUID, p_password, p_ID, 'move' ) = @OK ) THEN
    
    -- Find out if record exists for associated runID 
    SELECT COUNT(*) INTO count_records 
    FROM autoflow 
    WHERE ID = p_ID;

    -- Find out if record exists for associated pID 
    SELECT COUNT(*) INTO count_records_stages 
    FROM autoflowStages 
    WHERE autoflowID = p_ID;



    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'Record cannot be deleted as it does not exist for current experiment run';   

    ELSE
      DELETE FROM autoflow
      WHERE ID = p_ID;
    
    END IF;

    -- A run moved to history keeps its stages row as its run lock.
    -- Otherwise the run is being deleted, and its stages row goes with it.
    IF ( count_records_stages > 0
         AND NOT EXISTS ( SELECT 1 FROM autoflowHistory WHERE ID = p_ID ) ) THEN
       DELETE FROM autoflowStages
       WHERE autoflowID = p_ID;

    END IF;   

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$



-- DELETE  autoflowStages record by ID 
DROP PROCEDURE IF EXISTS delete_autoflow_stages_record$$
CREATE PROCEDURE delete_autoflow_stages_record ( p_personGUID    CHAR(36),
                                     	       p_password      VARCHAR(80),
                			       p_ID            INT )
  MODIFIES SQL DATA

BEGIN
  
  DECLARE count_records_stages INT;	

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_delete_guard( p_personGUID, p_password, p_ID, 'other' ) = @OK ) THEN
    
    -- Find out if record exists for associated pID 
    SELECT COUNT(*) INTO count_records_stages 
    FROM autoflowStages 
    WHERE autoflowID = p_ID;

    IF ( count_records_stages > 0 ) THEN
       DELETE FROM autoflowStages
       WHERE autoflowID = p_ID;

    END IF;   

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Returns complete information about autoflow record
DROP PROCEDURE IF EXISTS read_autoflow_record$$
CREATE PROCEDURE read_autoflow_record ( p_personGUID    CHAR(36),
                                       	p_password      VARCHAR(80),
                                       	p_autoflowID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   protName, cellChNum, tripleNum, duration, runName, expID, 
      	       runID, status, dataPath, optimaName, runStarted, invID, created, 
	       corrRadii, expAborted, label, gmpRun, filename, aprofileGUID, analysisIDs,
               intensityID, statusID, failedID, operatorID, devRecord, gmpReviewID, expType,
	       dataSource, opticsFailedType, filenameProtDevDataDisk
      FROM     autoflow 
      WHERE    ID = p_autoflowID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- Returns complete information about autoflowHistory record
DROP PROCEDURE IF EXISTS read_autoflow_history_record$$
CREATE PROCEDURE read_autoflow_history_record ( p_personGUID    CHAR(36),
                                       	        p_password      VARCHAR(80),
                                       	        p_autoflowID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowHistory
  WHERE      ID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   protName, cellChNum, tripleNum, duration, runName, expID, 
      	       runID, status, dataPath, optimaName, runStarted, invID, created, 
	       corrRadii, expAborted, label, gmpRun, filename, aprofileGUID, analysisIDs,
               intensityID, statusID, failedID, operatorID, devRecord, gmpReviewID, expType,
	       dataSource, opticsFailedType, filenameProtDevDataDisk
      FROM     autoflowHistory 
      WHERE    ID = p_autoflowID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Returns information about autoflow records for listing
DROP PROCEDURE IF EXISTS get_autoflow_desc$$
CREATE PROCEDURE get_autoflow_desc ( p_personGUID    CHAR(36),
                                     p_password      VARCHAR(80) )
                                     
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      devRecord = "NO";


  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   ID, protName, cellChNum, tripleNum, duration, runName, expID, 
      	       runID, status, dataPath, optimaName, runStarted, invID, created, gmpRun, filename, operatorID, failedID  
      FROM     autoflow
      WHERE    devRecord = "NO";
     
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- Returns information about autoflow DEV records for listing
DROP PROCEDURE IF EXISTS get_autoflow_dev_desc$$
CREATE PROCEDURE get_autoflow_dev_desc ( p_personGUID    CHAR(36),
                                         p_password      VARCHAR(80) )
                                     
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      devRecord = "YES";


  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   ID, protName, cellChNum, tripleNum, duration, runName, expID, 
      	       runID, status, dataPath, optimaName, runStarted, invID, created, gmpRun, filename,
	       operatorID, failedID, devRecord, dataSource, filenameProtDevDataDisk   
      FROM     autoflow
      WHERE    devRecord = "YES";
     
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$





-- Returns information about autoflowHistory records for listing
DROP PROCEDURE IF EXISTS get_autoflow_history_desc$$
CREATE PROCEDURE get_autoflow_history_desc ( p_personGUID    CHAR(36),
                                       	     p_password      VARCHAR(80) )
                                     
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowHistory;


  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   ID, protName, cellChNum, tripleNum, duration, runName, expID, 
      	       runID, status, dataPath, optimaName, runStarted, invID, created, gmpRun, filename,
	       operatorID, failedID, devRecord, dataSource, filenameProtDevDataDisk   
      FROM     autoflowHistory;
     
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$




-- Update autoflow record with Optima's RunID (ONLY once, first time )
DROP PROCEDURE IF EXISTS update_autoflow_runid_starttime$$
CREATE PROCEDURE update_autoflow_runid_starttime ( p_personGUID    CHAR(36),
                                         	 p_password      VARCHAR(80),
                                       	 	 p_expID    	 INT,
					 	 p_runid    	 INT,
                                                 p_optima        VARCHAR(300) )
  MODIFIES SQL DATA  

BEGIN
  DECLARE curr_runid INT;
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     runID
  INTO       curr_runid
  FROM       autoflow
  WHERE      expID = p_expID AND optimaName = p_optima;


  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      expID = p_expID AND optimaName = p_optima;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSEIF ( curr_runid IS NULL ) THEN
      UPDATE   autoflow
      SET      runID = p_runid, runStarted = NOW()
      WHERE    expID = p_expID AND optimaName = p_optima;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflow record with next stage && curDir at LIVE_UPDATE
DROP PROCEDURE IF EXISTS update_autoflow_at_live_update$$
CREATE PROCEDURE update_autoflow_at_live_update ( p_personGUID    CHAR(36),
                                             	p_password      VARCHAR(80),
                                       	     	p_runID    	 INT,
					  	p_curDir        VARCHAR(300),
                                                p_optima        VARCHAR(300)  )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      runID = p_runID AND optimaName = p_optima;

  IF ( us3_stage_guard( p_personGUID, p_password, us3_run_id( p_runID, p_optima ), 'EDITING' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      dataPath = p_curDir, status = 'EDITING'
      WHERE    runID = p_runID AND optimaName = p_optima;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflow record with corrRadii value at LIVE_UPDATE
DROP PROCEDURE IF EXISTS update_autoflow_at_live_update_radiicorr$$
CREATE PROCEDURE update_autoflow_at_live_update_radiicorr ( p_personGUID    CHAR(36),
                                             	p_password      VARCHAR(80),
                                       	     	p_runID    	 INT,
                                                p_optima         VARCHAR(300)   )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      runID = p_runID AND optimaName = p_optima;

  IF ( us3_run_guard( p_personGUID, p_password, us3_run_id( p_runID, p_optima ), 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      corrRadii = 'NO'
      WHERE    runID = p_runID AND optimaName = p_optima;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflow record with expAborted value at LIVE_UPDATE
DROP PROCEDURE IF EXISTS update_autoflow_at_live_update_expaborted$$
CREATE PROCEDURE update_autoflow_at_live_update_expaborted ( p_personGUID    CHAR(36),
                                             	p_password      VARCHAR(80),
                                       	     	p_runID    	 INT,
                                                p_optima        VARCHAR(300) )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      runID = p_runID AND optimaName = p_optima;

  IF ( us3_run_guard( p_personGUID, p_password, us3_run_id( p_runID, p_optima ), 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      expAborted = 'YES'
      WHERE    runID = p_runID AND optimaName = p_optima;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflow record with expAborted_[REMOTELY] at LIVE_UPDATE
DROP PROCEDURE IF EXISTS update_autoflow_at_live_update_expaborted_remotely$$
CREATE PROCEDURE update_autoflow_at_live_update_expaborted_remotely ( p_personGUID    CHAR(36),
                                             			    p_password      VARCHAR(80),
								    p_statusID      INT,
                                       	     			    p_runID    	    INT,
                                                		    p_optima        VARCHAR(300) )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      runID = p_runID AND optimaName = p_optima;

  IF ( us3_run_guard( p_personGUID, p_password, us3_run_id( p_runID, p_optima ), 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      expAborted = 'YES', statusID = p_statusID
      WHERE    runID = p_runID AND optimaName = p_optima;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Update autoflow record with opticsFailedType(s) at LIVE_UPDATE
DROP PROCEDURE IF EXISTS update_autoflow_at_live_update_optics_types_failed$$
CREATE PROCEDURE update_autoflow_at_live_update_optics_types_failed( p_personGUID      CHAR(36),
                                             			    p_password         VARCHAR(80),
								    p_opticsFailedType VARCHAR(300),
                                       	     			    p_runID    	       INT,
                                                		    p_optima           VARCHAR(300) )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      runID = p_runID AND optimaName = p_optima;

  IF ( us3_run_guard( p_personGUID, p_password, us3_run_id( p_runID, p_optima ), 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      opticsFailedType = p_opticsFailedType
      WHERE    runID = p_runID AND optimaName = p_optima;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflow record with next stage && filename at EDITING (LIMS IMPORT)
DROP PROCEDURE IF EXISTS update_autoflow_at_lims_import$$
CREATE PROCEDURE update_autoflow_at_lims_import ( p_personGUID    CHAR(36),
                                             	p_password      VARCHAR(80),
                                       	       	p_filename      VARCHAR(300),
                                                p_intensityID   INT,
						p_statusID      INT,
						p_autoflowID    INT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_autoflowID;

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'EDIT_DATA' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      filename = p_filename, status = 'EDIT_DATA', intensityID = p_intensityID, statusID = p_statusID
      WHERE    ID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflow record with next stage && filename at EDITING (LIMS IMPORT: dataDisk)
DROP PROCEDURE IF EXISTS update_autoflow_at_lims_import_dataDisk$$
CREATE PROCEDURE update_autoflow_at_lims_import_dataDisk ( p_personGUID    CHAR(36),
                                             		 p_password      VARCHAR(80),
                                       	       		 p_filename      VARCHAR(300),
                                                	 p_intensityID   INT,
							 p_statusID      INT,
							 p_autoflowID    INT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_autoflowID;

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'EDIT_DATA' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      filename = p_filename,
      	       filenameProtDevDataDisk = p_filename,
      	       status = 'EDIT_DATA',
	       intensityID = p_intensityID,
	       statusID = p_statusID
      WHERE    ID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflow record with next stage at EDIT DATA (EDIT DATA to ANALYSIS)
DROP PROCEDURE IF EXISTS update_autoflow_at_edit_data$$
CREATE PROCEDURE update_autoflow_at_edit_data ( p_personGUID    CHAR(36),
                                             	p_password      VARCHAR(80),
                                       	   	p_analysisIDs   TEXT,
                                                p_autoflowID    INT )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_autoflowID;

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'ANALYSIS' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      status = 'ANALYSIS', analysisIDs = p_analysisIDs
      WHERE    ID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflow record with next stage at ANALYSIS (ANALYSIS  to REPORT)
DROP PROCEDURE IF EXISTS update_autoflow_at_analysis$$
CREATE PROCEDURE update_autoflow_at_analysis   ( p_personGUID    CHAR(36),
                                             	p_password       VARCHAR(80),
                                                p_autoflowID     INT  )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_autoflowID;

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'REPORT' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      status = 'REPORT'
      WHERE    ID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Update autoflow record with next stage at REPORT (REPORT to E-SIGNS)
DROP PROCEDURE IF EXISTS update_autoflow_at_report$$
CREATE PROCEDURE update_autoflow_at_report   ( p_personGUID    CHAR(36),
                                               p_password      VARCHAR(80),
					       p_autoflowID     INT )		       
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_autoflowID;

  IF ( us3_stage_guard( p_personGUID, p_password, p_autoflowID, 'E-SIGNATURES' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      status = 'E-SIGNATURES'
      WHERE    ID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- - Create record in the autoflowAnalysis table -------------------------

DROP FUNCTION IF EXISTS new_autoflow_analysis_record$$
CREATE FUNCTION new_autoflow_analysis_record ( p_personGUID CHAR(36),
                                      	      p_password   VARCHAR(80),
					      p_triplename TEXT,
					      p_filename   TEXT,
					      p_aprofileguid CHAR(36),
					      p_invID    int(11),
					      p_json TEXT,
					      p_autoflowID int(11) )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowAnalysis SET
      tripleName        = p_triplename,
      filename          = p_filename,
      aprofileGUID      = p_aprofileguid,
      invID             = p_invID,	
      statusJson        = p_json,
      autoflowID        = p_autoflowID;
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$

-- -- read AutoflowAnalysis record -------------------------------------------
DROP PROCEDURE IF EXISTS read_autoflowAnalysis_record$$
CREATE PROCEDURE read_autoflowAnalysis_record ( p_personGUID    CHAR(36),
                                      	       	p_password      VARCHAR(80),
                                       		p_requestID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysis
  WHERE      requestID = p_requestID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   requestID, tripleName, clusterDefault, filename, aprofileGUID, invID, currentGfacID,
      	       currentHPCARID, statusJson, status, statusMsg, createTime, updateTime, createUser, updateUser,
               nextWaitStatus, nextWaitStatusMsg
      FROM     autoflowAnalysis 
      WHERE    requestID = p_requestID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- -- read AutoflowAnalysis record -------------------------------------------
DROP PROCEDURE IF EXISTS read_autoflowAnalysisHistory_record$$
CREATE PROCEDURE read_autoflowAnalysisHistory_record ( p_personGUID    CHAR(36),
                                      	       	     p_password      VARCHAR(80),
                                       		     p_requestID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisHistory
  WHERE      requestID = p_requestID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   requestID, tripleName, clusterDefault, filename, aprofileGUID, invID, currentGfacID, 
      	       currentHPCARID, statusJson, status, statusMsg, createTime, updateTime, createUser, updateUser,
               nextWaitStatus, nextWaitStatusMsg
      FROM     autoflowAnalysisHistory 
      WHERE    requestID = p_requestID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$



-- Update autoflowAnalysis record with COMPLETE status and msg at FITMEN stage 
DROP PROCEDURE IF EXISTS update_autoflow_analysis_record_at_fitmen$$
CREATE PROCEDURE update_autoflow_analysis_record_at_fitmen ( p_personGUID  CHAR(36),
                                             		   p_password      VARCHAR(80),
                                       	     		   p_requestID     INT  )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;
  DECLARE current_status TEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysis
  WHERE      requestID = p_requestID;

  SELECT     status
  INTO       current_status
  FROM	     autoflowAnalysis
  WHERE	     requestID = p_requestID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowAnalysis
      SET      nextWaitStatus = 'COMPLETE', nextWaitStatusMsg = 'The manual stage has been completed'
      WHERE    requestID = p_requestID;
	

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- New record in the autoflowAnalysisStages table ---
DROP PROCEDURE IF EXISTS new_autoflow_analysis_stages_record$$
CREATE PROCEDURE new_autoflow_analysis_stages_record ( p_personGUID CHAR(36),
                                      	            p_password   VARCHAR(80),
					            p_requestID  INT(11) )
					                                                
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisStages
  WHERE      requestID = p_requestID;


  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records > 0 ) THEN
      DELETE FROM autoflowAnalysisStages
      WHERE requestID = p_requestID;

    END IF;

    INSERT INTO autoflowAnalysisStages SET
      requestID         = p_requestID;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update and return status of the LIVE UPDATE while trying to switch to IMPORT ---
DROP PROCEDURE IF EXISTS autoflow_liveupdate_status$$
CREATE PROCEDURE autoflow_liveupdate_status ( p_personGUID CHAR(36),
                                              p_password   VARCHAR(80),
                                              p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;
       

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;
  
  SELECT     liveUpdate 
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowStages
      SET     liveUpdate = 'STARTED'
      WHERE   autoflowID = p_id;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  -- RETURN (unique_start);
  COMMIT;

END$$


-- Revert liveUpdate status in autoflowStages record ---
DROP PROCEDURE IF EXISTS autoflow_liveupdate_status_revert$$
CREATE PROCEDURE autoflow_liveupdate_status_revert ( p_personGUID CHAR(36),
                                                   p_password   VARCHAR(80),
                                                   p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  -- DECLARE unique_start TINYINT DEFAULT 0;
       
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  
  SELECT     liveUpdate 
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id;

  IF ( us3_run_guard( p_personGUID, p_password, p_id, 'run' ) = @OK ) THEN
    IF ( current_status != 'unknown' ) THEN
      CALL us3_stage_recover_audit( p_id, 'liveUpdate', current_status, 0 );
      UPDATE  autoflowStages
      SET     liveUpdate = DEFAULT
      WHERE   autoflowID = p_id;

    END IF;

  END IF;

  -- SELECT unique_start as status;
  -- RETURN (unique_start);
  
  SELECT @US3_LAST_ERRNO AS status;

END$$





-- Update and return status of the IMPORT while trying to switch to EDITING ---
DROP PROCEDURE IF EXISTS autoflow_import_status$$
CREATE PROCEDURE autoflow_import_status ( p_personGUID CHAR(36),
                                          p_password   VARCHAR(80),
                                          p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;
       

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;
  
  SELECT     import 
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowStages
      SET     import = 'STARTED'
      WHERE   autoflowID = p_id;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  -- RETURN (unique_start);
  COMMIT;

END$$


-- Revert IMPORT status in autoflowStages record ---
DROP PROCEDURE IF EXISTS autoflow_import_status_revert$$
CREATE PROCEDURE autoflow_import_status_revert ( p_personGUID CHAR(36),
                                                 p_password   VARCHAR(80),
                                                 p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  -- DECLARE unique_start TINYINT DEFAULT 0;
       
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  
  SELECT     import 
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id;

  IF ( us3_run_guard( p_personGUID, p_password, p_id, 'run' ) = @OK ) THEN
    IF ( current_status != 'unknown' ) THEN
      CALL us3_stage_recover_audit( p_id, 'import', current_status, 0 );
      UPDATE  autoflowStages
      SET     import = DEFAULT
      WHERE   autoflowID = p_id;

    END IF;

  END IF;

  -- SELECT unique_start as status;
  -- RETURN (unique_start);
  
  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update and return status of the EDIT while trying to switch to ANALYSIS ---
DROP PROCEDURE IF EXISTS autoflow_edit_status$$
CREATE PROCEDURE autoflow_edit_status ( p_personGUID CHAR(36),
                                        p_password   VARCHAR(80),
                                        p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;
       

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;
  
  SELECT     editing 
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowStages
      SET     editing = 'STARTED'
      WHERE   autoflowID = p_id;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  -- RETURN (unique_start);
  COMMIT;

END$$


-- Revert EDIT status in autoflowStages record ---
DROP PROCEDURE IF EXISTS autoflow_edit_status_revert$$
CREATE PROCEDURE autoflow_edit_status_revert ( p_personGUID CHAR(36),
                                               p_password   VARCHAR(80),
                                               p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  -- DECLARE unique_start TINYINT DEFAULT 0;
       
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  
  SELECT     editing 
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id;

  IF ( us3_run_guard( p_personGUID, p_password, p_id, 'run' ) = @OK ) THEN
    IF ( current_status != 'unknown' ) THEN
      CALL us3_stage_recover_audit( p_id, 'editing', current_status, 0 );
      UPDATE  autoflowStages
      SET     editing = DEFAULT
      WHERE   autoflowID = p_id;

    END IF;

  END IF;

  -- SELECT unique_start as status;
  -- RETURN (unique_start);
  
  SELECT @US3_LAST_ERRNO AS status;

END$$








-- Update and return status of the FITMEN while trying to update edit profiles ---
DROP PROCEDURE IF EXISTS fitmen_autoflow_analysis_status$$
CREATE PROCEDURE fitmen_autoflow_analysis_status ( p_personGUID CHAR(36),
                                              p_password   VARCHAR(80),
                                              p_requestID  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;
       

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;
  
  SELECT     analysisFitmen 
  INTO       current_status
  FROM       autoflowAnalysisStages
  WHERE      requestID = p_requestID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowAnalysisStages
      SET     analysisFitmen = 'STARTED'
      WHERE   requestID = p_requestID;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  -- RETURN (unique_start);
  COMMIT;

END$$



-- Revert FITMEN status in autoflowAnalysisStages record ---
DROP PROCEDURE IF EXISTS fitmen_autoflow_analysis_status_revert$$
CREATE PROCEDURE fitmen_autoflow_analysis_status_revert ( p_personGUID CHAR(36),
                                                        p_password   VARCHAR(80),
                                                        p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  -- DECLARE unique_start TINYINT DEFAULT 0;
       
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  
  SELECT     analysisFitmen 
  INTO       current_status
  FROM       autoflowAnalysisStages
  WHERE      requestID = p_id;

  IF ( us3_run_guard( p_personGUID, p_password, us3_request_run_id( p_id ), 'run' ) = @OK ) THEN
    IF ( current_status != 'unknown' ) THEN
      CALL us3_stage_recover_audit( us3_request_run_id( p_id ), 'analysisFitmen', current_status, 0 );
      UPDATE  autoflowAnalysisStages
      SET     analysisFitmen = DEFAULT
      WHERE   requestID = p_id;

    END IF;

  END IF;

  -- SELECT unique_start as status;
  -- RETURN (unique_start);
  
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update and return status of the ABDE analysis while trying to update ABDE profiles ---
DROP PROCEDURE IF EXISTS autoflow_abde_analysis_status$$
CREATE PROCEDURE autoflow_abde_analysis_status( p_personGUID CHAR(36),
                                              p_password   VARCHAR(80),
                                              p_ID         INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;
       

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;
  
  SELECT     analysisABDE
  INTO       current_status
  FROM       autoflowAnalysisABDEStages
  WHERE      autoflowID = p_ID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowAnalysisABDEStages
      SET     analysisABDE = 'STARTED'
      WHERE   autoflowID = p_ID;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  -- RETURN (unique_start);
  COMMIT;

END$$


-- Revert ABDEAnalysis status in autoflowAnalysisABDEStages record ---
DROP PROCEDURE IF EXISTS autoflow_abde_analysis_status_revert$$
CREATE PROCEDURE autoflow_abde_analysis_status_revert ( p_personGUID CHAR(36),
                                                        p_password   VARCHAR(80),
                                                        p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  -- DECLARE unique_start TINYINT DEFAULT 0;
       
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  
  SELECT     analysisABDE
  INTO       current_status
  FROM       autoflowAnalysisABDEStages
  WHERE      autoflowID = p_id;

  IF ( us3_run_guard( p_personGUID, p_password, p_id, 'run' ) = @OK ) THEN
    IF ( current_status != 'unknown' ) THEN
      CALL us3_stage_recover_audit( p_id, 'analysisABDE', current_status, 0 );
      UPDATE  autoflowAnalysisABDEStages
      SET     analysisABDE = DEFAULT
      WHERE   autoflowID = p_id;

    END IF;

  END IF;

  -- SELECT unique_start as status;
  -- RETURN (unique_start);
  
  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update and return status of the REPORT while trying to save GMP Report into DB ---
DROP PROCEDURE IF EXISTS autoflow_report_status$$
CREATE PROCEDURE autoflow_report_status ( p_personGUID CHAR(36),
                                 	  p_password   VARCHAR(80),
                                          p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;
       

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;
  
  SELECT     reporting
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowStages
      SET     reporting = 'STARTED'
      WHERE   autoflowID = p_id;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  -- RETURN (unique_start);
  COMMIT;

END$$




-- Update autoflowAnalysis record with CANCELED status and msg at DELETION of the primary channel wvl 
DROP PROCEDURE IF EXISTS update_autoflow_analysis_record_at_deletion$$
CREATE PROCEDURE update_autoflow_analysis_record_at_deletion ( p_personGUID  CHAR(36),
                                             		     p_password      VARCHAR(80),
                                                             p_statusMsg     TEXT,
                                       	     		     p_requestID     INT  )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;
  DECLARE current_status TEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysis
  WHERE      requestID = p_requestID;

  SELECT     status
  INTO       current_status
  FROM	     autoflowAnalysis
  WHERE	     requestID = p_requestID;

  IF ( us3_run_guard( p_personGUID, p_password, us3_request_run_id( p_requestID ), 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowAnalysis
      SET      status = 'CANCELED', statusMsg = p_statusMsg
      WHERE    requestID = p_requestID;
	

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflowAnalysis record with CANCELED status and msg at DELETION of other wvl in a channel  
DROP PROCEDURE IF EXISTS update_autoflow_analysis_record_at_deletion_other_wvl$$
CREATE PROCEDURE update_autoflow_analysis_record_at_deletion_other_wvl ( p_personGUID  CHAR(36),
                                             		               p_password      VARCHAR(80),
                                       	     		               p_requestID     INT  )
					 
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;
  DECLARE current_status TEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysis
  WHERE      requestID = p_requestID;

  SELECT     status
  INTO       current_status
  FROM	     autoflowAnalysis
  WHERE	     requestID = p_requestID;

  IF ( us3_run_guard( p_personGUID, p_password, us3_request_run_id( p_requestID ), 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowAnalysis
      SET      nextWaitStatus = 'CANCELED', nextWaitStatusMsg = 'Job has been scheduled for deletion'
      WHERE    requestID = p_requestID;
	

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$




-- --  get initial elapsed time upon reattachment ----------------------------- 
DROP FUNCTION IF EXISTS read_autoflow_times$$
CREATE FUNCTION read_autoflow_times ( p_personGUID CHAR(36),
                                       p_password   VARCHAR(80), 
				       p_runID      INT )
                                       
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_records INT;
  DECLARE l_sec_difference INT; 

  SET l_sec_difference = 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      runID = p_runID;

  SELECT TIMESTAMPDIFF( SECOND, runStarted, NOW() ) 
  INTO l_sec_difference 
  FROM autoflow WHERE runID = p_runID AND runStarted IS NOT NULL;


  RETURN( l_sec_difference );

END$$



-- --  get initial elapsed time upon reattachment ----------------------------- 
DROP FUNCTION IF EXISTS read_autoflow_times_mod$$
CREATE FUNCTION read_autoflow_times_mod ( p_personGUID CHAR(36),
                                       	p_password   VARCHAR(80), 
				       	p_runID      INT,
                                        p_optima      VARCHAR(300) )
                                       
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_records INT;
  DECLARE l_sec_difference INT;
  DECLARE cur_runStarted TIMESTAMP; 
  	  
  SET l_sec_difference = 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      runID = p_runID AND optimaName = p_optima;

  SELECT     runStarted
  INTO       cur_runStarted
  FROM       autoflow
  WHERE      runID = p_runID AND optimaName = p_optima;
  
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records > 0 ) THEN
      IF ( cur_runStarted IS NOT NULL ) THEN 
        	
	SELECT TIMESTAMPDIFF( SECOND, runStarted, NOW() )
	INTO l_sec_difference FROM autoflow WHERE runID = p_runID AND optimaName = p_optima; 

      END IF;	
    END IF;
  END IF;
    
  RETURN( l_sec_difference );

END$$

-- --  TEST: TO BE DELETED: get initial elapsed time upon reattachment ----------------------------- 
DROP FUNCTION IF EXISTS read_autoflow_times_mod_test$$
CREATE FUNCTION read_autoflow_times_mod_test ( p_personGUID CHAR(36),
                                       	     p_password   VARCHAR(80) ) 
				       	
                                       
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_records INT;
  DECLARE l_sec_difference INT;
  DECLARE cur_runStarted TIMESTAMP; 
  	  
  SET l_sec_difference = 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow;
 
  SELECT     created
  INTO       cur_runStarted
  FROM       autoflow LIMIT 1;
   
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records > 0 ) THEN
      IF ( cur_runStarted IS NOT NULL ) THEN 
        
	SELECT TIMESTAMPDIFF( SECOND, cur_runStarted, NOW() ) 
 	INTO l_sec_difference; 
  	
      END IF;	
    END IF;
  END IF;
    
  RETURN( l_sec_difference );

END$$


-- -----------------------------------------------------------------------
-- - PROCS and FUNCTIONS related to report and reportItem tables
-- -----------------------------------------------------------------------

-- - Create record in the report table ------------------------

DROP FUNCTION IF EXISTS new_report$$
CREATE FUNCTION new_report ( p_personGUID CHAR(36),
                             p_password   VARCHAR(80),
                             p_guid        varchar(80),
			     p_channame    varchar(80),
			     p_totconc     float,
			     p_rmsdlim     float,
			     p_avintensity float,
                             p_expduration INT ,
                             p_wvl         INT ,
                             p_totconc_tol float ,
                             p_expduration_tol float,
                             p_maskJson    TEXT)
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE report_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowReport SET
      reportGUID        = p_guid,
      channelName       = p_channame,
      totalConc         = p_totconc,
      rmsdLimit         = p_rmsdlim,	
      avIntensity       = p_avintensity,
      expDuration       = p_expduration,
      wavelength        = p_wvl,
      totalConcTol      = p_totconc_tol,
      expDurationTol    = p_expduration_tol,
      reportMaskJson    = p_maskJson;
     
    SELECT LAST_INSERT_ID() INTO report_id;

  END IF;

  RETURN( report_id );

END$$



-- Update autoflow report at IMPORT for dropped triples/channels

DROP PROCEDURE IF EXISTS update_autoflow_report_at_import$$
CREATE PROCEDURE update_autoflow_report_at_import ( p_personGUID    CHAR(36),
                                             	  p_password      VARCHAR(80),
                                       	     	  p_reportID      INT,
					  	  p_dropped       TEXT  )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowReport
  WHERE      reportID = p_reportID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowReport
      SET      tripleDropped = p_dropped
      WHERE    reportID = p_reportID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Run-aware version of update_autoflow_report_at_import. Records the run's own value,
-- and keeps the shared autoflowReport.tripleDropped updated as before.
DROP PROCEDURE IF EXISTS update_autoflow_report_at_import_for_run$$
CREATE PROCEDURE update_autoflow_report_at_import_for_run ( p_personGUID CHAR(36),
                                                            p_password   VARCHAR(80),
                                                            p_autoflowID INT,
                                                            p_reportID   INT,
                                                            p_dropped    TEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT     COUNT(*)
    INTO       count_records
    FROM       autoflowReport
    WHERE      reportID = p_reportID
    FOR UPDATE;

    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      INSERT INTO autoflowReportRunState ( autoflowID, reportID, tripleDropped )
        VALUES ( p_autoflowID, p_reportID, p_dropped )
        ON DUPLICATE KEY UPDATE tripleDropped = p_dropped;

      UPDATE   autoflowReport
      SET      tripleDropped = p_dropped
      WHERE    reportID = p_reportID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- - Create record in the reportItem table ------------------------

DROP FUNCTION IF EXISTS new_report_item$$
CREATE FUNCTION new_report_item ( p_personGUID CHAR(36),
                                p_password    VARCHAR(80),
                                p_reportguid  varchar(80),
			        p_reportid    int,
			        p_type        text,
			        p_method      text,
			        p_low         float,
                                p_hi          float,
                                p_intval      float,
                                p_tolerance   float,
                                p_percent     float,
				p_combinedplot TINYINT,
				p_ind_combinedplot TINYINT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE reportitem_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowReportItem SET
      reportGUID        = p_reportguid,
      reportID          = p_reportid,
      type              = p_type,
      method            = p_method,
      rangeLow          = p_low,	
      rangeHi           = p_hi,
      integration       = p_intval,
      tolerance         = p_tolerance,
      totalPercent      = p_percent,
      combinedPlot      = p_combinedplot,
      indCombinedPlot   = p_ind_combinedplot;
     
    SELECT LAST_INSERT_ID() INTO reportitem_id;

  END IF;

  RETURN( reportitem_id );

END$$



-- --- Returns complete information about autoflowReport record by ID
DROP PROCEDURE IF EXISTS get_report_info_by_id$$
CREATE PROCEDURE get_report_info_by_id( p_personGUID    CHAR(36),
                                       	p_password      VARCHAR(80),
                                       	p_reportID      INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowReport
  WHERE      reportID = p_reportID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   channelName, totalConc, rmsdLimit, avIntensity, expDuration, wavelength,
      	       totalConcTol, expDurationTol, reportMaskJson, tripleDropped
      FROM     autoflowReport 
      WHERE    reportID = p_reportID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$



-- --- Run-aware version of get_report_info_by_id. tripleDropped is the run's own value when
-- --- one was recorded, and otherwise the value shared by every run of the profile, marked legacy.
DROP PROCEDURE IF EXISTS get_report_info_by_id_for_run$$
CREATE PROCEDURE get_report_info_by_id_for_run( p_personGUID    CHAR(36),
                                                p_password      VARCHAR(80),
                                                p_autoflowID    INT,
                                                p_reportID      INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT     COUNT(*)
    INTO       count_records
    FROM       autoflowReport
    WHERE      reportID = p_reportID;

    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   r.channelName, r.totalConc, r.rmsdLimit, r.avIntensity, r.expDuration, r.wavelength,
               r.totalConcTol, r.expDurationTol, r.reportMaskJson,
               IF( s.reportID IS NULL, r.tripleDropped, s.tripleDropped ) AS tripleDropped,
               ( s.reportID IS NULL )                                     AS tripleDroppedLegacy
      FROM     autoflowReport r
      LEFT JOIN autoflowReportRunState s ON ( s.autoflowID = p_autoflowID AND s.reportID = r.reportID )
      WHERE    r.reportID = p_reportID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$



-- --- Returns list of autoflowReportItem IDs by parent report's ID
DROP PROCEDURE IF EXISTS get_report_items_ids_by_report_id$$
CREATE PROCEDURE get_report_items_ids_by_report_id( p_personGUID    CHAR(36),
                                       	            p_password      VARCHAR(80),
                                       	            p_reportID      INT )
  READS SQL DATA

BEGIN
  DECLARE count_report_records INT;
  DECLARE count_report_item_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_report_records
  FROM       autoflowReport
  WHERE      reportID = p_reportID;

  SELECT     COUNT(*)
  INTO       count_report_item_records
  FROM       autoflowReportItem
  WHERE      reportID = p_reportID;


  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_report_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
       IF ( count_report_item_records = 0 ) THEN
          SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
          SET @US3_LAST_ERROR = 'MySQL: no rows returned';

          SELECT @US3_LAST_ERRNO AS status;

       ELSE
          SELECT @OK AS status;

          SELECT   reportItemID
          FROM     autoflowReportItem 
          WHERE    reportID = p_reportID;

       END IF;
    END IF;   

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- --- Returns complete information about autoflowReportItem record by ID
DROP PROCEDURE IF EXISTS get_report_item_info_by_id$$
CREATE PROCEDURE get_report_item_info_by_id( p_personGUID    CHAR(36),
                                       	     p_password      VARCHAR(80),
                                       	     p_reportItemID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowReportItem
  WHERE      reportItemID  = p_reportItemID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   type, method, rangeLow, rangeHi, integration, tolerance,
      	       totalPercent, combinedPlot, indCombinedPlot
      FROM     autoflowReportItem 
      WHERE    reportItemID = p_reportItemID;

    END IF;
 
  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- - Create record in the autoflowIntensity table ------------------------

DROP FUNCTION IF EXISTS new_autoflow_intensity_record$$
CREATE FUNCTION new_autoflow_intensity_record ( p_personGUID CHAR(36),
                                      	      p_password   VARCHAR(80),
					      p_autoflowID int(11),
					      p_intensityJson TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowIntensity SET
      autoflowID        = p_autoflowID,
      intensityRI       = p_intensityJson;
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$

-- Returns complete information about autoflow Intensity record
DROP PROCEDURE IF EXISTS read_autoflow_intensity_record$$
CREATE PROCEDURE read_autoflow_intensity_record ( p_personGUID    CHAR(36),
                                       	          p_password      VARCHAR(80),
                                       	          p_ID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowIntensity
  WHERE      ID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   intensityRI, intensityIP
      FROM     autoflowIntensity 
      WHERE    ID = p_ID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$



-- Returns JSON about models processed at 5. ANALYSIS 
DROP PROCEDURE IF EXISTS get_modelAnalysisInfo$$
CREATE PROCEDURE get_modelAnalysisInfo ( p_personGUID    CHAR(36),
                                         p_password      VARCHAR(80),
                                       	 p_triplename    TEXT,
					 p_autoflowID    int(11) )
  READS SQL DATA

BEGIN
  DECLARE autoAnalID INT;
  SET     autoAnalID = 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     requestID
  INTO       autoAnalID
  FROM       autoflowAnalysisHistory
  WHERE      autoflowID = p_autoflowID AND tripleName = p_triplename
  ORDER BY   requestID
  DESC LIMIT 1;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( autoAnalID = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   modelsDesc
      FROM     autoflowModelsLink
      WHERE    autoflowAnalysisID = autoAnalID AND autoflowID = p_autoflowID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Returns JSONs about ALL models processed at 5. ANALYSIS 
DROP PROCEDURE IF EXISTS get_modelIDs_for_autoflow$$
CREATE PROCEDURE get_modelIDs_for_autoflow ( p_personGUID    CHAR(36),
                                           p_password      VARCHAR(80) )
                                       	 
  READS SQL DATA

BEGIN

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
      SELECT @OK AS status;

      SELECT   modelsDesc
      FROM     autoflowModelsLink;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- - Get ID of the autoflowStatus record by autoflowID -----------------------------

DROP FUNCTION IF EXISTS get_autoflowStatus_id$$
CREATE FUNCTION get_autoflowStatus_id ( p_personGUID CHAR(36),
                                        p_password   VARCHAR(80),
					p_autoflowID int(11) )
                                       
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE record_id INT;
  DECLARE count_records INT;

  CALL config();
  SET  record_id = 0;
  SET  count_records = 0;

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      autoflowID = p_autoflowID;
       
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records > 0 ) THEN
      SELECT    ID
      INTO      record_id
      FROM      autoflowStatus
      WHERE     autoflowID = p_autoflowID;

    END IF;
      
  END IF;

  RETURN( record_id );

END$$





-- - Create record in the autoflowStatus table via importRI && importIP for ProtDEv module ------------------------

DROP FUNCTION IF EXISTS new_autoflowStatusRI_IP_dev_record$$
CREATE FUNCTION new_autoflowStatusRI_IP_dev_record ( p_personGUID CHAR(36),
                                      	      	   p_password   VARCHAR(80),
					      	   p_autoflowID int(11),
					      	   p_RIJson TEXT,
						   p_RIts   TEXT,
						   p_IPJson TEXT,
						   p_IPts   TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      importRI          = p_RIJson,
      importRIts        = p_RIts,
      importIP          = p_IPJson,
      importIPts        = p_IPts;
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$

-- - Create record in the autoflowStatus table via importRI for ProtDEv module ------------------------

DROP FUNCTION IF EXISTS new_autoflowStatusRI_dev_record$$
CREATE FUNCTION new_autoflowStatusRI_dev_record ( p_personGUID CHAR(36),
                                      	      	   p_password   VARCHAR(80),
					      	   p_autoflowID int(11),
					      	   p_RIJson TEXT,
						   p_RIts   TEXT)
						                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      importRI          = p_RIJson,
      importRIts        = p_RIts;
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$

-- - Create record in the autoflowStatus table via importIP for ProtDEv module ------------------------

DROP FUNCTION IF EXISTS new_autoflowStatusIP_dev_record$$
CREATE FUNCTION new_autoflowStatusIP_dev_record ( p_personGUID CHAR(36),
                                      	      	   p_password   VARCHAR(80),
					      	   p_autoflowID int(11),
					      	   p_IPJson TEXT,
						   p_IPts   TEXT)
						                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      importIP          = p_IPJson,
      importIPts        = p_IPts;
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$


-- - Create record in the autoflowStatus table via EXPERIMENT's creation GMP run --------------
DROP FUNCTION IF EXISTS new_autoflowStatusGMPCreate_record$$
CREATE FUNCTION new_autoflowStatusGMPCreate_record( p_personGUID CHAR(36),
                                      	      	    p_password   VARCHAR(80),
					      	    p_autoflowID int(11),
					      	    p_createdGMPrun TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      createdGMPrun     = p_createdGMPrun,
      createdGMPrunts   = NOW();
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$


-- - Create record in the autoflowAnalysisABDE table via EXPERIMENT's creation GMP run --------------
DROP FUNCTION IF EXISTS new_autoflowAnalysisABDE_record$$
CREATE FUNCTION new_autoflowAnalysisABDE_record( p_personGUID   CHAR(36),
                                                 p_password     VARCHAR(80),
                                                 p_autoflowID   int(11),
                                                 p_etypeABDE    TEXT )

  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowAnalysisABDE SET
      autoflowID        = p_autoflowID,
      etype             = p_etypeABDE;

    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$


-- read autoflowAnalysisABDE record
DROP PROCEDURE IF EXISTS read_autoflowAnalysisABDE_record$$
CREATE PROCEDURE read_autoflowAnalysisABDE_record ( p_personGUID    CHAR(36),
                                       		  p_password     VARCHAR(80),
                                       		  p_autoflowID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisABDE
  WHERE      autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   ID, etype, xNormPercent, filename_blc
      FROM     autoflowAnalysisABDE
      WHERE    autoflowID = p_autoflowID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Update autoflowAnalysisABDE record with ABDE profiles info
DROP PROCEDURE IF EXISTS update_autoflowAnalysisABDE_record$$
CREATE PROCEDURE update_autoflowAnalysisABDE_record ( p_personGUID    CHAR(36),
                                             	    p_password      VARCHAR(80),
                                       	       	    p_xNormPercent  TEXT,
						    p_filename_blc  TEXT,
						    p_autoflowID    INT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisABDE
  WHERE      autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowAnalysisABDE
      SET      xNormPercent = p_xNormPercent, filename_blc = p_filename_blc
      WHERE    autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- add autoflowAnalysisABDEStages record
DROP PROCEDURE IF EXISTS new_autoflowAnalyisABDEstages_record$$
CREATE PROCEDURE new_autoflowAnalyisABDEstages_record ( p_personGUID  CHAR(36),
                                                      p_password      VARCHAR(80),
                                                      p_id      INT )

  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowAnalysisABDEStages SET
      autoflowID        = p_id;

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- =====================================================================
-- VEL-MWL Accept/Reject deconvolution decisions (autoflowAnalysisVelMwl)
--   One row per run (autoflowID), JSON-keyed by channel -- mirrors
--   autoflowAnalysisABDE's "one row per run" shape, but updated
--   incrementally (one channel's key at a time) rather than written
--   once at Save-Profiles time.
-- =====================================================================


-- Create the (single, empty) autoflowAnalysisVelMwl record for a run --
-- called once, at run-creation time (see US_ExperGuiUpload::
-- add_autoflow_record*() in us_experiment_gui_optima.cpp), analogous to
-- new_autoflowAnalysisABDE_record() above. channelDecisions starts as
-- an empty JSON object and gets one key added per channel as
-- US_MwlSpeciesFit records each Accept/Reject decision.
DROP FUNCTION IF EXISTS new_autoflowAnalysisVelMwl_record$$
CREATE FUNCTION new_autoflowAnalysisVelMwl_record ( p_personGUID  CHAR(36),
                                                  p_password      VARCHAR(80),
                                                  p_autoflowID    INT )
  RETURNS INT
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowAnalysisVelMwl SET
      autoflowID         = p_autoflowID,
      channelDecisions   = JSON_OBJECT(),
      channelDecisionsTs = NOW();

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  RETURN @LAST_INSERT_ID;

END$$


-- Save one channel's Accept/Reject decision -- and, for an Accept, its
-- deconvolved-edit filename -- within the run's single
-- autoflowAnalysisVelMwl row -- called from US_MwlSpeciesFit::
-- record_velmwl_channel_decision() as soon as the user clicks
-- Accept/Reject. Locks the row (FOR UPDATE) for the duration of the
-- read-modify-write so two sessions deciding the same channel at
-- nearly the same moment can't race each other.
--
-- ALEXEY: p_filename used to be persisted separately and later, by a
-- second, fire-and-forget call (update_autoflowAnalysisVelMwl_channel_
-- filename() below, from US_Analysis_auto::velmwl_deconv_accepted())
-- made only after US_ConvertGui::import_ssf_data_auto()/US_Edit::
-- load_auto_velmwl() had already run. That left a window where a
-- channel could be on record as "Accepted" with no filename yet -- or
-- permanently, if that second write failed, since its failure was only
-- logged, never surfaced or retried. process_velmwl_after_all_channels_
-- decided() had to defensively detect and skip such channels. Folding
-- the filename into this call removes that gap: US_MwlSpeciesFit
-- already knows protocol_details["ssf_dir_name"] (and therefore the
-- filename derived from it) at the moment the user clicks Accept, so it
-- can go out atomically with the decision, in one write, instead of as
-- a second, independent one. Pass an empty string for p_filename on a
-- Reject -- there's nothing to store, and Rejected channels are
-- disregarded by process_velmwl_after_all_channels_decided() regardless
-- of what's in "filename".
--
-- ALEXEY: FIRST DECISION WINS. If this channel already has a decision
-- recorded -- by this session or, more to the point, a different one
-- that got there first -- this call does NOT overwrite it (filename
-- included); the existing decision/filename pair stands as a unit.
-- Either way (newly recorded here, or already decided by someone else)
-- the second result set below reports what actually ended up recorded
-- for the channel, so the caller can tell which case happened and, when
-- it lost the race, show the user who/what/when won -- and use the
-- filename that actually won, not the one it computed locally --
-- instead of silently clobbering it or silently doing nothing.
--
-- If no row exists yet for this autoflowID -- e.g. an older run
-- predating this feature -- one is created inline rather than
-- failing. Client side maps the QStringList {"update_
-- autoflowAnalysisVelMwl_channel_decision", autoflowID, channel,
-- decision, userID, userName, filename} onto this procedure's params
-- (after personGUID/password, which US_DB2 prepends automatically).
-- Deliberately read via US_DB2::query() + next(), NOT statusQuery() --
-- this proc returns a second result set beyond the status one (see the
-- comment on US_MwlSpeciesFit::record_velmwl_channel_decision() in
-- us_mwl_species_fit.cpp), and statusQuery() alone would not reach it.
-- That second result set (US_DB2::next()/value()) carries: newly_recorded
-- (0/1), recorded_decision, recorded_decisionByID, recorded_decisionByName,
-- recorded_decisionTs, recorded_filename -- the decision (and filename)
-- now on record for this channel, whoever's it turned out to be.
DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_decision$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_decision (
                                                  p_personGUID     CHAR(36),
                                                  p_password       VARCHAR(80),
                                                  p_autoflowID     INT,
                                                  p_channel        VARCHAR(20),
                                                  p_decision       VARCHAR(20),
                                                  p_decisionByID   INT,
                                                  p_decisionByName VARCHAR(160),
                                                  p_filename       VARCHAR(255) )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records      INT;
  DECLARE json_path          VARCHAR(64);
  DECLARE decision_json_path VARCHAR(80);
  DECLARE existing_decision  VARCHAR(20) DEFAULT NULL;

  DECLARE exit handler for sqlexception
   BEGIN
    ROLLBACK;
   END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET json_path          = CONCAT( '$."', p_channel, '"' );
  SET decision_json_path = CONCAT( json_path, '."decision"' );

  START TRANSACTION;

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      -- No run-level record yet (older run, or created outside the
      -- normal add_autoflow_record*() path) -- create it now rather
      -- than losing this decision. Trivially not yet decided.
      INSERT INTO autoflowAnalysisVelMwl SET
        autoflowID         = p_autoflowID,
        channelDecisions   = JSON_OBJECT(),
        channelDecisionsTs = NOW();

    ELSE
      SELECT     JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, decision_json_path ) )
      INTO       existing_decision
      FROM       autoflowAnalysisVelMwl
      WHERE      autoflowID = p_autoflowID;

    END IF;

    IF ( existing_decision IS NULL ) THEN
      -- Nobody has decided this channel yet -- this call wins it,
      -- filename included.
      UPDATE  autoflowAnalysisVelMwl
      SET     channelDecisions   = JSON_SET( COALESCE( channelDecisions, JSON_OBJECT() ),
                                              json_path,
                                              JSON_OBJECT( 'decision',       p_decision,
                                                            'decisionByID',   CAST( p_decisionByID AS SIGNED ),
                                                            'decisionByName', p_decisionByName,
                                                            'decisionTs',     NOW(),
                                                            'filename',       p_filename,
                                                            -- prepDone: 1 = everything 2DSA-IT needs for this
                                                            -- channel is in the DB. Rejected channels need nothing
                                                            -- further (1 right away); an Accepted channel starts at
                                                            -- 0 until US_Analysis_auto has finished the post-Accept
                                                            -- Convert import + Edit profile save, and then flips it
                                                            -- via update_..._channel_prepDone() below.
                                                            'prepDone',       IF( p_decision = 'Accepted', 0, 1 ) ) ),
              channelDecisionsTs = NOW()
      WHERE   autoflowID = p_autoflowID;

    END IF;
    -- else: already decided (by this or another session) -- leave it
    -- exactly as recorded, filename included; the SELECT below reports
    -- that decision (and filename) back.

  END IF;

  COMMIT;

  SELECT @US3_LAST_ERRNO AS status;

  SELECT   ( existing_decision IS NULL )                                                            AS newly_recorded,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, decision_json_path ) )                      AS recorded_decision,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."decisionByID"' ) ) )  AS recorded_decisionByID,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."decisionByName"' ) ) )AS recorded_decisionByName,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."decisionTs"' ) ) )    AS recorded_decisionTs,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( json_path, '."filename"' ) ) )      AS recorded_filename
  FROM     autoflowAnalysisVelMwl
  WHERE    autoflowID = p_autoflowID;

END$$


-- ALEXEY: NO LONGER CALLED by the client. This used to persist one
-- channel's deconvolved-edit filename (protocol_details_at_analysis_
-- velmwl["filename"]) into channelDecisions as a second, separate,
-- fire-and-forget write, made from US_Analysis_auto::velmwl_deconv_
-- accepted() sometime after the Accept decision itself was recorded.
-- That filename is now passed as p_filename directly into
-- update_autoflowAnalysisVelMwl_channel_decision() above and written
-- atomically with the decision, from US_MwlSpeciesFit::
-- record_velmwl_channel_decision() -- see that procedure's header
-- comment. This procedure is left in place, unused, in case anything
-- outside this codebase still calls it directly; it's safe to DROP it
-- for good once that's confirmed not to be the case. Original doc
-- below, for reference:
--
-- Persists one channel's deconvolved-edit filename into that channel's
-- entry in channelDecisions, alongside its decision/decisionByID/
-- decisionByName/decisionTs. Without this, process_velmwl_after_all_
-- channels_decided() has no way to know which data to reload for each
-- Approved channel when it later constructs US_2dsa -- see
-- start_next_2dsa_channel() in us_autoflow_analysis.cpp.
--
-- Unlike update_autoflowAnalysisVelMwl_channel_decision() above, this is
-- NOT a contested first-decision-wins write: by the time this is called,
-- the decision for this channel is already settled, and only the session
-- that actually ran US_Edit::load_auto_velmwl() (and therefore knows
-- where the resulting edit landed) ever calls this. A plain JSON_SET is
-- sufficient. read_autoflowAnalysisVelMwl_record() below needs no
-- changes -- it already returns the whole channelDecisions blob, so
-- "filename" shows up automatically once this call has run.
--
-- Client side maps the QStringList {"update_autoflowAnalysisVelMwl_
-- channel_filename", autoflowID, channel, filename} onto this
-- procedure's params (after personGUID/password, prepended by US_DB2),
-- and reads the status via US_DB2::statusQuery() (same shape as most
-- other fire-and-forget updates in this file).
DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_filename$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_filename (
                                                  p_personGUID     CHAR(36),
                                                  p_password       VARCHAR(80),
                                                  p_autoflowID     INT,
                                                  p_channel        VARCHAR(20),
                                                  p_filename       VARCHAR(255) )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;
  DECLARE json_path     VARCHAR(80);

  DECLARE exit handler for sqlexception
   BEGIN
    ROLLBACK;
   END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET json_path = CONCAT( '$."', p_channel, '"."filename"' );

  START TRANSACTION;

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      -- Should not normally happen -- update_autoflowAnalysisVelMwl_
      -- channel_decision() always creates the row first, and this call
      -- only ever follows a successful decision recording. Don't lose
      -- the filename if it does happen, though.
      INSERT INTO autoflowAnalysisVelMwl SET
        autoflowID         = p_autoflowID,
        channelDecisions   = JSON_OBJECT(),
        channelDecisionsTs = NOW();
    END IF;

    UPDATE  autoflowAnalysisVelMwl
    SET     channelDecisions   = JSON_SET( COALESCE( channelDecisions, JSON_OBJECT() ),
                                            json_path, p_filename ),
            channelDecisionsTs = NOW()
    WHERE   autoflowID = p_autoflowID;

  END IF;

  COMMIT;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- ALEXEY: Records one deconvolved species' (S1, S2, ...) 2DSA-IT model
-- into the SAME channel entry in channelDecisions as its Accept/Reject
-- decision/filename above -- called from US_2dsa::
-- record_2dsa_model_in_velmwl(), right after that species' save()
-- returns (US_2dsa::analysis_done()'s savedata branch, us_gmp_auto_mode
-- only). Nested one level deeper than "decision"/"filename":
--   channelDecisions[ p_channel ].models[ p_species ] = p_modelGUID
-- e.g. channelDecisions["2 / A"].models.S1 = "<modelGUID>",
-- .models.S2 = "<modelGUID>" once that channel's second species is
-- also done -- so a channel with N deconvolved species accumulates N
-- entries under "models" as each one's fit+save completes, independent
-- of the others' timing. p_species is "S"+wavelength as US_2dsa builds
-- it (e.g. "S1", "S2"), NOT the "N / X" channel form p_channel is.
--
-- ALEXEY: FIRST MODEL WINS, same rule and same reason as
-- update_autoflowAnalysisVelMwl_channel_decision()'s header comment --
-- this channel+species key, once recorded, is never overwritten by a
-- later call here. Covers two cases: (1) two sessions racing to fit the
-- same channel/species at once, and (2) a channel that gets re-run
-- later (e.g. the first attempt fit S1 but crashed/was killed before
-- reaching S2) -- on that later attempt, S1's already-recorded model
-- stands even though US_2dsa will (currently) still re-fit and re-save
-- S1 along with S2; only S2's fresh model actually gets recorded here,
-- since S1's key is already taken. (If US_2dsa should also SKIP
-- re-fitting a species whose model is already on record here, rather
-- than just declining to overwrite the DB row, that's a separate,
-- larger change to US_2dsa's own species-selection loop, not something
-- this procedure can do by itself.) Same read-modify-write/locking
-- shape as update_autoflowAnalysisVelMwl_channel_decision() above: the
-- row is locked FOR UPDATE, the existing value at this exact channel+
-- species path is read first, and JSON_SET only runs when that read
-- comes back NULL. If no run-level row exists yet (should not normally
-- happen -- this only ever follows a channel that already has an
-- Accepted decision recorded, which always creates the row first), one
-- is created inline rather than losing the model. Client side maps the
-- QStringList {"update_autoflowAnalysisVelMwl_channel_2dsaModel",
-- autoflowID, channel, species, modelGUID} onto this procedure's params
-- (after personGUID/password, which US_DB2 prepends automatically).
-- Deliberately read via US_DB2::query()+next(), NOT statusQuery() --
-- like update_autoflowAnalysisVelMwl_channel_decision(), this procedure
-- returns a second result set beyond the status one: newly_recorded
-- (0/1), recorded_modelGUID -- the modelGUID now on record for this
-- channel+species, whoever's it turned out to be -- so the caller can
-- tell whether it won or lost the race and log accordingly, the same
-- way US_MwlSpeciesFit::record_velmwl_channel_decision() does for
-- decisions.
DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_2dsaModel$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_2dsaModel (
                                                  p_personGUID     CHAR(36),
                                                  p_password       VARCHAR(80),
                                                  p_autoflowID     INT,
                                                  p_channel        VARCHAR(20),
                                                  p_species        VARCHAR(20),
                                                  p_modelGUID      CHAR(36) )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records   INT;
  DECLARE json_path       VARCHAR(96);
  DECLARE models_path     VARCHAR(64);
  DECLARE existing_modelG CHAR(36) DEFAULT NULL;
  DECLARE new_decisions   LONGTEXT;

  DECLARE exit handler for sqlexception
   BEGIN
    ROLLBACK;
   END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET json_path   = CONCAT( '$."', p_channel, '"."models"."', p_species, '"' );
  SET models_path = CONCAT( '$."', p_channel, '"."models"' );

  START TRANSACTION;

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      -- Should not normally happen -- see header comment. Don't lose
      -- the model if it does happen. Trivially not yet recorded.
      INSERT INTO autoflowAnalysisVelMwl SET
        autoflowID         = p_autoflowID,
        channelDecisions   = JSON_OBJECT(),
        channelDecisionsTs = NOW();

    END IF;

    SELECT     channelDecisions,
               JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, json_path ) )
    INTO       new_decisions, existing_modelG
    FROM       autoflowAnalysisVelMwl
    WHERE      autoflowID = p_autoflowID;

    IF ( new_decisions IS NULL ) THEN
      SET new_decisions = JSON_OBJECT();
    END IF;

    IF ( existing_modelG IS NULL ) THEN
      -- Nobody has recorded a model for this channel+species yet --
      -- this call wins it. JSON_SET() only auto-creates the LAST
      -- missing path component, so "models" has to be created as its
      -- own step the first time either species is recorded for this
      -- channel -- a single JSON_SET() straight to ..."models".
      -- "<species>" would silently no-op (two missing levels).
      -- Do this via a session variable rather than nesting the calls:
      -- passing COALESCE( JSON_EXTRACT(...), JSON_OBJECT() ) straight
      -- in as JSON_SET()'s value argument loses the JSON typing of the
      -- result (COALESCE doesn't propagate it), so the object gets
      -- written back as an escaped JSON *string* instead of a nested
      -- object -- getting more escaped on every subsequent call.
      IF ( JSON_CONTAINS_PATH( new_decisions, 'one', models_path ) = 0 ) THEN
        SET new_decisions = JSON_SET( new_decisions, models_path, JSON_OBJECT() );
      END IF;

      SET new_decisions = JSON_SET( new_decisions, json_path, p_modelGUID );

      UPDATE  autoflowAnalysisVelMwl
      SET     channelDecisions   = new_decisions,
              channelDecisionsTs = NOW()
      WHERE   autoflowID = p_autoflowID;

    END IF;
    -- else: already recorded (by this or another session, possibly a
    -- prior, incomplete run of this same channel) -- leave it exactly
    -- as recorded; the SELECT below reports that value back.

  END IF;

  COMMIT;

  SELECT @US3_LAST_ERRNO AS status;

  SELECT   ( existing_modelG IS NULL )                                AS newly_recorded,
           JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, json_path ) ) AS recorded_modelGUID
  FROM     autoflowAnalysisVelMwl
  WHERE    autoflowID = p_autoflowID;

END$$


-- ALEXEY: Read-side counterpart of update_autoflowAnalysisVelMwl_
-- channel_2dsaModel() above -- looks up whether one deconvolved species
-- (S1, S2, ...) already has a 2DSA-IT model recorded for it, within the
-- run's autoflowAnalysisVelMwl row. Called from US_2dsa::
-- species_model_already_recorded(), before run_2dsa_auto() fits each
-- species, so a channel picked back up after a prior, incomplete run
-- (e.g. one that fit S1 but crashed/was killed before reaching S2)
-- doesn't waste a full 2DSA-IT grid fit re-doing a species that already
-- finished and got recorded -- see update_autoflowAnalysisVelMwl_
-- channel_2dsaModel()'s "first model wins" rule, which this exists to
-- let the client check ahead of a fit rather than only find out about
-- after wastefully re-fitting. Mirrors get_autoflowAnalysisVelMwl_
-- channel_decision() above exactly, for "models"."<species>" instead of
-- "decision". Client side maps the QStringList {"get_
-- autoflowAnalysisVelMwl_channel_2dsaModel", autoflowID, channel,
-- species} onto this procedure's params, then reads the modelGUID from
-- column 0 of the (single) returned row via US_DB2::next()/value(0). If
-- no run record exists yet, or this channel+species isn't in
-- channelDecisions[channel].models yet (not fit yet -- including "not
-- fit yet by this same, still-in-progress run", the common case), no
-- rows are returned and @US3_LAST_ERRNO is set to @NO_AUTOFLOW_RECORD,
-- same convention as get_autoflowAnalysisVelMwl_channel_decision().
DROP PROCEDURE IF EXISTS get_autoflowAnalysisVelMwl_channel_2dsaModel$$
CREATE PROCEDURE get_autoflowAnalysisVelMwl_channel_2dsaModel (
                                                  p_personGUID  CHAR(36),
                                                  p_password      VARCHAR(80),
                                                  p_autoflowID    INT,
                                                  p_channel       VARCHAR(20),
                                                  p_species       VARCHAR(20) )
  READS SQL DATA

BEGIN
  DECLARE json_path VARCHAR(96);
  DECLARE modelG_v  CHAR(36);

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET json_path = CONCAT( '$."', p_channel, '"."models"."', p_species, '"' );

  SELECT     JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, json_path ) )
  INTO       modelG_v
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( modelG_v IS NULL ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no model recorded yet for this channel/species';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   modelG_v AS modelGUID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Look up one channel's already-recorded Accept/Reject decision within
-- the run's autoflowAnalysisVelMwl row -- e.g. on run re-attachment, so
-- the channel is not re-processed. Client side maps the QStringList
-- {"get_autoflowAnalysisVelMwl_channel_decision", autoflowID, channel}
-- onto this procedure's params, then reads the decision from column 0
-- of the (single) returned row via US_DB2::next()/value(0). If no run
-- record exists yet, or the channel's key isn't in channelDecisions
-- yet (not decided so far), no rows are returned and @US3_LAST_ERRNO
-- is set to @NO_AUTOFLOW_RECORD, same convention as
-- read_autoflowAnalysisABDE_record() above.
-- (Extended) Second column prepDone: '1' if the channel's post-decision
-- preparation (Convert import + Edit profile save) is complete, '0' if not.
-- A record that has no prepDone key at all (written before this flag
-- existed) is reported as '1' so older, already-processed runs are not
-- needlessly redone. Existing callers that read only column 0 are unaffected.
DROP PROCEDURE IF EXISTS get_autoflowAnalysisVelMwl_channel_decision$$
CREATE PROCEDURE get_autoflowAnalysisVelMwl_channel_decision (
                                                  p_personGUID  CHAR(36),
                                                  p_password      VARCHAR(80),
                                                  p_autoflowID    INT,
                                                  p_channel       VARCHAR(20) )
  READS SQL DATA

BEGIN
  DECLARE json_path  VARCHAR(64);
  DECLARE decision_v VARCHAR(20);
  DECLARE prep_v     VARCHAR(8);

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET json_path = CONCAT( '$."', p_channel, '"."decision"' );

  SELECT     JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, json_path ) ),
             COALESCE( JSON_UNQUOTE( JSON_EXTRACT( channelDecisions,
                         CONCAT( '$."', p_channel, '"."prepDone"' ) ) ), '1' )
  INTO       decision_v, prep_v
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( decision_v IS NULL ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no decision recorded yet for this channel';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   decision_v AS decision, prep_v AS prepDone;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Marks one channel's post-Accept preparation (Convert import + Edit profile
-- save) as complete. Called by US_Analysis_auto::velmwl_deconv_accepted()
-- only after both have run. No-op if the channel has no entry yet.
DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_channel_prepDone$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_channel_prepDone (
                                                  p_personGUID     CHAR(36),
                                                  p_password       VARCHAR(80),
                                                  p_autoflowID     INT,
                                                  p_channel        VARCHAR(20) )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;

  DECLARE exit handler for sqlexception
   BEGIN
    ROLLBACK;
   END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  START TRANSACTION;

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records > 0 ) THEN
      -- JSON_SET on a path whose parent (the channel's object) does not
      -- exist changes nothing, so this cannot create a stray entry.
      UPDATE  autoflowAnalysisVelMwl
      SET     channelDecisions   = JSON_SET( COALESCE( channelDecisions, JSON_OBJECT() ),
                                              CONCAT( '$."', p_channel, '"."prepDone"' ), 1 ),
              channelDecisionsTs = NOW()
      WHERE   autoflowID = p_autoflowID;
    END IF;
  END IF;

  COMMIT;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Discards one channel's recorded decision, but ONLY if it is Accepted and
-- its prepDone is 0 (i.e. a previous session stopped between recording the
-- Accept and finishing Convert/Edit). Lets the channel be re-simulated and
-- re-decided cleanly: update_..._channel_decision() is first-decision-wins,
-- so without this the stale Accept (and its filename) would stick.
-- A channel that is Rejected, or Accepted with prepDone = 1, is never touched.
DROP PROCEDURE IF EXISTS reset_autoflowAnalysisVelMwl_channel_incomplete$$
CREATE PROCEDURE reset_autoflowAnalysisVelMwl_channel_incomplete (
                                                  p_personGUID     CHAR(36),
                                                  p_password       VARCHAR(80),
                                                  p_autoflowID     INT,
                                                  p_channel        VARCHAR(20) )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;
  DECLARE decision_v    VARCHAR(20) DEFAULT NULL;
  DECLARE prep_v        VARCHAR(8)  DEFAULT NULL;

  DECLARE exit handler for sqlexception
   BEGIN
    ROLLBACK;
   END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  START TRANSACTION;

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records > 0 ) THEN
      SELECT   JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( '$."', p_channel, '"."decision"' ) ) ),
               JSON_UNQUOTE( JSON_EXTRACT( channelDecisions, CONCAT( '$."', p_channel, '"."prepDone"' ) ) )
      INTO     decision_v, prep_v
      FROM     autoflowAnalysisVelMwl
      WHERE    autoflowID = p_autoflowID;

      IF ( decision_v = 'Accepted' AND prep_v = '0' ) THEN
        UPDATE  autoflowAnalysisVelMwl
        SET     channelDecisions   = JSON_REMOVE( channelDecisions, CONCAT( '$."', p_channel, '"' ) ),
                channelDecisionsTs = NOW()
        WHERE   autoflowID = p_autoflowID;
      END IF;
    END IF;
  END IF;

  COMMIT;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- REMOVED: autoflow_velmwl_channel_claim() / autoflow_velmwl_channel_
-- claim_revert(). These used to write a transient {"status":"STARTED",
-- "claimedTs":...} placeholder into a channel's key in channelDecisions
-- before its US_MwlSpeciesFit dialog opened, purely to stop two
-- overlapping sessions from re-simulating/re-deciding the same channel
-- at once. In practice this is a single-session interactive workflow,
-- and the placeholder had no way to get cleared on a hard crash (or,
-- before revert calls were added on the other exit paths, on a plain
-- tab-switch or program close either) -- once left behind, it
-- permanently blocked that channel's reprocessing with no in-app way
-- to fix it. The client no longer calls either procedure: the only
-- guard against reprocessing a channel now is whether it has a real
-- decision recorded, via get_autoflowAnalysisVelMwl_channel_decision()
-- below. These two DROPs just clean up the procedures on a database
-- that still has them from before this change.
DROP PROCEDURE IF EXISTS autoflow_velmwl_channel_claim$$
DROP PROCEDURE IF EXISTS autoflow_velmwl_channel_claim_revert$$


-- Read the whole autoflowAnalysisVelMwl record for a run -- one row,
-- channelDecisions holding every channel decided so far -- for the
-- Report stage to reflect each channel's Accept/Reject status (per the
-- "(2) for the report..." note in
-- US_Analysis_auto::velmwl_deconv_rejected()/accepted()). Analogous to
-- read_autoflowAnalysisABDE_record() above; the caller parses the
-- returned JSON client-side (e.g. QJsonDocument) rather than this
-- procedure flattening it into rows, since the set of channels/fields
-- can grow over time without a signature change here.
DROP PROCEDURE IF EXISTS read_autoflowAnalysisVelMwl_record$$
CREATE PROCEDURE read_autoflowAnalysisVelMwl_record ( p_personGUID  CHAR(36),
                                                    p_password      VARCHAR(80),
                                                    p_autoflowID    INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   channelDecisions, timestamp2UTC( channelDecisionsTs ),
               speciesSelections, timestamp2UTC( speciesSelectionsTs )
      FROM     autoflowAnalysisVelMwl
      WHERE    autoflowID = p_autoflowID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$



-- =====================================================================
-- autoflowAnalysisVelMwlStages -- run-level "is the whole VEL-MWL
-- analysis for this run finished" gate (NOT a per-channel guard --
-- that one lives inside autoflowAnalysisVelMwl.channelDecisions'
-- per-channel decision, via update_/get_autoflowAnalysisVelMwl_
-- channel_decision() above). One row per autoflowID, exactly
-- mirroring autoflowAnalysisABDEStages.
-- =====================================================================


-- Seed the (single) autoflowAnalysisVelMwlStages record for a run --
-- called once, at run-creation time alongside
-- new_autoflowAnalysisVelMwl_record() (see US_ExperGuiUpload::
-- add_autoflow_record*() in us_experiment_gui_optima.cpp), exactly as
-- ABDE seeds both its data and Stages rows together at creation.
DROP PROCEDURE IF EXISTS new_autoflowAnalyisVelMwlStages_record$$
CREATE PROCEDURE new_autoflowAnalyisVelMwlStages_record ( p_personGUID  CHAR(36),
                                                        p_password      VARCHAR(80),
                                                        p_autoflowID    INT )

  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowAnalysisVelMwlStages SET
      autoflowID        = p_autoflowID;

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Claim the run-wide "VEL-MWL analysis complete" transition -- called
-- from US_Analysis_auto::velmwl_deconv_rejected()/accepted() (in
-- us_autoflow_analysis.cpp) once the LAST channel's decision comes in,
-- BEFORE calling update_autoflow_record_atAnalysis() and emitting
-- analysis_complete_auto() to switch to the Report stage. Analogous to
-- autoflow_abde_analysis_status() above: only the caller that
-- transitions unknown->STARTED (unique_start = 1) should proceed with
-- the switch; anyone else (e.g. this run being re-attached after it
-- already switched to Report) sees STARTED already and backs off,
-- so the switch can't fire twice for the same run.
DROP PROCEDURE IF EXISTS autoflow_velmwl_analysis_status$$
CREATE PROCEDURE autoflow_velmwl_analysis_status( p_personGUID CHAR(36),
                                                p_password      VARCHAR(80),
                                                p_autoflowID    INT )

  -- RETURNS INT
  MODIFIES SQL DATA

BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;

  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;

  SELECT     analysisVelMwl
  INTO       current_status
  FROM       autoflowAnalysisVelMwlStages
  WHERE      autoflowID = p_autoflowID FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowAnalysisVelMwlStages
      SET     analysisVelMwl = 'STARTED'
      WHERE   autoflowID = p_autoflowID;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  COMMIT;

END$$


-- Revert the run-wide completion claim -- e.g. update_autoflow_record_
-- atAnalysis() or the emit that follows somehow didn't complete, so a
-- later attempt should be allowed to retry the switch. Analogous to
-- autoflow_abde_analysis_status_revert() above.
DROP PROCEDURE IF EXISTS autoflow_velmwl_analysis_status_revert$$
CREATE PROCEDURE autoflow_velmwl_analysis_status_revert ( p_personGUID CHAR(36),
                                                        p_password     VARCHAR(80),
                                                        p_autoflowID   INT )

  -- RETURNS INT
  MODIFIES SQL DATA

BEGIN
  DECLARE current_status TEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  SELECT     analysisVelMwl
  INTO       current_status
  FROM       autoflowAnalysisVelMwlStages
  WHERE      autoflowID = p_autoflowID;

  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) = @OK ) THEN
    IF ( current_status != 'unknown' ) THEN
      CALL us3_stage_recover_audit( p_autoflowID, 'analysisVelMwl', current_status, 0 );
      UPDATE  autoflowAnalysisVelMwlStages
      SET     analysisVelMwl = DEFAULT
      WHERE   autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Record the per-channel species selection for the Report's Integration
-- Results (VEL-MWL) -- called from US_Analysis_auto::
-- finalize_velmwl_species_selection(), after every Approved channel's 2DSA-IT
-- models are recorded, the user confirmed the selection dialog, and the
-- run-wide transition was claimed via autoflow_velmwl_analysis_status().
-- p_selectionsJson: { "2 / A": {"selected":["S1"],"available":["S1","S2"]}, ... }
-- A channel missing from the object means "no selection recorded" -> the Report
-- shows every species for it (same convention as ABDE's selected signals).
-- Unlike the channel_decision / 2dsaModel writers this OVERWRITES (the user's
-- confirmed choice is final), and touches only speciesSelections*, never
-- channelDecisions.
DROP PROCEDURE IF EXISTS update_autoflowAnalysisVelMwl_species_selections$$
CREATE PROCEDURE update_autoflowAnalysisVelMwl_species_selections (
                                                  p_personGUID     CHAR(36),
                                                  p_password       VARCHAR(80),
                                                  p_autoflowID     INT,
                                                  p_selectionsJson LONGTEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisVelMwl
  WHERE      autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowAnalysisVelMwl
      SET      speciesSelections   = p_selectionsJson,
               speciesSelectionsTs = NOW()
      WHERE    autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- - Create record in the autoflowStatus table via LIVE_UPDATE's STOP Optima event--------------

DROP FUNCTION IF EXISTS new_autoflowStatusStopOptima_record$$
CREATE FUNCTION new_autoflowStatusStopOptima_record ( p_personGUID CHAR(36),
                                      	      	    p_password   VARCHAR(80),
					      	    p_autoflowID int(11),
					      	    p_stopOptimaJson TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      stopOptima        = p_stopOptimaJson,
      stopOptimats      = NOW();
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$


-- - Create record in the autoflowStatus table via LIVE_UPDATE's SKIP Optima event--------------

DROP FUNCTION IF EXISTS new_autoflowStatusSkipOptima_record$$
CREATE FUNCTION new_autoflowStatusSkipOptima_record ( p_personGUID CHAR(36),
                                      	      	    p_password   VARCHAR(80),
					      	    p_autoflowID int(11),
					      	    p_skipOptimaJson TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      skipOptima        = p_skipOptimaJson,
      skipOptimats      = NOW();
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$



-- Update record in the autoflowStatus table via LIVE_UPDATE's STOP Optima event --------------

DROP PROCEDURE IF EXISTS update_autoflowStatusStopOptima_record$$
CREATE PROCEDURE update_autoflowStatusStopOptima_record ( p_personGUID    CHAR(36),
                                             	  	p_password        VARCHAR(80),
                                       	     	  	p_ID    	  INT,
					  	  	p_autoflowID      INT,
                                                  	p_stopOptimaJson  TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      stopOptima  = p_stopOptimaJson, stopOptimats = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update record in the autoflowStatus table via LIVE_UPDATE's SKIP Optima event --------------

DROP PROCEDURE IF EXISTS update_autoflowStatusSkipOptima_record$$
CREATE PROCEDURE update_autoflowStatusSkipOptima_record ( p_personGUID    CHAR(36),
                                             	  	  p_password        VARCHAR(80),
                                       	     	  	  p_ID    	  INT,
					  	  	  p_autoflowID      INT,
                                                  	  p_skipOptimaJson  TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      skipOptima  = p_skipOptimaJson, skipOptimats = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$




-- - Create record in the autoflowStatus table via importRI ------------------------

DROP FUNCTION IF EXISTS new_autoflowStatusRI_record$$
CREATE FUNCTION new_autoflowStatusRI_record ( p_personGUID CHAR(36),
                                      	      p_password   VARCHAR(80),
					      p_autoflowID int(11),
					      p_RIJson TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      importRI          = p_RIJson,
      importRIts        = NOW();
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$


-- - Create record in the autoflowStatus table via importIP ------------------------

DROP FUNCTION IF EXISTS new_autoflowStatusIP_record$$
CREATE FUNCTION new_autoflowStatusIP_record ( p_personGUID CHAR(36),
                                      	      p_password   VARCHAR(80),
					      p_autoflowID int(11),
					      p_IPJson TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowStatus SET
      autoflowID        = p_autoflowID,
      importIP          = p_IPJson,
      importIPts        = NOW();
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$





-- Update autoflowStatus record via importRI
DROP PROCEDURE IF EXISTS update_autoflowStatusRI_record$$
CREATE PROCEDURE update_autoflowStatusRI_record ( p_personGUID    CHAR(36),
                                             	  p_password      VARCHAR(80),
                                       	     	  p_ID    	  INT,
					  	  p_autoflowID    INT,
                                                  p_RIJson        TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      importRI  = p_RIJson, importRIts = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflowStatus record via importIP
DROP PROCEDURE IF EXISTS update_autoflowStatusIP_record$$
CREATE PROCEDURE update_autoflowStatusIP_record ( p_personGUID    CHAR(36),
                                             	  p_password      VARCHAR(80),
                                       	     	  p_ID    	  INT,
					  	  p_autoflowID    INT,
                                                  p_IPJson        TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      importIP  = p_IPJson, importIPts = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflowStatus record via editIR
DROP PROCEDURE IF EXISTS update_autoflowStatusEditRI_record$$
CREATE PROCEDURE update_autoflowStatusEditRI_record ( p_personGUID    CHAR(36),
                                             	      p_password      VARCHAR(80),
                                       	     	      p_ID    	      INT,
					  	      p_autoflowID    INT,
                                                      p_RIJson        TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      editRI  = p_RIJson, editRIts = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflowStatus record via editIP
DROP PROCEDURE IF EXISTS update_autoflowStatusEditIP_record$$
CREATE PROCEDURE update_autoflowStatusEditIP_record ( p_personGUID    CHAR(36),
                                             	      p_password      VARCHAR(80),
                                       	     	      p_ID    	      INT,
					  	      p_autoflowID    INT,
                                                      p_IPJson        TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      editIP  = p_IPJson, editIPts = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflowStatus record via analysisABDE
DROP PROCEDURE IF EXISTS update_autoflowStatusAnalysisABDE_record$$
CREATE PROCEDURE update_autoflowStatusAnalysisABDE_record ( p_personGUID    CHAR(36),
                                             	      	  p_password      VARCHAR(80),
                                       	     	      	  p_ID    	  INT,
					  	      	  p_autoflowID    INT,
                                                      	  p_abdeJson      TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      analysisABDE  = p_abdeJson, analysisABDEts = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflowStatus record via analysisVelMwl
DROP PROCEDURE IF EXISTS update_autoflowStatusAnalysisVelMwl_record$$
CREATE PROCEDURE update_autoflowStatusAnalysisVelMwl_record ( p_personGUID    CHAR(36),
                                                              p_password      VARCHAR(80),
                                                              p_ID            INT,
                                                              p_autoflowID    INT,
                                                              p_velmwlJson    TEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      analysisVelMwl  = p_velmwlJson, analysisVelMwlts = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflowStatus record via GMPreport
DROP PROCEDURE IF EXISTS update_autoflowStatusReport_record$$
CREATE PROCEDURE update_autoflowStatusReport_record ( p_personGUID    CHAR(36),
                                             	      p_password      VARCHAR(80),
                                       	     	      p_ID    	      INT,
					  	      p_autoflowID    INT,
                                                      p_reportJson    TEXT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflowStatus
      SET      GMPreport = p_reportJson, GMPreportts = NOW()
      WHERE    ID = p_ID AND autoflowID = p_autoflowID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflowStatus record via analysis FITMEN
DROP PROCEDURE IF EXISTS update_autoflowStatusAnalysisFitmen_record$$
CREATE PROCEDURE update_autoflowStatusAnalysisFitmen_record ( p_personGUID    CHAR(36),
                                             	            p_password      VARCHAR(80),
                                       	     	            p_ID    	      INT,
					  	            p_autoflowID      INT,
                                                            p_AnalysisTriple  TEXT,
                                                            p_AnalysisAction  TEXT )

  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;
  DECLARE analysis_json TEXT;
  DECLARE p_AnalysisAction_plus_date TEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  SELECT     analysis
  INTO       analysis_json
  FROM       autoflowStatus
  WHERE     ID = p_ID AND autoflowID = p_autoflowID;
  
  SELECT concat( p_AnalysisAction, '; ', DATE_FORMAT(timestamp2UTC( NOW() ), '%Y-%m-%d %H:%i:%s'))
  INTO   p_AnalysisAction_plus_date;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      IF ( analysis_json IS NULL ) THEN 
        UPDATE   autoflowStatus
        SET      analysis  = JSON_OBJECT(p_AnalysisTriple, p_AnalysisAction_plus_date )
        WHERE    ID = p_ID AND autoflowID = p_autoflowID;

      ELSE
         UPDATE  autoflowStatus
         SET     analysis = JSON_ARRAY_APPEND(analysis, '$', JSON_OBJECT(p_AnalysisTriple, p_AnalysisAction_plus_date))
         WHERE   ID = p_ID AND autoflowID = p_autoflowID;

      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Update autoflowStatus record via analysis CANCEL Job
DROP PROCEDURE IF EXISTS update_autoflowStatusAnalysisCancel_record$$
CREATE PROCEDURE update_autoflowStatusAnalysisCancel_record ( p_personGUID    CHAR(36),
                                             	            p_password      VARCHAR(80),
                                       	     	            p_ID    	      INT,
					  	            p_autoflowID      INT,
                                                            p_CancelTriples   TEXT,
                                                            p_CancelAction    TEXT )

  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;
  DECLARE analysisCancel_json TEXT;
  DECLARE p_CancelAction_plus_date TEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  SELECT     analysisCancel
  INTO       analysisCancel_json
  FROM       autoflowStatus
  WHERE     ID = p_ID AND autoflowID = p_autoflowID;
  
  SELECT concat( p_CancelAction, '; ', DATE_FORMAT(timestamp2UTC( NOW() ), '%Y-%m-%d %H:%i:%s'))
  INTO   p_CancelAction_plus_date;

  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      IF ( analysisCancel_json IS NULL ) THEN 
        UPDATE   autoflowStatus
        SET      analysisCancel  = JSON_OBJECT(p_CancelTriples, p_CancelAction_plus_date )
        WHERE    ID = p_ID AND autoflowID = p_autoflowID;

      ELSE
         UPDATE  autoflowStatus
         SET     analysisCancel = JSON_ARRAY_APPEND(analysisCancel, '$', JSON_OBJECT(p_CancelTriples, p_CancelAction_plus_date ))
         WHERE   ID = p_ID AND autoflowID = p_autoflowID;

      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$




-- [OLD] Update autoflowStatus record via analysis FITMEN
DROP PROCEDURE IF EXISTS update_autoflowStatusAnalysisFitmen_record_old$$
CREATE PROCEDURE update_autoflowStatusAnalysisFitmen_record_old ( p_personGUID    CHAR(36),
                                             	            p_password      VARCHAR(80),
                                       	     	            p_ID    	      INT,
					  	            p_autoflowID      INT,
                                                            p_AnalysisJson    TEXT,
                                                            p_AnalysisTriple  TEXT,
                                                            p_AnalysisAction  TEXT )

  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;
  DECLARE analysis_json TEXT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID AND autoflowID = p_autoflowID;

  SELECT     analysis
  INTO       analysis_json
  FROM       autoflowStatus
  WHERE     ID = p_ID AND autoflowID = p_autoflowID;
  
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      IF ( analysis_json IS NULL ) THEN 
        UPDATE   autoflowStatus
        SET      analysis  = p_AnalysisJson
        WHERE    ID = p_ID AND autoflowID = p_autoflowID;

      ELSE
         UPDATE  autoflowStatus
         SET     analysis = JSON_ARRAY_APPEND(analysis, '$', JSON_OBJECT(p_AnalysisTriple, p_AnalysisAction))
         WHERE   ID = p_ID AND autoflowID = p_autoflowID;

      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Returns complete information about autoflowStatus record
DROP PROCEDURE IF EXISTS read_autoflow_status_record$$
CREATE PROCEDURE read_autoflow_status_record ( p_personGUID    CHAR(36),
                                       	       p_password      VARCHAR(80),
                                       	       p_ID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowStatus
  WHERE      ID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   importRI, timestamp2UTC( importRIts ), importIP, timestamp2UTC( importIPts ),
               editRI, timestamp2UTC( editRIts ), editIP, timestamp2UTC( editIPts ), analysis,
	       stopOptima, timestamp2UTC( stopOptimats ), skipOptima, timestamp2UTC( skipOptimats ),
	       analysisCancel, createdGMPrun, timestamp2UTC( createdGMPrunts ),
	       analysisABDE, timestamp2UTC( analysisABDEts ),
	       analysisVelMwl, timestamp2UTC( analysisVelMwlts )
      FROM     autoflowStatus 
      WHERE    ID = p_ID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Set AUTO_INCREMENT in autoflow to greater of:
-- current autoflow AUTO_INCREMENT
-- max( ID ) of autoflowHistory
DROP PROCEDURE IF EXISTS set_autoflow_auto_increment$$
CREATE PROCEDURE set_autoflow_auto_increment ( p_personGUID CHAR(36),
                                               p_password   VARCHAR(80),
                                               p_current_db VARCHAR(255) )

-- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET @db_name            = p_current_db;

  START TRANSACTION;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT `AUTO_INCREMENT` INTO @autoinc
    FROM   INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = @db_name AND TABLE_NAME = 'autoflow';
    -- An empty history table leaves the counter as it is
    SELECT GREATEST( COALESCE( MAX( ID ) + 1, 1 ), COALESCE( @autoinc, 1 ) ) INTO @new_autoinc FROM autoflowHistory;
    SET @sql = CONCAT('ALTER TABLE autoflow AUTO_INCREMENT = ', @new_autoinc);
    PREPARE st FROM @sql;
    EXECUTE st;
  ELSE
    SET @new_autoinc = NULL;
  END IF;

  SELECT @US3_LAST_ERRNO AS status, @new_autoinc AS autoIncrement;  

  COMMIT;

END$$


-- Set AUTO_INCREMENT in autoflowAnalysis to greater of:
-- current autoflowAnalysis AUTO_INCREMENT
-- max( requestID ) of autoflowAnalysisHistory
DROP PROCEDURE IF EXISTS set_autoflowAnalysis_auto_increment$$
CREATE PROCEDURE set_autoflowAnalysis_auto_increment ( p_personGUID CHAR(36),
                                                       p_password   VARCHAR(80),
                                                       p_current_db VARCHAR(255) )

-- RETURNS INT
  MODIFIES SQL DATA
  
set_ai: BEGIN
  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) <> @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
    LEAVE set_ai;
  END IF;

  SET @db_name            = p_current_db;

  START TRANSACTION;

  SELECT @autoinc := `AUTO_INCREMENT` FROM  INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = @db_name AND TABLE_NAME = 'autoflowAnalysis' FOR UPDATE;
  SELECT @new_autoinc := GREATEST( MAX( requestID ) + 1, @autoinc ) FROM autoflowAnalysisHistory;
  SET @sql = CONCAT('ALTER TABLE autoflowAnalysis AUTO_INCREMENT = ', @new_autoinc);
  PREPARE st FROM @sql;
  EXECUTE st;     

  SELECT @new_autoinc AS status;  

  COMMIT;

END$$


-- ------------------------------------------------------------------------------------------------------------
-- -- stored procs related to autoflowFailed table, clearing autoflow fields, and exp./rawData-----------------
-- ------------------------------------------------------------------------------------------------------------

DROP FUNCTION IF EXISTS new_autoflow_failed_record$$
CREATE FUNCTION new_autoflow_failed_record  ( p_personGUID CHAR(36),
                                      	      p_password   VARCHAR(80),
					      p_autoflowID int(11),
					      p_stage      TEXT,
					      p_failedmsg  TEXT )
                                       
  RETURNS INT
  MODIFIES SQL DATA

BEGIN

  DECLARE record_id INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    INSERT INTO autoflowFailed SET
      autoflowID        = p_autoflowID,
      failedStage       = p_stage,
      failedMsg         = p_failedmsg,
      failedTs          = NOW();
     
    SELECT LAST_INSERT_ID() INTO record_id;

  END IF;

  RETURN( record_id );

END$$


-- Update autoflow's "failedID" with the new autoflowFailed ID
DROP PROCEDURE IF EXISTS update_autoflow_failedID$$
CREATE PROCEDURE update_autoflow_failedID     ( p_personGUID    CHAR(36),
                                             	p_password      VARCHAR(80),
                                       	     	p_ID            INT,
					  	p_failedID      INT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      UPDATE   autoflow
      SET      failedID = p_failedID
      WHERE    ID = p_ID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Returns complete information about autoflow Failed record
DROP PROCEDURE IF EXISTS read_autoflow_failed_record$$
CREATE PROCEDURE read_autoflow_failed_record    ( p_personGUID    CHAR(36),
                                       	          p_password      VARCHAR(80),
                                       	          p_ID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowFailed
  WHERE      ID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   failedStage, failedMsg, failedTs
      FROM     autoflowFailed
      WHERE    ID = p_ID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$



-- Revert autoflowStages record fields to DEFAULT -------------------------------------
DROP PROCEDURE IF EXISTS autoflow_stages_revert$$
CREATE PROCEDURE autoflow_stages_revert ( p_personGUID CHAR(36),
                                          p_password   VARCHAR(80),
                                          p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
       
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  
  IF ( us3_stage_reset_guard( p_personGUID, p_password, p_id ) = @OK ) THEN
    CALL us3_stage_recover_audit( p_id, 'liveUpdate,import,editing',
                                  ( SELECT CONCAT_WS( ',', liveUpdate, `import`, editing ) FROM autoflowStages WHERE autoflowID = p_id ), 1 );
    UPDATE  autoflowStages
    SET   liveUpdate = DEFAULT,
    	  import     = DEFAULT,
	  editing    = DEFAULT
    WHERE   autoflowID = p_id;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- Delete autoflowIntensity record ------------------------------------------------------
DROP PROCEDURE IF EXISTS delete_autoflow_intensity_record$$
CREATE PROCEDURE delete_autoflow_intensity_record ( p_personGUID    CHAR(36),
                                     	            p_password      VARCHAR(80),
						    p_autoflowID    INT,
                			       	    p_ID            INT )
  MODIFIES SQL DATA

BEGIN
  
  DECLARE count_records INT;	

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_delete_guard( p_personGUID, p_password, p_autoflowID, 'other' ) = @OK ) THEN
    
    -- Find out if record exists for associated pID 
    SELECT COUNT(*) INTO count_records 
    FROM autoflowIntensity
    WHERE ID = p_ID AND autoflowID = p_autoflowID;

    IF ( count_records > 0 ) THEN
       DELETE FROM autoflowIntensity
       WHERE ID = p_ID AND autoflowID = p_autoflowID;

    END IF;   

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Delete autoflowStatus record ---------------------------------------------------------
DROP PROCEDURE IF EXISTS delete_autoflow_status_record$$
CREATE PROCEDURE delete_autoflow_status_record ( p_personGUID    CHAR(36),
                                     	         p_password      VARCHAR(80),
						 p_autoflowID    INT,
                			       	 p_ID            INT )
  MODIFIES SQL DATA

BEGIN
  
  DECLARE count_records INT;	

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_delete_guard( p_personGUID, p_password, p_autoflowID, 'other' ) = @OK ) THEN
    
    -- Find out if record exists for associated pID 
    SELECT COUNT(*) INTO count_records 
    FROM autoflowStatus
    WHERE ID = p_ID AND autoflowID = p_autoflowID;

    IF ( count_records > 0 ) THEN
       DELETE FROM autoflowStatus
       WHERE ID = p_ID AND autoflowID = p_autoflowID;

    END IF;   

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Delete autoflowFailed record ---------------------------------------------------------
DROP PROCEDURE IF EXISTS delete_autoflow_failed_record$$
CREATE PROCEDURE delete_autoflow_failed_record ( p_personGUID    CHAR(36),
                                     	         p_password      VARCHAR(80),
						 p_autoflowID    INT,
                			       	 p_ID            INT )
  MODIFIES SQL DATA

BEGIN
  
  DECLARE count_records INT;	

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_delete_guard( p_personGUID, p_password, p_autoflowID, 'other' ) = @OK ) THEN
    
    -- Find out if record exists for associated pID 
    SELECT COUNT(*) INTO count_records 
    FROM autoflowFailed
    WHERE ID = p_ID AND autoflowID = p_autoflowID;

    IF ( count_records > 0 ) THEN
       DELETE FROM autoflowFailed
       WHERE ID = p_ID AND autoflowID = p_autoflowID;

       UPDATE autoflow SET failedID = DEFAULT WHERE ID = p_autoflowID;
    END IF;   

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Clean certain field in autoflow record when re-initializing from 2. LIVE_UPDATE ------
DROP PROCEDURE IF EXISTS update_autoflow_at_reset_live_update$$
CREATE PROCEDURE update_autoflow_at_reset_live_update ( p_personGUID    CHAR(36),
                                             	      p_password      VARCHAR(80),
                                       	     	      p_ID    	 INT  )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_ID;

  IF ( us3_stage_reset_guard( p_personGUID, p_password, p_ID ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      CALL us3_stage_recover_audit( p_ID, 'status', ( SELECT status FROM autoflow WHERE ID = p_ID ), 1 );
      UPDATE   autoflow
      SET      dataPath    = DEFAULT,
      	       filename    = DEFAULT,
	       analysisIDs = DEFAULT,
	       intensityID = DEFAULT,
	       statusID    = DEFAULT,
	       failedID    = DEFAULT,
      	       status = 'LIVE_UPDATE'
	       	      
      WHERE    ID = p_ID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Delete record from autoflowHistory table if any ------
DROP PROCEDURE IF EXISTS delete_autoflow_history_record$$
CREATE PROCEDURE delete_autoflow_history_record ( p_personGUID    CHAR(36),
                                             	  p_password      VARCHAR(80),
                                       	     	  p_ID    	 INT  )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowHistory
  WHERE      ID = p_ID;

  IF ( us3_delete_guard( p_personGUID, p_password, p_ID, 'other' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      DELETE FROM  autoflowHistory WHERE ID = p_ID;
      
    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Delete autoflowAnalysisHistory records for given autoflowID --
DROP PROCEDURE IF EXISTS delete_autoflow_analysis_history_records_by_autoflowID$$
CREATE PROCEDURE delete_autoflow_analysis_history_records_by_autoflowID ( p_personGUID    CHAR(36),
                                             	  			p_password      VARCHAR(80),
                                       	     	  			p_autoflowID     INT  )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowAnalysisHistory
  WHERE      autoflowID = p_autoflowID;

  IF ( us3_delete_guard( p_personGUID, p_password, p_autoflowID, 'other' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      DELETE FROM  autoflowAnalysisHistory WHERE autoflowID = p_autoflowID;
      
    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Delete autoflowModelsLink records for given autoflowID  --
DROP PROCEDURE IF EXISTS delete_autoflow_model_links_records_by_autoflowID$$
CREATE PROCEDURE  delete_autoflow_model_links_records_by_autoflowID( p_personGUID    CHAR(36),
                                             	  		     p_password      VARCHAR(80),
                                       	     	  		     p_autoflowID     INT  )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowModelsLink
  WHERE      autoflowID = p_autoflowID;

  IF ( us3_delete_guard( p_personGUID, p_password, p_autoflowID, 'other' ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    ELSE
      DELETE FROM  autoflowModelsLink WHERE autoflowID = p_autoflowID;
      
    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- set_table_auto_increment procedure --
DROP PROCEDURE IF EXISTS set_table_auto_increment$$
CREATE PROCEDURE  set_table_auto_increment( p_personGUID CHAR(36),
                                            p_password   VARCHAR(80),
                                            p_current_db VARCHAR(255) )
    MODIFIES SQL DATA

BEGIN
  DECLARE max_id_table_history INT DEFAULT 0;
  DECLARE max_id_table         INT DEFAULT 0;
  DECLARE table_auto_increment INT DEFAULT 0;
  DECLARE greatest_value       INT DEFAULT 0;

  DECLARE exit handler for sqlexception
   BEGIN
      
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     
    ROLLBACK;
   END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SET @db_name            = p_current_db;

  START TRANSACTION;

  SELECT @autoinc := `AUTO_INCREMENT` FROM  INFORMATION_SCHEMA.TABLES WHERE TABLE_SCHEMA = @db_name AND TABLE_NAME = 'autoflow';
  SELECT @new_autoinc := GREATEST( MAX( ID ) + 1, @autoinc ) FROM autoflowHistory;
  SET @sql = CONCAT('ALTER TABLE autoflow AUTO_INCREMENT = ', @new_autoinc);
  PREPARE st FROM @sql;
  EXECUTE st;     
  
  COMMIT;

END$$


-- ----------------------------------------------------------------------------
-- -- GMP Report --------------------------------------------------------------

-- add new autoflowGMPreport record
DROP PROCEDURE IF EXISTS new_autoflow_gmp_report_record$$
CREATE PROCEDURE new_autoflow_gmp_report_record ( p_personGUID   CHAR(36),
                                    		 p_password      VARCHAR(80),
                                     		 p_autoflowHID   INT,
                                     		 p_autoflowHName VARCHAR(300),
						 p_protocolName  VARCHAR(80),
						 p_filenamepdf   VARCHAR(300) )
                                                        
  MODIFIES SQL DATA

BEGIN
  DECLARE duplicate_key TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;
	
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowHID, 'owner' ) = @OK ) THEN
    INSERT INTO autoflowGMPReport SET
      autoflowHistoryID   = p_autoflowHID,
      autoflowHistoryName = p_autoflowHName,
      protocolName        = p_protocolName,
      timeCreated         = NOW(),
      fileNamePdf         = p_filenamepdf;
      
    IF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for autoflowHistoryID field(s)";

    ELSE
      SET @LAST_INSERT_ID = LAST_INSERT_ID();

    END IF; 

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs the blob data of the autoflowGMPRecord table
DROP PROCEDURE IF EXISTS upload_gmpReportData$$
CREATE PROCEDURE  upload_gmpReportData( p_personGUID   CHAR(36),
                                        p_password     VARCHAR(80),
                                        p_gmpReportID  INT,
                                        p_data         LONGBLOB,
                                        p_checksum     CHAR(33) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_checksum     CHAR(33);
  DECLARE not_found      TINYINT DEFAULT 0;
  DECLARE l_rows         INT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR NOT FOUND
    SET not_found = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- Compare checksum with calculated checksum
  SET l_checksum = MD5( p_data );
  SET @DEBUG = CONCAT( l_checksum , ' ', p_checksum );

  IF ( l_checksum != p_checksum ) THEN
  
    -- Checksums don't match; abort
    SET @US3_LAST_ERRNO = @BAD_CHECKSUM;
    SET @US3_LAST_ERROR = "MySQL: Transmission error, bad checksum";

  ELSEIF ( us3_report_guard( p_personGUID, p_password, us3_report_run_id( p_gmpReportID ), 'signer' ) = @OK ) THEN

    -- Since this is autoflow framework, any user of level >=2 can initiate: 
    UPDATE autoflowGMPReport SET
   	  data  = p_data
    WHERE  ID = p_gmpReportID;
    SET l_rows = ROW_COUNT();

    -- An update that matched no row is an error
    IF ( l_rows = 0 AND NOT EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE ID = p_gmpReportID ) ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = "MySQL: No GMP Report data with that ID exists";

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- SELECTs the blob data of the autoflowGMPReport table
DROP PROCEDURE IF EXISTS download_gmpReportData$$
CREATE PROCEDURE download_gmpReportData ( p_personGUID   CHAR(36),
                                          p_password     VARCHAR(80),
                                          p_gmpReportID  INT )
  READS SQL DATA

BEGIN
  DECLARE l_count_GMPReportData INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- Get information to verify that there are records
  SELECT COUNT(*)
  INTO   l_count_GMPReportData
  FROM   autoflowGMPReport
  WHERE  ID = p_gmpReportID;

  IF ( l_count_GMPReportData != 1 ) THEN
    -- Probably no rows
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows exist with that ID (or too many rows)';

    SELECT @NOROWS AS status;
    
  ELSEIF ( verify_userlevel( p_personGUID, p_password, @US3_ANALYST ) != @OK ) THEN
 
    -- verify_user_permission
    SELECT @US3_LAST_ERRNO AS status;

  ELSE

    SELECT @OK AS status;

    SELECT data, MD5( data )
    FROM   autoflowGMPReport
    WHERE  ID = p_gmpReportID;

  END IF;

END$$


-- UPDATEs the blob html_s of the autoflowGMPRecord table
DROP PROCEDURE IF EXISTS upload_gmpReportData_html$$
CREATE PROCEDURE  upload_gmpReportData_html( p_personGUID   CHAR(36),
                                             p_password     VARCHAR(80),
                                             p_gmpReportID  INT,
                                             p_htmlData     LONGBLOB,
                                             p_checksum     CHAR(33) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_checksum     CHAR(33);
  DECLARE not_found      TINYINT DEFAULT 0;
  DECLARE l_rows         INT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR NOT FOUND
    SET not_found = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- Compare checksum with calculated checksum
  SET l_checksum = MD5( p_htmlData );
  SET @DEBUG = CONCAT( l_checksum , ' ', p_checksum );

  IF ( l_checksum != p_checksum ) THEN
  
    -- Checksums don't match; abort
    SET @US3_LAST_ERRNO = @BAD_CHECKSUM;
    SET @US3_LAST_ERROR = "MySQL: Transmission error, bad checksum";

  ELSEIF ( us3_report_guard( p_personGUID, p_password, us3_report_run_id( p_gmpReportID ), 'signer' ) = @OK ) THEN

    -- Since this is autoflow framework, any user of level >=2 can initiate: 
    UPDATE autoflowGMPReport SET
   	  html_s = p_htmlData
    WHERE  ID = p_gmpReportID;
    SET l_rows = ROW_COUNT();

    -- An update that matched no row is an error
    IF ( l_rows = 0 AND NOT EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE ID = p_gmpReportID ) ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = "MySQL: No GMP Report data with that ID exists";

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- SELECTs the blob html_s of the autoflowGMPReport table
DROP PROCEDURE IF EXISTS download_gmpReportData_html$$
CREATE PROCEDURE download_gmpReportData_html ( p_personGUID   CHAR(36),
                                             p_password     VARCHAR(80),
                                             p_gmpReportID  INT )
  READS SQL DATA

BEGIN
  DECLARE l_count_GMPReportData INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- Get information to verify that there are records
  SELECT COUNT(*)
  INTO   l_count_GMPReportData
  FROM   autoflowGMPReport
  WHERE  ID = p_gmpReportID;

  IF ( l_count_GMPReportData != 1 ) THEN
    -- Probably no rows
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows exist with that ID (or too many rows)';

    SELECT @NOROWS AS status;
    
  ELSEIF ( verify_userlevel( p_personGUID, p_password, @US3_ANALYST ) != @OK ) THEN
 
    -- verify_user_permission
    SELECT @US3_LAST_ERRNO AS status;

  ELSE

    SELECT @OK AS status;

    SELECT html_s, MD5( html_s )
    FROM   autoflowGMPReport
    WHERE  ID = p_gmpReportID;

  END IF;

END$$




-- UPDATEs to clear a record from the autoflowGMPReport table
DROP PROCEDURE IF EXISTS clear_autoflowGMPReportRecord$$
CREATE PROCEDURE clear_autoflowGMPReportRecord ( p_personGUID   CHAR(36),
                                               p_password       VARCHAR(80),
                                               p_gmpReportID    INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_count_GMPReportData INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- Get information to verify that there are records
  SELECT COUNT(*)
  INTO   l_count_GMPReportData
  FROM   autoflowGMPReport
  WHERE  ID = p_gmpReportID;

SET @DEBUG = CONCAT('Reference Scan ID = ', p_gmpReportID,
                    'Count = ', l_count_GMPReportData );

  IF ( l_count_GMPReportData != 1 ) THEN
    -- Probably no rows
    SET @US3_LAST_ERRNO =  @NO_AUTOFLOW_RECORD;
    SET @US3_LAST_ERROR = 'MySQL: no rows exist with that ID (or too many rows)';

    SELECT @NOROWS AS status;
    
  ELSEIF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) != @OK ) THEN
 
    -- verify_user_permission
    SELECT @US3_LAST_ERRNO AS status;

  ELSEIF ( EXISTS ( SELECT 1 FROM autoflowGMPReport r
                    WHERE  r.ID = p_gmpReportID
                      AND  ( EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory h WHERE h.autoflowID = r.autoflowHistoryID )
                             OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsign e
                                         WHERE  e.autoflowID = r.autoflowHistoryID
                                           AND  us3_gmp_signed_count( e.eSignStatusJson ) > 0 ) ) ) ) THEN

    -- A signed report is evidence; only an unsigned one is cleared
    SELECT us3_gmp_refuse( 'the report of a signed run cannot be cleared' ) AS status;

  ELSE

    DELETE FROM autoflowGMPReport
    WHERE ID = p_gmpReportID ;

    SELECT @OK AS status;

  END IF;

END$$


-- Returns information about autoflowGMPReport records for listing
DROP PROCEDURE IF EXISTS get_autoflowGMPReport_desc$$
CREATE PROCEDURE  get_autoflowGMPReport_desc( p_personGUID    CHAR(36),
                                       	      p_password      VARCHAR(80) )
                                     
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowGMPReport;


  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   ID, autoflowHistoryID, autoflowHistoryName, protocolName,
      	       timeCreated, fileNamePdf
      FROM     autoflowGMPReport;
     
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- -------------------------------------------------------------------------------------------
-- - e-Signatures related --------------------------------------------------------------------
-- -------------------------------------------------------------------------------------------

-- --- Returns complete information about autoflowGMPReportEsign record by autoflowID
DROP PROCEDURE IF EXISTS get_gmp_review_info_by_autoflowID$$
CREATE PROCEDURE get_gmp_review_info_by_autoflowID( p_personGUID    CHAR(36),
                                       		    p_password      VARCHAR(80),
                                       		    p_ID            INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowGMPReportEsign
  WHERE      autoflowID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   ID, autoflowID, autoflowName, operatorListJson, reviewersListJson,
      	       eSignStatusJson, eSignStatusAll, createUpdateLogJson, approversListJson,
	       smeListJson
      FROM     autoflowGMPReportEsign
      WHERE    autoflowID = p_ID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- --- Returns complete information about autoflowGMPReportEsignHistory record by autoflowID
DROP PROCEDURE IF EXISTS get_gmp_review_info_by_autoflowID_history$$
CREATE PROCEDURE get_gmp_review_info_by_autoflowID_history( p_personGUID    CHAR(36),
                                       		    	    p_password      VARCHAR(80),
                                       		    	    p_ID            INT )
  READS SQL DATA

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflowGMPReportEsignHistory
  WHERE      autoflowID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   ID, autoflowID, autoflowName, operatorListJson, reviewersListJson,
      	       eSignStatusJson, eSignStatusAll, createUpdateLogJson, approversListJson,
	       smeListJson
      FROM     autoflowGMPReportEsignHistory
      WHERE    autoflowID = p_ID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- --- new autoflowGMPReportEsign record ---------------------------------
DROP PROCEDURE IF EXISTS new_gmp_review_record$$
CREATE PROCEDURE  new_gmp_review_record ( p_personGUID   CHAR(36),
                                      	 p_password     VARCHAR(80),
					 p_autoflowID   INT(11),
                                         p_autoflowName VARCHAR(300),
                                         p_operListJson TEXT CHARACTER SET utf8mb4,
                                         p_revListJson  TEXT CHARACTER SET utf8mb4,
					 p_apprListJson TEXT CHARACTER SET utf8mb4,
					 p_smeListJson  TEXT CHARACTER SET utf8mb4,
                                         p_logJson      TEXT CHARACTER SET utf8mb4 )

  MODIFIES SQL DATA

BEGIN
  DECLARE l_problem VARCHAR(120);

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  -- The run's owner, operator or an administrator names the signers, and each must be able to hold the role
  IF ( us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) = @OK ) THEN
    SET l_problem = us3_gmp_lists_problem( p_operListJson, p_revListJson, p_apprListJson );

    IF ( l_problem <> '' ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_problem );

    ELSE
      INSERT INTO autoflowGMPReportEsign SET
         autoflowID          = p_autoflowID,
         autoflowName        = p_autoflowName,
         operatorListJson    = p_operListJson,
         reviewersListJson   = p_revListJson,
         approversListJson   = p_apprListJson,
         smeListJson         = p_smeListJson,
         createUpdateLogJson = p_logJson;

      SET @LAST_INSERT_ID = LAST_INSERT_ID();

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- - new autoflowGMPReportEsignHistory record
DROP PROCEDURE IF EXISTS new_gmp_review_history_record$$
CREATE PROCEDURE new_gmp_review_history_record ( p_personGUID  CHAR(36),
                                       	       p_password      VARCHAR(80),
                                       	       p_ID            INT )
                                    
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( us3_run_guard( p_personGUID, p_password, us3_esign_run_id( p_ID ), 'signer' ) = @OK ) THEN
    IF ( gmp_esign_may_archive( p_ID ) = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: not permitted to copy this e-signature record to history';

    ELSE
      -- Explicit columns: the row-version columns are the history row's own
      INSERT INTO autoflowGMPReportEsignHistory ( ID, autoflowID, autoflowName, operatorListJson,
                                                  reviewersListJson, approversListJson, smeListJson,
                                                  eSignStatusJson, eSignStatusAll, createUpdateLogJson, data )
        SELECT ID, autoflowID, autoflowName, operatorListJson,
               reviewersListJson, approversListJson, smeListJson,
               eSignStatusJson, eSignStatusAll, createUpdateLogJson, data
        FROM   autoflowGMPReportEsign WHERE ID = p_ID;

      IF ( ROW_COUNT() = 0 ) THEN
        SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
        SET @US3_LAST_ERROR = 'MySQL: no e-signature record was copied to history';
      END IF;

      SET @LAST_INSERT_ID = LAST_INSERT_ID();
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- DELETE  autoflowGMPReportEsign record by ID 
DROP PROCEDURE IF EXISTS delete_gmp_review_record_by_id$$
CREATE PROCEDURE delete_gmp_review_record_by_id ( p_personGUID    CHAR(36),
                                     	      	p_password      VARCHAR(80),
                			      	p_ID            INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_records INT;	
  
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_run_guard( p_personGUID, p_password, us3_esign_run_id( p_ID ), 'signer' ) = @OK ) THEN
    
    -- Find out if record exists for associated runID 
    SELECT COUNT(*) INTO count_records 
    FROM  autoflowGMPReportEsign
    WHERE ID = p_ID;

    IF ( count_records = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'Record cannot be deleted as it does not exist for current experiment run';   

    ELSEIF ( gmp_esign_may_archive( p_ID ) = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: not permitted to delete this e-signature record';

    ELSE
      DELETE FROM autoflowGMPReportEsign
      WHERE ID = p_ID;
    
    END IF;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflowGMPReportEsign record by ADMIN assigner
DROP PROCEDURE IF EXISTS update_gmp_review_record_by_admin$$
CREATE PROCEDURE update_gmp_review_record_by_admin ( p_personGUID  CHAR(36),
                                             	     p_password      VARCHAR(80),
                                       	     	     p_eSignID       INT,
					  	     p_autoflowID    INT,
						     p_operListJson  TEXT CHARACTER SET utf8mb4,
                                                     p_revListJson   TEXT CHARACTER SET utf8mb4,
						     p_apprListJson  TEXT CHARACTER SET utf8mb4,
						     p_smeListJson   TEXT CHARACTER SET utf8mb4,
						     p_eSignJson     TEXT CHARACTER SET utf8mb4,
						     p_logJson       TEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA  

update_gmp_review_record_by_admin: BEGIN
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_msg     TEXT;
  DECLARE refused   TINYINT DEFAULT 0;
  DECLARE l_actor   INT;
  DECLARE l_level   INT;
  DECLARE l_inv     INT DEFAULT NULL;
  DECLARE l_ops     LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_revs    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_apps    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_status  LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_all     VARCHAR(3);
  DECLARE l_new     LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_why     VARCHAR(160) DEFAULT '';
  DECLARE i         INT DEFAULT 0;
  DECLARE n         INT DEFAULT 0;
  DECLARE l_label   TEXT CHARACTER SET utf8mb4;
  DECLARE l_q       TEXT CHARACTER SET utf8mb4;

  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;
  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
  BEGIN
    GET DIAGNOSTICS CONDITION 1 l_msg = MESSAGE_TEXT;
    IF ( l_msg LIKE 'us3 gmp evidence:%' ) THEN
      SET refused = 1;
    ELSE
      RESIGNAL;
    END IF;
  END;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
    RESIGNAL;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) <> @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
    LEAVE update_gmp_review_record_by_admin;
  END IF;

  -- One unit: the row is locked from the check to the write, so a signature made while a panel was open
  -- is seen here and cannot be dropped
  IF ( @@in_transaction = 0 ) THEN
    START TRANSACTION;
    SET l_own = 1;
  END IF;

  SELECT operatorListJson, reviewersListJson, approversListJson, eSignStatusJson, eSignStatusAll, 1
  INTO   l_ops, l_revs, l_apps, l_status, l_all, l_found
  FROM   autoflowGMPReportEsign
  WHERE  ID = p_eSignID AND autoflowID = p_autoflowID
  FOR UPDATE;

  IF ( l_found = 0 ) THEN
    SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

  ELSE
    SET l_actor = us3_gmp_actor();
    SET l_level = us3_gmp_stored_level( l_actor );
    SELECT invID INTO l_inv FROM autoflow WHERE ID = p_autoflowID;
    IF ( l_inv IS NULL ) THEN
      SELECT invID INTO l_inv FROM autoflowHistory WHERE ID = p_autoflowID;
    END IF;

    -- Who: an administrator for any run, a level 2 person only for a run they own
    IF ( NOT ( COALESCE( l_level, 0 ) >= 3 OR ( l_level = 2 AND l_inv <=> l_actor ) ) ) THEN
      SET l_why = 'only an administrator, or the owner of the run, may reassign its signers';

    ELSEIF ( l_all = 'YES' ) THEN
      SET l_why = 'the signing of this run is complete';

    ELSE
      -- The new parties can hold their roles, once each
      SET l_why = us3_gmp_lists_problem( p_operListJson, p_revListJson, p_apprListJson );

      -- Everyone who signed stays in their role, and a role that has fully signed is left as it is
      IF ( l_why = '' AND us3_gmp_roles_kept( l_status, l_ops, l_revs, l_apps, p_operListJson, p_revListJson, p_apprListJson ) = 0 ) THEN
        SET l_why = 'someone who signed cannot be removed from their role';
      END IF;
      IF ( l_why = '' AND ( us3_gmp_complete_role_changed( l_status, l_ops, p_operListJson )
                            OR us3_gmp_complete_role_changed( l_status, l_revs, p_revListJson )
                            OR us3_gmp_complete_role_changed( l_status, l_apps, p_apprListJson ) ) ) THEN
        SET l_why = 'a role whose parties have all signed cannot be changed';
      END IF;

      -- The status keeps the signatures stored; the queue must name only people still to sign
      IF ( l_why = '' AND p_eSignJson IS NOT NULL ) THEN
        IF ( NOT JSON_VALID( p_eSignJson ) OR JSON_TYPE( p_eSignJson ) <> 'OBJECT' ) THEN
          SET l_why = 'the signing status is not a JSON object';
        ELSEIF ( us3_gmp_signed_count( p_eSignJson ) > us3_gmp_signed_count( l_status ) ) THEN
          SET l_why = 'a signature cannot be added by a reassignment';
        ELSEIF ( COALESCE( JSON_TYPE( JSON_EXTRACT( p_eSignJson, '$.to_sign' ) ), '' ) <> 'ARRAY' ) THEN
          SET l_why = 'the signing queue is missing';
        END IF;
        SET n = IF( l_why = '', JSON_LENGTH( JSON_EXTRACT( p_eSignJson, '$.to_sign' ) ), 0 );
        WHILE ( i < n AND l_why = '' ) DO
          SET l_label = JSON_UNQUOTE( JSON_EXTRACT( p_eSignJson, CONCAT( '$.to_sign[', i, ']' ) ) );
          SET l_q     = JSON_QUOTE( l_label );
          IF ( NOT ( ( COALESCE( JSON_VALID( p_operListJson ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_operListJson, l_q ), 0 ) = 1 )
                  OR ( COALESCE( JSON_VALID( p_revListJson ), 0 )  = 1 AND COALESCE( JSON_CONTAINS( p_revListJson,  l_q ), 0 ) = 1 )
                  OR ( COALESCE( JSON_VALID( p_apprListJson ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_apprListJson, l_q ), 0 ) = 1 ) ) ) THEN
            SET l_why = 'the signing queue names someone who is not assigned';
          ELSEIF ( us3_gmp_label_signed( l_status, l_label ) = 1 ) THEN
            SET l_why = 'the signing queue names someone who has already signed';
          END IF;
          SET i = i + 1;
        END WHILE;
      END IF;

      -- Something changes
      IF ( l_why = '' AND l_status IS NOT NULL AND p_eSignJson IS NOT NULL
           AND us3_gmp_lists_equal( l_ops, p_operListJson ) AND us3_gmp_lists_equal( l_revs, p_revListJson )
           AND us3_gmp_lists_equal( l_apps, p_apprListJson )
           AND us3_gmp_lists_equal( JSON_EXTRACT( l_status, '$.to_sign' ), JSON_EXTRACT( p_eSignJson, '$.to_sign' ) ) ) THEN
        SET l_why = 'the assignment would not change';
      END IF;
    END IF;

    IF ( l_why <> '' ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );

    ELSE
      -- The signatures already stored are kept as stored, whatever the caller sends for them
      -- A payload that already carries the stored signatures is stored as sent, since JSON_SET reformats the text
      SET l_new = IF( p_eSignJson IS NOT NULL AND us3_gmp_signed_count( l_status ) > 0
                      AND NOT ( us3_gmp_signed_count( p_eSignJson ) = us3_gmp_signed_count( l_status )
                                AND us3_gmp_signed_preserved( l_status, p_eSignJson ) = 1 ),
                      JSON_SET( p_eSignJson, '$.signed', JSON_EXTRACT( l_status, '$.signed' ) ),
                      p_eSignJson );

      UPDATE   autoflowGMPReportEsign
      SET      operatorListJson    = p_operListJson,
      	       reviewersListJson   = p_revListJson,
	       approversListJson   = p_apprListJson,
	       smeListJson         = p_smeListJson,
	       eSignStatusJson     = l_new,
	       createUpdateLogJson = p_logJson
      WHERE    ID = p_eSignID AND autoflowID = p_autoflowID;

      IF ( refused = 1 ) THEN
        SET @US3_LAST_ERRNO = @NOTPERMITTED;
        SET @US3_LAST_ERROR = 'MySQL: the change was refused by the signature rules';
      ELSE
        CALL us3_access_audit( 'GMP_REASSIGN', l_actor, 'autoflowGMPReportEsign', p_eSignID,
                               CONCAT( '{"operators":', COALESCE( l_ops, 'null' ), ',"reviewers":', COALESCE( l_revs, 'null' ),
                                       ',"approvers":', COALESCE( l_apps, 'null' ), '}' ),
                               CONCAT( '{"operators":', COALESCE( p_operListJson, 'null' ), ',"reviewers":', COALESCE( p_revListJson, 'null' ),
                                       ',"approvers":', COALESCE( p_apprListJson, 'null' ), '}' ),
                               CONCAT( 'run ', p_autoflowID ) );
      END IF;

    END IF;

  END IF;

  IF ( l_own = 1 ) THEN
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      COMMIT;
    ELSE
      ROLLBACK;
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Update autoflowGMPReportEsign record by e-Signer
DROP PROCEDURE IF EXISTS update_gmp_review_record_by_esigner$$
CREATE PROCEDURE update_gmp_review_record_by_esigner ( p_personGUID  CHAR(36),
                                             	     p_password      VARCHAR(80),
                                       	     	     p_eSignID       INT,
					  	     p_autoflowID    INT,
                                                     p_eSignJson     TEXT CHARACTER SET utf8mb4,
						     p_eSignAll      TEXT )
  MODIFIES SQL DATA  

update_gmp_review_record_by_esigner: BEGIN
  DECLARE l_own     TINYINT DEFAULT 0;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_msg     TEXT;
  DECLARE refused   TINYINT DEFAULT 0;
  DECLARE l_actor   INT;
  DECLARE l_status  LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_all     VARCHAR(3);
  DECLARE l_why     VARCHAR(160) DEFAULT '';
  DECLARE l_old_n   INT DEFAULT 0;
  DECLARE l_new_n   INT DEFAULT 0;
  DECLARE l_old_to  INT DEFAULT 0;
  DECLARE l_new_to  INT DEFAULT 0;
  DECLARE l_head    TEXT CHARACTER SET utf8mb4;
  DECLARE l_entry   TEXT CHARACTER SET utf8mb4;
  DECLARE i         INT DEFAULT 0;
  DECLARE j         INT DEFAULT 0;
  DECLARE l_signing TINYINT DEFAULT 0;
  DECLARE l_ops     LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_revs    LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_apps    LONGTEXT CHARACTER SET utf8mb4;

  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;
  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
  BEGIN
    GET DIAGNOSTICS CONDITION 1 l_msg = MESSAGE_TEXT;
    IF ( l_msg LIKE 'us3 gmp evidence:%' ) THEN
      SET refused = 1;
    ELSE
      RESIGNAL;
    END IF;
  END;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    IF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
    RESIGNAL;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) <> @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
    LEAVE update_gmp_review_record_by_esigner;
  END IF;

  IF ( @@in_transaction = 0 ) THEN
    START TRANSACTION;
    SET l_own = 1;
  END IF;

  SELECT eSignStatusJson, eSignStatusAll, operatorListJson, reviewersListJson, approversListJson, 1
  INTO   l_status, l_all, l_ops, l_revs, l_apps, l_found
  FROM   autoflowGMPReportEsign
  WHERE  ID = p_eSignID AND autoflowID = p_autoflowID
  FOR UPDATE;

  IF ( l_found = 0 ) THEN
    SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

  ELSE
    SET l_actor  = us3_gmp_actor();
    SET l_old_n  = us3_gmp_signed_count( l_status );
    SET l_new_n  = us3_gmp_signed_count( p_eSignJson );
    SET l_old_to = us3_gmp_to_sign_count( l_status );
    SET l_new_to = us3_gmp_to_sign_count( p_eSignJson );

    IF ( l_status IS NULL AND COALESCE( JSON_VALID( p_eSignJson ), 0 ) = 1 AND JSON_TYPE( p_eSignJson ) = 'OBJECT' ) THEN
      -- The reporter's first status, once the report exists: the assigned lists in order, nothing signed
      IF ( us3_run_exists( p_autoflowID ) = 0 OR us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' ) <> @OK ) THEN
        SET l_why = 'only the run''s owner, operator or an administrator starts the signing';
      ELSEIF ( NOT EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE autoflowHistoryID = p_autoflowID ) ) THEN
        SET l_why = 'the signing starts once the report exists';
      ELSEIF ( l_new_n <> 0 ) THEN
        SET l_why = 'the signing starts with nothing signed';
      ELSEIF ( l_new_to = 0 OR us3_gmp_lists_equal( JSON_EXTRACT( p_eSignJson, '$.to_sign' ),
                                                    JSON_MERGE_PRESERVE( l_ops, l_revs, l_apps ) ) = 0 ) THEN
        SET l_why = 'the signing queue is the assigned operators, reviewers and approvers in order';
      ELSEIF ( UPPER( COALESCE( p_eSignAll, '' ) ) <> 'NO' ) THEN
        SET l_why = 'the all-signed flag does not match the queue';
      END IF;

    ELSEIF ( l_status IS NULL OR p_eSignJson IS NULL OR NOT JSON_VALID( l_status ) OR NOT JSON_VALID( p_eSignJson )
         OR JSON_TYPE( p_eSignJson ) <> 'OBJECT' ) THEN
      SET l_why = 'the signing status is not a JSON object';

    ELSEIF ( l_new_n = l_old_n AND l_new_to = l_old_to ) THEN
      -- Nothing is signed by this write. Only the notifier's stamp may differ.
      IF ( us3_gmp_signed_preserved( l_status, p_eSignJson ) = 0 ) THEN
        SET l_why = 'a signature cannot be changed';
      ELSEIF ( us3_gmp_lists_equal( JSON_EXTRACT( l_status, '$.to_sign' ), JSON_EXTRACT( p_eSignJson, '$.to_sign' ) ) = 0 ) THEN
        SET l_why = 'the signing queue cannot be changed here';
      ELSEIF ( UPPER( COALESCE( p_eSignAll, '' ) ) <> UPPER( l_all ) ) THEN
        SET l_why = 'the all-signed flag cannot be changed here';
      END IF;

    ELSE
      -- One new signature, by the caller, who is first in the queue, and nobody else leaves it
      SET l_signing = 1;
      SET l_head = JSON_UNQUOTE( JSON_EXTRACT( l_status, '$.to_sign[0]' ) );

      IF ( COALESCE( us3_gmp_stored_level( l_actor ), 0 ) < 2 ) THEN
        SET l_why = 'the signer is not an active analyst';
      ELSEIF ( l_old_to = 0 OR NOT ( us3_gmp_entry_id( l_head ) <=> l_actor ) ) THEN
        SET l_why = 'it is not this person''s turn to sign';
      ELSEIF ( l_new_n <> l_old_n + 1 OR us3_gmp_signed_preserved( l_status, p_eSignJson ) = 0 ) THEN
        SET l_why = 'the earlier signatures must stay and exactly one is added';
      ELSEIF ( NOT ( us3_gmp_signed_key( p_eSignJson, l_old_n ) <=> l_head ) ) THEN
        SET l_why = 'the new signature is not the person at the head of the queue';
      -- BINARY: an exact match whatever collation the routines were loaded with
      ELSEIF ( BINARY COALESCE( us3_gmp_signed_field( p_eSignJson, l_old_n, 'Decision' ), '' ) NOT IN ( 'Approve', 'Reject' ) ) THEN
        SET l_why = 'the decision is Approve or Reject';
      ELSEIF ( UPPER( COALESCE( p_eSignAll, '' ) ) <> IF( l_new_to = 0, 'YES', 'NO' ) ) THEN
        SET l_why = 'the all-signed flag does not match the queue';
      ELSEIF ( us3_signature_confirmed( p_personGUID, p_password ) = 0 ) THEN
        SET l_why = 'a signature needs the signer''s password confirmed just before it';
      ELSE
        -- The queue is the old queue less this person
        SET i = 0;
        WHILE ( i < l_old_to AND l_why = '' ) DO
          SET l_entry = JSON_UNQUOTE( JSON_EXTRACT( l_status, CONCAT( '$.to_sign[', i, ']' ) ) );
          IF ( NOT ( us3_gmp_entry_id( l_entry ) <=> l_actor ) ) THEN
            IF ( j >= l_new_to OR NOT ( JSON_UNQUOTE( JSON_EXTRACT( p_eSignJson, CONCAT( '$.to_sign[', j, ']' ) ) ) <=> l_entry ) ) THEN
              SET l_why = 'the signing queue lost someone besides the signer';
            END IF;
            SET j = j + 1;
          END IF;
          SET i = i + 1;
        END WHILE;
        IF ( l_why = '' AND j <> l_new_to ) THEN
          SET l_why = 'the signing queue gained someone';
        END IF;
      END IF;
    END IF;

    IF ( l_why <> '' ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', l_why );

    ELSE
      UPDATE   autoflowGMPReportEsign
      SET      eSignStatusJson = p_eSignJson, eSignStatusAll = p_eSignAll
      WHERE    ID = p_eSignID AND autoflowID = p_autoflowID;

      IF ( refused = 1 ) THEN
        SET @US3_LAST_ERRNO = @NOTPERMITTED;
        SET @US3_LAST_ERROR = 'MySQL: the change was refused by the signature rules';
      END IF;

    END IF;

  END IF;

  IF ( l_own = 1 ) THEN
    IF ( @US3_LAST_ERRNO = @OK ) THEN
      COMMIT;
    ELSE
      ROLLBACK;
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflow's 'gmpReviewID' with the newly returned e-Signature ID
DROP PROCEDURE IF EXISTS update_autoflow_with_gmpReviewID$$
CREATE PROCEDURE update_autoflow_with_gmpReviewID ( p_personGUID   CHAR(36),
                                             	  p_password       VARCHAR(80),
                                       	     	  p_ID		   INT,
					  	  p_gmpReviewID    INT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;
  DECLARE count_records_history INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_ID;

  SELECT     COUNT(*)
  INTO       count_records_history
  FROM       autoflowHistory
  WHERE      ID = p_ID; 

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records != 0 ) THEN
      UPDATE   autoflow
      SET      gmpReviewID = p_gmpReviewID
      WHERE    ID = p_ID;
   END IF;    
      
   IF ( count_records_history != 0 ) THEN
      UPDATE   autoflowHistory
      SET      gmpReviewID = p_gmpReviewID
      WHERE    ID = p_ID;
   END IF;

   IF ( count_records = 0 AND count_records_history = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
   END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- Update autoflow's 'statusID' with the newly returned statusID
DROP PROCEDURE IF EXISTS update_autoflow_with_statusID$$
CREATE PROCEDURE update_autoflow_with_statusID ( p_personGUID   CHAR(36),
                                             	 p_password       VARCHAR(80),
                                       	     	 p_ID		   INT,
					  	 p_statusID    INT )
  MODIFIES SQL DATA  

BEGIN
  DECLARE count_records INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_records
  FROM       autoflow
  WHERE      ID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_records != 0 ) THEN
      UPDATE   autoflow
      SET      statusID = p_statusID
      WHERE    ID = p_ID;
   ELSE
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
   END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$



-- UPDATEs the blob data of the autoflowGMPReportEsign
DROP PROCEDURE IF EXISTS upload_gmpReportEsignData$$
CREATE PROCEDURE  upload_gmpReportEsignData( p_personGUID   CHAR(36),
                                       	     p_password     VARCHAR(80),
                                             p_eSignID      INT,
                                             p_data         LONGBLOB,
                                             p_checksum     CHAR(33) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_checksum     CHAR(33);
  DECLARE not_found      TINYINT DEFAULT 0;
  DECLARE l_rows         INT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR NOT FOUND
    SET not_found = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- Compare checksum with calculated checksum
  SET l_checksum = MD5( p_data );
  SET @DEBUG = CONCAT( l_checksum , ' ', p_checksum );

  IF ( l_checksum != p_checksum ) THEN
  
    -- Checksums don't match; abort
    SET @US3_LAST_ERRNO = @BAD_CHECKSUM;
    SET @US3_LAST_ERROR = "MySQL: Transmission error, bad checksum";

  ELSEIF ( us3_report_guard( p_personGUID, p_password, us3_esign_run_id( p_eSignID ), 'signer' ) = @OK ) THEN

    -- Since this is autoflow framework, any user of level >=2 can initiate: 
    UPDATE autoflowGMPReportEsign SET
   	  data  = p_data
    WHERE  ID = p_eSignID;
    SET l_rows = ROW_COUNT();

    -- An update that matched no row is an error
    IF ( l_rows = 0 AND NOT EXISTS ( SELECT 1 FROM autoflowGMPReportEsign WHERE ID = p_eSignID ) ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = "MySQL: No GMP Report ESign data with that ID exists";

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- SELECTs the blob data of the autoflowGMPReportEsign table
DROP PROCEDURE IF EXISTS download_gmpReportEsignData$$
CREATE PROCEDURE download_gmpReportEsignData ( p_personGUID   CHAR(36),
                                             p_password     VARCHAR(80),
                                             p_eSignID      INT )
  READS SQL DATA

BEGIN
  DECLARE l_count_GMPReportData INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- Get information to verify that there are records
  SELECT COUNT(*)
  INTO   l_count_GMPReportData
  FROM   autoflowGMPReportEsign
  WHERE  ID = p_eSignID;

  IF ( l_count_GMPReportData != 1 ) THEN
    -- Probably no rows
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows exist with that ID (or too many rows)';

    SELECT @NOROWS AS status;
    
  ELSEIF ( verify_userlevel( p_personGUID, p_password, @US3_ANALYST ) != @OK ) THEN
 
    -- verify_user_permission
    SELECT @US3_LAST_ERRNO AS status;

  ELSE

    SELECT @OK AS status;

    SELECT data, MD5( data )
    FROM   autoflowGMPReportEsign
    WHERE  ID = p_eSignID;

  END IF;

END$$


-- Update and return status of the E-Signing while trying to ESign || update reviewers || upload blob ---
DROP PROCEDURE IF EXISTS autoflow_esigning_status$$
CREATE PROCEDURE autoflow_esigning_status ( p_personGUID CHAR(36),
                                            p_password   VARCHAR(80),
                                            p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  DECLARE unique_start TINYINT DEFAULT 0;
       

  DECLARE exit handler for sqlexception
   BEGIN
      -- ERROR
    ROLLBACK;
   END;
   
  DECLARE exit handler for sqlwarning
   BEGIN
     -- WARNING
    ROLLBACK;
   END;


  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';


  START TRANSACTION;
  
  SELECT     esigning
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id FOR UPDATE;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( current_status = 'unknown' ) THEN
      UPDATE  autoflowStages
      SET     esigning = 'STARTED'
      WHERE   autoflowID = p_id;

      SET unique_start = 1;

    END IF;

  END IF;

  SELECT unique_start as status;
  -- RETURN (unique_start);
  COMMIT;

END$$


-- Revert eSigning status in autoflowStages record ---
DROP PROCEDURE IF EXISTS autoflow_esigning_status_revert$$
CREATE PROCEDURE autoflow_esigning_status_revert ( p_personGUID CHAR(36),
                                                   p_password   VARCHAR(80),
                                                   p_id  INT )

  -- RETURNS INT
  MODIFIES SQL DATA
  
BEGIN
  DECLARE current_status TEXT;
  -- DECLARE unique_start TINYINT DEFAULT 0;
       
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  
  SELECT     esigning
  INTO       current_status
  FROM       autoflowStages
  WHERE      autoflowID = p_id;

  IF ( us3_run_guard( p_personGUID, p_password, p_id, 'signer' ) = @OK ) THEN
    IF ( current_status != 'unknown' ) THEN
      CALL us3_stage_recover_audit( p_id, 'esigning', current_status, 0 );
      UPDATE  autoflowStages
      SET     esigning = DEFAULT
      WHERE   autoflowID = p_id;

    END IF;

  END IF;

  -- SELECT unique_start as status;
  -- RETURN (unique_start);
  
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- GMP workflow, signing and evidence.
--
-- Run authority: a run's owner is autoflow.invID, its operator is autoflow.operatorID, an administrator is a
-- person whose effective level is 3 or above. A selected or delegated investigator is never the owner. The guards
-- below take the person from @US3_ACTING_ID when a program declares one (us_gmp_sign names the signer) and from
-- the verified caller otherwise. check_user clears a declared signer unless the caller is a registered issuer,
-- and a signature made with a session token needs a signing grant (us3_signature_confirmed). They only refuse;
-- nothing here changes a stored row.
--
-- Evidence triggers: the history table and the signed entries of a live e-sign row are append-only, whoever
-- connects, and the triggers do not depend on @US3_ACTOR_ID.


-- The person a GMP write is made for: the signer a program declares, else the verified caller
DROP FUNCTION IF EXISTS us3_gmp_actor$$
CREATE FUNCTION us3_gmp_actor()
  RETURNS INT
  NOT DETERMINISTIC
  NO SQL

BEGIN
  RETURN NULLIF( COALESCE( @US3_ACTING_ID, @US3_ID ), 0 );
END$$

-- The numeric ID before the first "." of an assignee label ("12. Last, First"), or NULL
DROP FUNCTION IF EXISTS us3_gmp_entry_id$$
CREATE FUNCTION us3_gmp_entry_id( p_entry TEXT CHARACTER SET utf8mb4 )
  RETURNS INT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( p_entry IS NULL OR NOT ( p_entry REGEXP '^[0-9]+[.]' ) ) THEN
    RETURN NULL;
  END IF;
  RETURN CAST( SUBSTRING_INDEX( p_entry, '.', 1 ) AS UNSIGNED );
END$$

-- 1 when a JSON array of labels names the person
DROP FUNCTION IF EXISTS us3_gmp_list_has$$
CREATE FUNCTION us3_gmp_list_has( p_list LONGTEXT CHARACTER SET utf8mb4, p_personID INT )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  IF ( p_list IS NULL OR p_personID IS NULL OR NOT JSON_VALID( p_list ) OR COALESCE( JSON_TYPE( p_list ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  SET n = JSON_LENGTH( p_list );
  WHILE ( i < n ) DO
    IF ( us3_gmp_entry_id( JSON_UNQUOTE( JSON_EXTRACT( p_list, CONCAT( '$[', i, ']' ) ) ) ) <=> p_personID ) THEN
      RETURN 1;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 0;
END$$

-- The stored level of an active, enabled person, else NULL. The signing chain never uses a group-conveyed level.
DROP FUNCTION IF EXISTS us3_gmp_stored_level$$
CREATE FUNCTION us3_gmp_stored_level( p_personID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_level INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_level = NULL;

  SELECT userlevel INTO l_level FROM people
  WHERE  personID = p_personID AND activated = 1 AND account_enabled = 1;
  RETURN l_level;
END$$

-- 1 when the run has a live or history record
DROP FUNCTION IF EXISTS us3_run_exists$$
CREATE FUNCTION us3_run_exists( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM autoflow WHERE ID = p_autoflowID )
      OR EXISTS ( SELECT 1 FROM autoflowHistory WHERE ID = p_autoflowID );
END$$

-- The run a (runID, instrument name) pair names, or NULL
DROP FUNCTION IF EXISTS us3_run_id$$
CREATE FUNCTION us3_run_id( p_runID INT, p_optima VARCHAR(300) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT MIN( ID ) INTO l_id FROM autoflow WHERE runID = p_runID AND optimaName = p_optima;
  RETURN l_id;
END$$

-- The run an analysis request belongs to, or NULL
DROP FUNCTION IF EXISTS us3_request_run_id$$
CREATE FUNCTION us3_request_run_id( p_requestID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT autoflowID INTO l_id FROM autoflowAnalysis WHERE requestID = p_requestID LIMIT 1;
  RETURN l_id;
END$$

-- The run a GMP report row belongs to, or NULL
DROP FUNCTION IF EXISTS us3_report_run_id$$
CREATE FUNCTION us3_report_run_id( p_reportID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT autoflowHistoryID INTO l_id FROM autoflowGMPReport WHERE ID = p_reportID;
  RETURN l_id;
END$$

-- The run an e-sign row belongs to (live, else history), or NULL
DROP FUNCTION IF EXISTS us3_esign_run_id$$
CREATE FUNCTION us3_esign_run_id( p_eSignID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  SELECT autoflowID INTO l_id FROM autoflowGMPReportEsign WHERE ID = p_eSignID;
  IF ( l_id IS NULL ) THEN
    SELECT autoflowID INTO l_id FROM autoflowGMPReportEsignHistory WHERE ID = p_eSignID;
  END IF;
  RETURN l_id;
END$$

-- How a person stands to a run: 'owner', 'operator', 'admin' or NULL (also NULL for no such run). A person who
-- is not active and enabled stands in no way. The administrator test uses the effective level.
DROP FUNCTION IF EXISTS us3_run_authority$$
CREATE FUNCTION us3_run_authority( p_personID INT, p_autoflowID INT )
  RETURNS VARCHAR(8)
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_inv   INT DEFAULT NULL;
  DECLARE l_op    INT DEFAULT NULL;
  DECLARE l_found TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  IF ( p_personID IS NULL OR p_autoflowID IS NULL OR us3_gmp_stored_level( p_personID ) IS NULL ) THEN
    RETURN NULL;
  END IF;

  SELECT invID, operatorID, 1 INTO l_inv, l_op, l_found FROM autoflow WHERE ID = p_autoflowID;
  IF ( l_found = 0 ) THEN
    SELECT invID, operatorID, 1 INTO l_inv, l_op, l_found FROM autoflowHistory WHERE ID = p_autoflowID;
  END IF;
  IF ( l_found = 0 ) THEN
    RETURN NULL;
  END IF;

  IF ( l_inv <=> p_personID ) THEN
    RETURN 'owner';
  ELSEIF ( l_op <=> p_personID ) THEN
    RETURN 'operator';
  ELSEIF ( COALESCE( us3_person_authority( p_personID ), 0 ) >= 3 ) THEN
    RETURN 'admin';
  END IF;
  RETURN NULL;
END$$

-- 1 when the person is named in the operator, reviewer or approver list of the run's e-sign row (live, else history)
DROP FUNCTION IF EXISTS us3_run_signer$$
CREATE FUNCTION us3_run_signer( p_personID INT, p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_ops   LONGTEXT;
  DECLARE l_revs  LONGTEXT;
  DECLARE l_apps  LONGTEXT;
  DECLARE l_found TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  IF ( p_personID IS NULL OR us3_gmp_stored_level( p_personID ) IS NULL ) THEN
    RETURN 0;
  END IF;
  SELECT operatorListJson, reviewersListJson, approversListJson, 1 INTO l_ops, l_revs, l_apps, l_found
  FROM   autoflowGMPReportEsign WHERE autoflowID = p_autoflowID;
  IF ( l_found = 0 ) THEN
    SELECT operatorListJson, reviewersListJson, approversListJson, 1 INTO l_ops, l_revs, l_apps, l_found
    FROM   autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID;
  END IF;
  IF ( l_found = 0 ) THEN
    RETURN 0;
  END IF;
  RETURN us3_gmp_list_has( l_ops, p_personID ) OR us3_gmp_list_has( l_revs, p_personID )
         OR us3_gmp_list_has( l_apps, p_personID );
END$$

-- The GMP report rule for one run: active, enabled, stored level 2 or above, and named in the operator,
-- reviewer or approver list of the live e-sign row (the history row only when there is no live row).
DROP FUNCTION IF EXISTS us3_gmp_report_reader$$
CREATE FUNCTION us3_gmp_report_reader( p_personID INT, p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  IF ( COALESCE( us3_gmp_stored_level( p_personID ), 0 ) < 2 ) THEN
    RETURN 0;
  END IF;
  RETURN us3_run_signer( p_personID, p_autoflowID );
END$$

-- 1 when the run has a GMP report row or an e-sign row, live or history
DROP FUNCTION IF EXISTS us3_gmp_run_protected$$
CREATE FUNCTION us3_gmp_run_protected( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE autoflowHistoryID = p_autoflowID )
      OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsign WHERE autoflowID = p_autoflowID )
      OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID );
END$$

-- 1 when the run's signing is complete: its e-sign row has moved to history
DROP FUNCTION IF EXISTS us3_gmp_completed$$
CREATE FUNCTION us3_gmp_completed( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID );
END$$

-- 1 when the run has a signature, or its signing is complete
DROP FUNCTION IF EXISTS us3_gmp_run_signed$$
CREATE FUNCTION us3_gmp_run_signed( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN us3_gmp_completed( p_autoflowID ) = 1
      OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsign
                  WHERE  autoflowID = p_autoflowID AND us3_gmp_signed_count( eSignStatusJson ) > 0 );
END$$

-- 1 when a development run may not be made from this finished run: it is signed, and making one deletes its data.
-- A run from disk data keeps its data, so it is not refused.
DROP FUNCTION IF EXISTS us3_gmp_dev_refused$$
CREATE FUNCTION us3_gmp_dev_refused( p_autoflowID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN us3_gmp_run_signed( p_autoflowID ) = 1
     AND EXISTS ( SELECT 1 FROM autoflowHistory
                  WHERE  ID = p_autoflowID AND COALESCE( dataSource, '' ) NOT LIKE 'dataDiskAUC%' );
END$$

-- 1 when the data of a run ID belongs to a signed run. filename holds one run ID, or two separated by a comma.
-- A finished instrument run marked Processed gave its data up to a development run and no longer counts.
DROP FUNCTION IF EXISTS us3_gmp_data_signed$$
CREATE FUNCTION us3_gmp_data_signed( p_runID VARCHAR(80) )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM autoflow
                  WHERE  FIND_IN_SET( p_runID, filename ) > 0 AND us3_gmp_run_signed( ID ) = 1 )
      OR EXISTS ( SELECT 1 FROM autoflowHistory
                  WHERE  FIND_IN_SET( p_runID, filename ) > 0 AND us3_gmp_run_signed( ID ) = 1
                    AND  NOT ( COALESCE( devRecord, '' ) = 'Processed' AND COALESCE( dataSource, '' ) NOT LIKE 'dataDiskAUC%' ) );
END$$

-- The number of entries in the signed array of an e-sign status document (0 for anything else)
DROP FUNCTION IF EXISTS us3_gmp_signed_count$$
CREATE FUNCTION us3_gmp_signed_count( p_doc LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS INT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( p_doc IS NULL OR NOT JSON_VALID( p_doc ) OR COALESCE( JSON_TYPE( p_doc ), '' ) <> 'OBJECT' ) THEN
    RETURN 0;
  END IF;
  IF ( COALESCE( JSON_TYPE( JSON_EXTRACT( p_doc, '$.signed' ) ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  RETURN JSON_LENGTH( JSON_EXTRACT( p_doc, '$.signed' ) );
END$$

-- The number of entries in the to_sign array (0 for anything else)
DROP FUNCTION IF EXISTS us3_gmp_to_sign_count$$
CREATE FUNCTION us3_gmp_to_sign_count( p_doc LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS INT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( p_doc IS NULL OR NOT JSON_VALID( p_doc ) OR COALESCE( JSON_TYPE( p_doc ), '' ) <> 'OBJECT' ) THEN
    RETURN 0;
  END IF;
  IF ( COALESCE( JSON_TYPE( JSON_EXTRACT( p_doc, '$.to_sign' ) ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  RETURN JSON_LENGTH( JSON_EXTRACT( p_doc, '$.to_sign' ) );
END$$

-- The label (decoded) a signed entry is keyed by
DROP FUNCTION IF EXISTS us3_gmp_signed_key$$
CREATE FUNCTION us3_gmp_signed_key( p_doc LONGTEXT CHARACTER SET utf8mb4, p_i INT )
  RETURNS TEXT CHARACTER SET utf8mb4
  DETERMINISTIC
  NO SQL

BEGIN
  RETURN JSON_UNQUOTE( JSON_EXTRACT( JSON_KEYS( JSON_EXTRACT( p_doc, CONCAT( '$.signed[', p_i, ']' ) ) ), '$[0]' ) );
END$$

-- One field (decoded) of the object a signed entry holds
DROP FUNCTION IF EXISTS us3_gmp_signed_field$$
CREATE FUNCTION us3_gmp_signed_field( p_doc LONGTEXT CHARACTER SET utf8mb4, p_i INT, p_field VARCHAR(32) )
  RETURNS TEXT CHARACTER SET utf8mb4
  DETERMINISTIC
  NO SQL

BEGIN
  RETURN JSON_UNQUOTE( JSON_EXTRACT( JSON_EXTRACT( JSON_EXTRACT( p_doc, CONCAT( '$.signed[', p_i, ']' ) ), '$.*' ),
                                     CONCAT( '$[0].', p_field ) ) );
END$$

-- 1 when every signed entry of the old document is in the new one, in the same place, with the same signer,
-- comment, decision and time. Anything added to an entry (the notifier's stamp) does not count as a change.
DROP FUNCTION IF EXISTS us3_gmp_signed_preserved$$
CREATE FUNCTION us3_gmp_signed_preserved( p_old LONGTEXT CHARACTER SET utf8mb4, p_new LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  SET n = us3_gmp_signed_count( p_old );
  IF ( n = 0 ) THEN
    RETURN 1;
  END IF;
  IF ( us3_gmp_signed_count( p_new ) < n ) THEN
    RETURN 0;
  END IF;
  -- BINARY: a signature differing only by case, accent or spacing is a changed signature
  WHILE ( i < n ) DO
    IF ( NOT ( BINARY us3_gmp_signed_key( p_old, i ) <=> us3_gmp_signed_key( p_new, i ) )
         OR NOT ( BINARY us3_gmp_signed_field( p_old, i, 'Comment' )  <=> us3_gmp_signed_field( p_new, i, 'Comment' ) )
         OR NOT ( BINARY us3_gmp_signed_field( p_old, i, 'Decision' ) <=> us3_gmp_signed_field( p_new, i, 'Decision' ) )
         OR NOT ( BINARY us3_gmp_signed_field( p_old, i, 'timeDate' ) <=> us3_gmp_signed_field( p_new, i, 'timeDate' ) ) ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 1;
END$$

-- 1 when everyone who signed in the document is still listed in the same role in the new lists
DROP FUNCTION IF EXISTS us3_gmp_roles_kept$$
CREATE FUNCTION us3_gmp_roles_kept( p_doc LONGTEXT CHARACTER SET utf8mb4,
                                    p_old_ops LONGTEXT CHARACTER SET utf8mb4, p_old_revs LONGTEXT CHARACTER SET utf8mb4,
                                    p_old_apps LONGTEXT CHARACTER SET utf8mb4,
                                    p_new_ops LONGTEXT CHARACTER SET utf8mb4, p_new_revs LONGTEXT CHARACTER SET utf8mb4,
                                    p_new_apps LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;
  DECLARE l_q TEXT CHARACTER SET utf8mb4;

  SET n = us3_gmp_signed_count( p_doc );
  WHILE ( i < n ) DO
    SET l_q = JSON_QUOTE( us3_gmp_signed_key( p_doc, i ) );
    IF ( ( COALESCE( JSON_VALID( p_old_ops ), 0 )  = 1 AND COALESCE( JSON_CONTAINS( p_old_ops,  l_q ), 0 ) = 1
           AND NOT ( COALESCE( JSON_VALID( p_new_ops ), 0 )  = 1 AND COALESCE( JSON_CONTAINS( p_new_ops,  l_q ), 0 ) = 1 ) )
      OR ( COALESCE( JSON_VALID( p_old_revs ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_old_revs, l_q ), 0 ) = 1
           AND NOT ( COALESCE( JSON_VALID( p_new_revs ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_new_revs, l_q ), 0 ) = 1 ) )
      OR ( COALESCE( JSON_VALID( p_old_apps ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_old_apps, l_q ), 0 ) = 1
           AND NOT ( COALESCE( JSON_VALID( p_new_apps ), 0 ) = 1 AND COALESCE( JSON_CONTAINS( p_new_apps, l_q ), 0 ) = 1 ) ) ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 1;
END$$

-- 1 when the person may be named in a role: active, enabled, stored level 2 or above, and for a reviewer or
-- approver holding that GMP role. p_role is 'operators', 'reviewers' or 'approvers'.
DROP FUNCTION IF EXISTS us3_gmp_assignee_ok$$
CREATE FUNCTION us3_gmp_assignee_ok( p_personID INT, p_role VARCHAR(12) )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_role VARCHAR(12) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_role = NULL;

  IF ( COALESCE( us3_gmp_stored_level( p_personID ), 0 ) < 2 ) THEN
    RETURN 0;
  END IF;
  SELECT gmpReviewerRole INTO l_role FROM people WHERE personID = p_personID;
  RETURN CASE p_role WHEN 'operators' THEN 1
                     WHEN 'reviewers' THEN COALESCE( l_role, '' ) = 'REVIEWER'
                     WHEN 'approvers' THEN COALESCE( l_role, '' ) = 'APPROVER'
                     ELSE 0 END;
END$$

-- Why a set of three role lists cannot be assigned, or '' when it can: each entry names a person who
-- may hold the role, and nobody is named twice. A list that is not valid JSON is left to the column's own check.
DROP FUNCTION IF EXISTS us3_gmp_lists_problem$$
CREATE FUNCTION us3_gmp_lists_problem( p_ops LONGTEXT CHARACTER SET utf8mb4, p_revs LONGTEXT CHARACTER SET utf8mb4,
                                       p_apps LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS VARCHAR(120)
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE r INT DEFAULT 0;
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;
  DECLARE l_role VARCHAR(12);
  DECLARE l_list LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_id INT;
  DECLARE l_seen VARCHAR(4000) DEFAULT ',';

  WHILE ( r < 3 ) DO
    SET l_role = ELT( r + 1, 'operators', 'reviewers', 'approvers' );
    SET l_list = ELT( r + 1, p_ops, p_revs, p_apps );
    IF ( l_list IS NOT NULL AND JSON_VALID( l_list ) ) THEN
      IF ( JSON_TYPE( l_list ) <> 'ARRAY' ) THEN
        RETURN CONCAT( l_role, ' is not a list' );
      END IF;
      SET i = 0;
      SET n = JSON_LENGTH( l_list );
      WHILE ( i < n ) DO
        SET l_id = us3_gmp_entry_id( JSON_UNQUOTE( JSON_EXTRACT( l_list, CONCAT( '$[', i, ']' ) ) ) );
        IF ( l_id IS NULL ) THEN
          RETURN CONCAT( l_role, ' has an entry without a person ID' );
        ELSEIF ( us3_gmp_assignee_ok( l_id, l_role ) = 0 ) THEN
          RETURN CONCAT( 'person ', l_id, ' cannot be assigned as ', l_role );
        ELSEIF ( LOCATE( CONCAT( ',', l_id, ',' ), l_seen ) > 0 ) THEN
          RETURN CONCAT( 'person ', l_id, ' is named twice' );
        END IF;
        SET l_seen = CONCAT( l_seen, l_id, ',' );
        SET i = i + 1;
      END WHILE;
    END IF;
    SET r = r + 1;
  END WHILE;
  RETURN '';
END$$

-- 1 when two JSON arrays hold the same strings in the same order (decoded), 0 otherwise; two missing lists are equal
DROP FUNCTION IF EXISTS us3_gmp_lists_equal$$
CREATE FUNCTION us3_gmp_lists_equal( p_a LONGTEXT CHARACTER SET utf8mb4, p_b LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;
  DECLARE l_a TINYINT;
  DECLARE l_b TINYINT;

  SET l_a = COALESCE( JSON_VALID( p_a ), 0 ) = 1 AND COALESCE( JSON_TYPE( p_a ), '' ) = 'ARRAY';
  SET l_b = COALESCE( JSON_VALID( p_b ), 0 ) = 1 AND COALESCE( JSON_TYPE( p_b ), '' ) = 'ARRAY';
  IF ( l_a = 0 OR l_b = 0 ) THEN
    RETURN l_a = l_b;
  END IF;
  SET n = JSON_LENGTH( p_a );
  IF ( n <> JSON_LENGTH( p_b ) ) THEN
    RETURN 0;
  END IF;
  WHILE ( i < n ) DO
    IF ( NOT ( JSON_UNQUOTE( JSON_EXTRACT( p_a, CONCAT( '$[', i, ']' ) ) ) <=> JSON_UNQUOTE( JSON_EXTRACT( p_b, CONCAT( '$[', i, ']' ) ) ) ) ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 1;
END$$

-- 1 when the label is a key of a signed entry of the status document
DROP FUNCTION IF EXISTS us3_gmp_label_signed$$
CREATE FUNCTION us3_gmp_label_signed( p_doc LONGTEXT CHARACTER SET utf8mb4, p_label TEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  SET n = us3_gmp_signed_count( p_doc );
  WHILE ( i < n ) DO
    IF ( us3_gmp_signed_key( p_doc, i ) <=> p_label ) THEN
      RETURN 1;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN 0;
END$$

-- 1 when a role whose every party has signed is given a different list
DROP FUNCTION IF EXISTS us3_gmp_complete_role_changed$$
CREATE FUNCTION us3_gmp_complete_role_changed( p_doc LONGTEXT CHARACTER SET utf8mb4,
                                               p_old LONGTEXT CHARACTER SET utf8mb4, p_new LONGTEXT CHARACTER SET utf8mb4 )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE i INT DEFAULT 0;
  DECLARE n INT DEFAULT 0;

  IF ( COALESCE( JSON_VALID( p_old ), 0 ) = 0 OR COALESCE( JSON_TYPE( p_old ), '' ) <> 'ARRAY' ) THEN
    RETURN 0;
  END IF;
  SET n = JSON_LENGTH( p_old );
  IF ( n = 0 ) THEN
    RETURN 0;
  END IF;
  WHILE ( i < n ) DO
    IF ( us3_gmp_label_signed( p_doc, JSON_UNQUOTE( JSON_EXTRACT( p_old, CONCAT( '$[', i, ']' ) ) ) ) = 0 ) THEN
      RETURN 0;
    END IF;
    SET i = i + 1;
  END WHILE;
  RETURN us3_gmp_lists_equal( p_old, p_new ) = 0;
END$$

-- A refusal: sets the error the caller shows and returns @NOTPERMITTED
DROP FUNCTION IF EXISTS us3_gmp_refuse$$
CREATE FUNCTION us3_gmp_refuse( p_reason VARCHAR(200) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @NOTPERMITTED;
  SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', p_reason );
  RETURN @NOTPERMITTED;
END$$

-- The guard of every run writer. Verifies the caller, then requires a stand in the run:
--   'run'    owner, operator or administrator
--   'owner'  owner or administrator
--   'signer' owner, operator, administrator or a person named in the run's e-sign lists
--   'admin'  administrator
-- A run that does not exist passes, so the procedure reports it as it did before.
DROP FUNCTION IF EXISTS us3_run_guard$$
CREATE FUNCTION us3_run_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_mode VARCHAR(8) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;
  DECLARE l_actor  INT;
  DECLARE l_auth   VARCHAR(8);
  DECLARE l_ok     TINYINT DEFAULT 0;

  SET l_status = verify_user( p_personGUID, p_password );
  IF ( l_status <> @OK ) THEN
    RETURN l_status;
  END IF;
  IF ( p_autoflowID IS NULL OR us3_run_exists( p_autoflowID ) = 0 ) THEN
    RETURN @OK;
  END IF;

  SET l_actor = us3_gmp_actor();
  SET l_auth  = us3_run_authority( l_actor, p_autoflowID );
  SET l_ok = CASE p_mode WHEN 'run'    THEN l_auth IS NOT NULL
                         WHEN 'owner'  THEN COALESCE( l_auth IN ( 'owner', 'admin' ), 0 )
                         WHEN 'signer' THEN l_auth IS NOT NULL OR us3_run_signer( l_actor, p_autoflowID ) = 1
                         WHEN 'admin'  THEN COALESCE( l_auth = 'admin', 0 )
                         ELSE 0 END;
  IF ( l_ok = 1 ) THEN
    RETURN @OK;
  END IF;
  RETURN us3_gmp_refuse( 'only the run''s owner, operator or an administrator may do that for this run' );
END$$

-- The guard of the forward stage writers: the run guard, then the move is forward (or the same stage). A move
-- back needs an administrator and is refused outright once the run has a GMP report row.
DROP FUNCTION IF EXISTS us3_stage_guard$$
CREATE FUNCTION us3_stage_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_new VARCHAR(16) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;
  DECLARE l_cur    INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_cur = NULL;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' );
  IF ( l_status <> @OK OR p_autoflowID IS NULL ) THEN
    RETURN l_status;
  END IF;
  SELECT status + 0 INTO l_cur FROM autoflow WHERE ID = p_autoflowID;
  IF ( l_cur IS NOT NULL
       AND FIELD( p_new, 'LIVE_UPDATE', 'EDITING', 'EDIT_DATA', 'ANALYSIS', 'REPORT', 'E-SIGNATURES' ) < l_cur ) THEN
    IF ( EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE autoflowHistoryID = p_autoflowID ) ) THEN
      RETURN us3_gmp_refuse( 'a run with a GMP report does not move back to an earlier stage' );
    END IF;
    -- BINARY: an exact match whatever the database collation
    IF ( BINARY COALESCE( us3_run_authority( us3_gmp_actor(), p_autoflowID ), '' ) <> 'admin' ) THEN
      RETURN us3_gmp_refuse( 'only an administrator moves a run back to an earlier stage' );
    END IF;
  END IF;
  RETURN @OK;
END$$

-- The guard of the writers that start a run over: an administrator, or the owner or operator of a run that
-- failed. Never for a run that has a GMP report row.
DROP FUNCTION IF EXISTS us3_stage_reset_guard$$
CREATE FUNCTION us3_stage_reset_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;
  DECLARE l_failed INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_failed = 0;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, 'run' );
  IF ( l_status <> @OK OR p_autoflowID IS NULL OR us3_run_exists( p_autoflowID ) = 0 ) THEN
    RETURN l_status;
  END IF;
  IF ( EXISTS ( SELECT 1 FROM autoflowGMPReport WHERE autoflowHistoryID = p_autoflowID ) ) THEN
    RETURN us3_gmp_refuse( 'a run with a GMP report is not started over' );
  END IF;
  SELECT COALESCE( failedID, 0 ) INTO l_failed FROM autoflow WHERE ID = p_autoflowID;
  -- BINARY: an exact match whatever the database collation
  IF ( BINARY COALESCE( us3_run_authority( us3_gmp_actor(), p_autoflowID ), '' ) <> 'admin' AND l_failed = 0 ) THEN
    RETURN us3_gmp_refuse( 'only an administrator starts a run that has not failed over' );
  END IF;
  RETURN @OK;
END$$

-- The guard of the delete family. A run with a GMP report row or an e-sign row, live or history, is never deleted
-- from, except the live autoflow row after its history row exists (kind 'move'). Every other run needs a stand.
DROP FUNCTION IF EXISTS us3_delete_guard$$
CREATE FUNCTION us3_delete_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_kind VARCHAR(8) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, IF( p_kind = 'move', 'signer', 'run' ) );
  IF ( l_status <> @OK OR p_autoflowID IS NULL ) THEN
    RETURN l_status;
  END IF;
  IF ( us3_gmp_run_protected( p_autoflowID ) = 1
       AND NOT ( p_kind = 'move' AND EXISTS ( SELECT 1 FROM autoflowHistory WHERE ID = p_autoflowID ) ) ) THEN
    RETURN us3_gmp_refuse( 'the records of a run with a GMP report or e-signatures cannot be deleted' );
  END IF;
  RETURN @OK;
END$$

-- The guard of the report writers: a stand in the run, and no change once signing is complete
DROP FUNCTION IF EXISTS us3_report_guard$$
CREATE FUNCTION us3_report_guard( p_personGUID CHAR(36), p_password VARCHAR(80), p_autoflowID INT, p_mode VARCHAR(8) )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  SET l_status = us3_run_guard( p_personGUID, p_password, p_autoflowID, p_mode );
  IF ( l_status <> @OK OR p_autoflowID IS NULL ) THEN
    RETURN l_status;
  END IF;
  IF ( us3_gmp_completed( p_autoflowID ) = 1 ) THEN
    RETURN us3_gmp_refuse( 'the report of a completed run cannot be replaced' );
  END IF;
  RETURN @OK;
END$$

-- Writes the recovery of a stage to the audit when it was made from outside the run (an administrator who is not
-- a person named in the run's e-sign lists) or when p_always is 1. p_old is the value removed.
DROP PROCEDURE IF EXISTS us3_stage_recover_audit$$
CREATE PROCEDURE us3_stage_recover_audit( p_autoflowID INT, p_stage VARCHAR(32), p_old TEXT, p_always TINYINT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_actor INT;
  DECLARE l_auth  VARCHAR(8);

  SET l_actor = us3_gmp_actor();
  SET l_auth  = us3_run_authority( l_actor, p_autoflowID );
  IF ( p_always = 1 OR ( l_auth = 'admin' AND us3_run_signer( l_actor, p_autoflowID ) = 0 ) ) THEN
    CALL us3_access_audit( 'GMP_STAGE_RECOVER', l_actor, 'autoflow_stage', CONCAT( p_autoflowID, ':', p_stage ),
                           IF( claim_is_owned( p_old ), JSON_REMOVE( p_old, '$.owner' ), p_old ),
                           'unknown', NULL );
  END IF;
END$$

-- ----------------------------------------------------------------------------
-- Evidence triggers. They run for every account, with or without @US3_ACTOR_ID.

DROP TRIGGER IF EXISTS autoflowGMPReportEsignHistory_au_evidence$$
CREATE TRIGGER autoflowGMPReportEsignHistory_au_evidence AFTER UPDATE ON autoflowGMPReportEsignHistory FOR EACH ROW
BEGIN
  IF ( NOT ( NEW.ID <=> OLD.ID AND NEW.autoflowID <=> OLD.autoflowID AND NEW.autoflowName <=> OLD.autoflowName
             AND NEW.operatorListJson <=> OLD.operatorListJson AND NEW.reviewersListJson <=> OLD.reviewersListJson
             AND NEW.approversListJson <=> OLD.approversListJson AND NEW.smeListJson <=> OLD.smeListJson
             AND NEW.eSignStatusJson <=> OLD.eSignStatusJson AND NEW.eSignStatusAll <=> OLD.eSignStatusAll
             AND NEW.createUpdateLogJson <=> OLD.createUpdateLogJson AND NEW.data <=> OLD.data ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a completed e-signature record cannot be changed';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReportEsignHistory_ad_evidence$$
CREATE TRIGGER autoflowGMPReportEsignHistory_ad_evidence AFTER DELETE ON autoflowGMPReportEsignHistory FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a completed e-signature record cannot be deleted';
END$$

DROP TRIGGER IF EXISTS autoflowGMPReportEsign_au_evidence$$
CREATE TRIGGER autoflowGMPReportEsign_au_evidence AFTER UPDATE ON autoflowGMPReportEsign FOR EACH ROW
BEGIN
  IF ( us3_gmp_signed_count( OLD.eSignStatusJson ) > 0 ) THEN
    IF ( us3_gmp_signed_preserved( OLD.eSignStatusJson, NEW.eSignStatusJson ) = 0 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a signature cannot be changed or removed';
    END IF;
    IF ( us3_gmp_roles_kept( OLD.eSignStatusJson, OLD.operatorListJson, OLD.reviewersListJson, OLD.approversListJson,
                             NEW.operatorListJson, NEW.reviewersListJson, NEW.approversListJson ) = 0 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: someone who signed stays in their role';
    END IF;
  END IF;
  IF ( OLD.eSignStatusAll = 'YES' AND NEW.eSignStatusAll <> 'YES' ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a completed signing is not reopened';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReportEsign_ad_evidence$$
CREATE TRIGGER autoflowGMPReportEsign_ad_evidence AFTER DELETE ON autoflowGMPReportEsign FOR EACH ROW
BEGIN
  IF ( us3_gmp_signed_count( OLD.eSignStatusJson ) > 0
       AND NOT EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory h
                        WHERE  h.ID = OLD.ID AND h.autoflowID = OLD.autoflowID
                          AND  h.eSignStatusJson <=> OLD.eSignStatusJson AND h.eSignStatusAll <=> OLD.eSignStatusAll
                          AND  h.operatorListJson <=> OLD.operatorListJson AND h.reviewersListJson <=> OLD.reviewersListJson
                          AND  h.approversListJson <=> OLD.approversListJson AND h.smeListJson <=> OLD.smeListJson
                          AND  h.createUpdateLogJson <=> OLD.createUpdateLogJson AND h.data <=> OLD.data ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: a signed e-signature record is deleted only after its history copy exists';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReport_ad_evidence$$
CREATE TRIGGER autoflowGMPReport_ad_evidence AFTER DELETE ON autoflowGMPReport FOR EACH ROW
BEGIN
  IF ( EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = OLD.autoflowHistoryID )
       OR EXISTS ( SELECT 1 FROM autoflowGMPReportEsign e
                   WHERE  e.autoflowID = OLD.autoflowHistoryID AND us3_gmp_signed_count( e.eSignStatusJson ) > 0 ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: the report of a signed run cannot be deleted';
  END IF;
END$$

DROP TRIGGER IF EXISTS autoflowGMPReport_au_evidence$$
CREATE TRIGGER autoflowGMPReport_au_evidence AFTER UPDATE ON autoflowGMPReport FOR EACH ROW
BEGIN
  IF ( EXISTS ( SELECT 1 FROM autoflowGMPReportEsignHistory WHERE autoflowID = OLD.autoflowHistoryID )
       AND NOT ( NEW.data <=> OLD.data AND NEW.html_s <=> OLD.html_s ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: the report of a completed run cannot be replaced';
  END IF;
END$$

-- An operation record of a GMP signature, reassignment or meniscus fit is never changed, except that the receipt of a
-- record written without one is completed once.
DROP TRIGGER IF EXISTS operationRecord_au_evidence$$
CREATE TRIGGER operationRecord_au_evidence AFTER UPDATE ON operationRecord FOR EACH ROW
BEGIN
  IF ( OLD.kind LIKE 'gmp.%'
       AND NOT ( NEW.operationID <=> OLD.operationID AND NEW.kind <=> OLD.kind AND NEW.roots <=> OLD.roots
                 AND NEW.actingPersonID <=> OLD.actingPersonID AND NEW.authPersonID <=> OLD.authPersonID
                 AND NEW.client <=> OLD.client AND NEW.requestSHA256 <=> OLD.requestSHA256
                 AND NEW.createdAt <=> OLD.createdAt AND ( OLD.receipt IS NULL OR NEW.receipt <=> OLD.receipt ) ) ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: an operation record of a signature is not changed';
  END IF;
END$$

DROP TRIGGER IF EXISTS operationRecord_ad_evidence$$
CREATE TRIGGER operationRecord_ad_evidence AFTER DELETE ON operationRecord FOR EACH ROW
BEGIN
  IF ( OLD.kind LIKE 'gmp.%' ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 gmp evidence: an operation record of a signature is not deleted';
  END IF;
END$$

-- ----------------------------------------------------------------------------
-- Read-only checks of the evidence

-- The digest of the stored report archive next to the digest in the last gmp.sign receipt for it.
-- result is 'match', 'mismatch' or 'no receipt' (a legacy signature, or a receipt that carries no digest).
-- Analyst level; reads only.
DROP PROCEDURE IF EXISTS gmp_evidence_verify$$
CREATE PROCEDURE gmp_evidence_verify( p_personGUID CHAR(36), p_password VARCHAR(80), p_reportID INT )
  READS SQL DATA

BEGIN
  DECLARE l_current CHAR(64) DEFAULT NULL;
  DECLARE l_receipt TEXT DEFAULT NULL;
  DECLARE l_digest  VARCHAR(64) DEFAULT NULL;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  CALL config();
  IF ( verify_userlevel( p_personGUID, p_password, @US3_ANALYST ) <> @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
  ELSE
    SELECT SHA2( data, 256 ), 1 INTO l_current, l_found FROM autoflowGMPReport WHERE ID = p_reportID;
    IF ( l_found = 0 ) THEN
      SELECT @NO_AUTOFLOW_RECORD AS status;
    ELSE
      SELECT receipt INTO l_receipt FROM operationRecord
      WHERE  kind = 'gmp.sign' AND receipt IS NOT NULL AND JSON_VALID( receipt )
        AND  roots LIKE CONCAT( '%"aggregate":"gmpReport","id":', p_reportID, '}%' )
      ORDER BY createdAt DESC, operationID DESC LIMIT 1;
      IF ( l_receipt IS NOT NULL ) THEN
        SET l_digest = COALESCE( JSON_UNQUOTE( JSON_EXTRACT( l_receipt, '$.report_sha256' ) ),
                                 JSON_UNQUOTE( JSON_EXTRACT( l_receipt, '$.archive_sha256' ) ),
                                 JSON_UNQUOTE( JSON_EXTRACT( l_receipt, '$.data_sha256' ) ) );
      END IF;
      SELECT @OK AS status, l_current AS current_sha256, l_digest AS receipt_sha256,
             CASE WHEN l_digest IS NULL THEN 'no receipt'
                  WHEN LOWER( l_digest ) = LOWER( l_current ) THEN 'match'
                  ELSE 'mismatch' END AS result;
    END IF;
  END IF;
END$$

-- What a person sees of a run's signing in a comparison: the overall status always, and the signer rows
-- (names, decisions, comments, times) only to a person who passes the report rule for that run. The caller is
-- the token's person.
DROP PROCEDURE IF EXISTS gmp_signing_summary$$
CREATE PROCEDURE gmp_signing_summary( p_token VARCHAR(128), p_autoflowID INT )
  READS SQL DATA

gmp_signing_summary: BEGIN
  DECLARE l_actor   INT DEFAULT NULL;
  DECLARE l_status  LONGTEXT DEFAULT NULL;
  DECLARE l_all     VARCHAR(3) DEFAULT NULL;
  DECLARE l_live    TINYINT DEFAULT 1;
  DECLARE l_found   TINYINT DEFAULT 0;
  DECLARE l_overall VARCHAR(24);
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_found = 0;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR us3_gmp_stored_level( l_actor ) IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE gmp_signing_summary;
  END IF;

  SELECT eSignStatusJson, eSignStatusAll, 1 INTO l_status, l_all, l_found
  FROM   autoflowGMPReportEsign WHERE autoflowID = p_autoflowID;
  IF ( l_found = 0 ) THEN
    SELECT eSignStatusJson, eSignStatusAll, 1 INTO l_status, l_all, l_found
    FROM   autoflowGMPReportEsignHistory WHERE autoflowID = p_autoflowID;
    SET l_live = 0;
  END IF;
  IF ( l_found = 0 ) THEN
    SELECT @NO_AUTOFLOW_RECORD AS status;
    LEAVE gmp_signing_summary;
  END IF;

  SET l_overall = IF( us3_gmp_to_sign_count( l_status ) = 0 OR l_all = 'YES', 'COMPLETED',
                      IF( us3_gmp_signed_count( l_status ) = 0, 'NOT STARTED', 'PARTIALLY COMPLETED' ) );
  IF ( us3_gmp_report_reader( l_actor, p_autoflowID ) = 1 ) THEN
    SELECT @OK AS status, l_overall AS overall, 1 AS may_see_signers, l_live AS live, l_status AS eSignStatusJson;
  ELSE
    SELECT @OK AS status, l_overall AS overall, 0 AS may_see_signers, l_live AS live, NULL AS eSignStatusJson;
  END IF;
END$$
