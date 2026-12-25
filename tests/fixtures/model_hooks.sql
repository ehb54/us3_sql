-- Test-only hooks for the model save and delete tests; load into a disposable database only.
-- mw_obs logs each row-level write (MyISAM, so it survives a rollback); mw_fail arms a failure or pause on the Nth write to a table.

DROP TABLE IF EXISTS mw_obs;
CREATE TABLE mw_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  sql_login VARCHAR(64) NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS mw_fail;
CREATE TABLE mw_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS mw_hook$$
CREATE PROCEDURE mw_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO mw_obs ( conn_id, sql_login, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), SUBSTRING_INDEX( USER(), '@', 1 ), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE mw_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   mw_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'mw injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS mw_ai_model$$
CREATE TRIGGER mw_ai_model AFTER INSERT ON model FOR EACH ROW CALL mw_hook( 'model', 'I' )$$

DROP TRIGGER IF EXISTS mw_au_model$$
CREATE TRIGGER mw_au_model AFTER UPDATE ON model FOR EACH ROW CALL mw_hook( 'model', 'U' )$$

DROP TRIGGER IF EXISTS mw_ad_model$$
CREATE TRIGGER mw_ad_model AFTER DELETE ON model FOR EACH ROW CALL mw_hook( 'model', 'D' )$$

DROP TRIGGER IF EXISTS mw_ai_modelPerson$$
CREATE TRIGGER mw_ai_modelPerson AFTER INSERT ON modelPerson FOR EACH ROW CALL mw_hook( 'modelPerson', 'I' )$$

DROP TRIGGER IF EXISTS mw_au_modelPerson$$
CREATE TRIGGER mw_au_modelPerson AFTER UPDATE ON modelPerson FOR EACH ROW CALL mw_hook( 'modelPerson', 'U' )$$

DROP TRIGGER IF EXISTS mw_ad_modelPerson$$
CREATE TRIGGER mw_ad_modelPerson AFTER DELETE ON modelPerson FOR EACH ROW CALL mw_hook( 'modelPerson', 'D' )$$

DROP TRIGGER IF EXISTS mw_ai_noise$$
CREATE TRIGGER mw_ai_noise AFTER INSERT ON noise FOR EACH ROW CALL mw_hook( 'noise', 'I' )$$

DROP TRIGGER IF EXISTS mw_au_noise$$
CREATE TRIGGER mw_au_noise AFTER UPDATE ON noise FOR EACH ROW CALL mw_hook( 'noise', 'U' )$$

DROP TRIGGER IF EXISTS mw_ad_noise$$
CREATE TRIGGER mw_ad_noise AFTER DELETE ON noise FOR EACH ROW CALL mw_hook( 'noise', 'D' )$$

DROP TRIGGER IF EXISTS mw_ai_operationRecord$$
CREATE TRIGGER mw_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL mw_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS mw_au_operationRecord$$
CREATE TRIGGER mw_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL mw_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS mw_ad_operationRecord$$
CREATE TRIGGER mw_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL mw_hook( 'operationRecord', 'D' )$$

DELIMITER ;
