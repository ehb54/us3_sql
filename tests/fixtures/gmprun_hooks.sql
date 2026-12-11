-- Test-only hooks for the GMP run tests. Load into a disposable test database only.
--   gr_obs   one row per row-level write on the run tables and operationRecord; MyISAM, so the rows survive a rollback.
--   gr_fail  arms a failure or a pause on the Nth write to a table.

DROP TABLE IF EXISTS gr_obs;
CREATE TABLE gr_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(40) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS gr_fail;
CREATE TABLE gr_fail (
  tbl     VARCHAR(40) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS gr_hook$$
CREATE PROCEDURE gr_hook( p_tbl VARCHAR(40), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO gr_obs ( conn_id, stage, tbl, op ) VALUES ( CONNECTION_ID(), @gr_stage, p_tbl, p_op );

  UPDATE gr_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   gr_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'gr injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS gr_ai_autoflow$$
CREATE TRIGGER gr_ai_autoflow AFTER INSERT ON autoflow FOR EACH ROW CALL gr_hook( 'autoflow', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflow$$
CREATE TRIGGER gr_au_autoflow AFTER UPDATE ON autoflow FOR EACH ROW CALL gr_hook( 'autoflow', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflow$$
CREATE TRIGGER gr_ad_autoflow AFTER DELETE ON autoflow FOR EACH ROW CALL gr_hook( 'autoflow', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowStages$$
CREATE TRIGGER gr_ai_autoflowStages AFTER INSERT ON autoflowStages FOR EACH ROW CALL gr_hook( 'autoflowStages', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowStages$$
CREATE TRIGGER gr_au_autoflowStages AFTER UPDATE ON autoflowStages FOR EACH ROW CALL gr_hook( 'autoflowStages', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowStages$$
CREATE TRIGGER gr_ad_autoflowStages AFTER DELETE ON autoflowStages FOR EACH ROW CALL gr_hook( 'autoflowStages', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowGMPReportEsign$$
CREATE TRIGGER gr_ai_autoflowGMPReportEsign AFTER INSERT ON autoflowGMPReportEsign FOR EACH ROW CALL gr_hook( 'autoflowGMPReportEsign', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowGMPReportEsign$$
CREATE TRIGGER gr_au_autoflowGMPReportEsign AFTER UPDATE ON autoflowGMPReportEsign FOR EACH ROW CALL gr_hook( 'autoflowGMPReportEsign', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowGMPReportEsign$$
CREATE TRIGGER gr_ad_autoflowGMPReportEsign AFTER DELETE ON autoflowGMPReportEsign FOR EACH ROW CALL gr_hook( 'autoflowGMPReportEsign', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowStatus$$
CREATE TRIGGER gr_ai_autoflowStatus AFTER INSERT ON autoflowStatus FOR EACH ROW CALL gr_hook( 'autoflowStatus', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowStatus$$
CREATE TRIGGER gr_au_autoflowStatus AFTER UPDATE ON autoflowStatus FOR EACH ROW CALL gr_hook( 'autoflowStatus', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowStatus$$
CREATE TRIGGER gr_ad_autoflowStatus AFTER DELETE ON autoflowStatus FOR EACH ROW CALL gr_hook( 'autoflowStatus', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowAnalysisABDE$$
CREATE TRIGGER gr_ai_autoflowAnalysisABDE AFTER INSERT ON autoflowAnalysisABDE FOR EACH ROW CALL gr_hook( 'autoflowAnalysisABDE', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowAnalysisABDE$$
CREATE TRIGGER gr_au_autoflowAnalysisABDE AFTER UPDATE ON autoflowAnalysisABDE FOR EACH ROW CALL gr_hook( 'autoflowAnalysisABDE', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowAnalysisABDE$$
CREATE TRIGGER gr_ad_autoflowAnalysisABDE AFTER DELETE ON autoflowAnalysisABDE FOR EACH ROW CALL gr_hook( 'autoflowAnalysisABDE', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowAnalysisABDEStages$$
CREATE TRIGGER gr_ai_autoflowAnalysisABDEStages AFTER INSERT ON autoflowAnalysisABDEStages FOR EACH ROW CALL gr_hook( 'autoflowAnalysisABDEStages', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowAnalysisABDEStages$$
CREATE TRIGGER gr_au_autoflowAnalysisABDEStages AFTER UPDATE ON autoflowAnalysisABDEStages FOR EACH ROW CALL gr_hook( 'autoflowAnalysisABDEStages', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowAnalysisABDEStages$$
CREATE TRIGGER gr_ad_autoflowAnalysisABDEStages AFTER DELETE ON autoflowAnalysisABDEStages FOR EACH ROW CALL gr_hook( 'autoflowAnalysisABDEStages', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowAnalysisVelMwl$$
CREATE TRIGGER gr_ai_autoflowAnalysisVelMwl AFTER INSERT ON autoflowAnalysisVelMwl FOR EACH ROW CALL gr_hook( 'autoflowAnalysisVelMwl', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowAnalysisVelMwl$$
CREATE TRIGGER gr_au_autoflowAnalysisVelMwl AFTER UPDATE ON autoflowAnalysisVelMwl FOR EACH ROW CALL gr_hook( 'autoflowAnalysisVelMwl', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowAnalysisVelMwl$$
CREATE TRIGGER gr_ad_autoflowAnalysisVelMwl AFTER DELETE ON autoflowAnalysisVelMwl FOR EACH ROW CALL gr_hook( 'autoflowAnalysisVelMwl', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowAnalysisVelMwlStages$$
CREATE TRIGGER gr_ai_autoflowAnalysisVelMwlStages AFTER INSERT ON autoflowAnalysisVelMwlStages FOR EACH ROW CALL gr_hook( 'autoflowAnalysisVelMwlStages', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowAnalysisVelMwlStages$$
CREATE TRIGGER gr_au_autoflowAnalysisVelMwlStages AFTER UPDATE ON autoflowAnalysisVelMwlStages FOR EACH ROW CALL gr_hook( 'autoflowAnalysisVelMwlStages', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowAnalysisVelMwlStages$$
CREATE TRIGGER gr_ad_autoflowAnalysisVelMwlStages AFTER DELETE ON autoflowAnalysisVelMwlStages FOR EACH ROW CALL gr_hook( 'autoflowAnalysisVelMwlStages', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowHistory$$
CREATE TRIGGER gr_ai_autoflowHistory AFTER INSERT ON autoflowHistory FOR EACH ROW CALL gr_hook( 'autoflowHistory', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowHistory$$
CREATE TRIGGER gr_au_autoflowHistory AFTER UPDATE ON autoflowHistory FOR EACH ROW CALL gr_hook( 'autoflowHistory', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowHistory$$
CREATE TRIGGER gr_ad_autoflowHistory AFTER DELETE ON autoflowHistory FOR EACH ROW CALL gr_hook( 'autoflowHistory', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_operationRecord$$
CREATE TRIGGER gr_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL gr_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_operationRecord$$
CREATE TRIGGER gr_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL gr_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_operationRecord$$
CREATE TRIGGER gr_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL gr_hook( 'operationRecord', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowReport$$
CREATE TRIGGER gr_ai_autoflowReport AFTER INSERT ON autoflowReport FOR EACH ROW CALL gr_hook( 'autoflowReport', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowReport$$
CREATE TRIGGER gr_au_autoflowReport AFTER UPDATE ON autoflowReport FOR EACH ROW CALL gr_hook( 'autoflowReport', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowReport$$
CREATE TRIGGER gr_ad_autoflowReport AFTER DELETE ON autoflowReport FOR EACH ROW CALL gr_hook( 'autoflowReport', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowReportRunState$$
CREATE TRIGGER gr_ai_autoflowReportRunState AFTER INSERT ON autoflowReportRunState FOR EACH ROW CALL gr_hook( 'autoflowReportRunState', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowReportRunState$$
CREATE TRIGGER gr_au_autoflowReportRunState AFTER UPDATE ON autoflowReportRunState FOR EACH ROW CALL gr_hook( 'autoflowReportRunState', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowReportRunState$$
CREATE TRIGGER gr_ad_autoflowReportRunState AFTER DELETE ON autoflowReportRunState FOR EACH ROW CALL gr_hook( 'autoflowReportRunState', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowAnalysis$$
CREATE TRIGGER gr_ai_autoflowAnalysis AFTER INSERT ON autoflowAnalysis FOR EACH ROW CALL gr_hook( 'autoflowAnalysis', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowAnalysis$$
CREATE TRIGGER gr_au_autoflowAnalysis AFTER UPDATE ON autoflowAnalysis FOR EACH ROW CALL gr_hook( 'autoflowAnalysis', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowAnalysis$$
CREATE TRIGGER gr_ad_autoflowAnalysis AFTER DELETE ON autoflowAnalysis FOR EACH ROW CALL gr_hook( 'autoflowAnalysis', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowIntensity$$
CREATE TRIGGER gr_ai_autoflowIntensity AFTER INSERT ON autoflowIntensity FOR EACH ROW CALL gr_hook( 'autoflowIntensity', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowIntensity$$
CREATE TRIGGER gr_au_autoflowIntensity AFTER UPDATE ON autoflowIntensity FOR EACH ROW CALL gr_hook( 'autoflowIntensity', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowIntensity$$
CREATE TRIGGER gr_ad_autoflowIntensity AFTER DELETE ON autoflowIntensity FOR EACH ROW CALL gr_hook( 'autoflowIntensity', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowFailed$$
CREATE TRIGGER gr_ai_autoflowFailed AFTER INSERT ON autoflowFailed FOR EACH ROW CALL gr_hook( 'autoflowFailed', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowFailed$$
CREATE TRIGGER gr_au_autoflowFailed AFTER UPDATE ON autoflowFailed FOR EACH ROW CALL gr_hook( 'autoflowFailed', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowFailed$$
CREATE TRIGGER gr_ad_autoflowFailed AFTER DELETE ON autoflowFailed FOR EACH ROW CALL gr_hook( 'autoflowFailed', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowAnalysisHistory$$
CREATE TRIGGER gr_ai_autoflowAnalysisHistory AFTER INSERT ON autoflowAnalysisHistory FOR EACH ROW CALL gr_hook( 'autoflowAnalysisHistory', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowAnalysisHistory$$
CREATE TRIGGER gr_au_autoflowAnalysisHistory AFTER UPDATE ON autoflowAnalysisHistory FOR EACH ROW CALL gr_hook( 'autoflowAnalysisHistory', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowAnalysisHistory$$
CREATE TRIGGER gr_ad_autoflowAnalysisHistory AFTER DELETE ON autoflowAnalysisHistory FOR EACH ROW CALL gr_hook( 'autoflowAnalysisHistory', 'D' )$$

DROP TRIGGER IF EXISTS gr_ai_autoflowModelsLink$$
CREATE TRIGGER gr_ai_autoflowModelsLink AFTER INSERT ON autoflowModelsLink FOR EACH ROW CALL gr_hook( 'autoflowModelsLink', 'I' )$$

DROP TRIGGER IF EXISTS gr_au_autoflowModelsLink$$
CREATE TRIGGER gr_au_autoflowModelsLink AFTER UPDATE ON autoflowModelsLink FOR EACH ROW CALL gr_hook( 'autoflowModelsLink', 'U' )$$

DROP TRIGGER IF EXISTS gr_ad_autoflowModelsLink$$
CREATE TRIGGER gr_ad_autoflowModelsLink AFTER DELETE ON autoflowModelsLink FOR EACH ROW CALL gr_hook( 'autoflowModelsLink', 'D' )$$

DELIMITER ;
