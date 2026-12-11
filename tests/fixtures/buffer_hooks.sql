-- Test-only hooks for the buffer save tests. Load into a disposable test database only.
--   bs_obs   one row per row-level write on the buffer tables and operationRecord; MyISAM, so the
--            rows survive a rollback. actor is the person the save procedure verified.
--   bs_fail  arms a failure or a pause on the Nth write to a table.
-- Cascaded deletes do not fire triggers, so cascades are checked by comparing state, not by this log.

DROP TABLE IF EXISTS bs_obs;
CREATE TABLE bs_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  sql_login VARCHAR(64) NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS bs_fail;
CREATE TABLE bs_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS bs_hook$$
CREATE PROCEDURE bs_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO bs_obs ( conn_id, sql_login, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), SUBSTRING_INDEX( USER(), '@', 1 ), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE bs_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   bs_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'bs injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS bs_ai_buffer$$
CREATE TRIGGER bs_ai_buffer AFTER INSERT ON buffer FOR EACH ROW CALL bs_hook( 'buffer', 'I' )$$

DROP TRIGGER IF EXISTS bs_au_buffer$$
CREATE TRIGGER bs_au_buffer AFTER UPDATE ON buffer FOR EACH ROW CALL bs_hook( 'buffer', 'U' )$$

DROP TRIGGER IF EXISTS bs_ad_buffer$$
CREATE TRIGGER bs_ad_buffer AFTER DELETE ON buffer FOR EACH ROW CALL bs_hook( 'buffer', 'D' )$$

DROP TRIGGER IF EXISTS bs_ai_bufferPerson$$
CREATE TRIGGER bs_ai_bufferPerson AFTER INSERT ON bufferPerson FOR EACH ROW CALL bs_hook( 'bufferPerson', 'I' )$$

DROP TRIGGER IF EXISTS bs_au_bufferPerson$$
CREATE TRIGGER bs_au_bufferPerson AFTER UPDATE ON bufferPerson FOR EACH ROW CALL bs_hook( 'bufferPerson', 'U' )$$

DROP TRIGGER IF EXISTS bs_ad_bufferPerson$$
CREATE TRIGGER bs_ad_bufferPerson AFTER DELETE ON bufferPerson FOR EACH ROW CALL bs_hook( 'bufferPerson', 'D' )$$

DROP TRIGGER IF EXISTS bs_ai_bufferLink$$
CREATE TRIGGER bs_ai_bufferLink AFTER INSERT ON bufferLink FOR EACH ROW CALL bs_hook( 'bufferLink', 'I' )$$

DROP TRIGGER IF EXISTS bs_au_bufferLink$$
CREATE TRIGGER bs_au_bufferLink AFTER UPDATE ON bufferLink FOR EACH ROW CALL bs_hook( 'bufferLink', 'U' )$$

DROP TRIGGER IF EXISTS bs_ad_bufferLink$$
CREATE TRIGGER bs_ad_bufferLink AFTER DELETE ON bufferLink FOR EACH ROW CALL bs_hook( 'bufferLink', 'D' )$$

DROP TRIGGER IF EXISTS bs_ai_extinctionProfile$$
CREATE TRIGGER bs_ai_extinctionProfile AFTER INSERT ON extinctionProfile FOR EACH ROW CALL bs_hook( 'extinctionProfile', 'I' )$$

DROP TRIGGER IF EXISTS bs_au_extinctionProfile$$
CREATE TRIGGER bs_au_extinctionProfile AFTER UPDATE ON extinctionProfile FOR EACH ROW CALL bs_hook( 'extinctionProfile', 'U' )$$

DROP TRIGGER IF EXISTS bs_ad_extinctionProfile$$
CREATE TRIGGER bs_ad_extinctionProfile AFTER DELETE ON extinctionProfile FOR EACH ROW CALL bs_hook( 'extinctionProfile', 'D' )$$

DROP TRIGGER IF EXISTS bs_ai_operationRecord$$
CREATE TRIGGER bs_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL bs_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS bs_au_operationRecord$$
CREATE TRIGGER bs_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL bs_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS bs_ad_operationRecord$$
CREATE TRIGGER bs_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL bs_hook( 'operationRecord', 'D' )$$

DELIMITER ;
