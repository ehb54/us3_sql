-- LIMS-issued reports in each LIMS instance database: the request record and the immutable report.
-- The one definition: us3.sql and the upgrade migration both load this file.
-- CREATE TABLE IF NOT EXISTS and DROP TRIGGER IF EXISTS only, so it is safe to run against a live database.
-- Text columns are ASCII-safe (an instance database may be latin1); JSON and text payloads are LONGBLOB.

CREATE TABLE IF NOT EXISTS limsReportRequest (
  ID            INT(11)      NOT NULL AUTO_INCREMENT,
  operationUUID CHAR(36)     NOT NULL,
  requesterID   INT(11)      NOT NULL,
  purpose       ENUM('custom','historical') NOT NULL DEFAULT 'custom',
  requestDigest CHAR(64)     NOT NULL,
  state         ENUM('pending','complete','failed') NOT NULL DEFAULT 'pending',
  claimToken    CHAR(32)     NULL,
  claimExpires  DATETIME     NULL,
  reportID      INT(11)      NULL,
  errorText     VARCHAR(500) NULL,
  payload       LONGBLOB     NULL,
  attempts      INT(11)      NOT NULL DEFAULT 0,
  createdAt     TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updatedAt     TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (ID),
  UNIQUE KEY limsReportRequest_operationUUID (operationUUID) )
ENGINE = InnoDB;

CREATE TABLE IF NOT EXISTS limsReport (
  ID                INT(11)      NOT NULL AUTO_INCREMENT,
  reference         VARCHAR(20)  NOT NULL,
  requestID         INT(11)      NOT NULL,
  autoflowHistoryID INT(11)      NOT NULL,
  runName           VARCHAR(300) NULL,
  sourceStore       ENUM('desktop','lims') NOT NULL DEFAULT 'desktop',
  sourceReportID    INT(11)      NOT NULL,
  purpose           ENUM('custom','historical') NOT NULL DEFAULT 'custom',
  classification    VARCHAR(40)  NOT NULL DEFAULT 'Non-GMP unsigned',
  requesterID       INT(11)      NOT NULL,
  createdAt         TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
  templateSlug      VARCHAR(40)  NULL,
  templateName      VARCHAR(100) NULL,
  templateVersion   INT(11)      NULL,
  templateSha256    CHAR(64)     NULL,
  generatorVersion  VARCHAR(60)  NULL,
  resultsOrigin     ENUM('stored','calculated') NOT NULL DEFAULT 'stored',
  provenance        LONGBLOB     NULL,
  fields            LONGBLOB     NULL,
  sections          LONGBLOB     NULL,
  pdf               LONGBLOB     NOT NULL,
  pdfSha256         CHAR(64)     NOT NULL,
  results           LONGBLOB     NULL,
  resultsSha256     CHAR(64)     NULL,
  plots             LONGBLOB     NULL,
  PRIMARY KEY (ID),
  UNIQUE KEY limsReport_reference (reference),
  UNIQUE KEY limsReport_requestID (requestID),
  KEY limsReport_autoflowHistoryID (autoflowHistoryID) )
ENGINE = InnoDB;

-- A report is written once and never changed or removed
DELIMITER $$

DROP TRIGGER IF EXISTS limsReport_bu_immutable$$
CREATE TRIGGER limsReport_bu_immutable BEFORE UPDATE ON limsReport FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'limsReport rows are immutable'$$
DROP TRIGGER IF EXISTS limsReport_bd_immutable$$
CREATE TRIGGER limsReport_bd_immutable BEFORE DELETE ON limsReport FOR EACH ROW
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'limsReport rows are immutable'$$

DELIMITER ;
