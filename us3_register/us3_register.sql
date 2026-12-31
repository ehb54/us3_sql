-- UltraScan III registration schema, based on SHOW CREATE TABLE from 2026-12-22 on MariaDB 10.5.29.
-- Fresh install or offline upgrade. Back up first. Run without --force.
-- Use the LIMS utf8mb4 standard in place of the original latin1_swedish_ci.
-- No records, grants or production AUTO_INCREMENT counter values are included.

CREATE DATABASE IF NOT EXISTS `us3_register`
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

USE `us3_register`;

DELIMITER //
BEGIN NOT ATOMIC
    IF (SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=DATABASE()
        AND table_name IN ('people','license')) = 1 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Partial registration schema. Restore before upgrading.';
    END IF;
END//
DELIMITER ;

CREATE TABLE IF NOT EXISTS `people` (
  `personID` int(11) NOT NULL AUTO_INCREMENT,
  `fname` varchar(50) DEFAULT NULL,
  `lname` varchar(50) DEFAULT NULL,
  `institution` varchar(100) DEFAULT NULL,
  `address` varchar(255) DEFAULT NULL,
  `city` varchar(50) DEFAULT NULL,
  `state` varchar(10) DEFAULT NULL,
  `zip` varchar(10) DEFAULT NULL,
  `phone` varchar(30) DEFAULT NULL,
  `email` varchar(100) NOT NULL DEFAULT '',
  `mailing_list` char(1) DEFAULT NULL,
  `validated` char(1) DEFAULT 'n',
  `random` int(11) DEFAULT NULL,
  `time` timestamp NOT NULL DEFAULT current_timestamp() ON UPDATE current_timestamp(),
  PRIMARY KEY (`personID`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE IF NOT EXISTS `license` (
  `licenseID` int(11) NOT NULL AUTO_INCREMENT,
  `personID` int(11) DEFAULT NULL,
  `license_type` varchar(20) DEFAULT NULL,
  `platform` varchar(20) DEFAULT NULL,
  `os` varchar(50) DEFAULT NULL,
  `version` varchar(15) DEFAULT NULL,
  `license_key` varchar(25) DEFAULT NULL,
  `expiration` varchar(20) DEFAULT NULL,
  `time` timestamp NOT NULL DEFAULT current_timestamp() ON UPDATE current_timestamp(),
  PRIMARY KEY (`licenseID`)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- MariaDB DDL commits implicitly. Rerun under maintenance after interruption.
DELIMITER //
BEGIN NOT ATOMIC
    IF EXISTS (SELECT 1 FROM people GROUP BY CONVERT(email USING utf8mb4)
            COLLATE utf8mb4_unicode_ci HAVING COUNT(*) > 1)
       OR EXISTS (SELECT 1 FROM license l LEFT JOIN people p USING(personID) WHERE p.personID IS NULL)
       OR EXISTS (SELECT 1 FROM people WHERE random IS NOT NULL GROUP BY random HAVING COUNT(*) > 1)
    THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Resolve duplicate identities, confirmation IDs or orphan licenses before upgrading';
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema=DATABASE()
            AND table_name='people' AND (engine <> 'InnoDB' OR table_collation <> 'utf8mb4_unicode_ci')) THEN
        ALTER TABLE people ENGINE=InnoDB, CONVERT TO CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
    END IF;
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema=DATABASE()
            AND table_name='license' AND (engine <> 'InnoDB' OR table_collation <> 'utf8mb4_unicode_ci')) THEN
        ALTER TABLE license ENGINE=InnoDB, CONVERT TO CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
    END IF;
END//
DELIMITER ;
ALTER DATABASE us3_register CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
ALTER TABLE license
    ADD COLUMN IF NOT EXISTS registration_id CHAR(36) CHARACTER SET ascii DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS current_term CHAR(36) CHARACTER SET ascii DEFAULT NULL;
ALTER TABLE license
    ADD COLUMN IF NOT EXISTS web_person INT DEFAULT NULL,
    ADD UNIQUE INDEX IF NOT EXISTS one_registration (registration_id),
    ADD UNIQUE INDEX IF NOT EXISTS one_web_person (web_person),
    ADD INDEX IF NOT EXISTS legacy_person (personID);
ALTER TABLE people
    ADD COLUMN IF NOT EXISTS country VARCHAR(80) DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS operating_systems VARCHAR(120) DEFAULT NULL,
    ADD INDEX IF NOT EXISTS registration_email (email);

CREATE TABLE IF NOT EXISTS registration_term (
    term_id CHAR(36) PRIMARY KEY,
    registration_id CHAR(36) NOT NULL,
    previous_term CHAR(36) UNIQUE,
    request_id CHAR(36) NOT NULL UNIQUE,
    issued_at BIGINT NOT NULL,
    expires_at BIGINT NOT NULL,
    key_id VARCHAR(64) NOT NULL,
    KEY (registration_id)
) ENGINE=InnoDB DEFAULT CHARSET=ascii;

CREATE TABLE IF NOT EXISTS registration_challenge (
    digest BINARY(32) PRIMARY KEY,
    email VARCHAR(100) NOT NULL,
    expires_at BIGINT NOT NULL,
    created_at BIGINT NOT NULL,
    source_hash BINARY(32) NOT NULL,
    KEY (email,created_at), KEY (source_hash,created_at), KEY(expires_at)
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

-- Retain pending desktop details only for the lifetime of the email challenge.
-- Existing browser challenges remain valid without a profile.
ALTER TABLE registration_challenge
    ADD COLUMN IF NOT EXISTS pending_profile TEXT DEFAULT NULL;

CREATE TABLE IF NOT EXISTS registration_device (
    device_hash BINARY(32) PRIMARY KEY,
    expires_at BIGINT NOT NULL,
    next_poll BIGINT NOT NULL,
    poll_interval INT NOT NULL DEFAULT 5,
    term_id CHAR(36),
    access_hash BINARY(32) UNIQUE,
    access_until BIGINT,
    KEY(expires_at)
) ENGINE=InnoDB DEFAULT CHARSET=ascii;

-- Preserve active desktop requests when upgrading the earlier pairing preview.
ALTER TABLE registration_device DROP COLUMN IF EXISTS user_code;
