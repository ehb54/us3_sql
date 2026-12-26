-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- The version of this LIMS. The version bump workflow keeps it the same as the VERSION file.
-- Loaded after every other procedure file. Clients use it to choose between procedures of
-- different releases. A LIMS without this procedure is 4.2 or older.

DELIMITER $$

DROP PROCEDURE IF EXISTS get_lims_version$$
CREATE PROCEDURE get_lims_version ( p_personGUID CHAR(36), p_password VARCHAR(80) )
  READS SQL DATA
BEGIN
  CALL config();
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT @OK AS status;
    SELECT '4.3.0-dev' AS version;
  ELSE
    SELECT @US3_LAST_ERRNO AS status;
  END IF;
END$$

DELIMITER ;
