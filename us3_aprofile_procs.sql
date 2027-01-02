-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_aprofile_procs.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
--   These are procedures related to the analysisprofile data
-- Run as us3admin
--

DELIMITER $$

-- Routines that deal with an analysis profile

-- Returns the count of all analysis profiles
DROP FUNCTION IF EXISTS count_aprofiles$$
CREATE FUNCTION count_aprofiles( p_personGUID CHAR(36),
                                 p_password VARCHAR(80) )
  RETURNS INT
  READS SQL DATA

BEGIN
  
  DECLARE count_aprofiles INT;

  CALL config();
  SET count_aprofiles = 0;

  SELECT COUNT(*)
  INTO   count_aprofiles
  FROM   analysisprofile;

  RETURN( count_aprofiles );

END$$

-- INSERTs new analysis profile information
DROP PROCEDURE IF EXISTS new_aprofile$$
CREATE PROCEDURE new_aprofile ( p_personGUID   CHAR(36),
                                p_password     VARCHAR(80),
                                p_aprofileGUID CHAR(36),
                                p_name         VARCHAR(160),
                                p_xml          LONGTEXT,
                                p_reportMask   LONGTEXT,
                                p_combPlots    LONGTEXT )
  MODIFIES SQL DATA

BEGIN

  DECLARE l_aprofileID INT;

  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE null_field    TINYINT DEFAULT 0;
  DECLARE l_ids         TEXT;
  DECLARE l_id          VARCHAR(32);
  DECLARE l_linkStatus  INT DEFAULT 0;
  DECLARE l_elsewhere   TEXT DEFAULT NULL;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  DECLARE CONTINUE HANDLER FOR 1048
    SET null_field = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = -1;
 
  IF ( ( verify_user( p_personGUID, p_password ) = @OK ) &&
       ( check_GUID ( p_personGUID, p_password, p_aprofileGUID ) = @OK ) ) THEN
 
    INSERT INTO analysisprofile SET
      aprofileGUID   = p_aprofileGUID,
      name           = p_name,
      xml            = p_xml,
      dateUpdated    = NOW(),
      reportMask     = p_reportMask,
      combinedPlots  = p_combPlots;	

    IF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for aprofileGUID/name field(s)";

    ELSEIF ( null_field = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTNULL;
      SET @US3_LAST_ERROR = "MySQL: Attempt to insert NULL value in the analysisprofile table";

    ELSE
      SET @LAST_INSERT_ID = LAST_INSERT_ID();
      SET l_aprofileID    = @LAST_INSERT_ID;

      -- Link the reports the profile's XML names. A report already linked
      -- to another profile is left as it is and reported in reportLinkStatus.
      SET l_ids = TRIM( REPLACE( ExtractValue( p_xml, '//@report_id' ), ',', ' ' ) );
      WHILE ( l_ids <> '' ) DO
        SET l_id  = SUBSTRING_INDEX( l_ids, ' ', 1 );
        SET l_ids = TRIM( SUBSTRING( l_ids, CHAR_LENGTH( l_id ) + 1 ) );

        IF ( l_id REGEXP '^[0-9]+$' ) THEN
          UPDATE autoflowReport SET aprofileID = l_aprofileID
          WHERE  reportID = CAST( l_id AS UNSIGNED ) AND aprofileID IS NULL;

          IF ( ROW_COUNT() = 0
               AND EXISTS ( SELECT 1 FROM autoflowReport
                            WHERE  reportID = CAST( l_id AS UNSIGNED )
                            AND    aprofileID <> l_aprofileID ) ) THEN
            SET l_linkStatus = @REPORT_LINKED_ELSEWHERE;
            SET l_elsewhere  = CONCAT_WS( ',', l_elsewhere, l_id );
          END IF;
        END IF;
      END WHILE;

    END IF;
 
  END IF;

  SELECT @US3_LAST_ERRNO AS status, l_linkStatus AS reportLinkStatus, l_elsewhere AS reportsLinkedElsewhere;

END$$

-- Returns the aprofileID and base information for all analysis profiles
DROP PROCEDURE IF EXISTS get_aprofile_desc$$
CREATE PROCEDURE get_aprofile_desc ( p_personGUID CHAR(36),
                                     p_password VARCHAR(80) )
  READS SQL DATA

BEGIN

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  -- Any signed-in user may read analysis profiles
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;

  ELSEIF ( count_aprofiles( p_personGUID, p_password ) < 1 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';
   
    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT @OK AS status;
  
    SELECT   aprofileID, aprofileGUID, name, xml,
             timestamp2UTC( dateUpdated ) AS UTC_lastUpdated, reportMask
    FROM     analysisprofile
    ORDER BY aprofileID DESC;

  END IF;

END$$

-- Returns the aprofileID and base information for one analysis profile
--  as identified by GUID
DROP PROCEDURE IF EXISTS get_aprofile_info$$
CREATE PROCEDURE get_aprofile_info ( p_personGUID    CHAR(36),
                                     p_password      VARCHAR(80),
                                     p_aprofileGUID  CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE count_aprofiles INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_aprofiles
  FROM       analysisprofile
  WHERE      aprofileGUID = p_aprofileGUID;

  -- Any signed-in user may read analysis profiles
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;

  ELSEIF ( count_aprofiles = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSEIF ( count_aprofiles > 1 ) THEN
    SET @US3_LAST_ERRNO = @MORE_THAN_SINGLE_ROW;
    SET @US3_LAST_ERROR = 'MySQL: more than a single row for an analysis profile';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT @OK AS status;

    SELECT   aprofileID, name, xml,
             timestamp2UTC( dateUpdated ) AS UTC_lastUpdated, reportMask, combinedPlots
    FROM     analysisprofile
    WHERE    aprofileGUID = p_aprofileGUID;
  END IF;

END$$

-- Returns the aprofileID and base information for one analysis profile
--  as identified by database ID
DROP PROCEDURE IF EXISTS get_aprofile_info_byID$$
CREATE PROCEDURE get_aprofile_info_byID ( p_personGUID  CHAR(36),
                                          p_password    VARCHAR(80),
                                          p_aprofileID  INT(11) )
  READS SQL DATA

BEGIN
  DECLARE count_aprofiles INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_aprofiles
  FROM       analysisprofile
  WHERE      aprofileID = p_aprofileID;

  -- Any signed-in user may read analysis profiles
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;

  ELSEIF ( count_aprofiles = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSEIF ( count_aprofiles > 1 ) THEN
    SET @US3_LAST_ERRNO = @MORE_THAN_SINGLE_ROW;
    SET @US3_LAST_ERROR = 'MySQL: more than a single row for an analysis profile';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT @OK AS status;

    SELECT   aprofileGUID, name, xml,
             timestamp2UTC( dateUpdated ) AS UTC_lastUpdated, reportMask
    FROM     analysisprofile
    WHERE    aprofileID = p_aprofileID;
  END IF;

END$$

-- DELETEs an aprofile, plus information in related tables
DROP PROCEDURE IF EXISTS delete_aprofile$$
CREATE PROCEDURE delete_aprofile ( p_personGUID  CHAR(36),
                                   p_password  VARCHAR(80),
                                   p_aprofileID   INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_aprofiles INT;
  DECLARE l_protocolID    INT DEFAULT NULL;
  DECLARE l_permitted     INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT COUNT(*)
  INTO   count_aprofiles
  FROM   analysisprofile
  WHERE  aprofileID = p_aprofileID;

  -- A profile shares its GUID with its protocol, whose owners may delete it.
  -- A profile with no protocol needs an administrator.
  SELECT MIN( p.protocolID )
  INTO   l_protocolID
  FROM   analysisprofile a
  JOIN   protocol p ON ( p.protocolGUID = a.aprofileGUID )
  WHERE  a.aprofileID = p_aprofileID;

  IF ( l_protocolID IS NULL ) THEN
    SET l_permitted = verify_userlevel( p_personGUID, p_password, @US3_ADMIN );
  ELSE
    SET l_permitted = verify_protocol_permission( p_personGUID, p_password, l_protocolID );
  END IF;

  IF ( l_permitted = @OK ) THEN
    IF ( count_aprofiles = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: the specified analysis profile does not exist';

    ELSEIF EXISTS ( SELECT 1 FROM autoflowReport r
                    JOIN autoflowReportRunState s ON s.reportID = r.reportID
                    WHERE r.aprofileID = p_aprofileID ) THEN
      -- Refuse before removing any report items from the profile.
      SET @US3_LAST_ERRNO = @PROTOCOL_IN_USE;
      SET @US3_LAST_ERROR = 'The analysis profile has reports in use by a run';

    ELSE
      -- The profile's reports go with it
      DELETE i
      FROM   autoflowReportItem i
      JOIN   autoflowReport r ON ( r.reportID = i.reportID )
      WHERE  r.aprofileID = p_aprofileID;

      DELETE FROM autoflowReport
      WHERE  aprofileID = p_aprofileID;

      DELETE FROM analysisprofile
      WHERE  aprofileID = p_aprofileID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$
