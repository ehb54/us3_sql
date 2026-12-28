-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Sign-in session tables in each LIMS instance database.
-- The one definition: us3.sql, the upgrade migrations and new instances all load this file.
-- Safe to run against a live database: CREATE TABLE IF NOT EXISTS, trigger re-creation, and dropping the retired account_session table.

-- The web tier's sign-ins used to be kept in account_session; they are authSession rows now,
-- and any left in the old table lapse with it.
DROP TABLE IF EXISTS account_session;

-- A session token stands in for the person's password in the second argument of
-- every procedure. Only its SHA-256 is stored.
CREATE TABLE IF NOT EXISTS authSession (
  tokenHash   CHAR(64)    NOT NULL,
  personID    int(11)     NOT NULL,
  method      varchar(16) NOT NULL,           -- how the person proved who they are
  created     datetime    NOT NULL,
  expires     datetime    NOT NULL,           -- moved forward by renew_session
  hardExpires datetime    NOT NULL,           -- never moved
  idleSeconds int(11)     NOT NULL,
  PRIMARY KEY (tokenHash),
  KEY authSession_person (personID),
  KEY authSession_hardExpires (hardExpires)
) ENGINE=InnoDB;

-- The database accounts of services that verify people some other way, such as
-- an OIDC sign-in service. Written by an administrator only.
CREATE TABLE IF NOT EXISTS authSessionIssuer (
  dbUser varchar(80) NOT NULL,
  PRIMARY KEY (dbUser)
) ENGINE=InnoDB;

-- Failed passwords per person. Ten within fifteen minutes lock password sign-in
-- for fifteen minutes; a correct password clears the count.
CREATE TABLE IF NOT EXISTS authPasswordFailure (
  personID     int(11)  NOT NULL,
  failures     int(11)  NOT NULL,
  firstFailure datetime NOT NULL,
  lockedUntil  datetime NULL,
  PRIMARY KEY (personID)
) ENGINE=InnoDB;

-- A signature the person confirmed moments ago, usable once by the session that
-- confirmed it. A token alone never signs.
CREATE TABLE IF NOT EXISTS authSigningGrant (
  grantID   int(11)  NOT NULL AUTO_INCREMENT,
  personID  int(11)  NOT NULL,
  tokenHash CHAR(64) NOT NULL,              -- the session that confirmed it
  expires   datetime NOT NULL,
  used      datetime NULL,
  PRIMARY KEY (grantID),
  KEY authSigningGrant_person (personID, tokenHash)
) ENGINE=InnoDB;

-- Instance settings for sign-in, written by an administrator only.
-- procedure_only = 1 once the instance's desktop accounts may only call the
-- allowed procedures; PAM people then sign in only through a session.
CREATE TABLE IF NOT EXISTS authSetting (
  name  varchar(64)  NOT NULL,
  value varchar(255) NOT NULL,
  PRIMARY KEY (name)
) ENGINE=InnoDB;

-- A changed password or a closed account ends the person's sessions, however
-- the change is made, except the one token account_set_password names in @US3_KEEP_SESSION.
-- BINARY: the token match is exact whatever the database collation.
DROP TRIGGER IF EXISTS people_ends_sessions_on_update;
CREATE TRIGGER people_ends_sessions_on_update AFTER UPDATE ON people FOR EACH ROW
  DELETE FROM authSession
  WHERE personID = OLD.personID
  AND BINARY tokenHash <> COALESCE( @US3_KEEP_SESSION, '' )
  AND ( NOT ( OLD.password <=> NEW.password )
        OR COALESCE( NEW.activated, 0 ) = 0
        OR COALESCE( NEW.account_enabled, 0 ) = 0 );

DROP TRIGGER IF EXISTS people_ends_sessions_on_delete;
CREATE TRIGGER people_ends_sessions_on_delete AFTER DELETE ON people FOR EACH ROW
  DELETE FROM authSession WHERE personID = OLD.personID;
