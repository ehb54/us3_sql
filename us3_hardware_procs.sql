-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_hardware_procs.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
--   These are related to various tables pertaining to hardware
-- Run as root
--

DELIMITER $$

--
-- Hardware audit and dependents
--

-- Records a hardware change in access_audit as the caller the preceding verify call accepted.
-- Call it only after a successful change. Never put a secret in p_old or p_new.
DROP PROCEDURE IF EXISTS us3_hardware_audit$$
CREATE PROCEDURE us3_hardware_audit ( p_action VARCHAR(40),
                                      p_type   VARCHAR(40),
                                      p_id     VARCHAR(64),
                                      p_old    LONGTEXT,
                                      p_new    LONGTEXT )
  MODIFIES SQL DATA

BEGIN
  CALL us3_access_audit( p_action, @US3_ID, p_type, p_id, p_old, p_new, NULL );
END$$

-- Lists what still depends on a piece of hardware, as kind:count pairs separated by commas, or ''.
-- Types: rotor, calibration, instrument, lab. A dependent blocks a delete; nothing is cascaded.
DROP FUNCTION IF EXISTS us3_hardware_dependents$$
CREATE FUNCTION us3_hardware_dependents ( p_type VARCHAR(20),
                                          p_id   INT )
  RETURNS VARCHAR(255)
  READS SQL DATA

BEGIN
  DECLARE l_a INT DEFAULT 0;
  DECLARE l_b INT DEFAULT 0;
  DECLARE l_c INT DEFAULT 0;
  DECLARE l_d INT DEFAULT 0;

  IF ( p_type = 'rotor' ) THEN
    SELECT COUNT(*) INTO l_a FROM experiment WHERE rotorID = p_id;
    SELECT COUNT(*) INTO l_b FROM protocol   WHERE rotorID = p_id;
    -- experiments that use one of this rotor's calibrations, which a rotor delete removes with it
    SELECT COUNT(*) INTO l_c
    FROM   experiment e JOIN rotorCalibration c ON c.rotorCalibrationID = e.rotorCalibrationID
    WHERE  c.rotorID = p_id AND NOT ( e.rotorID <=> p_id );
    RETURN CONCAT_WS( ',', IF( l_a > 0, CONCAT( 'experiment:', l_a ), NULL ),
                           IF( l_b > 0, CONCAT( 'protocol:', l_b ), NULL ),
                           IF( l_c > 0, CONCAT( 'calibrationExperiment:', l_c ), NULL ) );

  ELSEIF ( p_type = 'calibration' ) THEN
    SELECT COUNT(*) INTO l_a FROM experiment WHERE rotorCalibrationID = p_id;
    RETURN CONCAT_WS( ',', IF( l_a > 0, CONCAT( 'experiment:', l_a ), NULL ) );

  ELSEIF ( p_type = 'instrument' ) THEN
    SELECT COUNT(*) INTO l_a FROM experiment    WHERE instrumentID = p_id;
    SELECT COUNT(*) INTO l_b FROM permits       WHERE instrumentID = p_id;
    SELECT COUNT(*) INTO l_c FROM referenceScan WHERE instrumentID = p_id;
    -- Optima plugin operations are kept history and name the instrument by ID
    SELECT COUNT(*) INTO l_d FROM optimaOperation WHERE instrumentID = p_id;
    RETURN CONCAT_WS( ',', IF( l_a > 0, CONCAT( 'experiment:', l_a ), NULL ),
                           IF( l_b > 0, CONCAT( 'permit:', l_b ), NULL ),
                           IF( l_c > 0, CONCAT( 'referenceScan:', l_c ), NULL ),
                           IF( l_d > 0, CONCAT( 'optimaOperation:', l_d ), NULL ) );

  ELSEIF ( p_type = 'lab' ) THEN
    SELECT COUNT(*) INTO l_a FROM instrument WHERE labID = p_id;
    SELECT COUNT(*) INTO l_b FROM rotor      WHERE labID = p_id;
    SELECT COUNT(*) INTO l_c FROM experiment WHERE labID = p_id;
    RETURN CONCAT_WS( ',', IF( l_a > 0, CONCAT( 'instrument:', l_a ), NULL ),
                           IF( l_b > 0, CONCAT( 'rotor:', l_b ), NULL ),
                           IF( l_c > 0, CONCAT( 'experiment:', l_c ), NULL ) );
  END IF;

  RETURN '';

END$$


--
-- Rotor Calibration procedures
--

-- Returns the count of all calibration profiles associated with a given rotor
DROP FUNCTION IF EXISTS count_rotor_calibrations$$
CREATE FUNCTION count_rotor_calibrations ( p_personGUID CHAR(36),
                                           p_password   VARCHAR(80),
                                           p_rotorID    INT )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_profiles INT;
  DECLARE count_rotors      INT;

  CALL config();
  SET count_profiles = 0;

  SELECT     COUNT(*)
  INTO       count_rotors
  FROM       rotor
  WHERE      rotorID = p_rotorID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_rotors < 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_ROTOR;
      SET @US3_LAST_ERROR = CONCAT('MySQL: No rotor with ID ',
                                   p_rotorID,
                                   ' exists' );

    ELSE
      SELECT    COUNT(*)
      INTO      count_profiles
      FROM      rotorCalibration
      WHERE     rotorID = p_rotorID;

    END IF;

  END IF;

  RETURN( count_profiles );

END$$

-- Returns the count of all calibration profiles associated with a given
--  experiment
DROP FUNCTION IF EXISTS count_calibration_experiments$$
CREATE FUNCTION count_calibration_experiments ( p_personGUID CHAR(36),
                                                p_password   VARCHAR(80),
                                                p_experimentID INT )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_profiles    INT;
  DECLARE count_experiments INT;

  CALL config();
  SET count_profiles = -1;    -- 0 could be a legitimate count

  SELECT     COUNT(*)
  INTO       count_experiments
  FROM       experiment
  WHERE      experimentID = p_experimentID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_experiments < 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_EXPERIMENT;
      SET @US3_LAST_ERROR = CONCAT('MySQL: No experiment with ID ',
                                   p_experimentID,
                                   ' exists' );

    ELSE
      SELECT    COUNT(*)
      INTO      count_profiles
      FROM      rotorCalibration
      WHERE     calibrationExperimentID = p_experimentID;

    END IF;

  END IF;

  RETURN( count_profiles );

END$$

-- SELECTs names of all rotor calibration profiles associated with a rotor
DROP PROCEDURE IF EXISTS get_rotor_calibration_profiles$$
CREATE PROCEDURE get_rotor_calibration_profiles ( p_personGUID CHAR(36),
                                                  p_password   VARCHAR(80),
                                                  p_rotorID    INT )
  READS SQL DATA

BEGIN
  DECLARE count_profiles INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_profiles
    FROM      rotorCalibration
    WHERE     rotorID = p_rotorID;

    IF ( count_profiles = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
 
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   rotorCalibrationID, dateUpdated, label
      FROM     rotorCalibration
      WHERE    rotorID = p_rotorID
      ORDER BY dateUpdated DESC;
 
    END IF;

  END IF;

END$$

-- Returns a more complete list of information about one rotor calibration profile
DROP PROCEDURE IF EXISTS get_rotor_calibration_info$$
CREATE PROCEDURE get_rotor_calibration_info ( p_personGUID CHAR(36),
                                              p_password   VARCHAR(80),
                                              p_calibrationID INT )
  READS SQL DATA

BEGIN
  DECLARE count_profiles INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_profiles
  FROM       rotorCalibration
  WHERE      rotorCalibrationID = p_calibrationID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_profiles = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   rotorCalibrationGUID, rotorCalibration.rotorID, rotorGUID,
               report, coeff1, coeff2, omega2_t, dateUpdated, 
               calibrationExperimentID, label 
      FROM     rotorCalibration, rotor
      WHERE    rotorCalibrationID = p_calibrationID
      AND      rotorCalibration.rotorID = rotor.rotorID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- adds a new rotor calibration profile
-- the experimentID is the ID of the calibration experiment
-- experimentID = -1 is a special value that doesn't exist
DROP PROCEDURE IF EXISTS add_rotor_calibration$$
CREATE PROCEDURE add_rotor_calibration ( p_personGUID        CHAR(36),
                                         p_password          VARCHAR(80),
                                         p_rotorID           INT,
                                         p_calibrationGUID   CHAR(36),
                                         p_report            TEXT,
                                         p_coeff1            FLOAT,
                                         p_coeff2            FLOAT,
                                         p_omega2_t          FLOAT,
                                         p_experimentID      INT,
                                         p_label             VARCHAR(80) )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_rotors      INT;
  DECLARE count_experiments INT;

  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE null_field    TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  DECLARE CONTINUE HANDLER FOR 1048
    SET null_field = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  SELECT     COUNT(*)
  INTO       count_rotors
  FROM       rotor
  WHERE      rotorID = p_rotorID;

  SELECT     COUNT(*)
  INTO       count_experiments
  FROM       experiment
  WHERE      experimentID = p_experimentID;

  -- Special value -1
  IF ( p_experimentID = -1 ) THEN
    SET count_experiments = 1;
  END IF;

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN         ) = @OK ) &&
       ( check_GUID      ( p_personGUID, p_password, p_calibrationGUID  ) = @OK ) ) THEN
    IF ( count_rotors < 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_ROTOR;
      SET @US3_LAST_ERROR = CONCAT('MySQL: No rotor with ID ',
                                   p_rotorID,
                                   ' exists' );

    ELSEIF ( count_experiments < 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_EXPERIMENT;
      SET @US3_LAST_ERROR = CONCAT('MySQL: No experiment with ID ',
                                   p_experimentID,
                                   ' exists' );

    ELSE
      INSERT INTO rotorCalibration SET
        rotorID                 = p_rotorID,
        rotorCalibrationGUID    = p_calibrationGUID,
        label                   = p_label,
        report                  = p_report,
        coeff1                  = p_coeff1,
        coeff2                  = p_coeff2,
        omega2_t                = p_omega2_t,
        dateUpdated             = NOW(),
        calibrationExperimentID = p_experimentID;
        
      IF ( duplicate_key = 1 ) THEN
        SET @US3_LAST_ERRNO = @INSERTDUP;
        SET @US3_LAST_ERROR = "MySQL: Duplicate entry for rotorCalibrationGUID field";
  
      ELSEIF ( null_field = 1 ) THEN
        SET @US3_LAST_ERRNO = @INSERTNULL;
        SET @US3_LAST_ERROR = "MySQL: NULL value for rotorCalibrationGUID field";
  
      ELSE
        SET @LAST_INSERT_ID = LAST_INSERT_ID();
        CALL us3_hardware_audit( 'CALIBRATION_CREATE', 'calibration', @LAST_INSERT_ID, NULL,
                                 JSON_OBJECT( 'rotorID', CAST( p_rotorID AS SIGNED ), 'label', p_label, 'calibrationGUID', p_calibrationGUID,
                                              'experimentID', CAST( p_experimentID AS SIGNED ) ) );
  
      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Translate a rotorCalibrationGUID into a rotorCalibrationID
DROP PROCEDURE IF EXISTS get_rotorCalibrationID_from_GUID$$
CREATE PROCEDURE get_rotorCalibrationID_from_GUID ( p_rotorGUID   CHAR(36),
                                                    p_password     VARCHAR(80),
                                                    p_lookupGUID   CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE count_profile INT;
  DECLARE l_rotorCalibrationID     INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_profile
  FROM       rotorCalibration
  WHERE      rotorCalibrationGUID = p_lookupGUID;

  IF ( count_profile = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT rotorCalibrationID
    INTO   l_rotorCalibrationID
    FROM   rotorCalibration
    WHERE  rotorCalibrationGUID = p_lookupGUID
    LIMIT  1;                           -- should be only 1

    SELECT @OK AS status;

    SELECT l_rotorCalibrationID AS rotorCalibrationID;

  END IF;

END$$

-- DELETEs an individual rotor calibration, unless it is used in an experiment
DROP PROCEDURE IF EXISTS delete_rotor_calibration$$
CREATE PROCEDURE delete_rotor_calibration ( p_personGUID   CHAR(36),
                                            p_password     VARCHAR(80),
                                            p_rotor_calibrationID   INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_deps VARCHAR(255) DEFAULT '';
  DECLARE l_old  LONGTEXT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) ) THEN
    SET l_deps = us3_hardware_dependents( 'calibration', p_rotor_calibrationID );

    IF ( l_deps <> '' ) THEN
      -- Something still uses this calibration profile
      SET @US3_LAST_ERRNO = @CALIB_IN_USE;
      SET @US3_LAST_ERROR = CONCAT( "MySQL: the rotor calibration profile is in use (", l_deps,
                                    "), and cannot be deleted\n" );

    ELSE
      -- We are verified as an admin, and nothing uses this rotorCalibrationID
      SELECT JSON_OBJECT( 'rotorID', rotorID, 'label', label, 'calibrationGUID', rotorCalibrationGUID )
      INTO   l_old
      FROM   rotorCalibration
      WHERE  rotorCalibrationID = p_rotor_calibrationID;

      DELETE FROM rotorCalibration
      WHERE       rotorCalibrationID   = p_rotor_calibrationID;

      IF ( l_old IS NOT NULL ) THEN
        CALL us3_hardware_audit( 'CALIBRATION_DELETE', 'calibration', p_rotor_calibrationID, l_old, NULL );
      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- replaces an individual rotor calibration with another, unless the calibrationID
--  doesn't exist. Used when the original dummy calibration is being replaced
DROP PROCEDURE IF EXISTS replace_rotor_calibration$$
CREATE PROCEDURE replace_rotor_calibration ( p_personGUID   CHAR(36),
                                             p_password     VARCHAR(80),
                                             p_old_calibrationID   INT,
                                             p_new_calibrationID   INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_experiments          INT;
  DECLARE count_calibrations         INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_experiments
  FROM       experiment
  WHERE      rotorCalibrationID = p_old_calibrationID;

  SELECT     COUNT(*)
  INTO       count_calibrations
  FROM       rotorCalibration
  WHERE      rotorCalibrationID = p_new_calibrationID;

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) ) THEN
    IF ( count_calibrations = 0 ) THEN
      -- We are verified as an admin, but no calibration by that ID exists
      SET @US3_LAST_ERRNO = @NO_CALIB;
      SET @US3_LAST_ERROR = "MySQL: The new calibration does not exist\n";

    ELSEIF ( count_experiments > 0 ) THEN
      -- Experiments with the old rotorCalibrationID exist
      UPDATE experiment SET
        rotorCalibrationID = p_new_calibrationID
      WHERE  rotorCalibrationID = p_old_calibrationID;
      CALL us3_hardware_audit( 'CALIBRATION_REPLACE', 'calibration', p_old_calibrationID,
                               JSON_OBJECT( 'calibrationID', CAST( p_old_calibrationID AS SIGNED ) ),
                               JSON_OBJECT( 'calibrationID', CAST( p_new_calibrationID AS SIGNED ), 'experiments', CAST( count_experiments AS SIGNED ) ) );

    -- ELSE
      -- No records to update, but this is not really an error
        
    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

--
-- Rotor procedures
--

-- Returns the count of all rotors in the lab
DROP FUNCTION IF EXISTS count_rotors$$
CREATE FUNCTION count_rotors ( p_personGUID CHAR(36),
                               p_password   VARCHAR(80),
                               p_labID      INT )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_rotors INT;

  CALL config();
  SET count_rotors = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_rotors
    FROM      rotor
    WHERE     labID = p_labID;

  END IF;

  RETURN( count_rotors );

END$$

-- SELECTs names of all rotors in the lab
DROP PROCEDURE IF EXISTS get_rotor_names$$
CREATE PROCEDURE get_rotor_names ( p_personGUID CHAR(36),
                                   p_password   VARCHAR(80),
                                   p_labID      INT )
  READS SQL DATA

BEGIN
  DECLARE count_rotors INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_rotors
    FROM      rotor
    WHERE     labID = p_labID;

    IF ( count_rotors = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
 
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   rotorID, name
      FROM     rotor
      WHERE    labID = p_labID
      ORDER BY UPPER( name );
 
    END IF;

  END IF;

END$$

-- Returns a more complete list of information about one rotor
DROP PROCEDURE IF EXISTS get_rotor_info$$
CREATE PROCEDURE get_rotor_info ( p_personGUID CHAR(36),
                                  p_password   VARCHAR(80),
                                  p_rotorID    INT )
  READS SQL DATA

BEGIN
  DECLARE count_rotors INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_rotors
  FROM       rotor
  WHERE      rotorID = p_rotorID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_rotors = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   r.rotorGUID, r.name, serialNumber,  
               a.name, r.abstractRotorID, a.abstractRotorGUID, r.labID
      FROM     rotor r, abstractRotor a
      WHERE    r.abstractRotorID = a.abstractRotorID
      AND      rotorID = p_rotorID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- adds a new rotor using an abstractRotor
DROP PROCEDURE IF EXISTS add_rotor$$
CREATE PROCEDURE add_rotor ( p_personGUID        CHAR(36),
                             p_password          VARCHAR(80),
                             p_abstractRotorID   INT,
                             p_abstractRotorGUID CHAR(36),
                             p_labID             INT,
                             p_rotorGUID         CHAR(36),
                             p_name              TEXT,
                             p_serialNumber      TEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_abstract_rotors      INT;
  DECLARE count_labs                 INT;
  DECLARE l_abstractRotorID          INT;
  DECLARE l_abstractRotorID_count    INT;
  DECLARE l_abstractRotorGUID        CHAR(36);
  DECLARE l_abstractRotorGUID_count  INT;

  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE null_field    TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  DECLARE CONTINUE HANDLER FOR 1048
    SET null_field = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  -- User can specify either abstractRotorID or abstractRotorGUID
  SELECT COUNT(*)
  INTO   l_abstractRotorGUID_count
  FROM   abstractRotor
  WHERE  abstractRotorGUID = p_abstractRotorGUID
  LIMIT  1;                         -- should be exactly 1, if p_abstractRotorGUID is supplied

  SELECT COUNT(*)
  INTO   l_abstractRotorID_count
  FROM   abstractRotor
  WHERE  abstractRotorID = p_abstractRotorID
  LIMIT  1;                         -- should be exactly 1, if p_abstractRotorID is supplied

  IF ( l_abstractRotorGUID_count = 1 ) THEN -- prefer the GUID
    SET l_abstractRotorGUID = p_abstractRotorGUID;

    SELECT abstractRotorID
    INTO   l_abstractRotorID
    FROM   abstractRotor
    WHERE  abstractRotorGUID = p_abstractRotorGUID
    LIMIT  1;

  ELSEIF ( l_abstractRotorID_count = 1 ) THEN
    SET l_abstractRotorID = p_abstractRotorID;

    SELECT abstractRotorGUID
    INTO   l_abstractRotorGUID
    FROM   abstractRotor
    WHERE  abstractRotorID = p_abstractRotorID;

  ELSE
    -- rotor doesn't correspond to any abstractRotor
    SET l_abstractRotorID   = 0;
    SET l_abstractRotorGUID = p_abstractRotorGUID;

  END IF;

  SELECT     COUNT(*)
  INTO       count_abstract_rotors
  FROM       abstractRotor
  WHERE      abstractRotorID = l_abstractRotorID;

  SELECT     COUNT(*)
  INTO       count_labs
  FROM       lab
  WHERE      labID = p_labID;

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN   ) = @OK ) &&
       ( check_GUID      ( p_personGUID, p_password, p_rotorGUID  ) = @OK ) ) THEN
    IF ( count_abstract_rotors < 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_ROTOR;
      SET @US3_LAST_ERROR = CONCAT('MySQL: No abstract rotor with ID ',
                                   p_abstractRotorID,
                                   ' and/or GUID ',
                                   p_abstractRotorGUID,
                                   ' exists' );

    ELSEIF ( count_labs < 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_LAB;
      SET @US3_LAST_ERROR = CONCAT('MySQL: No lab with ID ',
                                   p_labID,
                                   ' exists' );

    ELSE
      INSERT INTO rotor SET
        abstractRotorID   = l_abstractRotorID,
        labID             = p_labID,
        name              = p_name,
        rotorGUID         = p_rotorGUID,
        serialNumber      = p_serialNumber;
        
      IF ( duplicate_key = 1 ) THEN
        SET @US3_LAST_ERRNO = @INSERTDUP;
        SET @US3_LAST_ERROR = "MySQL: Duplicate entry for abstractRotorGUID field";
  
      ELSEIF ( null_field = 1 ) THEN
        SET @US3_LAST_ERRNO = @INSERTNULL;
        SET @US3_LAST_ERROR = "MySQL: NULL value for abstractRotorGUID field";
  
      ELSE
        SET @LAST_INSERT_ID = LAST_INSERT_ID();
        CALL us3_hardware_audit( 'ROTOR_CREATE', 'rotor', @LAST_INSERT_ID, NULL,
                                 JSON_OBJECT( 'name', p_name, 'serialNumber', p_serialNumber, 'labID', CAST( p_labID AS SIGNED ),
                                              'abstractRotorID', CAST( l_abstractRotorID AS SIGNED ), 'rotorGUID', p_rotorGUID ) );
  
      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Translate a rotorGUID into a rotorID
DROP PROCEDURE IF EXISTS get_rotorID_from_GUID$$
CREATE PROCEDURE get_rotorID_from_GUID ( p_rotorGUID   CHAR(36),
                                         p_password     VARCHAR(80),
                                         p_lookupGUID   CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE count_rotor  INT;
  DECLARE l_rotorID    INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_rotor
  FROM       rotor
  WHERE      rotorGUID = p_lookupGUID;

  IF ( count_rotor = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT rotorID
    INTO   l_rotorID
    FROM   rotor
    WHERE  rotorGUID = p_lookupGUID
    LIMIT  1;                           -- should be only 1

    SELECT @OK AS status;

    SELECT l_rotorID AS rotorID;

  END IF;

END$$

-- DELETEs an individual rotor, unless it is used in an experiment
-- This should include a rotor calibration experiment, so one test ought to do
DROP PROCEDURE IF EXISTS delete_rotor$$
CREATE PROCEDURE delete_rotor ( p_personGUID   CHAR(36),
                                p_password     VARCHAR(80),
                                p_rotorID      INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_deps  VARCHAR(255) DEFAULT '';
  DECLARE l_old   LONGTEXT DEFAULT NULL;
  DECLARE l_calibs VARCHAR(255) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) ) THEN
    SET l_deps = us3_hardware_dependents( 'rotor', p_rotorID );

    IF ( l_deps <> '' ) THEN
      -- Experiments or saved protocols use this rotor, or one of its calibrations
      SET @US3_LAST_ERRNO = @ROTOR_IN_USE;
      SET @US3_LAST_ERROR = CONCAT( "MySQL: the rotor is in use (", l_deps,
                                    "), and cannot be deleted\n" );

    ELSE
      -- We are verified as an admin, and nothing uses this rotorID
      SELECT JSON_OBJECT( 'name', name, 'serialNumber', serialNumber, 'labID', labID, 'rotorGUID', rotorGUID )
      INTO   l_old
      FROM   rotor
      WHERE  rotorID = p_rotorID;

      SELECT GROUP_CONCAT( rotorCalibrationID ORDER BY rotorCalibrationID )
      INTO   l_calibs
      FROM   rotorCalibration
      WHERE  rotorID = p_rotorID;

      -- delete calibration first or rotorID will change to NULL
      DELETE FROM rotorCalibration 
      WHERE       rotorID   = p_rotorID;

      DELETE FROM rotor
      WHERE       rotorID   = p_rotorID;

      IF ( l_old IS NOT NULL ) THEN
        CALL us3_hardware_audit( 'ROTOR_DELETE', 'rotor', p_rotorID, l_old,
                                 JSON_OBJECT( 'deletedCalibrationIDs', COALESCE( l_calibs, '' ) ) );
      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Get a list of abstract rotor names
DROP PROCEDURE IF EXISTS get_abstractRotor_names$$
CREATE PROCEDURE get_abstractRotor_names ( p_personGUID CHAR(36),
                                           p_password   VARCHAR(80) )
  READS SQL DATA

BEGIN
  DECLARE count_abstract_rotors INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_abstract_rotors
    FROM      abstractRotor;

    IF ( count_abstract_rotors = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
 
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   abstractRotorID, name
      FROM     abstractRotor
      ORDER BY UPPER( name );
 
    END IF;

  END IF;

END$$

-- Translate an abstractRotorGUID into an abstractRotorID
DROP PROCEDURE IF EXISTS get_abstractRotorID_from_GUID$$
CREATE PROCEDURE get_abstractRotorID_from_GUID ( p_abstractRotorGUID   CHAR(36),
                                                 p_password     VARCHAR(80),
                                                 p_lookupGUID   CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE count_abstractRotor  INT;
  DECLARE l_abstractRotorID    INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_abstractRotor
  FROM       abstractRotor
  WHERE      abstractRotorGUID = p_lookupGUID;

  IF ( count_abstractRotor = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT abstractRotorID
    INTO   l_abstractRotorID
    FROM   abstractRotor
    WHERE  abstractRotorGUID = p_lookupGUID
    LIMIT  1;                           -- should be only 1

    SELECT @OK AS status;

    SELECT l_abstractRotorID AS abstractRotorID;

  END IF;

END$$

-- Returns a more complete list of information about one abstractRotor
DROP PROCEDURE IF EXISTS get_abstractRotor_info$$
CREATE PROCEDURE get_abstractRotor_info ( p_personGUID CHAR(36),
                                          p_password   VARCHAR(80),
                                          p_abstractRotorID    INT )
  READS SQL DATA

BEGIN
  DECLARE count_abstractRotors INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_abstractRotors
  FROM       abstractRotor
  WHERE      abstractRotorID = p_abstractRotorID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_abstractRotors = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   abstractRotorGUID, name, materialName, numHoles,
               maxRPM, magnetOffset, cellCenter, manufacturer
      FROM     abstractRotor
      WHERE    abstractRotorID = p_abstractRotorID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

--
-- Lab procedures
--

-- Returns the count of all labs in db
DROP FUNCTION IF EXISTS count_labs$$
CREATE FUNCTION count_labs ( p_personGUID CHAR(36),
                             p_password   VARCHAR(80) )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_labs INT;

  CALL config();
  SET count_labs = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_labs
    FROM      lab;

  END IF;

  RETURN( count_labs );

END$$

-- SELECTs names of all labs
DROP PROCEDURE IF EXISTS get_lab_names$$
CREATE PROCEDURE get_lab_names ( p_personGUID CHAR(36),
                                 p_password   VARCHAR(80) )
  READS SQL DATA

BEGIN
  DECLARE count_labs INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_labs
    FROM      lab;

    IF ( count_labs = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
 
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT labID, name
      FROM lab
      ORDER BY name;
 
    END IF;

  END IF;

END$$

-- Returns a more complete list of information about one lab
DROP PROCEDURE IF EXISTS get_lab_info$$
CREATE PROCEDURE get_lab_info ( p_personGUID CHAR(36),
                                p_password   VARCHAR(80),
                                p_labID      INT )
  READS SQL DATA

BEGIN
  DECLARE count_labs INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_labs
  FROM       lab
  WHERE      labID = p_labID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_labs = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   labGUID, name, building, room
      FROM     lab
      WHERE    labID = p_labID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- adds a new lab
DROP PROCEDURE IF EXISTS add_lab$$
CREATE PROCEDURE add_lab ( p_personGUID        CHAR(36),
                           p_password          VARCHAR(80),
                           p_labGUID           CHAR(36),
                           p_name              TEXT,
                           p_building          TEXT,
                           p_room              TEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE null_field    TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  DECLARE CONTINUE HANDLER FOR 1048
    SET null_field = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_SUPER ) = @OK ) &&
       ( check_GUID      ( p_personGUID, p_password, p_labGUID  ) = @OK ) ) THEN
    INSERT INTO lab SET
      labGUID           = p_labGUID,
      name              = p_name,
      building          = p_building,
      room              = p_room,
      dateUpdated       = NOW();

    IF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for labGUID field";

    ELSEIF ( null_field = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTNULL;
      SET @US3_LAST_ERROR = "MySQL: NULL value for labGUID field";

    ELSE
      SET @LAST_INSERT_ID = LAST_INSERT_ID();
      CALL us3_hardware_audit( 'LAB_CREATE', 'lab', @LAST_INSERT_ID, NULL,
                               JSON_OBJECT( 'name', p_name, 'building', p_building, 'room', p_room, 'labGUID', p_labGUID ) );

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- The web page's lab writers. The caller is a Superuser or Host operator (level 4 or above, as add_lab) whose sign-in token the
-- database verifies; the level is read from people on every call. Each returns a status (and the lab ID).
DROP FUNCTION IF EXISTS us3_lab_manager$$
CREATE FUNCTION us3_lab_manager ( p_token VARCHAR(128) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
    IF ( l_level >= 4 ) THEN
      RETURN l_actor;
    END IF;
  END IF;

  RETURN NULL;
END$$

DROP PROCEDURE IF EXISTS lab_create$$
CREATE PROCEDURE lab_create ( p_token     VARCHAR(128),
                              p_labGUID   CHAR(36),
                              p_name      TEXT,
                              p_building  TEXT,
                              p_room      TEXT )
  MODIFIES SQL DATA

lab_create: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_new   INT DEFAULT 0;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  SET l_actor = us3_lab_manager( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS labID;
    LEAVE lab_create;
  END IF;

  IF ( p_labGUID IS NULL OR NOT p_labGUID REGEXP '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
    SELECT @BADGUID AS status, 0 AS labID;
    LEAVE lab_create;
  END IF;

  INSERT INTO lab SET
    labGUID     = p_labGUID,
    name        = p_name,
    building    = p_building,
    room        = p_room,
    dateUpdated = NOW();

  IF ( duplicate_key = 1 ) THEN
    SELECT @INSERTDUP AS status, 0 AS labID;
    LEAVE lab_create;
  END IF;

  SET l_new = LAST_INSERT_ID();   -- the audit insert below changes it
  CALL us3_access_audit( 'LAB_CREATE', l_actor, 'lab', l_new, NULL,
                         JSON_OBJECT( 'name', p_name, 'building', p_building, 'room', p_room, 'labGUID', p_labGUID ), NULL );
  SELECT @OK AS status, l_new AS labID;
END$$

-- A NULL room leaves the room as it is, as the page does not edit it
DROP PROCEDURE IF EXISTS lab_update$$
CREATE PROCEDURE lab_update ( p_token     VARCHAR(128),
                              p_labID     INT,
                              p_name      TEXT,
                              p_building  TEXT,
                              p_room      TEXT )
  MODIFIES SQL DATA

lab_update: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_old   LONGTEXT DEFAULT NULL;
  DECLARE l_new   LONGTEXT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_lab_manager( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE lab_update;
  END IF;

  SELECT JSON_OBJECT( 'name', name, 'building', building, 'room', room ) INTO l_old FROM lab WHERE labID = p_labID;
  IF ( l_old IS NULL ) THEN
    SELECT @NO_LAB AS status;
    LEAVE lab_update;
  END IF;

  UPDATE lab SET
    name        = p_name,
    building    = p_building,
    room        = COALESCE( p_room, room ),
    dateUpdated = NOW()
  WHERE labID = p_labID;

  SELECT JSON_OBJECT( 'name', name, 'building', building, 'room', room ) INTO l_new FROM lab WHERE labID = p_labID;
  CALL us3_access_audit( 'LAB_UPDATE', l_actor, 'lab', p_labID, l_old, l_new, NULL );
  SELECT @OK AS status;
END$$

-- Deletes a lab only when nothing depends on it. The dependents are locked first, so the cascade the lab's
-- foreign keys would run never runs on a row another session just added.
DROP PROCEDURE IF EXISTS lab_delete$$
CREATE PROCEDURE lab_delete ( p_token VARCHAR(128),
                              p_labID INT )
  MODIFIES SQL DATA

lab_delete: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_old   LONGTEXT DEFAULT NULL;
  DECLARE l_deps  VARCHAR(255) DEFAULT '';
  DECLARE l_n     INT DEFAULT 0;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  CALL config();
  SET l_actor = us3_lab_manager( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status, '' AS dependents;
    LEAVE lab_delete;
  END IF;

  START TRANSACTION;
  SELECT JSON_OBJECT( 'name', name, 'building', building, 'room', room, 'labGUID', labGUID ) INTO l_old
  FROM   lab WHERE labID = p_labID FOR UPDATE;
  IF ( l_old IS NULL ) THEN
    ROLLBACK;
    SELECT @NO_LAB AS status, '' AS dependents;
    LEAVE lab_delete;
  END IF;

  SELECT COUNT(*) INTO l_n FROM instrument WHERE labID = p_labID FOR UPDATE;
  SELECT COUNT(*) INTO l_n FROM rotor      WHERE labID = p_labID FOR UPDATE;
  SELECT COUNT(*) INTO l_n FROM experiment WHERE labID = p_labID FOR UPDATE;
  SET l_deps = us3_hardware_dependents( 'lab', p_labID );
  IF ( l_deps <> '' ) THEN
    ROLLBACK;
    SET @US3_LAST_ERRNO = @LAB_IN_USE;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: the lab is in use (', l_deps, '), and cannot be deleted' );
    SELECT @LAB_IN_USE AS status, l_deps AS dependents;
    LEAVE lab_delete;
  END IF;

  DELETE FROM lab WHERE labID = p_labID;
  CALL us3_access_audit( 'LAB_DELETE', l_actor, 'lab', p_labID, l_old, NULL, NULL );
  COMMIT;
  SELECT @OK AS status, '' AS dependents;
END$$


-- Translate a labGUID into a labID
DROP PROCEDURE IF EXISTS get_labID_from_GUID$$
CREATE PROCEDURE get_labID_from_GUID ( p_labGUID      CHAR(36),
                                       p_password     VARCHAR(80),
                                       p_lookupGUID   CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE count_lab  INT;
  DECLARE l_labID    INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_lab
  FROM       lab
  WHERE      labGUID = p_lookupGUID;

  IF ( count_lab = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT labID
    INTO   l_labID
    FROM   lab
    WHERE  labGUID = p_lookupGUID
    LIMIT  1;                           -- should be only 1

    SELECT @OK AS status;

    SELECT l_labID AS labID;

  END IF;

END$$

--
-- Instrument procedures
--

-- Returns the count of all instruments in db
DROP FUNCTION IF EXISTS count_instruments$$
CREATE FUNCTION count_instruments ( p_personGUID CHAR(36),
                                    p_password   VARCHAR(80),
                                    p_labID      INT )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_instruments INT;

  CALL config();
  SET count_instruments = 0;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_instruments
    FROM      instrument
    WHERE     labID = p_labID;

  END IF;

  RETURN( count_instruments );

END$$

-- SELECTs names of all instruments
DROP PROCEDURE IF EXISTS get_instrument_names$$
CREATE PROCEDURE get_instrument_names ( p_personGUID CHAR(36),
                                        p_password   VARCHAR(80),
                                        p_labID      INT )
  READS SQL DATA

BEGIN
  DECLARE count_instruments INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_instruments
    FROM      instrument
    WHERE     labID = p_labID;

    IF ( count_instruments = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
 
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   instrumentID, name, selected 
      FROM     instrument
      WHERE    labID = p_labID 
      ORDER BY name;
 
    END IF;

  END IF;

END$$

-- Returns a more complete list of information about one instrument
DROP PROCEDURE IF EXISTS get_instrument_info$$
CREATE PROCEDURE get_instrument_info ( p_personGUID    CHAR(36),
                                       p_password      VARCHAR(80),
                                       p_instrumentID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_instruments INT;
  DECLARE count_rcal_instrs INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_instruments
  FROM       instrument
  WHERE      instrumentID = p_instrumentID;

  SELECT     COUNT(*)
  INTO       count_rcal_instrs
  FROM       instrument ins, radialCalibration rac
  WHERE      ins.instrumentID = p_instrumentID
  AND        rac.radialCalID = ins.radialCalID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_instruments = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      IF ( count_rcal_instrs = 0 ) THEN
        SELECT   name, serialNumber, labID, dateUpdated, radialCalID
        FROM     instrument
        WHERE    instrumentID = p_instrumentID;

      ELSE
        SELECT   name, serialNumber, labID, dateUpdated, radialCalID,
                 rac.speed, rac.rotorCalID, roc.coeff1, roc.coeff2
        FROM     instrument ins, radialCalibration rac, rotorCalibration roc
        WHERE    instrumentID = p_instrumentID
        AND      rac.radialCalID = ins.radialCalID
        AND      roc.rotorCalibrationID = rac.rotorCalID ;

      END IF;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Returns a more complete list of information about one instrument including connection, optimaDB name etc.
DROP PROCEDURE IF EXISTS get_instrument_info_new$$
CREATE PROCEDURE get_instrument_info_new ( p_personGUID    CHAR(36),
                                       p_password      VARCHAR(80),
                                       p_instrumentID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_instruments INT;
  DECLARE count_rcal_instrs INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_instruments
  FROM       instrument
  WHERE      instrumentID = p_instrumentID;

  SELECT     COUNT(*)
  INTO       count_rcal_instrs
  FROM       instrument ins, radialCalibration rac
  WHERE      ins.instrumentID = p_instrumentID
  AND        rac.radialCalID = ins.radialCalID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_instruments = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      IF ( count_rcal_instrs = 0 ) THEN
        SELECT   name, serialNumber, labID, dateUpdated, radialCalID, 
	         optimaHost, optimaPort, optimaDBname, optimaDBusername, 
		 DECODE(optimaDBpassw,'secretOptimaDB'), selected, opsys1, opsys2, opsys3, RadCalWvl, chromaticAB, optimaPortMsg
        FROM     instrument
        WHERE    instrumentID = p_instrumentID;

      ELSE
        SELECT   name, serialNumber, labID, dateUpdated, radialCalID,
                 rac.speed, rac.rotorCalID, roc.coeff1, roc.coeff2
        FROM     instrument ins, radialCalibration rac, rotorCalibration roc
        WHERE    instrumentID = p_instrumentID
        AND      rac.radialCalID = ins.radialCalID
        AND      roc.rotorCalibrationID = rac.rotorCalID ;

      END IF;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- adds a new instrument
DROP PROCEDURE IF EXISTS add_instrument$$
CREATE PROCEDURE add_instrument ( p_personGUID    CHAR(36),
                                  p_password      VARCHAR(80),
                                  p_name          TEXT,
                                  p_serialNumber  TEXT,
                                  p_labID         INT )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    INSERT INTO instrument SET
      name              = p_name,
      serialNumber      = p_serialNumber,
      labID             = p_labID,
      dateUpdated       = NOW();

    SET @LAST_INSERT_ID = LAST_INSERT_ID();
    CALL us3_hardware_audit( 'INSTRUMENT_CREATE', 'instrument', @LAST_INSERT_ID, NULL,
                             JSON_OBJECT( 'name', p_name, 'serialNumber', p_serialNumber, 'labID', CAST( p_labID AS SIGNED ) ) );

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- adds a new instrument with more information
DROP PROCEDURE IF EXISTS add_instrument_new$$
CREATE PROCEDURE add_instrument_new ( p_personGUID    CHAR(36),
                                    p_password      VARCHAR(80),
                                    p_name          TEXT,
                                    p_serialNumber  TEXT,
                                    p_labID         INT,
				    p_host          TEXT,
				    p_port          INT,
        			    p_optimadbname  TEXT,
				    p_optimadbuser  TEXT,
				    p_optimadbpassw  VARCHAR(100),
				    p_opsys1        TEXT,
                                    p_opsys2        TEXT,
                                    p_opsys3        TEXT,
				    p_radcalwvl     INT,
                                    p_chromoab      TEXT,
				    p_msgport       INT  )

  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    INSERT INTO instrument SET
      name              = p_name,
      serialNumber      = p_serialNumber,
      labID             = p_labID,
      optimaHost        = p_host,
      optimaPort        = p_port,
      optimaDBname      = p_optimadbname,
      optimaDBusername  = p_optimadbuser,
      optimaDBpassw     = ENCODE( p_optimadbpassw, 'secretOptimaDB' ),
      opsys1            = p_opsys1,
      opsys2		= p_opsys2,
      opsys3            = p_opsys3,
      RadCalWvl         = p_radcalwvl,
      chromaticAB       = p_chromoab,
      dateUpdated       = NOW(),
      optimaPortMsg     = p_msgport;

    SET @LAST_INSERT_ID = LAST_INSERT_ID();
    CALL us3_hardware_audit( 'INSTRUMENT_CREATE', 'instrument', @LAST_INSERT_ID, NULL,
                             JSON_OBJECT( 'name', p_name, 'serialNumber', p_serialNumber, 'labID', CAST( p_labID AS SIGNED ),
                                          'optimaHost', p_host, 'optimaPort', CAST( p_port AS SIGNED ), 'optimaDBname', p_optimadbname,
                                          'optimaDBusername', p_optimadbuser, 'optimaDBpasswordSet', p_optimadbpassw IS NOT NULL,
                                          'opsys1', p_opsys1, 'opsys2', p_opsys2, 'opsys3', p_opsys3,
                                          'RadCalWvl', CAST( p_radcalwvl AS SIGNED ), 'chromaticAB', p_chromoab, 'optimaPortMsg', CAST( p_msgport AS SIGNED ) ) );

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs an existing instrument with radial calibration ID information
DROP PROCEDURE IF EXISTS update_instrument$$
CREATE PROCEDURE update_instrument ( p_personGUID    CHAR(36),
                                     p_password      VARCHAR(80),
                                     p_instrumentID  INT,
                                     p_radialCalID   INT(11) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_n      INT DEFAULT 0;
  DECLARE l_oldcal INT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN

    SELECT COUNT(*), COALESCE( MAX( radialCalID ), 0 ) INTO l_n, l_oldcal
    FROM   instrument
    WHERE  instrumentID = p_instrumentID;

    UPDATE instrument SET radialCalID = p_radialCalID
    WHERE instrumentID = p_instrumentID;

    IF ( l_n > 0 ) THEN
      CALL us3_hardware_audit( 'INSTRUMENT_UPDATE', 'instrument', p_instrumentID,
                               JSON_OBJECT( 'radialCalID', CAST( l_oldcal AS SIGNED ) ), JSON_OBJECT( 'radialCalID', CAST( p_radialCalID AS SIGNED ) ) );
    END IF;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- UPDATEs an existing instrument; a NULL p_optimadbpassw keeps the stored password
DROP PROCEDURE IF EXISTS update_instrument_new$$
CREATE PROCEDURE update_instrument_new ( p_personGUID    CHAR(36),
                                       p_password      VARCHAR(80),
                                       p_instrumentID  INT,
                                       p_name          TEXT,
                                       p_serialNumber  TEXT,
                                       p_labID         INT,
                                       p_host          TEXT,
                                       p_port          INT,
                                       p_optimadbname  TEXT,
                                       p_optimadbuser  TEXT,
                                       p_optimadbpassw  VARCHAR(100),
				       p_opsys1        TEXT,
				       p_opsys2        TEXT,
				       p_opsys3        TEXT,
				       p_radcalwvl     INT,
				       p_chromoab      TEXT,
				       p_msgport       INT  )

  MODIFIES SQL DATA

BEGIN
  DECLARE l_old LONGTEXT DEFAULT NULL;
  DECLARE l_pw_changed TINYINT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN

    SELECT JSON_OBJECT( 'name', name, 'serialNumber', serialNumber, 'labID', labID,
                        'optimaHost', optimaHost, 'optimaPort', optimaPort, 'optimaDBname', optimaDBname,
                        'optimaDBusername', optimaDBusername,
                        'opsys1', opsys1, 'opsys2', opsys2, 'opsys3', opsys3,
                        'RadCalWvl', RadCalWvl, 'chromaticAB', chromaticAB, 'optimaPortMsg', optimaPortMsg ),
           p_optimadbpassw IS NOT NULL AND NOT ( DECODE( optimaDBpassw, 'secretOptimaDB' ) <=> CAST( p_optimadbpassw AS BINARY ) )
    INTO   l_old, l_pw_changed
    FROM   instrument
    WHERE  instrumentID = p_instrumentID;

    UPDATE instrument SET 
      name              = p_name,
      serialNumber      = p_serialNumber,
      labID             = p_labID,
      optimaHost        = p_host,
      optimaPort        = p_port,
      optimaDBname      = p_optimadbname,
      optimaDBusername  = p_optimadbuser,
      optimaDBpassw     = IF( p_optimadbpassw IS NULL, optimaDBpassw, ENCODE( p_optimadbpassw, 'secretOptimaDB' ) ),
      opsys1            = p_opsys1,
      opsys2            = p_opsys2,
      opsys3            = p_opsys3,	
      RadCalWvl         = p_radcalwvl,
      chromaticAB       = p_chromoab,
      dateUpdated       = NOW(),
      optimaPortMsg     = p_msgport 
    WHERE instrumentID = p_instrumentID;

    IF ( l_old IS NOT NULL ) THEN
      CALL us3_hardware_audit( 'INSTRUMENT_UPDATE', 'instrument', p_instrumentID, l_old,
                               JSON_OBJECT( 'name', p_name, 'serialNumber', p_serialNumber, 'labID', CAST( p_labID AS SIGNED ),
                                            'optimaHost', p_host, 'optimaPort', CAST( p_port AS SIGNED ), 'optimaDBname', p_optimadbname,
                                            'optimaDBusername', p_optimadbuser, 'optimaDBpasswordChanged', CAST( l_pw_changed AS SIGNED ),
                                            'opsys1', p_opsys1, 'opsys2', p_opsys2, 'opsys3', p_opsys3,
                                            'RadCalWvl', CAST( p_radcalwvl AS SIGNED ), 'chromaticAB', p_chromoab, 'optimaPortMsg', CAST( p_msgport AS SIGNED ) ) );
    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$


-- UPDATEs an existing instrument: set selected
DROP PROCEDURE IF EXISTS update_instrument_set_selected$$
CREATE PROCEDURE update_instrument_set_selected ( p_personGUID    CHAR(36),
                                     p_password      VARCHAR(80),
                                     p_name          TEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_ids VARCHAR(255) DEFAULT NULL;
  DECLARE l_sel INT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN

    SELECT GROUP_CONCAT( instrumentID ORDER BY instrumentID ), COALESCE( MAX( selected ), 0 )
    INTO   l_ids, l_sel
    FROM   instrument
    WHERE  name = p_name;

    UPDATE instrument SET selected = 1 
    WHERE name = p_name;

    IF ( l_ids IS NOT NULL ) THEN
      CALL us3_hardware_audit( 'INSTRUMENT_SELECT', 'instrument', LEFT( l_ids, 64 ),
                               JSON_OBJECT( 'selected', CAST( l_sel AS SIGNED ) ), JSON_OBJECT( 'selected', 1, 'name', p_name ) );
    END IF;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs an existing instrument: set unselected
-- Makes one instrument its lab's selected instrument, in one statement.
-- update_instrument_set_selected and _unselected match on the unindexed name.
DROP PROCEDURE IF EXISTS update_instrument_select_by_id$$
CREATE PROCEDURE update_instrument_select_by_id ( p_personGUID   CHAR(36),
                                                  p_password     VARCHAR(80),
                                                  p_instrumentID INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_labID INT DEFAULT NULL;
  DECLARE l_prev  VARCHAR(255) DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    SELECT labID INTO l_labID FROM instrument WHERE instrumentID = p_instrumentID;

    IF ( l_labID IS NULL ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no instrument with that ID exists';

    ELSE
      SELECT GROUP_CONCAT( instrumentID ORDER BY instrumentID ) INTO l_prev
      FROM   instrument
      WHERE  labID = l_labID AND selected = 1;

      UPDATE instrument SET selected = ( instrumentID = p_instrumentID )
      WHERE  labID = l_labID;

      CALL us3_hardware_audit( 'INSTRUMENT_SELECT', 'instrument', p_instrumentID,
                               JSON_OBJECT( 'labID', CAST( l_labID AS SIGNED ), 'selectedInstrumentIDs', COALESCE( l_prev, '' ) ),
                               JSON_OBJECT( 'labID', CAST( l_labID AS SIGNED ), 'selectedInstrumentIDs', CAST( p_instrumentID AS CHAR ) ) );

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

DROP PROCEDURE IF EXISTS update_instrument_set_unselected$$
CREATE PROCEDURE update_instrument_set_unselected ( p_personGUID    CHAR(36),
                                     p_password      VARCHAR(80),
                                     p_name          TEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_ids VARCHAR(255) DEFAULT NULL;
  DECLARE l_sel INT DEFAULT 0;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN

    SELECT GROUP_CONCAT( instrumentID ORDER BY instrumentID ), COALESCE( MAX( selected ), 0 )
    INTO   l_ids, l_sel
    FROM   instrument
    WHERE  name = p_name;

    UPDATE instrument SET selected = 0  
    WHERE name = p_name;

    IF ( l_ids IS NOT NULL ) THEN
      CALL us3_hardware_audit( 'INSTRUMENT_SELECT', 'instrument', LEFT( l_ids, 64 ),
                               JSON_OBJECT( 'selected', CAST( l_sel AS SIGNED ) ), JSON_OBJECT( 'selected', 0, 'name', p_name ) );
    END IF;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- DELETE  existing instrument:
DROP PROCEDURE IF EXISTS delete_instrument$$
CREATE PROCEDURE delete_instrument ( p_personGUID    CHAR(36),
                                     p_password      VARCHAR(80),
                                     p_instrumentID  INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_deps VARCHAR(255) DEFAULT '';
  DECLARE l_old  LONGTEXT DEFAULT NULL;
	
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN  ) = @OK ) THEN
    
    -- Find out what uses this instrument first: experiments, its permits and its reference scans
    SET l_deps = us3_hardware_dependents( 'instrument', p_instrumentID );

    IF ( l_deps = '' ) THEN
       SELECT JSON_OBJECT( 'name', name, 'serialNumber', serialNumber, 'labID', labID )
       INTO   l_old
       FROM   instrument
       WHERE  instrumentID = p_instrumentID;

       DELETE FROM instrument
       WHERE instrumentID = p_instrumentID;

       IF ( l_old IS NOT NULL ) THEN
         CALL us3_hardware_audit( 'INSTRUMENT_DELETE', 'instrument', p_instrumentID, l_old, NULL );
       END IF;

    ELSE
      SET @US3_LAST_ERRNO = @INSTRUMENT_IN_USE;
      SET @US3_LAST_ERROR = CONCAT( 'The instrument is in use (', l_deps, ')' );
    
    END IF;  

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- ENCODE instrument's DB password:
DROP PROCEDURE IF EXISTS decode_instrument_passw$$
CREATE PROCEDURE decode_instrument_passw ( p_personGUID    CHAR(36),
                                     	  p_password      VARCHAR(80),
                                     	   p_instrumentID  INT )
  MODIFIES SQL DATA

BEGIN

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN

    -- Reading the instrument secret is recorded; the audit row carries no value
    CALL us3_hardware_audit( 'INSTRUMENT_SECRET_READ', 'instrument', p_instrumentID, NULL, NULL );

    SELECT DECODE(optimaDBpassw,'secretOptimaDB') FROM instrument
    WHERE instrumentID = p_instrumentID;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;
  
END$$

-- Get ID of the selected instrument ---
DROP PROCEDURE IF EXISTS get_instrument_selected$$
CREATE PROCEDURE get_instrument_selected ( p_personGUID    CHAR(36),
                                           p_password      VARCHAR(80),
					   p_selected      TINYINT )
                                     	       
  READS SQL DATA

BEGIN

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN

    SELECT instrumentID FROM instrument WHERE selected = p_selected;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$


-- SELECTs names of all operators permitted to operate a specified instrument
DROP PROCEDURE IF EXISTS get_operator_names$$
CREATE PROCEDURE get_operator_names ( p_personGUID   CHAR(36),
                                      p_password     VARCHAR(80),
                                      p_instrumentID INT )
  READS SQL DATA

BEGIN
  DECLARE count_operators INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_operators
    FROM      permits
    WHERE     instrumentID = p_instrumentID;

    IF ( count_operators = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
 
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   m.personID, p.personGUID, p.lname, p.fname
      FROM     permits m, people p
      WHERE    m.instrumentID = p_instrumentID 
      AND      m.personID = p.personID
      ORDER BY p.lname, p.fname;
 
    END IF;

  END IF;

END$$

--
-- Centerpiece procedures
--

-- SELECTs names of all abstract centerpieces
DROP PROCEDURE IF EXISTS get_abstractCenterpiece_names$$
CREATE PROCEDURE get_abstractCenterpiece_names ( p_personGUID CHAR(36),
                                                 p_password   VARCHAR(80) )
  READS SQL DATA

BEGIN
  DECLARE count_abstract_centerpieces INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT    COUNT(*)
    INTO      count_abstract_centerpieces
    FROM      abstractCenterpiece;

    IF ( count_abstract_centerpieces = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
 
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT abstractCenterpieceID, name
      FROM abstractCenterpiece
      ORDER BY name;
 
    END IF;

  END IF;

END$$

-- Returns a more complete list of information about one centerpiece
DROP PROCEDURE IF EXISTS get_abstractCenterpiece_info$$
CREATE PROCEDURE get_abstractCenterpiece_info ( p_personGUID CHAR(36),
                                                p_password   VARCHAR(80),
                                                p_abstractCenterpieceID  INT )
  READS SQL DATA

BEGIN
  DECLARE count_abstract_centerpieces INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_abstract_centerpieces
  FROM       abstractCenterpiece
  WHERE      abstractCenterpieceID = p_abstractCenterpieceID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_abstract_centerpieces = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   abstractCenterpieceGUID, name, channels, bottom, shape,
               maxRPM, pathLength, angle, width
      FROM     abstractCenterpiece
      WHERE    abstractCenterpieceID = p_abstractCenterpieceID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


--
-- Radial Calibration procedures
--

-- adds a new radial calibration profile
DROP PROCEDURE IF EXISTS add_radialcal$$
CREATE PROCEDURE add_radialcal ( p_personGUID      CHAR(36),
                                 p_password        VARCHAR(80),
                                 p_radialCalGUID   CHAR(36),
                                 p_speed           INT,
                                 p_rotorCalID      INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_rotorcals   INT;

  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE null_field    TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  DECLARE CONTINUE HANDLER FOR 1048
    SET null_field = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  SELECT     COUNT(*)
  INTO       count_rotorcals
  FROM       rotorCalibration
  WHERE      rotorCalibrationID = p_rotorCalID;

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN       ) = @OK ) &&
       ( check_GUID      ( p_personGUID, p_password, p_radialCalGUID  ) = @OK ) ) THEN
    IF ( count_rotorcals < 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_ROTOR_CAL;
      SET @US3_LAST_ERROR = CONCAT('MySQL: No rotor calibration with ID ',
                                   p_rotorCalID,
                                   ' exists' );

    ELSE
      INSERT INTO radialCalibration SET
        radialCalGUID   = p_radialCalGUID,
        speed           = p_speed,
        rotorCalID      = p_rotorCalID,
        dateUpdated     = NOW() ;
        
      IF ( duplicate_key = 1 ) THEN
        SET @US3_LAST_ERRNO = @INSERTDUP;
        SET @US3_LAST_ERROR = "MySQL: Duplicate entry for radialCalGUID field";
  
      ELSEIF ( null_field = 1 ) THEN
        SET @US3_LAST_ERRNO = @INSERTNULL;
        SET @US3_LAST_ERROR = "MySQL: NULL value for radialCalGUID field";
  
      ELSE
        SET @LAST_INSERT_ID = LAST_INSERT_ID();
        CALL us3_hardware_audit( 'RADIALCAL_CREATE', 'calibration', CONCAT( 'radial:', @LAST_INSERT_ID ), NULL,
                                 JSON_OBJECT( 'radialCalGUID', p_radialCalGUID, 'speed', CAST( p_speed AS SIGNED ), 'rotorCalID', CAST( p_rotorCalID AS SIGNED ) ) );
  
      END IF;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Returns information about one or all radial calibration profile(s)
DROP PROCEDURE IF EXISTS get_radialcal_info$$
CREATE PROCEDURE get_radialcal_info ( p_personGUID  CHAR(36),
                                      p_password    VARCHAR(80),
                                      p_radialCalID INT )
  READS SQL DATA

BEGIN
  DECLARE count_profiles INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( p_radialCalID > 0 ) THEN
    SELECT     COUNT(*)
    INTO       count_profiles
    FROM       radialCalibration
    WHERE      radialCalID = p_radialCalID;
  ELSE
    SELECT     COUNT(*)
    INTO       count_profiles
    FROM       radialCalibration;
  END IF;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_profiles = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      IF ( p_radialCalID > 0 ) THEN
        SELECT   radialCalID, radialCalGUID, speed, rotorCalID, dateUpdated,
                 roc.coeff1, roc.coeff2
        FROM     radialCalibration, rotorCalibration roc
        WHERE    radialCalID = p_radialCalID
        AND      roc.rotorCalibrationID = rotorCalID ;
      ELSE
        SELECT   radialCalID, radialCalGUID, speed, rotorCalID, dateUpdated,
                 roc.coeff1, roc.coeff2
        FROM     radialCalibration, rotorCalibration roc
        WHERE    roc.rotorCalibrationID = rotorCalID ;
      END IF;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

DELIMITER ;

