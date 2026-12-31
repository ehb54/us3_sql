-- Shared by fresh installs and in-place upgrades. Never infer dates from instrument.dateUpdated.
-- A NULL pair ends calibration coverage at optical service until the next dated profile.
CREATE TABLE IF NOT EXISTS instrumentChromaticProfile (
  instrumentID INT NOT NULL,
  effectiveFromUTC DATETIME(6) NOT NULL,
  RadCalWvl INT NULL,
  chromaticAB TEXT NULL,
  PRIMARY KEY (instrumentID, effectiveFromUTC),
  CONSTRAINT fk_chromatic_instrument FOREIGN KEY (instrumentID)
    REFERENCES instrument (instrumentID) ON DELETE CASCADE,
  CONSTRAINT chk_chromatic_profile CHECK (
    (RadCalWvl IS NULL AND chromaticAB IS NULL) OR
    (RadCalWvl IS NOT NULL AND RadCalWvl BETWEEN 190 AND 800
     AND chromaticAB IS NOT NULL AND CHAR_LENGTH(TRIM(chromaticAB)) > 0)
  )
) ENGINE=InnoDB DEFAULT CHARSET=utf8mb4 COLLATE=utf8mb4_unicode_ci;
