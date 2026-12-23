-- The release line of this LIMS and the optional features it offers to clients. Loaded after
-- every other procedure file. A client uses a feature only when it is listed. Raise the
-- feature's version when its procedures change incompatibly. A LIMS from before this
-- procedure is 4.2 or older and offers none.
DROP PROCEDURE IF EXISTS get_lims_features$$
CREATE PROCEDURE get_lims_features ( p_personGUID CHAR(36), p_password VARCHAR(80) )
  READS SQL DATA
BEGIN
  CALL config();
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT @OK AS status;
    SELECT 'lims' AS name, '4.3' AS version   -- the first two numbers of the VERSION file
    UNION ALL SELECT 'dated_calibration', '1';
  ELSE
    SELECT @US3_LAST_ERRNO AS status;
  END IF;
END$$
