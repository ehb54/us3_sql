-- Optima acquisition plugin tables in each LIMS instance database: operations, reviewed submission input,
-- run bindings, connection observations, command outcomes and published artifacts.
-- The one definition: us3.sql and the upgrade migration both load this file.
-- CREATE TABLE IF NOT EXISTS and DROP TRIGGER IF EXISTS only, so it is safe to run against a live database.
-- Times are UTC from claim_clock_utc(). An operation's ID, kind, actor and request digest are its operationRecord row.
-- Rows are written only by us3_optima_procs.sql. No procedure deletes a row, so operation history is kept.
-- These tables and their trigger takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- The people who are the plugin's service accounts (the connector's sign-in). Written by provisioning only.
CREATE TABLE IF NOT EXISTS optimaServiceAccount (
  personID INT(11)  NOT NULL,
  addedAt  DATETIME NOT NULL,
  PRIMARY KEY (personID) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- Plugin settings by name, written by provisioning: handoff_max_attempts (claims of one handoff before it is
-- finished FAILED, default 5).
CREATE TABLE IF NOT EXISTS optimaSetting (
  name  VARCHAR(64)  NOT NULL,
  value VARCHAR(255) NOT NULL,
  PRIMARY KEY (name) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- One requested operation and its durable work state. A worker holds an operation through an expiring lease.
-- leaseGeneration rises with every claim and fences out a worker whose lease was taken over. confirmMethod is how
-- the operator's identity was confirmed for a stop or skip. auditStatusID is the autoflowStatus row of its audit record.
-- nativeIDs is a submission's checkpoint of the instrument rows it inserted (experiment_id, marker, others).
CREATE TABLE IF NOT EXISTS optimaOperation (
  operationID     CHAR(36)    NOT NULL,
  kind            ENUM('submit','stop','skip','handoff') NOT NULL DEFAULT 'submit',
  instrumentID    INT(11)     NOT NULL,
  autoflowID      INT(11)     NULL,
  expectedRunID   INT(11)     NULL,
  expectedStage   INT(11)     NULL,
  actorID         INT(11)     NOT NULL,
  reason          TEXT NULL,
  confirmMethod   ENUM('password','pam','none') NULL,
  state           ENUM('PENDING','DISPATCHED','DONE','FAILED','UNCERTAIN','REFUSED') NOT NULL DEFAULT 'PENDING',
  outcome         VARCHAR(32) NULL,
  evidence        LONGTEXT NULL,
  auditStatusID   INT(11)     NULL,
  nativeIDs       LONGTEXT NULL,
  leaseOwner      CHAR(36)    NULL,
  leaseGeneration INT(11)     NOT NULL DEFAULT 0,
  leaseExpiresAt  DATETIME    NULL,
  attempts        INT(11)     NOT NULL DEFAULT 0,
  createdAt       DATETIME    NOT NULL,
  dispatchedAt    DATETIME    NULL,
  completedAt     DATETIME    NULL,
  updatedAt       DATETIME    NOT NULL,
  PRIMARY KEY (operationID),
  KEY optimaOperation_state (state, leaseExpiresAt),
  KEY optimaOperation_instrument (instrumentID, kind, state),
  KEY optimaOperation_autoflow (autoflowID) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- The submission input as the operator reviewed it. Written once with its submit operation, never changed.
CREATE TABLE IF NOT EXISTS optimaReviewedInput (
  inputID          INT(11)         NOT NULL AUTO_INCREMENT,
  operationID      CHAR(36)        NOT NULL,
  protocolID       INT(11)         NOT NULL,
  protocolGUID     CHAR(36)        NOT NULL,
  protocolRevision BIGINT UNSIGNED NOT NULL,
  inputSHA256      CHAR(64)        NOT NULL,
  input            LONGBLOB        NOT NULL,
  createdAt        DATETIME        NOT NULL,
  PRIMARY KEY (inputID),
  UNIQUE KEY optimaReviewedInput_operation (operationID) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- The native experiment and runs a workflow (autoflow row) is bound to. An experiment may have several runs,
-- each bound once. A row with no run waits for the instrument to start. selected is 1 on the one run the
-- workflow follows and imports, NULL on every other row.
CREATE TABLE IF NOT EXISTS optimaRunBinding (
  bindingID          INT(11)         NOT NULL AUTO_INCREMENT,
  autoflowID         INT(11)         NOT NULL,
  operationID        CHAR(36)        NOT NULL,
  inputID            INT(11)         NOT NULL,
  instrumentID       INT(11)         NOT NULL,
  protocolRevision   BIGINT UNSIGNED NOT NULL,
  inputSHA256        CHAR(64)        NOT NULL,
  nativeExperimentID INT(11)         NOT NULL,
  nativeRunID        INT(11)         NULL,
  selected           TINYINT(1)      NULL,
  boundBy            INT(11)         NOT NULL,
  boundAt            DATETIME        NOT NULL,
  selectedAt         DATETIME        NULL,
  selectedBy         INT(11)         NULL,
  selectReason       VARCHAR(500)    NULL,
  selectEvidence     LONGTEXT        NULL,
  PRIMARY KEY (bindingID),
  UNIQUE KEY optimaRunBinding_native (instrumentID, nativeExperimentID, nativeRunID),
  UNIQUE KEY optimaRunBinding_selected (autoflowID, selected),
  KEY optimaRunBinding_operation (operationID) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- The last attempt and last success of each connection, per instrument (nativeRunID 0) or run.
-- degradedReason is set while the last attempt failed. snapshot is the last successful observation.
CREATE TABLE IF NOT EXISTS optimaObservation (
  instrumentID   INT(11)  NOT NULL,
  nativeRunID    INT(11)  NOT NULL DEFAULT 0,
  channel        ENUM('db','tls') NOT NULL DEFAULT 'db',
  lastAttemptAt  DATETIME NOT NULL,
  lastSuccessAt  DATETIME NULL,
  degradedSince  DATETIME NULL,
  degradedReason VARCHAR(500) NULL,
  snapshot       LONGTEXT NULL,
  PRIMARY KEY (instrumentID, nativeRunID, channel) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- What is known of a stop or skip command, kept apart: requested (marked before sending), what the transport
-- reported, and what was independently observed afterwards. uncertain is 1 when it cannot be established.
CREATE TABLE IF NOT EXISTS optimaCommandOutcome (
  operationID      CHAR(36)    NOT NULL,
  command          ENUM('stop','skip') NOT NULL DEFAULT 'stop',
  instrumentID     INT(11)     NOT NULL,
  autoflowID       INT(11)     NOT NULL,
  nativeRunID      INT(11)     NOT NULL,
  expectedStage    INT(11)     NOT NULL,
  requestedBy      INT(11)     NOT NULL,
  requestedAt      DATETIME    NOT NULL,
  transport        ENUM('DELIVERED','NOT_DELIVERED','UNCERTAIN') NULL,
  transportAt      DATETIME    NULL,
  transportNote    VARCHAR(500) NULL,
  observed         ENUM('APPLIED','NOT_APPLIED','INDETERMINATE') NULL,
  observedAt       DATETIME    NULL,
  observedEvidence LONGTEXT NULL,
  uncertain        TINYINT(1)  NOT NULL DEFAULT 0,
  PRIMARY KEY (operationID),
  KEY optimaCommandOutcome_run (autoflowID) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- A published acquisition: the manifest of the complete data set and its provenance. importIdentity names the
-- native acquisition, so it is published once. Written with the workflow advance, never changed.
CREATE TABLE IF NOT EXISTS optimaArtifact (
  artifactID         INT(11)         NOT NULL AUTO_INCREMENT,
  importIdentity     VARCHAR(191)    NOT NULL,
  operationID        CHAR(36)        NOT NULL,
  bindingID          INT(11)         NOT NULL,
  instrumentID       INT(11)         NOT NULL,
  autoflowID         INT(11)         NOT NULL,
  nativeExperimentID INT(11)         NOT NULL,
  nativeRunID        INT(11)         NOT NULL,
  protocolRevision   BIGINT UNSIGNED NOT NULL,
  inputSHA256        CHAR(64)        NOT NULL,
  converterVersion   VARCHAR(100)    NOT NULL,
  manifest           LONGBLOB        NOT NULL,
  manifestSHA256     CHAR(64)        NOT NULL,
  dataPath           VARCHAR(300)    NOT NULL,
  publishedBy        INT(11)         NOT NULL,
  publishedAt        DATETIME        NOT NULL,
  PRIMARY KEY (artifactID),
  UNIQUE KEY optimaArtifact_identity (importIdentity),
  UNIQUE KEY optimaArtifact_operation (operationID),
  KEY optimaArtifact_run (autoflowID) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- The files of a published artifact, in the manifest's order. The desktop importer reads them through the
-- database. Content is kept in chunks of at most 4 MiB (optimaArtifactChunk), so no value or row exceeds the
-- default 16 MiB max_allowed_packet whatever the file size. Removed with the run (triggers below).
CREATE TABLE IF NOT EXISTS optimaArtifactFile (
  artifactID INT(11)      NOT NULL,
  ord        INT(11)      NOT NULL,
  fileName   VARCHAR(255) NOT NULL,
  bytes      BIGINT       NOT NULL,
  sha256     CHAR(64)     NOT NULL,
  chunks     INT(11)      NOT NULL,
  PRIMARY KEY (artifactID, ord),
  UNIQUE KEY optimaArtifactFile_name (artifactID, fileName) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS optimaArtifactChunk (
  artifactID INT(11)    NOT NULL,
  ord        INT(11)    NOT NULL,
  seq        INT(11)    NOT NULL,
  chunk      MEDIUMBLOB NOT NULL,
  PRIMARY KEY (artifactID, ord, seq) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

-- File chunks a handoff worker has uploaded and not yet published, per lease generation. Publication moves
-- them into optimaArtifactChunk. Rows of another generation or an ended operation are discarded.
CREATE TABLE IF NOT EXISTS optimaArtifactUpload (
  operationID CHAR(36)     NOT NULL,
  generation  INT(11)      NOT NULL,
  fileName    VARCHAR(255) NOT NULL,
  seq         INT(11)      NOT NULL,
  chunk       MEDIUMBLOB   NOT NULL,
  uploadedAt  DATETIME     NOT NULL,
  PRIMARY KEY (operationID, generation, fileName, seq) )
ENGINE = InnoDB DEFAULT CHARSET = utf8mb4 COLLATE = utf8mb4_unicode_ci;

DELIMITER $$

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

DROP TRIGGER IF EXISTS optimaReviewedInput_bu_immutable$$
CREATE TRIGGER optimaReviewedInput_bu_immutable BEFORE UPDATE ON optimaReviewedInput FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaReviewedInput rows are immutable'$$
DROP TRIGGER IF EXISTS optimaReviewedInput_bd_immutable$$
CREATE TRIGGER optimaReviewedInput_bd_immutable BEFORE DELETE ON optimaReviewedInput FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaReviewedInput rows are immutable'$$

DROP TRIGGER IF EXISTS optimaArtifact_bu_immutable$$
CREATE TRIGGER optimaArtifact_bu_immutable BEFORE UPDATE ON optimaArtifact FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaArtifact rows are immutable'$$
DROP TRIGGER IF EXISTS optimaArtifact_bd_immutable$$
CREATE TRIGGER optimaArtifact_bd_immutable BEFORE DELETE ON optimaArtifact FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'optimaArtifact rows are immutable'$$

DELIMITER ;
