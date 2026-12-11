-- Test-only hooks for the investigator save tests. Load into a disposable test database only.
--   iv_obs   one row per row-level write on people and operationRecord; MyISAM, so the rows
--            survive a rollback. actor is the person the save procedure verified.
--   iv_fail  arms a failure or a pause on the Nth write to a table; action dead raises a deadlock error.

DROP TABLE IF EXISTS iv_obs;
CREATE TABLE iv_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  sql_login VARCHAR(64) NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS iv_fail;
CREATE TABLE iv_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS iv_hook$$
CREATE PROCEDURE iv_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO iv_obs ( conn_id, sql_login, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), SUBSTRING_INDEX( USER(), '@', 1 ), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE iv_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   iv_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSEIF ( l_action = 'dead' ) THEN
      SIGNAL SQLSTATE '40001' SET MYSQL_ERRNO = 1213, MESSAGE_TEXT = 'iv injected deadlock';
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'iv injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS iv_ai_people$$
CREATE TRIGGER iv_ai_people AFTER INSERT ON people FOR EACH ROW CALL iv_hook( 'people', 'I' )$$

DROP TRIGGER IF EXISTS iv_au_people$$
CREATE TRIGGER iv_au_people AFTER UPDATE ON people FOR EACH ROW CALL iv_hook( 'people', 'U' )$$

DROP TRIGGER IF EXISTS iv_ad_people$$
CREATE TRIGGER iv_ad_people AFTER DELETE ON people FOR EACH ROW CALL iv_hook( 'people', 'D' )$$

DROP TRIGGER IF EXISTS iv_ai_operationRecord$$
CREATE TRIGGER iv_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL iv_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS iv_au_operationRecord$$
CREATE TRIGGER iv_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL iv_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS iv_ad_operationRecord$$
CREATE TRIGGER iv_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL iv_hook( 'operationRecord', 'D' )$$

DELIMITER ;
