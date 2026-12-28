-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

DELIMITER $$

-- 1 when the person may read the operation: its operator, an administrator, the run's owner or
-- operator, or a holder of the instrument permit
DROP FUNCTION IF EXISTS optima_operation_visible$$
CREATE FUNCTION optima_operation_visible( p_personID INT, p_instrumentID INT, p_autoflowID INT, p_actorID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA
BEGIN
  IF ( p_personID IS NULL OR us3_gmp_stored_level( p_personID ) IS NULL ) THEN
    RETURN 0;
  END IF;
  RETURN p_personID = p_actorID
         OR COALESCE( us3_person_authority( p_personID ), 0 ) >= 3
         OR ( p_autoflowID IS NOT NULL AND us3_run_authority( p_personID, p_autoflowID ) IS NOT NULL )
         OR EXISTS ( SELECT 1 FROM permits WHERE personID = p_personID AND instrumentID = p_instrumentID );
END$$

-- Why the signed-in person may not import a run's published files, as the desktop importer checks: '' when they
-- may. Sets p_outcome to NOT_FOUND (no run or nothing published), STATUS_CHANGED (the run is not at EDITING) or
-- NOT_PERMITTED (not the run's owner, operator or an administrator). The person is the one signed in, not a
-- declared acting person.
DROP PROCEDURE IF EXISTS optima_import_check$$
CREATE PROCEDURE optima_import_check( p_person INT, p_autoflowID INT, OUT p_outcome VARCHAR(32), OUT p_artifact INT )
  READS SQL DATA
BEGIN
  DECLARE l_status VARCHAR(32) DEFAULT NULL;

  SET p_artifact = NULL;
  SET p_outcome  = 'OK';
  SELECT MAX( status ) INTO l_status FROM autoflow WHERE ID = p_autoflowID;
  IF ( l_status IS NULL ) THEN
    SET p_outcome = 'NOT_FOUND';
    SET @US3_LAST_ERROR = 'no such run';
  ELSEIF ( us3_run_authority( p_person, p_autoflowID ) IS NULL ) THEN
    SET p_outcome = 'NOT_PERMITTED';
    SET @US3_LAST_ERROR = 'MySQL: only the run''s owner, its operator or an administrator may import it';
  ELSEIF ( l_status <> 'EDITING' ) THEN
    SET p_outcome = 'STATUS_CHANGED';
    SET @US3_LAST_ERROR = CONCAT( 'the run is at ', l_status, ', not at the import stage' );
  ELSE
    SELECT MAX( artifactID ) INTO p_artifact FROM optimaArtifact WHERE autoflowID = p_autoflowID;
    IF ( p_artifact IS NULL ) THEN
      SET p_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'nothing was published for the run';
    END IF;
  END IF;
END$$

-- Lists the published files of a run for the desktop importer, signed in with its password or session token:
-- one row per file in the manifest's order (file_name, bytes, sha256, chunks), or one row with the refusal.
-- outcome: OK, NOT_FOUND, STATUS_CHANGED, NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_artifact_files$$
CREATE PROCEDURE optima_artifact_files( p_person_guid CHAR(36),
                                        p_credential  VARCHAR(80),
                                        p_autoflow_id INT )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'NOT_PERMITTED';
  DECLARE l_art     INT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth = @OK AND @US3_ID IS NOT NULL ) THEN
    CALL optima_import_check( @US3_ID, p_autoflow_id, l_outcome, l_art );
  END IF;
  IF ( l_outcome = 'OK' ) THEN
    SELECT 'OK' AS outcome, '' AS error, a.artifactID AS artifact_id, a.manifestSHA256 AS manifest_sha256,
           f.ord, f.fileName AS file_name, f.bytes, f.sha256, f.chunks
    FROM   optimaArtifact a JOIN optimaArtifactFile f ON f.artifactID = a.artifactID
    WHERE  a.artifactID = l_art ORDER BY f.ord;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS artifact_id, NULL AS manifest_sha256, NULL AS ord,
           NULL AS file_name, NULL AS bytes, NULL AS sha256, NULL AS chunks;
  END IF;
END$$

-- Reads one chunk (p_seq from 0) of a published file of a run, authorized as optima_artifact_files.
-- outcome: OK, NOT_FOUND (also for an unknown file or chunk), STATUS_CHANGED, NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_artifact_file_read$$
CREATE PROCEDURE optima_artifact_file_read( p_person_guid CHAR(36),
                                            p_credential  VARCHAR(80),
                                            p_autoflow_id INT,
                                            p_file_name   VARCHAR(255),
                                            p_seq         INT )
  READS SQL DATA
BEGIN
  DECLARE l_auth    INT DEFAULT NULL;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'NOT_PERMITTED';
  DECLARE l_art     INT DEFAULT NULL;

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth = @OK AND @US3_ID IS NOT NULL ) THEN
    CALL optima_import_check( @US3_ID, p_autoflow_id, l_outcome, l_art );
  END IF;
  IF ( l_outcome = 'OK' AND NOT EXISTS ( SELECT 1 FROM optimaArtifactFile f JOIN optimaArtifactChunk c
                                                     ON c.artifactID = f.artifactID AND c.ord = f.ord
                                         WHERE f.artifactID = l_art AND f.fileName = p_file_name AND c.seq = p_seq ) ) THEN
    SET l_outcome = 'NOT_FOUND';
    SET @US3_LAST_ERROR = 'no such file or chunk';
  END IF;
  IF ( l_outcome = 'OK' ) THEN
    SELECT 'OK' AS outcome, '' AS error, f.fileName AS file_name, c.seq, f.chunks, f.bytes, f.sha256, c.chunk
    FROM   optimaArtifactFile f JOIN optimaArtifactChunk c ON c.artifactID = f.artifactID AND c.ord = f.ord
    WHERE  f.artifactID = l_art AND f.fileName = p_file_name AND c.seq = p_seq;
  ELSE
    SELECT l_outcome AS outcome, @US3_LAST_ERROR AS error, NULL AS file_name, NULL AS seq, NULL AS chunks,
           NULL AS bytes, NULL AS sha256, NULL AS chunk;
  END IF;
END$$

-- Reads a published artifact by import identity (p_import_identity), or the newest one of a run (p_autoflow_id).
-- The acting person must be an administrator, the publishing operator, the run's owner or
-- operator, or a holder of the instrument permit. outcome is OK, NOT_FOUND, INVALID_PAYLOAD or NOT_PERMITTED.
DROP PROCEDURE IF EXISTS optima_artifact_get$$
CREATE PROCEDURE optima_artifact_get( p_person_guid     CHAR(36),
                                      p_credential      VARCHAR(80),
                                      p_import_identity VARCHAR(191),
                                      p_autoflow_id     INT )
  READS SQL DATA

main: BEGIN
  DECLARE l_auth  INT DEFAULT NULL;
  DECLARE l_art   INT DEFAULT NULL;
  DECLARE l_instr INT;
  DECLARE l_run   INT;
  DECLARE l_by    INT;
  DECLARE l_outcome VARCHAR(32) DEFAULT 'OK';

  CALL config();
  SET @US3_LAST_ERROR = '';
  SET @US3_ID = NULL;
  SET l_auth = verify_user( p_person_guid, p_credential );
  IF ( l_auth <> @OK OR @US3_ID IS NULL ) THEN
    SET l_outcome = 'NOT_PERMITTED';
  ELSEIF ( ( p_import_identity IS NULL ) = ( p_autoflow_id IS NULL ) ) THEN
    SET l_outcome = 'INVALID_PAYLOAD';
    SET @US3_LAST_ERROR = 'name the import identity or the run';
  ELSE
    IF ( p_import_identity IS NOT NULL ) THEN
      SELECT MAX( artifactID ) INTO l_art FROM optimaArtifact WHERE importIdentity = p_import_identity;
    ELSE
      SELECT MAX( artifactID ) INTO l_art FROM optimaArtifact WHERE autoflowID = p_autoflow_id;
    END IF;
    IF ( l_art IS NULL ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'no artifact was published for it';
    ELSE
      SELECT instrumentID, autoflowID, publishedBy INTO l_instr, l_run, l_by FROM optimaArtifact WHERE artifactID = l_art;
      IF ( optima_operation_visible( us3_gmp_actor(), l_instr, l_run, l_by ) = 0 ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        SET @US3_LAST_ERROR = 'MySQL: the artifact is not one this person may see';
      END IF;
    END IF;
  END IF;

  SELECT l_outcome AS outcome, IF( l_outcome = 'OK', '', @US3_LAST_ERROR ) AS error,
         a.artifactID AS artifact_id, a.importIdentity AS import_identity, a.operationID AS operation_id,
         a.bindingID AS binding_id, a.instrumentID AS instrument_id, a.autoflowID AS autoflow_id,
         a.nativeExperimentID AS native_experiment_id, a.nativeRunID AS native_run_id,
         a.protocolRevision AS protocol_revision, a.inputSHA256 AS input_sha256, a.converterVersion AS converter_version,
         a.manifest, a.manifestSHA256 AS manifest_sha256, a.dataPath AS data_path, a.publishedBy AS published_by,
         a.publishedAt AS published_at
  FROM   ( SELECT 1 AS one ) x
  LEFT JOIN optimaArtifact a ON a.artifactID = l_art AND l_outcome = 'OK';
END$$

DROP TRIGGER IF EXISTS optimaArtifactFile_bu_immutable$$
CREATE TRIGGER optimaArtifactFile_bu_immutable BEFORE UPDATE ON optimaArtifactFile FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaArtifactFile rows are immutable'$$
DROP TRIGGER IF EXISTS optimaArtifactChunk_bu_immutable$$
CREATE TRIGGER optimaArtifactChunk_bu_immutable BEFORE UPDATE ON optimaArtifactChunk FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaArtifactChunk rows are immutable'$$

-- Retention: the published files go when the run is deleted by any path (the desktop's delete procedures and
-- cleanup included). A run moved to history keeps them until its history row is deleted too. The artifact row
-- (manifest and provenance) stays as the record of the publication.
DROP TRIGGER IF EXISTS autoflow_ad_optima_files$$
CREATE TRIGGER autoflow_ad_optima_files AFTER DELETE ON autoflow FOR EACH ROW
BEGIN
  IF ( NOT EXISTS ( SELECT 1 FROM autoflowHistory WHERE ID = OLD.ID ) ) THEN
    DELETE c FROM optimaArtifactChunk c JOIN optimaArtifact a ON a.artifactID = c.artifactID WHERE a.autoflowID = OLD.ID;
    DELETE f FROM optimaArtifactFile f JOIN optimaArtifact a ON a.artifactID = f.artifactID WHERE a.autoflowID = OLD.ID;
  END IF;
END$$
DROP TRIGGER IF EXISTS autoflowHistory_ad_optima_files$$
CREATE TRIGGER autoflowHistory_ad_optima_files AFTER DELETE ON autoflowHistory FOR EACH ROW
BEGIN
  IF ( NOT EXISTS ( SELECT 1 FROM autoflow WHERE ID = OLD.ID ) ) THEN
    DELETE c FROM optimaArtifactChunk c JOIN optimaArtifact a ON a.artifactID = c.artifactID WHERE a.autoflowID = OLD.ID;
    DELETE f FROM optimaArtifactFile f JOIN optimaArtifact a ON a.artifactID = f.artifactID WHERE a.autoflowID = OLD.ID;
  END IF;
END$$

DROP TRIGGER IF EXISTS optimaArtifact_bu_immutable$$
CREATE TRIGGER optimaArtifact_bu_immutable BEFORE UPDATE ON optimaArtifact FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaArtifact rows are immutable'$$
DROP TRIGGER IF EXISTS optimaArtifact_bd_immutable$$
CREATE TRIGGER optimaArtifact_bd_immutable BEFORE DELETE ON optimaArtifact FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaArtifact rows are immutable'$$

DELIMITER ;
