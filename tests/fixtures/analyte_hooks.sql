-- Test-only hooks for the analyte save tests. Load into a disposable test database only.
--   an_obs   one row per row-level write on the analyte tables and operationRecord; MyISAM, so the
--            rows survive a rollback. actor is the person the save procedure verified.
--   an_fail  arms a failure or a pause on the Nth write to a table.
-- Cascaded deletes do not fire triggers, so cascades are checked by comparing state, not by this log.

DROP TABLE IF EXISTS an_obs;
CREATE TABLE an_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  sql_login VARCHAR(64) NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS an_fail;
CREATE TABLE an_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS an_hook$$
CREATE PROCEDURE an_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO an_obs ( conn_id, sql_login, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), SUBSTRING_INDEX( USER(), '@', 1 ), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE an_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   an_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'bs injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS an_ai_analyte$$
CREATE TRIGGER an_ai_analyte AFTER INSERT ON analyte FOR EACH ROW CALL an_hook( 'analyte', 'I' )$$

DROP TRIGGER IF EXISTS an_au_analyte$$
CREATE TRIGGER an_au_analyte AFTER UPDATE ON analyte FOR EACH ROW CALL an_hook( 'analyte', 'U' )$$

DROP TRIGGER IF EXISTS an_ad_analyte$$
CREATE TRIGGER an_ad_analyte AFTER DELETE ON analyte FOR EACH ROW CALL an_hook( 'analyte', 'D' )$$

DROP TRIGGER IF EXISTS an_ai_analytePerson$$
CREATE TRIGGER an_ai_analytePerson AFTER INSERT ON analytePerson FOR EACH ROW CALL an_hook( 'analytePerson', 'I' )$$

DROP TRIGGER IF EXISTS an_au_analytePerson$$
CREATE TRIGGER an_au_analytePerson AFTER UPDATE ON analytePerson FOR EACH ROW CALL an_hook( 'analytePerson', 'U' )$$

DROP TRIGGER IF EXISTS an_ad_analytePerson$$
CREATE TRIGGER an_ad_analytePerson AFTER DELETE ON analytePerson FOR EACH ROW CALL an_hook( 'analytePerson', 'D' )$$

DROP TRIGGER IF EXISTS an_ai_spectrum$$
CREATE TRIGGER an_ai_spectrum AFTER INSERT ON spectrum FOR EACH ROW CALL an_hook( 'spectrum', 'I' )$$

DROP TRIGGER IF EXISTS an_au_spectrum$$
CREATE TRIGGER an_au_spectrum AFTER UPDATE ON spectrum FOR EACH ROW CALL an_hook( 'spectrum', 'U' )$$

DROP TRIGGER IF EXISTS an_ad_spectrum$$
CREATE TRIGGER an_ad_spectrum AFTER DELETE ON spectrum FOR EACH ROW CALL an_hook( 'spectrum', 'D' )$$

DROP TRIGGER IF EXISTS an_ai_extinctionProfile$$
CREATE TRIGGER an_ai_extinctionProfile AFTER INSERT ON extinctionProfile FOR EACH ROW CALL an_hook( 'extinctionProfile', 'I' )$$

DROP TRIGGER IF EXISTS an_au_extinctionProfile$$
CREATE TRIGGER an_au_extinctionProfile AFTER UPDATE ON extinctionProfile FOR EACH ROW CALL an_hook( 'extinctionProfile', 'U' )$$

DROP TRIGGER IF EXISTS an_ad_extinctionProfile$$
CREATE TRIGGER an_ad_extinctionProfile AFTER DELETE ON extinctionProfile FOR EACH ROW CALL an_hook( 'extinctionProfile', 'D' )$$

DROP TRIGGER IF EXISTS an_ai_operationRecord$$
CREATE TRIGGER an_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL an_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS an_au_operationRecord$$
CREATE TRIGGER an_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL an_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS an_ad_operationRecord$$
CREATE TRIGGER an_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL an_hook( 'operationRecord', 'D' )$$

DELIMITER ;
