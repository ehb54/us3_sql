-- Test-only hooks for the project save tests. Load into a disposable test database only.
--   ps_obs   one row per row-level write on the project tables, experiment and operationRecord; MyISAM,
--            so the rows survive a rollback. actor is the person the save procedure verified.
--   ps_fail  arms a failure or a pause on the Nth write to a table.
-- Cascaded deletes do not fire triggers, so cascades are checked by comparing state, not by this log.

DROP TABLE IF EXISTS ps_obs;
CREATE TABLE ps_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  sql_login VARCHAR(64) NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS ps_fail;
CREATE TABLE ps_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS ps_hook$$
CREATE PROCEDURE ps_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO ps_obs ( conn_id, sql_login, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), SUBSTRING_INDEX( USER(), '@', 1 ), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE ps_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   ps_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ps injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS ps_ai_project$$
CREATE TRIGGER ps_ai_project AFTER INSERT ON project FOR EACH ROW CALL ps_hook( 'project', 'I' )$$

DROP TRIGGER IF EXISTS ps_au_project$$
CREATE TRIGGER ps_au_project AFTER UPDATE ON project FOR EACH ROW CALL ps_hook( 'project', 'U' )$$

DROP TRIGGER IF EXISTS ps_ad_project$$
CREATE TRIGGER ps_ad_project AFTER DELETE ON project FOR EACH ROW CALL ps_hook( 'project', 'D' )$$

DROP TRIGGER IF EXISTS ps_ai_projectPerson$$
CREATE TRIGGER ps_ai_projectPerson AFTER INSERT ON projectPerson FOR EACH ROW CALL ps_hook( 'projectPerson', 'I' )$$

DROP TRIGGER IF EXISTS ps_au_projectPerson$$
CREATE TRIGGER ps_au_projectPerson AFTER UPDATE ON projectPerson FOR EACH ROW CALL ps_hook( 'projectPerson', 'U' )$$

DROP TRIGGER IF EXISTS ps_ad_projectPerson$$
CREATE TRIGGER ps_ad_projectPerson AFTER DELETE ON projectPerson FOR EACH ROW CALL ps_hook( 'projectPerson', 'D' )$$

DROP TRIGGER IF EXISTS ps_ai_experiment$$
CREATE TRIGGER ps_ai_experiment AFTER INSERT ON experiment FOR EACH ROW CALL ps_hook( 'experiment', 'I' )$$

DROP TRIGGER IF EXISTS ps_au_experiment$$
CREATE TRIGGER ps_au_experiment AFTER UPDATE ON experiment FOR EACH ROW CALL ps_hook( 'experiment', 'U' )$$

DROP TRIGGER IF EXISTS ps_ad_experiment$$
CREATE TRIGGER ps_ad_experiment AFTER DELETE ON experiment FOR EACH ROW CALL ps_hook( 'experiment', 'D' )$$

DROP TRIGGER IF EXISTS ps_ai_operationRecord$$
CREATE TRIGGER ps_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL ps_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS ps_au_operationRecord$$
CREATE TRIGGER ps_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL ps_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS ps_ad_operationRecord$$
CREATE TRIGGER ps_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL ps_hook( 'operationRecord', 'D' )$$

DELIMITER ;
