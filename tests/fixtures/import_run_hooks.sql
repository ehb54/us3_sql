-- Test-only failure injection for the import run tests. Load into a disposable test database only.
--   ir_fail  arms a failure on the Nth write to a table; MyISAM, so the counts survive a rollback.

DROP TABLE IF EXISTS ir_fail;
CREATE TABLE ir_fail (
  tbl  VARCHAR(32) NOT NULL,
  n    INT         NOT NULL,
  seen INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS ir_hook$$
CREATE PROCEDURE ir_hook( p_tbl VARCHAR(32) )
BEGIN
  DECLARE l_hits INT DEFAULT 0;

  UPDATE ir_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*) INTO l_hits FROM ir_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ir injected failure';
  END IF;
END$$

DROP TRIGGER IF EXISTS ir_ai_rawData$$
CREATE TRIGGER ir_ai_rawData AFTER INSERT ON rawData FOR EACH ROW CALL ir_hook( 'rawData' )$$

DROP TRIGGER IF EXISTS ir_ad_cell$$
CREATE TRIGGER ir_ad_cell AFTER DELETE ON cell FOR EACH ROW CALL ir_hook( 'cell' )$$

DROP TRIGGER IF EXISTS ir_ad_noise$$
CREATE TRIGGER ir_ad_noise AFTER DELETE ON noise FOR EACH ROW CALL ir_hook( 'noise' )$$

DELIMITER ;
