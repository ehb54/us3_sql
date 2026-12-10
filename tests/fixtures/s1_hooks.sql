-- Test-only hooks for the solution save tests. Load into a disposable test database only.
--   s1_obs   one row per row-level write on the solution tables and operationRecord; MyISAM, so the
--            rows survive a rollback. actor is the person the save procedure verified.
--   s1_fail  arms a failure or a pause on the Nth write to a table.
-- Cascaded deletes do not fire triggers, so cascades are checked by comparing state, not by this log.

DROP TABLE IF EXISTS s1_obs;
CREATE TABLE s1_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  sql_login VARCHAR(64) NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS s1_fail;
CREATE TABLE s1_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS s1_hook$$
CREATE PROCEDURE s1_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO s1_obs ( conn_id, sql_login, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), SUBSTRING_INDEX( USER(), '@', 1 ), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE s1_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   s1_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 's1 injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS s1_ai_solution$$
CREATE TRIGGER s1_ai_solution AFTER INSERT ON solution FOR EACH ROW CALL s1_hook( 'solution', 'I' )$$
DROP TRIGGER IF EXISTS s1_au_solution$$
CREATE TRIGGER s1_au_solution AFTER UPDATE ON solution FOR EACH ROW CALL s1_hook( 'solution', 'U' )$$
DROP TRIGGER IF EXISTS s1_ad_solution$$
CREATE TRIGGER s1_ad_solution AFTER DELETE ON solution FOR EACH ROW CALL s1_hook( 'solution', 'D' )$$

DROP TRIGGER IF EXISTS s1_ai_solutionBuffer$$
CREATE TRIGGER s1_ai_solutionBuffer AFTER INSERT ON solutionBuffer FOR EACH ROW CALL s1_hook( 'solutionBuffer', 'I' )$$
DROP TRIGGER IF EXISTS s1_au_solutionBuffer$$
CREATE TRIGGER s1_au_solutionBuffer AFTER UPDATE ON solutionBuffer FOR EACH ROW CALL s1_hook( 'solutionBuffer', 'U' )$$
DROP TRIGGER IF EXISTS s1_ad_solutionBuffer$$
CREATE TRIGGER s1_ad_solutionBuffer AFTER DELETE ON solutionBuffer FOR EACH ROW CALL s1_hook( 'solutionBuffer', 'D' )$$

DROP TRIGGER IF EXISTS s1_ai_solutionAnalyte$$
CREATE TRIGGER s1_ai_solutionAnalyte AFTER INSERT ON solutionAnalyte FOR EACH ROW CALL s1_hook( 'solutionAnalyte', 'I' )$$
DROP TRIGGER IF EXISTS s1_au_solutionAnalyte$$
CREATE TRIGGER s1_au_solutionAnalyte AFTER UPDATE ON solutionAnalyte FOR EACH ROW CALL s1_hook( 'solutionAnalyte', 'U' )$$
DROP TRIGGER IF EXISTS s1_ad_solutionAnalyte$$
CREATE TRIGGER s1_ad_solutionAnalyte AFTER DELETE ON solutionAnalyte FOR EACH ROW CALL s1_hook( 'solutionAnalyte', 'D' )$$

DROP TRIGGER IF EXISTS s1_ai_solutionPerson$$
CREATE TRIGGER s1_ai_solutionPerson AFTER INSERT ON solutionPerson FOR EACH ROW CALL s1_hook( 'solutionPerson', 'I' )$$
DROP TRIGGER IF EXISTS s1_au_solutionPerson$$
CREATE TRIGGER s1_au_solutionPerson AFTER UPDATE ON solutionPerson FOR EACH ROW CALL s1_hook( 'solutionPerson', 'U' )$$
DROP TRIGGER IF EXISTS s1_ad_solutionPerson$$
CREATE TRIGGER s1_ad_solutionPerson AFTER DELETE ON solutionPerson FOR EACH ROW CALL s1_hook( 'solutionPerson', 'D' )$$

DROP TRIGGER IF EXISTS s1_ai_operationRecord$$
CREATE TRIGGER s1_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL s1_hook( 'operationRecord', 'I' )$$
DROP TRIGGER IF EXISTS s1_au_operationRecord$$
CREATE TRIGGER s1_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL s1_hook( 'operationRecord', 'U' )$$
DROP TRIGGER IF EXISTS s1_ad_operationRecord$$
CREATE TRIGGER s1_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL s1_hook( 'operationRecord', 'D' )$$

DELIMITER ;
