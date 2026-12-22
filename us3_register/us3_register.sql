-- UltraScan III registration schema, based on SHOW CREATE TABLE from 2026-12-22 on MariaDB 10.5.29.
-- For an empty registration database only. This is not a LIMS instance migration.
-- Use the LIMS utf8mb4 standard in place of the original latin1_swedish_ci.
-- No records, grants or production AUTO_INCREMENT counter values are included.

CREATE DATABASE IF NOT EXISTS `us3_register`
  CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

USE `us3_register`;

CREATE TABLE `people` (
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
) ENGINE=MyISAM DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;

CREATE TABLE `license` (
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
) ENGINE=MyISAM DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
