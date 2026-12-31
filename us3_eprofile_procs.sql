-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_eprofile_procs.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
--   These are related to the extinctionProfile table
-- Run as us3admin
--

DELIMITER $$

-- Verifies that the specified component ID (bufferID, analyteID) exists
DROP FUNCTION IF EXISTS verify_componentID$$
CREATE FUNCTION verify_componentID( p_personGUID    CHAR(36),
                                    p_password      VARCHAR(80),
                                    p_componentID   INT,
                                    p_componentType enum( 'Buffer', 'Analyte', 'Sample' ) )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_componentID INT;

  CALL config();
  SET count_componentID = 0;
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( p_componentType = 'Buffer' ) THEN
      SELECT COUNT(*)
      INTO   count_componentID
      FROM   buffer
      WHERE  bufferID = p_componentID;
  
      IF ( count_componentID < 1 ) THEN
        SET @US3_LAST_ERRNO = @NO_BUFFER;
        SET @US3_LAST_ERROR = CONCAT('MySQL: No buffer with ID ',
                                     p_componentID,
                                     ' exists' );
  
      END IF;

    ELSEIF ( p_componentType = 'Analyte' ) THEN
      SELECT COUNT(*)
      INTO   count_componentID
      FROM   analyte
      WHERE  analyteID = p_componentID;
  
      IF ( count_componentID < 1 ) THEN
        SET @US3_LAST_ERRNO = @NO_ANALYTE;
        SET @US3_LAST_ERROR = CONCAT('MySQL: No analyte with ID ',
                                     p_componentID,
                                     ' exists' );
  
      END IF;

    END IF;

  END IF;

  RETURN( @US3_LAST_ERRNO );

END$$

-- Whether the person may read ( p_write = 0 ) or change the extinction profile of a component: those who may change the
-- buffer, analyte or solution, and for reading also anyone when the buffer is public and holders of a reuse grant.
-- Returns the status, as the permission functions do.
DROP FUNCTION IF EXISTS us3_eprofile_permission$$
CREATE FUNCTION us3_eprofile_permission( p_personGUID    CHAR(36),
                                         p_password      VARCHAR(80),
                                         p_componentID   INT,
                                         p_componentType enum( 'Buffer', 'Analyte', 'Sample' ),
                                         p_write         TINYINT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  CALL config();
  SET l_status = @NOTPERMITTED;

  IF ( p_componentType = 'Buffer' ) THEN
    SET l_status = verify_buffer_permission( p_personGUID, p_password, p_componentID );
  ELSEIF ( p_componentType = 'Analyte' ) THEN
    SET l_status = verify_analyte_permission( p_personGUID, p_password, p_componentID );
  ELSEIF ( p_componentType = 'Sample' ) THEN
    SET l_status = verify_solution_permission( p_personGUID, p_password, p_componentID );
  END IF;

  IF ( l_status = @NOTPERMITTED AND p_write = 0 AND p_componentType <> 'Sample' ) THEN
    IF ( verify_user( p_personGUID, p_password ) = @OK AND
         us3_reuse_granted( p_personGUID, LOWER( p_componentType ), p_componentID ) = 1 ) THEN
      SET l_status = @OK;
    ELSE
      SET @US3_LAST_ERROR = 'MySQL: you do not have permission to view this extinction profile';
    END IF;
  END IF;

  SET @US3_LAST_ERRNO = l_status;
  IF ( l_status = @OK ) THEN
    SET @US3_LAST_ERROR = '';
  END IF;
  RETURN( l_status );

END$$

-- Returns the row count of extinctionProfile info associated with component ID and Type
DROP FUNCTION IF EXISTS count_eprofile$$
CREATE FUNCTION count_eprofile( p_personGUID    CHAR(36),
                                p_password      VARCHAR(80),
                                p_componentID   INT,
                                p_componentType enum( 'Buffer', 'Analyte', 'Sample' ) )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE count_component INT;

  CALL config();
  SET count_component = 0;

  IF ( us3_eprofile_permission( p_personGUID, p_password, p_componentID, p_componentType, 0 ) = @OK ) THEN
    SELECT COUNT(*)
    INTO   count_component
    FROM   extinctionProfile
    WHERE  componentID   = p_componentID
    AND    componentType = p_componentType;

  END IF;

  RETURN( count_component );

END$$

-- INSERTs a new extinctionProfile value for a component the caller may change
DROP PROCEDURE IF EXISTS new_eprofile$$
CREATE PROCEDURE new_eprofile( p_personGUID       CHAR(36),
                               p_password         VARCHAR(80),
                               p_componentID      INT,
                               p_componentType    enum( 'Buffer', 'Analyte', 'Sample' ),
                               p_valueType        enum( 'absorbance', 'molarExtinction', 'massExtinction' ),
                               p_xml              LONGTEXT )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;
 
  IF ( us3_eprofile_permission( p_personGUID, p_password, p_componentID, p_componentType, 1 ) = @OK ) THEN
    INSERT INTO extinctionProfile SET
      componentID      = p_componentID,
      componentType    = p_componentType,
      valueType        = p_valueType,
      xml              = p_xml;
    SET @LAST_INSERT_ID = LAST_INSERT_ID();
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs an existing extinctionProfile value with the specified information
DROP PROCEDURE IF EXISTS update_eprofile$$
CREATE PROCEDURE update_eprofile( p_personGUID       CHAR(36),
                                  p_password         VARCHAR(80),
                                  p_profileID        INT,
                                  p_componentID      INT,
                                  p_componentType    enum( 'Buffer', 'Analyte', 'Sample' ),
                                  p_valueType        enum( 'absorbance', 'molarExtinction', 'massExtinction' ),
                                  p_xml              LONGTEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_componentID   INT DEFAULT NULL;
  DECLARE l_componentType VARCHAR(10) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_componentID = NULL;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
 
  -- The caller needs permission on the component named and on the one the stored profile belongs to
  SELECT componentID, componentType INTO l_componentID, l_componentType FROM extinctionProfile WHERE profileID = p_profileID;

  IF ( us3_eprofile_permission( p_personGUID, p_password, p_componentID, p_componentType, 1 ) = @OK AND
       ( l_componentID IS NULL OR ( l_componentID = p_componentID AND l_componentType = p_componentType ) OR
         us3_eprofile_permission( p_personGUID, p_password, l_componentID, l_componentType, 1 ) = @OK ) ) THEN
    UPDATE extinctionProfile SET
      componentID      = p_componentID,
      componentType    = p_componentType,
      valueType        = p_valueType,
      xml              = p_xml
      WHERE profileID  = p_profileID;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Returns all extinctionProfile info associated with component ID and Type, to those who may read the component
DROP PROCEDURE IF EXISTS get_eprofile$$
CREATE PROCEDURE get_eprofile( p_personGUID    CHAR(36),
                               p_password      VARCHAR(80),
                               p_componentID   INT,
                               p_componentType enum( 'Buffer', 'Analyte', 'Sample' ) )
  READS SQL DATA

BEGIN

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( us3_eprofile_permission( p_personGUID, p_password, p_componentID, p_componentType, 0 ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;

  ELSEIF ( count_eprofile( p_personGUID, p_password, p_componentID, p_componentType ) < 1 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';
  
    SELECT @US3_LAST_ERRNO AS status;
      
  ELSE
    -- Ok, we found some extinctionProfile info
    SELECT @OK AS status;
  
    SELECT   profileID, valueType, xml
    FROM     extinctionProfile
    WHERE    componentID   = p_componentID
    AND      componentType = p_componentType;
  
  END IF;

END$$

-- DELETEs all extinction profile information associated with a component ID and Type
DROP PROCEDURE IF EXISTS delete_eprofile$$
CREATE PROCEDURE delete_eprofile( p_personGUID    CHAR(36),
                                  p_password      VARCHAR(80),
                                  p_componentID   INT,
                                  p_componentType enum( 'Buffer', 'Analyte', 'Sample' ) )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  -- The caller needs permission on the component the profile belongs to
  IF ( ( p_componentType = 'Buffer'  AND verify_buffer_permission  ( p_personGUID, p_password, p_componentID ) = @OK ) OR
       ( p_componentType = 'Analyte' AND verify_analyte_permission ( p_personGUID, p_password, p_componentID ) = @OK ) OR
       ( p_componentType = 'Sample'  AND verify_solution_permission( p_personGUID, p_password, p_componentID ) = @OK ) ) THEN

    DELETE FROM extinctionProfile
    WHERE  componentID   = p_componentID
    AND    componentType = p_componentType;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

