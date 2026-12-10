-- Row versions: the version sequence, the operation record table and the row-version columns.
-- Sourced by us3.sql after its data loads. The triggers (us3_row_version_triggers.sql) load separately, last.

CREATE SEQUENCE IF NOT EXISTS us3_row_version_seq
  START WITH 1 INCREMENT BY 1 MINVALUE 1 NO MAXVALUE CACHE 1000 NOCYCLE;

CREATE TABLE IF NOT EXISTS operationRecord (
  operationID    CHAR(36)    NOT NULL,
  kind           VARCHAR(64) NOT NULL,
  roots          TEXT        NOT NULL,
  actingPersonID INT         NULL,
  authPersonID   INT         NULL,
  client         VARCHAR(64) NULL,
  requestSHA256  CHAR(64)    NOT NULL,
  receipt        TEXT        NULL,
  createdAt      TIMESTAMP   NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (operationID),
  KEY operationRecord_kind_createdAt (kind, createdAt) )
ENGINE = InnoDB;

SOURCE us3_row_version_columns.sql
