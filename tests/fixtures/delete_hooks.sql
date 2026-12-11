-- Test-only hooks for the data delete tests. Load into a disposable test database only.
--   dd_obs   one row per row deleted from the data tables; MyISAM, so the rows survive a rollback.
--   dd_fail  arms a failure or a pause on the Nth delete from a table.
-- Cascaded deletes do not fire triggers, so cascades are checked by comparing state, not by this log.

DROP TABLE IF EXISTS dd_obs;
CREATE TABLE dd_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  tbl       VARCHAR(32) NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS dd_fail;
CREATE TABLE dd_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS dd_hook$$
CREATE PROCEDURE dd_hook( p_tbl VARCHAR(32) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO dd_obs ( conn_id, tbl ) VALUES ( CONNECTION_ID(), p_tbl );

  UPDATE dd_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   dd_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'dd injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS dd_ad_noise$$
CREATE TRIGGER dd_ad_noise AFTER DELETE ON noise FOR EACH ROW CALL dd_hook( 'noise' )$$

DROP TRIGGER IF EXISTS dd_ad_model$$
CREATE TRIGGER dd_ad_model AFTER DELETE ON model FOR EACH ROW CALL dd_hook( 'model' )$$

DROP TRIGGER IF EXISTS dd_ad_modelPerson$$
CREATE TRIGGER dd_ad_modelPerson AFTER DELETE ON modelPerson FOR EACH ROW CALL dd_hook( 'modelPerson' )$$

DROP TRIGGER IF EXISTS dd_ad_pcsa_modelrecs$$
CREATE TRIGGER dd_ad_pcsa_modelrecs AFTER DELETE ON pcsa_modelrecs FOR EACH ROW CALL dd_hook( 'pcsa_modelrecs' )$$

DROP TRIGGER IF EXISTS dd_ad_reportDocument$$
CREATE TRIGGER dd_ad_reportDocument AFTER DELETE ON reportDocument FOR EACH ROW CALL dd_hook( 'reportDocument' )$$

DROP TRIGGER IF EXISTS dd_ad_documentLink$$
CREATE TRIGGER dd_ad_documentLink AFTER DELETE ON documentLink FOR EACH ROW CALL dd_hook( 'documentLink' )$$

DROP TRIGGER IF EXISTS dd_ad_reportTriple$$
CREATE TRIGGER dd_ad_reportTriple AFTER DELETE ON reportTriple FOR EACH ROW CALL dd_hook( 'reportTriple' )$$

DROP TRIGGER IF EXISTS dd_ad_report$$
CREATE TRIGGER dd_ad_report AFTER DELETE ON report FOR EACH ROW CALL dd_hook( 'report' )$$

DROP TRIGGER IF EXISTS dd_ad_editedData$$
CREATE TRIGGER dd_ad_editedData AFTER DELETE ON editedData FOR EACH ROW CALL dd_hook( 'editedData' )$$

DROP TRIGGER IF EXISTS dd_ad_rawData$$
CREATE TRIGGER dd_ad_rawData AFTER DELETE ON rawData FOR EACH ROW CALL dd_hook( 'rawData' )$$

DROP TRIGGER IF EXISTS dd_ad_experimentPerson$$
CREATE TRIGGER dd_ad_experimentPerson AFTER DELETE ON experimentPerson FOR EACH ROW CALL dd_hook( 'experimentPerson' )$$

DROP TRIGGER IF EXISTS dd_ad_speedstep$$
CREATE TRIGGER dd_ad_speedstep AFTER DELETE ON speedstep FOR EACH ROW CALL dd_hook( 'speedstep' )$$

DROP TRIGGER IF EXISTS dd_ad_timestate$$
CREATE TRIGGER dd_ad_timestate AFTER DELETE ON timestate FOR EACH ROW CALL dd_hook( 'timestate' )$$

DROP TRIGGER IF EXISTS dd_ad_experiment$$
CREATE TRIGGER dd_ad_experiment AFTER DELETE ON experiment FOR EACH ROW CALL dd_hook( 'experiment' )$$
