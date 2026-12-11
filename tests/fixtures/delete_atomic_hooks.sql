-- Test-only hooks for the atomic delete tests. Load into a disposable test database only.
--   da_obs   one row per row-level write on the tables a delete touches; MyISAM, so the rows survive a rollback
--   da_fail  arms a failure or a pause on the Nth write to a table

DROP TABLE IF EXISTS da_obs;
CREATE TABLE da_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS da_fail;
CREATE TABLE da_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS da_hook$$
CREATE PROCEDURE da_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO da_obs ( conn_id, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE da_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   da_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'da injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS da_ai_buffer$$
CREATE TRIGGER da_ai_buffer AFTER INSERT ON buffer FOR EACH ROW CALL da_hook( 'buffer', 'I' )$$

DROP TRIGGER IF EXISTS da_au_buffer$$
CREATE TRIGGER da_au_buffer AFTER UPDATE ON buffer FOR EACH ROW CALL da_hook( 'buffer', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_buffer$$
CREATE TRIGGER da_ad_buffer AFTER DELETE ON buffer FOR EACH ROW CALL da_hook( 'buffer', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_bufferPerson$$
CREATE TRIGGER da_ai_bufferPerson AFTER INSERT ON bufferPerson FOR EACH ROW CALL da_hook( 'bufferPerson', 'I' )$$

DROP TRIGGER IF EXISTS da_au_bufferPerson$$
CREATE TRIGGER da_au_bufferPerson AFTER UPDATE ON bufferPerson FOR EACH ROW CALL da_hook( 'bufferPerson', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_bufferPerson$$
CREATE TRIGGER da_ad_bufferPerson AFTER DELETE ON bufferPerson FOR EACH ROW CALL da_hook( 'bufferPerson', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_bufferLink$$
CREATE TRIGGER da_ai_bufferLink AFTER INSERT ON bufferLink FOR EACH ROW CALL da_hook( 'bufferLink', 'I' )$$

DROP TRIGGER IF EXISTS da_au_bufferLink$$
CREATE TRIGGER da_au_bufferLink AFTER UPDATE ON bufferLink FOR EACH ROW CALL da_hook( 'bufferLink', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_bufferLink$$
CREATE TRIGGER da_ad_bufferLink AFTER DELETE ON bufferLink FOR EACH ROW CALL da_hook( 'bufferLink', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_analyte$$
CREATE TRIGGER da_ai_analyte AFTER INSERT ON analyte FOR EACH ROW CALL da_hook( 'analyte', 'I' )$$

DROP TRIGGER IF EXISTS da_au_analyte$$
CREATE TRIGGER da_au_analyte AFTER UPDATE ON analyte FOR EACH ROW CALL da_hook( 'analyte', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_analyte$$
CREATE TRIGGER da_ad_analyte AFTER DELETE ON analyte FOR EACH ROW CALL da_hook( 'analyte', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_analytePerson$$
CREATE TRIGGER da_ai_analytePerson AFTER INSERT ON analytePerson FOR EACH ROW CALL da_hook( 'analytePerson', 'I' )$$

DROP TRIGGER IF EXISTS da_au_analytePerson$$
CREATE TRIGGER da_au_analytePerson AFTER UPDATE ON analytePerson FOR EACH ROW CALL da_hook( 'analytePerson', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_analytePerson$$
CREATE TRIGGER da_ad_analytePerson AFTER DELETE ON analytePerson FOR EACH ROW CALL da_hook( 'analytePerson', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_solution$$
CREATE TRIGGER da_ai_solution AFTER INSERT ON solution FOR EACH ROW CALL da_hook( 'solution', 'I' )$$

DROP TRIGGER IF EXISTS da_au_solution$$
CREATE TRIGGER da_au_solution AFTER UPDATE ON solution FOR EACH ROW CALL da_hook( 'solution', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_solution$$
CREATE TRIGGER da_ad_solution AFTER DELETE ON solution FOR EACH ROW CALL da_hook( 'solution', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_solutionBuffer$$
CREATE TRIGGER da_ai_solutionBuffer AFTER INSERT ON solutionBuffer FOR EACH ROW CALL da_hook( 'solutionBuffer', 'I' )$$

DROP TRIGGER IF EXISTS da_au_solutionBuffer$$
CREATE TRIGGER da_au_solutionBuffer AFTER UPDATE ON solutionBuffer FOR EACH ROW CALL da_hook( 'solutionBuffer', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_solutionBuffer$$
CREATE TRIGGER da_ad_solutionBuffer AFTER DELETE ON solutionBuffer FOR EACH ROW CALL da_hook( 'solutionBuffer', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_solutionAnalyte$$
CREATE TRIGGER da_ai_solutionAnalyte AFTER INSERT ON solutionAnalyte FOR EACH ROW CALL da_hook( 'solutionAnalyte', 'I' )$$

DROP TRIGGER IF EXISTS da_au_solutionAnalyte$$
CREATE TRIGGER da_au_solutionAnalyte AFTER UPDATE ON solutionAnalyte FOR EACH ROW CALL da_hook( 'solutionAnalyte', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_solutionAnalyte$$
CREATE TRIGGER da_ad_solutionAnalyte AFTER DELETE ON solutionAnalyte FOR EACH ROW CALL da_hook( 'solutionAnalyte', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_solutionPerson$$
CREATE TRIGGER da_ai_solutionPerson AFTER INSERT ON solutionPerson FOR EACH ROW CALL da_hook( 'solutionPerson', 'I' )$$

DROP TRIGGER IF EXISTS da_au_solutionPerson$$
CREATE TRIGGER da_au_solutionPerson AFTER UPDATE ON solutionPerson FOR EACH ROW CALL da_hook( 'solutionPerson', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_solutionPerson$$
CREATE TRIGGER da_ad_solutionPerson AFTER DELETE ON solutionPerson FOR EACH ROW CALL da_hook( 'solutionPerson', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_extinctionProfile$$
CREATE TRIGGER da_ai_extinctionProfile AFTER INSERT ON extinctionProfile FOR EACH ROW CALL da_hook( 'extinctionProfile', 'I' )$$

DROP TRIGGER IF EXISTS da_au_extinctionProfile$$
CREATE TRIGGER da_au_extinctionProfile AFTER UPDATE ON extinctionProfile FOR EACH ROW CALL da_hook( 'extinctionProfile', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_extinctionProfile$$
CREATE TRIGGER da_ad_extinctionProfile AFTER DELETE ON extinctionProfile FOR EACH ROW CALL da_hook( 'extinctionProfile', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_spectrum$$
CREATE TRIGGER da_ai_spectrum AFTER INSERT ON spectrum FOR EACH ROW CALL da_hook( 'spectrum', 'I' )$$

DROP TRIGGER IF EXISTS da_au_spectrum$$
CREATE TRIGGER da_au_spectrum AFTER UPDATE ON spectrum FOR EACH ROW CALL da_hook( 'spectrum', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_spectrum$$
CREATE TRIGGER da_ad_spectrum AFTER DELETE ON spectrum FOR EACH ROW CALL da_hook( 'spectrum', 'D' )$$

DROP TRIGGER IF EXISTS da_ai_operationRecord$$
CREATE TRIGGER da_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL da_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS da_au_operationRecord$$
CREATE TRIGGER da_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL da_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS da_ad_operationRecord$$
CREATE TRIGGER da_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL da_hook( 'operationRecord', 'D' )$$

DELIMITER ;
