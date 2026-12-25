-- Test-only hooks for the run protocol write tests; load into a disposable database only.
-- pw_obs logs each row-level write (MyISAM, so it survives a rollback); pw_fail arms a failure or pause on the Nth write to a table.

DROP TABLE IF EXISTS pw_obs;
CREATE TABLE pw_obs (
  seq       BIGINT      NOT NULL AUTO_INCREMENT,
  conn_id   BIGINT      NOT NULL,
  actor     INT         NULL,
  stage     VARCHAR(32) NULL,
  tbl       VARCHAR(32) NOT NULL,
  op        CHAR(1)     NOT NULL,
  PRIMARY KEY ( seq ) ) ENGINE = MyISAM;

DROP TABLE IF EXISTS pw_fail;
CREATE TABLE pw_fail (
  tbl     VARCHAR(32) NOT NULL,
  n       INT         NOT NULL,
  seen    INT         NOT NULL DEFAULT 0,
  action  VARCHAR(8)  NOT NULL DEFAULT 'signal',
  sleep_s INT         NOT NULL DEFAULT 0 ) ENGINE = MyISAM;

DELIMITER $$

DROP PROCEDURE IF EXISTS pw_hook$$
CREATE PROCEDURE pw_hook( p_tbl VARCHAR(32), p_op CHAR(1) )
BEGIN
  DECLARE l_hits   INT DEFAULT 0;
  DECLARE l_action VARCHAR(8);
  DECLARE l_sleep  INT;

  INSERT INTO pw_obs ( conn_id, actor, stage, tbl, op )
  VALUES ( CONNECTION_ID(), @s1_verified_actor, @s1_stage, p_tbl, p_op );

  UPDATE pw_fail SET seen = seen + 1 WHERE tbl = p_tbl;
  SELECT COUNT(*), MAX( action ), MAX( sleep_s ) INTO l_hits, l_action, l_sleep
  FROM   pw_fail WHERE tbl = p_tbl AND seen = n;
  IF ( l_hits > 0 ) THEN
    IF ( l_action = 'sleep' ) THEN
      DO SLEEP( l_sleep );
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'da injected failure';
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS pw_ai_protocol$$
CREATE TRIGGER pw_ai_protocol AFTER INSERT ON protocol FOR EACH ROW CALL pw_hook( 'protocol', 'I' )$$

DROP TRIGGER IF EXISTS pw_au_protocol$$
CREATE TRIGGER pw_au_protocol AFTER UPDATE ON protocol FOR EACH ROW CALL pw_hook( 'protocol', 'U' )$$

DROP TRIGGER IF EXISTS pw_ad_protocol$$
CREATE TRIGGER pw_ad_protocol AFTER DELETE ON protocol FOR EACH ROW CALL pw_hook( 'protocol', 'D' )$$

DROP TRIGGER IF EXISTS pw_ai_protocolPerson$$
CREATE TRIGGER pw_ai_protocolPerson AFTER INSERT ON protocolPerson FOR EACH ROW CALL pw_hook( 'protocolPerson', 'I' )$$

DROP TRIGGER IF EXISTS pw_au_protocolPerson$$
CREATE TRIGGER pw_au_protocolPerson AFTER UPDATE ON protocolPerson FOR EACH ROW CALL pw_hook( 'protocolPerson', 'U' )$$

DROP TRIGGER IF EXISTS pw_ad_protocolPerson$$
CREATE TRIGGER pw_ad_protocolPerson AFTER DELETE ON protocolPerson FOR EACH ROW CALL pw_hook( 'protocolPerson', 'D' )$$

DROP TRIGGER IF EXISTS pw_ai_protocolAprofile$$
CREATE TRIGGER pw_ai_protocolAprofile AFTER INSERT ON protocolAprofile FOR EACH ROW CALL pw_hook( 'protocolAprofile', 'I' )$$

DROP TRIGGER IF EXISTS pw_au_protocolAprofile$$
CREATE TRIGGER pw_au_protocolAprofile AFTER UPDATE ON protocolAprofile FOR EACH ROW CALL pw_hook( 'protocolAprofile', 'U' )$$

DROP TRIGGER IF EXISTS pw_ad_protocolAprofile$$
CREATE TRIGGER pw_ad_protocolAprofile AFTER DELETE ON protocolAprofile FOR EACH ROW CALL pw_hook( 'protocolAprofile', 'D' )$$

DROP TRIGGER IF EXISTS pw_ai_analysisprofile$$
CREATE TRIGGER pw_ai_analysisprofile AFTER INSERT ON analysisprofile FOR EACH ROW CALL pw_hook( 'analysisprofile', 'I' )$$

DROP TRIGGER IF EXISTS pw_au_analysisprofile$$
CREATE TRIGGER pw_au_analysisprofile AFTER UPDATE ON analysisprofile FOR EACH ROW CALL pw_hook( 'analysisprofile', 'U' )$$

DROP TRIGGER IF EXISTS pw_ad_analysisprofile$$
CREATE TRIGGER pw_ad_analysisprofile AFTER DELETE ON analysisprofile FOR EACH ROW CALL pw_hook( 'analysisprofile', 'D' )$$

DROP TRIGGER IF EXISTS pw_ai_autoflowReport$$
CREATE TRIGGER pw_ai_autoflowReport AFTER INSERT ON autoflowReport FOR EACH ROW CALL pw_hook( 'autoflowReport', 'I' )$$

DROP TRIGGER IF EXISTS pw_au_autoflowReport$$
CREATE TRIGGER pw_au_autoflowReport AFTER UPDATE ON autoflowReport FOR EACH ROW CALL pw_hook( 'autoflowReport', 'U' )$$

DROP TRIGGER IF EXISTS pw_ad_autoflowReport$$
CREATE TRIGGER pw_ad_autoflowReport AFTER DELETE ON autoflowReport FOR EACH ROW CALL pw_hook( 'autoflowReport', 'D' )$$

DROP TRIGGER IF EXISTS pw_ai_autoflowReportItem$$
CREATE TRIGGER pw_ai_autoflowReportItem AFTER INSERT ON autoflowReportItem FOR EACH ROW CALL pw_hook( 'autoflowReportItem', 'I' )$$

DROP TRIGGER IF EXISTS pw_au_autoflowReportItem$$
CREATE TRIGGER pw_au_autoflowReportItem AFTER UPDATE ON autoflowReportItem FOR EACH ROW CALL pw_hook( 'autoflowReportItem', 'U' )$$

DROP TRIGGER IF EXISTS pw_ad_autoflowReportItem$$
CREATE TRIGGER pw_ad_autoflowReportItem AFTER DELETE ON autoflowReportItem FOR EACH ROW CALL pw_hook( 'autoflowReportItem', 'D' )$$

DROP TRIGGER IF EXISTS pw_ai_operationRecord$$
CREATE TRIGGER pw_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL pw_hook( 'operationRecord', 'I' )$$

DROP TRIGGER IF EXISTS pw_au_operationRecord$$
CREATE TRIGGER pw_au_operationRecord AFTER UPDATE ON operationRecord FOR EACH ROW CALL pw_hook( 'operationRecord', 'U' )$$

DROP TRIGGER IF EXISTS pw_ad_operationRecord$$
CREATE TRIGGER pw_ad_operationRecord AFTER DELETE ON operationRecord FOR EACH ROW CALL pw_hook( 'operationRecord', 'D' )$$

DELIMITER ;
