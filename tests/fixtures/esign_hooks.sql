-- Test-only failure injection for the e-signature tests. Load into a disposable test database only.
-- A row in ge_fail makes the next write to that table fail: 'history' is the history insert, 'live' the
-- delete of the live record.

DROP TABLE IF EXISTS ge_fail;
CREATE TABLE ge_fail ( tbl VARCHAR(16) NOT NULL ) ENGINE = MyISAM;

DELIMITER $$

DROP TRIGGER IF EXISTS ge_bi_history$$
CREATE TRIGGER ge_bi_history BEFORE INSERT ON autoflowGMPReportEsignHistory FOR EACH ROW
BEGIN
  IF ( SELECT COUNT(*) FROM ge_fail WHERE tbl = 'history' ) > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ge injected failure on history';
  END IF;
END$$

DROP TRIGGER IF EXISTS ge_bd_live$$
CREATE TRIGGER ge_bd_live BEFORE DELETE ON autoflowGMPReportEsign FOR EACH ROW
BEGIN
  IF ( SELECT COUNT(*) FROM ge_fail WHERE tbl = 'live' ) > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ge injected failure on live delete';
  END IF;
END$$

DELIMITER ;
