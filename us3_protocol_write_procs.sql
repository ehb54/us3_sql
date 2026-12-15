-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- us3_protocol_write_procs.sql: atomic save of a run protocol with its analysis profile and reports, and atomic deletes of a protocol and of an analysis profile.
-- Run as us3admin after us3_protocol_procs.sql, us3_aprofile_procs.sql and us3_autoflow_procs.sql. Outcome names are listed in us3_procedures.sql.

DELIMITER $$

-- Payload checks. Each returns 1 when the member at the path has the required form.
DROP FUNCTION IF EXISTS pw_is_str$$
CREATE FUNCTION pw_is_str( p_doc LONGTEXT CHARACTER SET utf8mb4, p_path VARCHAR(40), p_max INT, p_nullable TINYINT )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE l_type VARCHAR(16);

  IF ( JSON_CONTAINS_PATH( p_doc, 'one', p_path ) = 0 ) THEN
    RETURN 0;
  END IF;
  SET l_type = JSON_TYPE( JSON_EXTRACT( p_doc, p_path ) );
  IF ( l_type = 'NULL' ) THEN
    RETURN p_nullable;
  END IF;
  RETURN IF( l_type = 'STRING' AND CHAR_LENGTH( JSON_VALUE( p_doc, p_path ) ) <= p_max, 1, 0 );
END$$

DROP FUNCTION IF EXISTS pw_is_int$$
CREATE FUNCTION pw_is_int( p_doc LONGTEXT CHARACTER SET utf8mb4, p_path VARCHAR(40), p_lo BIGINT, p_hi BIGINT )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( JSON_CONTAINS_PATH( p_doc, 'one', p_path ) = 0 ) THEN
    RETURN 0;
  END IF;
  IF ( JSON_TYPE( JSON_EXTRACT( p_doc, p_path ) ) <> 'INTEGER' ) THEN
    RETURN 0;
  END IF;
  RETURN IF( JSON_VALUE( p_doc, p_path ) + 0e0 BETWEEN p_lo AND p_hi, 1, 0 );
END$$

-- A FLOAT column value: decimal text, or null when allowed
DROP FUNCTION IF EXISTS pw_is_float$$
CREATE FUNCTION pw_is_float( p_doc LONGTEXT CHARACTER SET utf8mb4, p_path VARCHAR(40), p_nullable TINYINT )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  DECLARE l_type VARCHAR(16);
  DECLARE l_text VARCHAR(100);

  IF ( JSON_CONTAINS_PATH( p_doc, 'one', p_path ) = 0 ) THEN
    RETURN 0;
  END IF;
  SET l_type = JSON_TYPE( JSON_EXTRACT( p_doc, p_path ) );
  IF ( l_type = 'NULL' ) THEN
    RETURN p_nullable;
  END IF;
  IF ( l_type <> 'STRING' ) THEN
    RETURN 0;
  END IF;
  SET l_text = JSON_VALUE( p_doc, p_path );
  IF ( CHAR_LENGTH( l_text ) > 40 OR
       l_text NOT REGEXP '^[-]?([0-9]+[.]?[0-9]*|[.][0-9]+)([eE][+-]?[0-9]{1,3})?$' ) THEN
    RETURN 0;
  END IF;
  RETURN IF( ABS( l_text + 0e0 ) <= 3.4028234663852886e38, 1, 0 );
END$$

-- Returns outcome, protocol_id, aprofile_id, protocol_revision, aprofile_revision, report_ids (JSON array).
-- Lock order: operation record, protocol, owner link, reports and items, analysis profile; every row is new.
DROP PROCEDURE IF EXISTS run_protocol_save_core$$
CREATE PROCEDURE run_protocol_save_core( p_person_guid       CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome      VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own          TINYINT DEFAULT 0;
  DECLARE l_sp           TINYINT DEFAULT 0;
  DECLARE l_prev_coord   INT;
  DECLARE l_prev_acting  INT;
  DECLARE l_actor        INT;
  DECLARE l_status       INT;
  DECLARE l_key          CHAR(36);
  DECLARE l_sha          CHAR(64);
  DECLARE l_dup          TINYINT DEFAULT 0;
  DECLARE l_count        INT;
  DECLARE l_i            INT;
  DECLARE l_j            INT;
  DECLARE l_n            INT;
  DECLARE l_m            INT;
  DECLARE l_prot         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_prof         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_reports      LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_rep          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_items        LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_item         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_xml          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_ids          LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_type         VARCHAR(16);
  DECLARE l_method       VARCHAR(16);
  DECLARE l_owner        INT;
  DECLARE l_pguid        CHAR(36);
  DECLARE l_aguid        CHAR(36);
  DECLARE l_rguid        VARCHAR(80);
  DECLARE l_protocol_id  INT DEFAULT NULL;
  DECLARE l_aprofile_id  INT DEFAULT NULL;
  DECLARE l_report_id    INT;
  DECLARE l_prot_rev     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_prof_rev     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_rec_kind     VARCHAR(64);
  DECLARE l_rec_actor    INT;
  DECLARE l_rec_sha      CHAR(64);
  DECLARE l_rec_receipt  TEXT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_lost  TINYINT DEFAULT 0;
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_COORDINATED = l_prev_coord;
    SET @US3_ACTING_ID = l_prev_acting;
    SET @s1_verified_actor = NULL;
    SET @s1_stage = NULL;
    IF l_errno = 1213 THEN
      SET l_lost = 1;
    ELSEIF l_sp = 1 THEN
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
        ROLLBACK TO SAVEPOINT pw_save;
      END;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS protocol_id, NULL AS aprofile_id,
           NULL AS protocol_revision, NULL AS aprofile_revision, NULL AS report_ids;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @s1_verified_actor = NULL;
  SET @s1_stage = 'entry';

  -- No lastLogin write (it would lock the person row inside the unit of work), and the session
  -- cannot supply the attributed person
  SET l_prev_coord  = @US3_COORDINATED;
  SET l_prev_acting = @US3_ACTING_ID;
  SET @US3_COORDINATED = 1;
  SET @US3_ACTING_ID = NULL;
  SET @US3_ID = NULL;

  body: BEGIN
    SET @s1_stage = 'auth';
    SET l_status = verify_user( p_person_guid, p_credential );
    SET l_actor  = @US3_ID;
    IF ( l_status <> @OK OR l_actor IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET @s1_verified_actor = l_actor;

    IF ( p_contract_version IS NULL OR p_contract_version <> 1 ) THEN
      SET l_outcome = 'INCOMPATIBLE_CONTRACT';
      SET @US3_LAST_ERROR = 'unsupported contract version';
      LEAVE body;
    END IF;

    -- Validate the request, without reading any state
    SET @s1_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';

    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );

    IF ( p_payload IS NULL OR JSON_VALID( p_payload ) = 0 OR JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;
    IF ( JSON_LENGTH( p_payload ) <> 3 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.protocol', '$.profile', '$.reports' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly protocol, profile and reports';
      LEAVE body;
    END IF;

    -- protocol
    SET l_prot = JSON_EXTRACT( p_payload, '$.protocol' );
    IF ( JSON_TYPE( l_prot ) <> 'OBJECT' OR JSON_LENGTH( l_prot ) <> 13 OR
         pw_is_str( l_prot, '$.guid', 36, 0 ) = 0 OR
         pw_is_int( l_prot, '$.owner_id', 1, 2147483647 ) = 0 OR
         pw_is_str( l_prot, '$.description', 160, 0 ) = 0 OR
         pw_is_str( l_prot, '$.xml', 1000000000, 0 ) = 0 OR
         pw_is_str( l_prot, '$.optima_host', 24, 0 ) = 0 OR
         pw_is_int( l_prot, '$.rotor_id', -2147483648, 2147483647 ) = 0 OR
         pw_is_int( l_prot, '$.speed1', -2147483648, 2147483647 ) = 0 OR
         pw_is_float( l_prot, '$.duration', 0 ) = 0 OR
         pw_is_int( l_prot, '$.used_cells', -2147483648, 2147483647 ) = 0 OR
         pw_is_int( l_prot, '$.est_scans', -2147483648, 2147483647 ) = 0 OR
         pw_is_str( l_prot, '$.solution1', 80, 0 ) = 0 OR
         pw_is_str( l_prot, '$.solution2', 80, 0 ) = 0 OR
         pw_is_int( l_prot, '$.wavelengths', -2147483648, 2147483647 ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'protocol holds an unknown, missing or malformed member';
      LEAVE body;
    END IF;
    SET l_pguid = JSON_VALUE( l_prot, '$.guid' );
    IF ( l_pguid NOT REGEXP '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'protocol guid must be a GUID';
      LEAVE body;
    END IF;
    SET l_owner = JSON_VALUE( l_prot, '$.owner_id' );

    -- profile
    SET l_prof = JSON_EXTRACT( p_payload, '$.profile' );
    IF ( JSON_TYPE( l_prof ) <> 'OBJECT' OR JSON_LENGTH( l_prof ) <> 5 OR
         pw_is_str( l_prof, '$.guid', 36, 0 ) = 0 OR
         pw_is_str( l_prof, '$.name', 16000, 0 ) = 0 OR
         pw_is_str( l_prof, '$.xml', 1000000000, 0 ) = 0 OR
         pw_is_str( l_prof, '$.report_mask', 1000000000, 1 ) = 0 OR
         pw_is_str( l_prof, '$.combined_plots', 1000000000, 1 ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'profile holds an unknown, missing or malformed member';
      LEAVE body;
    END IF;
    SET l_aguid = JSON_VALUE( l_prof, '$.guid' );
    IF ( l_aguid NOT REGEXP '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'profile guid must be a GUID';
      LEAVE body;
    END IF;

    -- reports and their items
    SET l_reports = JSON_EXTRACT( p_payload, '$.reports' );
    IF ( JSON_TYPE( l_reports ) <> 'ARRAY' OR JSON_LENGTH( l_reports ) > 2000 ) THEN
      SET @US3_LAST_ERROR = 'reports must be an array of at most 2000 entries';
      LEAVE body;
    END IF;
    SET l_n = JSON_LENGTH( l_reports );
    SET l_i = 0;
    WHILE l_i < l_n DO
      SET l_rep = JSON_EXTRACT( l_reports, CONCAT( '$[', l_i, ']' ) );
      IF ( JSON_TYPE( l_rep ) <> 'OBJECT' OR JSON_LENGTH( l_rep ) <> 11 OR
           pw_is_str( l_rep, '$.guid', 80, 0 ) = 0 OR
           pw_is_str( l_rep, '$.channel_name', 80, 0 ) = 0 OR
           pw_is_float( l_rep, '$.total_conc', 0 ) = 0 OR
           pw_is_float( l_rep, '$.rmsd_limit', 0 ) = 0 OR
           pw_is_float( l_rep, '$.av_intensity', 0 ) = 0 OR
           pw_is_int( l_rep, '$.exp_duration', -2147483648, 2147483647 ) = 0 OR
           pw_is_int( l_rep, '$.wavelength', -2147483648, 2147483647 ) = 0 OR
           pw_is_float( l_rep, '$.total_conc_tol', 0 ) = 0 OR
           pw_is_float( l_rep, '$.exp_duration_tol', 0 ) = 0 OR
           pw_is_str( l_rep, '$.mask_json', 1000000000, 1 ) = 0 OR
           JSON_CONTAINS_PATH( l_rep, 'one', '$.items' ) = 0 ) THEN
        SET @US3_LAST_ERROR = CONCAT( 'report ', l_i, ' holds an unknown, missing or malformed member' );
        LEAVE body;
      END IF;
      SET l_items = JSON_EXTRACT( l_rep, '$.items' );
      IF ( JSON_TYPE( l_items ) <> 'ARRAY' OR JSON_LENGTH( l_items ) > 500 ) THEN
        SET @US3_LAST_ERROR = CONCAT( 'report ', l_i, ' items must be an array of at most 500 entries' );
        LEAVE body;
      END IF;
      SET l_m = JSON_LENGTH( l_items );
      SET l_j = 0;
      WHILE l_j < l_m DO
        SET l_item = JSON_EXTRACT( l_items, CONCAT( '$[', l_j, ']' ) );
        IF ( JSON_TYPE( l_item ) <> 'OBJECT' OR JSON_LENGTH( l_item ) <> 9 OR
             pw_is_str( l_item, '$.type', 16, 0 ) = 0 OR
             pw_is_str( l_item, '$.method', 16, 0 ) = 0 OR
             pw_is_float( l_item, '$.range_low', 0 ) = 0 OR
             pw_is_float( l_item, '$.range_hi', 0 ) = 0 OR
             pw_is_float( l_item, '$.integration', 0 ) = 0 OR
             pw_is_float( l_item, '$.tolerance', 0 ) = 0 OR
             pw_is_float( l_item, '$.total_percent', 0 ) = 0 OR
             pw_is_int( l_item, '$.combined_plot', -128, 127 ) = 0 OR
             pw_is_int( l_item, '$.ind_combined_plot', -128, 127 ) = 0 ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'report ', l_i, ' item ', l_j, ' holds an unknown, missing or malformed member' );
          LEAVE body;
        END IF;
        SET l_type   = JSON_VALUE( l_item, '$.type' );
        SET l_method = JSON_VALUE( l_item, '$.method' );
        IF ( l_type NOT IN ( 's', 'D', 'f', 'f/f0', 'MW', 'Radius', 'vbar', 'Density' ) OR
             l_method NOT IN ( '2DSA-IT', 'PCSA-SL/DS/IS', '2DSA-MC', 'raw' ) ) THEN
          SET @US3_LAST_ERROR = CONCAT( 'report ', l_i, ' item ', l_j, ' has an unknown type or method' );
          LEAVE body;
        END IF;
        SET l_j = l_j + 1;
      END WHILE;
      SET l_i = l_i + 1;
    END WHILE;

    -- The profile XML names its reports by -1 to -n, in the order of reports; they become the new report IDs
    SET l_xml = JSON_VALUE( l_prof, '$.xml' );
    SET l_i = 1;
    WHILE l_i <= l_n DO
      SET l_xml = REGEXP_REPLACE( l_xml, CONCAT( '(report_id="([^"]*,)?)-', l_i, '(?=[,"])' ), CONCAT( CHAR( 92 ), '1N' ) );
      SET l_i = l_i + 1;
    END WHILE;
    IF ( l_xml REGEXP 'report_id="[^"]*-[0-9]' ) THEN
      SET @US3_LAST_ERROR = 'the profile xml names a report that is not in reports';
      LEAVE body;
    END IF;

    SET l_sha = SHA2( CONCAT_WS( '|', 'protocol.save', p_contract_version, p_payload ), 256 );

    -- The unit of work
    SET @s1_stage = 'begin';
    IF ( @@in_transaction = 0 ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT pw_save;
      SET l_sp = 1;
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @s1_stage = 'claim';
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'protocol.save', '[]', l_actor, l_actor,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      -- A committed earlier request. Read it fresh, whatever this transaction's snapshot.
      SET @s1_stage = 'replay';
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;

      IF ( l_rec_kind <> 'protocol.save' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;
      -- Present authority is checked before the earlier result is disclosed
      IF ( verify_owner_permission( p_person_guid, p_credential, l_owner, NULL ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SET l_protocol_id = JSON_VALUE( l_rec_receipt, '$.protocol_id' );
      SELECT COUNT(*) INTO l_count FROM protocol WHERE protocolID = l_protocol_id;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the saved protocol no longer exists';
        LEAVE body;
      END IF;
      SET l_aprofile_id = JSON_VALUE( l_rec_receipt, '$.aprofile_id' );
      SET l_prot_rev    = JSON_VALUE( l_rec_receipt, '$.protocol_revision' );
      SET l_prof_rev    = JSON_VALUE( l_rec_receipt, '$.aprofile_revision' );
      SET l_ids         = JSON_EXTRACT( l_rec_receipt, '$.report_ids' );
      SET l_outcome     = 'REPLAYED';
      LEAVE body;
    END IF;

    -- Authority, as new_protocol checks it
    SET @s1_stage = 'authority';
    IF ( verify_owner_permission( p_person_guid, p_credential, l_owner, NULL ) <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SELECT COUNT(*) INTO l_count FROM people WHERE personID = l_owner;
    IF ( l_count = 0 ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'the owner does not exist';
      LEAVE body;
    END IF;

    -- Writes. A concurrent save of the same GUID or name waits at its insert and then fails the unique key.
    SET @s1_stage = 'protocol';
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO protocol SET
        protocolGUID = l_pguid,
        description  = JSON_VALUE( l_prot, '$.description' ),
        xml          = JSON_VALUE( l_prot, '$.xml' ),
        optimaHost   = JSON_VALUE( l_prot, '$.optima_host' ),
        dateUpdated  = NOW(),
        rotorID      = JSON_VALUE( l_prot, '$.rotor_id' ),
        speed1       = JSON_VALUE( l_prot, '$.speed1' ),
        duration     = JSON_VALUE( l_prot, '$.duration' ),
        usedcells    = JSON_VALUE( l_prot, '$.used_cells' ),
        estscans     = JSON_VALUE( l_prot, '$.est_scans' ),
        solution1    = JSON_VALUE( l_prot, '$.solution1' ),
        solution2    = JSON_VALUE( l_prot, '$.solution2' ),
        wavelengths  = JSON_VALUE( l_prot, '$.wavelengths' );
    END;
    IF ( l_dup = 1 ) THEN
      SELECT COUNT(*) INTO l_count FROM protocol WHERE protocolGUID = l_pguid LOCK IN SHARE MODE;
      IF ( l_count > 0 ) THEN
        SET l_outcome = 'DUPLICATE_GUID';
        SET @US3_LAST_ERROR = 'a protocol with this GUID exists';
      ELSE
        SET l_outcome = 'DUPLICATE_NAME';
        SET @US3_LAST_ERROR = 'a protocol with this description exists';
      END IF;
      LEAVE body;
    END IF;
    SET l_protocol_id = LAST_INSERT_ID();

    SET @s1_stage = 'protocol_owner';
    INSERT INTO protocolPerson SET protocolID = l_protocol_id, personID = l_owner;

    SET l_ids = JSON_ARRAY();
    SET l_i = 0;
    WHILE l_i < l_n DO
      SET l_rep = JSON_EXTRACT( l_reports, CONCAT( '$[', l_i, ']' ) );
      SET l_rguid = JSON_VALUE( l_rep, '$.guid' );
      SET @s1_stage = 'report';
      INSERT INTO autoflowReport SET
        reportGUID     = l_rguid,
        channelName    = JSON_VALUE( l_rep, '$.channel_name' ),
        totalConc      = JSON_VALUE( l_rep, '$.total_conc' ),
        rmsdLimit      = JSON_VALUE( l_rep, '$.rmsd_limit' ),
        avIntensity    = JSON_VALUE( l_rep, '$.av_intensity' ),
        expDuration    = JSON_VALUE( l_rep, '$.exp_duration' ),
        wavelength     = JSON_VALUE( l_rep, '$.wavelength' ),
        totalConcTol   = JSON_VALUE( l_rep, '$.total_conc_tol' ),
        expDurationTol = JSON_VALUE( l_rep, '$.exp_duration_tol' ),
        reportMaskJson = JSON_VALUE( l_rep, '$.mask_json' );
      SET l_report_id = LAST_INSERT_ID();
      SET l_ids = JSON_ARRAY_APPEND( l_ids, '$', l_report_id );

      SET @s1_stage = 'report_item';
      SET l_items = JSON_EXTRACT( l_rep, '$.items' );
      SET l_m = JSON_LENGTH( l_items );
      SET l_j = 0;
      WHILE l_j < l_m DO
        SET l_item = JSON_EXTRACT( l_items, CONCAT( '$[', l_j, ']' ) );
        INSERT INTO autoflowReportItem SET
          reportGUID      = l_rguid,
          reportID        = l_report_id,
          type            = JSON_VALUE( l_item, '$.type' ),
          method          = JSON_VALUE( l_item, '$.method' ),
          rangeLow        = JSON_VALUE( l_item, '$.range_low' ),
          rangeHi         = JSON_VALUE( l_item, '$.range_hi' ),
          integration     = JSON_VALUE( l_item, '$.integration' ),
          tolerance       = JSON_VALUE( l_item, '$.tolerance' ),
          totalPercent    = JSON_VALUE( l_item, '$.total_percent' ),
          combinedPlot    = JSON_VALUE( l_item, '$.combined_plot' ),
          indCombinedPlot = JSON_VALUE( l_item, '$.ind_combined_plot' );
        SET l_j = l_j + 1;
      END WHILE;
      SET l_i = l_i + 1;
    END WHILE;

    -- The profile XML with the new report IDs
    SET l_xml = JSON_VALUE( l_prof, '$.xml' );
    SET l_i = 0;
    WHILE l_i < l_n DO
      SET l_xml = REGEXP_REPLACE( l_xml, CONCAT( '(report_id="([^"]*,)?)-', l_i + 1, '(?=[,"])' ),
                                  CONCAT( CHAR( 92 ), '1', JSON_VALUE( l_ids, CONCAT( '$[', l_i, ']' ) ) ) );
      SET l_i = l_i + 1;
    END WHILE;

    SET @s1_stage = 'profile';
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO analysisprofile SET
        aprofileGUID  = l_aguid,
        name          = JSON_VALUE( l_prof, '$.name' ),
        xml           = l_xml,
        dateUpdated   = NOW(),
        reportMask    = JSON_VALUE( l_prof, '$.report_mask' ),
        combinedPlots = JSON_VALUE( l_prof, '$.combined_plots' );
    END;
    IF ( l_dup = 1 ) THEN
      SET l_outcome = 'DUPLICATE_GUID';
      SET @US3_LAST_ERROR = 'an analysis profile with this GUID exists';
      LEAVE body;
    END IF;
    SET l_aprofile_id = LAST_INSERT_ID();

    SET @s1_stage = 'link_reports';
    SET l_i = 0;
    WHILE l_i < l_n DO
      UPDATE autoflowReport SET aprofileID = l_aprofile_id
      WHERE  reportID = JSON_VALUE( l_ids, CONCAT( '$[', l_i, ']' ) );
      SET l_i = l_i + 1;
    END WHILE;

    -- One write to each root last: its revision then follows every child change
    SET @s1_stage = 'touch_roots';
    UPDATE analysisprofile SET xml = l_xml WHERE aprofileID = l_aprofile_id;
    SELECT rowVersion INTO l_prof_rev FROM analysisprofile WHERE aprofileID = l_aprofile_id FOR UPDATE;
    UPDATE protocol SET xml = xml WHERE protocolID = l_protocol_id;
    SELECT rowVersion INTO l_prot_rev FROM protocol WHERE protocolID = l_protocol_id FOR UPDATE;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'protocol', 'id', CAST( l_protocol_id AS SIGNED ) ),
                            JSON_OBJECT( 'aggregate', 'analysisprofile', 'id', CAST( l_aprofile_id AS SIGNED ) ) ),
      receipt = JSON_OBJECT( 'protocol_id', CAST( l_protocol_id AS SIGNED ), 'aprofile_id', CAST( l_aprofile_id AS SIGNED ),
                             'protocol_revision', CAST( l_prot_rev AS UNSIGNED ), 'aprofile_revision', CAST( l_prof_rev AS UNSIGNED ),
                             'report_ids', JSON_COMPACT( l_ids ) )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  -- Finish: commit what this call owns, or undo it
  SET @s1_stage = 'finish';
  IF ( l_outcome IN ( 'SAVED', 'REPLAYED' ) ) THEN
    IF ( l_own = 1 ) THEN
      COMMIT;
    ELSEIF ( l_sp = 1 ) THEN
      RELEASE SAVEPOINT pw_save;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT pw_save;
      RELEASE SAVEPOINT pw_save;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_protocol_id = NULL;
    SET l_aprofile_id = NULL;
    SET l_prot_rev    = NULL;
    SET l_prof_rev    = NULL;
    SET l_ids         = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_protocol_id AS protocol_id, l_aprofile_id AS aprofile_id,
         l_prot_rev AS protocol_revision, l_prof_rev AS aprofile_revision, l_ids AS report_ids;

END$$

-- Saves a run protocol, its analysis profile, the profile's reports and their items in one transaction.
-- The profile XML names its reports by -1 to -n; the procedure replaces them with the new report IDs.
DROP PROCEDURE IF EXISTS save_run_protocol$$
CREATE PROCEDURE save_run_protocol( p_person_guid       CHAR(36),
                                    p_credential        VARCHAR(80),
                                    p_contract_version  INT UNSIGNED,
                                    p_request_key       CHAR(36),
                                    p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL run_protocol_save_core( p_person_guid, p_credential, p_contract_version, p_request_key, p_payload );
END$$

-- Verifies the caller itself and refuses any kind other than protocol and aprofile.
-- Returns outcome, target_id, revision (the revision the deleted row had).
-- Lock order: operation record, protocol or profile root, its child rows, in-use reference rows (share).
DROP PROCEDURE IF EXISTS run_protocol_delete_core$$
CREATE PROCEDURE run_protocol_delete_core( p_kind             VARCHAR(10),
                                           p_person_guid      CHAR(36),
                                           p_credential       VARCHAR(80),
                                           p_contract_version INT UNSIGNED,
                                           p_request_key      CHAR(36),
                                           p_expected_revision BIGINT UNSIGNED,
                                           p_id               INT )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome     VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own         TINYINT DEFAULT 0;
  DECLARE l_sp          TINYINT DEFAULT 0;
  DECLARE l_prev_coord  INT;
  DECLARE l_prev_acting INT;
  DECLARE l_actor       INT;
  DECLARE l_status      INT;
  DECLARE l_key         CHAR(36);
  DECLARE l_sha         CHAR(64);
  DECLARE l_count       INT;
  DECLARE l_uses        INT;
  DECLARE l_dup         TINYINT DEFAULT 0;
  DECLARE l_cur_rev     BIGINT UNSIGNED;
  DECLARE l_child_rev   BIGINT UNSIGNED;
  DECLARE l_revision    BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_target      INT DEFAULT NULL;
  DECLARE l_name        VARCHAR(160);
  DECLARE l_guid        CHAR(36);
  DECLARE l_prot_id     INT DEFAULT NULL;
  DECLARE l_exists      INT;
  DECLARE l_kind        VARCHAR(32);
  DECLARE l_rec_kind    VARCHAR(64);
  DECLARE l_rec_actor   INT;
  DECLARE l_rec_sha     CHAR(64);
  DECLARE l_rec_receipt TEXT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    DECLARE l_lost  TINYINT DEFAULT 0;
    DECLARE l_errno INT;
    GET DIAGNOSTICS CONDITION 1 l_errno = MYSQL_ERRNO, @US3_LAST_ERROR = MESSAGE_TEXT;
    SET @US3_LAST_ERRNO = l_errno;
    SET @US3_COORDINATED = l_prev_coord;
    SET @US3_ACTING_ID = l_prev_acting;
    SET @s1_verified_actor = NULL;
    SET @s1_stage = NULL;
    IF l_errno = 1213 THEN
      SET l_lost = 1;
    ELSEIF l_sp = 1 THEN
      BEGIN
        DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
        ROLLBACK TO SAVEPOINT pw_delete;
      END;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS target_id, NULL AS revision;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @s1_verified_actor = NULL;
  SET @s1_stage = 'entry';

  SET l_kind = CONCAT( p_kind, '.delete' );

  SET l_prev_coord  = @US3_COORDINATED;
  SET l_prev_acting = @US3_ACTING_ID;
  SET @US3_COORDINATED = 1;
  SET @US3_ACTING_ID = NULL;
  SET @US3_ID = NULL;

  body: BEGIN
    SET @s1_stage = 'auth';
    SET l_status = verify_user( p_person_guid, p_credential );
    SET l_actor  = @US3_ID;
    IF ( l_status <> @OK OR l_actor IS NULL ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    SET @s1_verified_actor = l_actor;

    IF ( p_contract_version IS NULL OR p_contract_version <> 1 ) THEN
      SET l_outcome = 'INCOMPATIBLE_CONTRACT';
      SET @US3_LAST_ERROR = 'unsupported contract version';
      LEAVE body;
    END IF;

    SET @s1_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';
    IF ( p_kind IS NULL OR BINARY p_kind NOT IN ( 'protocol', 'aprofile' ) ) THEN
      SET @US3_LAST_ERROR = 'unknown record type';
      LEAVE body;
    END IF;
    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );
    IF ( p_expected_revision IS NULL ) THEN
      SET @US3_LAST_ERROR = 'a delete needs expected_revision';
      LEAVE body;
    END IF;
    IF ( p_id IS NULL OR p_id < 1 ) THEN
      SET @US3_LAST_ERROR = 'the record ID must be positive';
      LEAVE body;
    END IF;

    SET l_sha = SHA2( CONCAT_WS( '|', l_kind, p_contract_version, p_id, p_expected_revision ), 256 );

    SET @s1_stage = 'begin';
    IF ( @@in_transaction = 0 ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT pw_delete;
      SET l_sp = 1;
    END IF;

    SET @s1_stage = 'claim';
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, l_kind, '[]', l_actor, l_actor,
               LEFT( COALESCE( @US3_CLIENT, SUBSTRING_INDEX( USER(), '@', 1 ) ), 64 ), l_sha );
    END;

    IF ( l_dup = 1 ) THEN
      SET @s1_stage = 'replay';
      SELECT kind, actingPersonID, requestSHA256, receipt
      INTO   l_rec_kind, l_rec_actor, l_rec_sha, l_rec_receipt
      FROM   operationRecord
      WHERE  operationID = l_key
      LOCK IN SHARE MODE;

      IF ( l_rec_kind <> l_kind OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;
      SET l_target   = JSON_VALUE( l_rec_receipt, '$.id' );
      SET l_revision = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome  = 'REPLAYED';
      LEAVE body;
    END IF;

    -- Authority first, as the legacy delete decides it; only an administrator is told that a record does not exist.
    -- A profile follows the protocol that shares its GUID; a profile with no protocol needs an administrator.
    SET @s1_stage = 'authority';
    IF ( p_kind = 'protocol' ) THEN
      SET l_status = verify_protocol_permission( p_person_guid, p_credential, p_id );
      SET l_exists = ( l_status <> @NO_PROTOCOL );
    ELSE
      SELECT COUNT(*) INTO l_exists FROM analysisprofile WHERE aprofileID = p_id;
      SELECT MIN( p.protocolID ) INTO l_prot_id
      FROM   analysisprofile a JOIN protocol p ON ( p.protocolGUID = a.aprofileGUID )
      WHERE  a.aprofileID = p_id;
      IF ( l_prot_id IS NULL ) THEN
        SET l_status = verify_userlevel( p_person_guid, p_credential, @US3_ADMIN );
      ELSE
        SET l_status = verify_protocol_permission( p_person_guid, p_credential, l_prot_id );
      END IF;
    END IF;
    IF ( l_status <> @OK ) THEN
      IF ( l_exists = 0 AND verify_userlevel( p_person_guid, p_credential, @US3_ADMIN ) = @OK ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the record does not exist';
      ELSE
        SET l_outcome = 'NOT_PERMITTED';
      END IF;
      LEAVE body;
    END IF;
    IF ( l_exists = 0 ) THEN
      SET l_outcome = 'NOT_FOUND';
      SET @US3_LAST_ERROR = 'the record does not exist';
      LEAVE body;
    END IF;

    SET @s1_stage = 'lock';
    IF ( p_kind = 'protocol' ) THEN
      SELECT COUNT(*), MAX( rowVersion ), MAX( description ) INTO l_count, l_cur_rev, l_name
      FROM   protocol WHERE protocolID = p_id FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the record does not exist';
        LEAVE body;
      END IF;
      SELECT MAX( rowVersion ) INTO l_child_rev FROM protocolPerson   WHERE protocolID = p_id FOR UPDATE;
      SET l_cur_rev = GREATEST( l_cur_rev, COALESCE( l_child_rev, 0 ) );
      SELECT MAX( rowVersion ) INTO l_child_rev FROM protocolAprofile WHERE protocolID = p_id FOR UPDATE;
      SET l_cur_rev = GREATEST( l_cur_rev, COALESCE( l_child_rev, 0 ) );
    ELSE
      SELECT COUNT(*), MAX( rowVersion ), MAX( aprofileGUID ) INTO l_count, l_cur_rev, l_guid
      FROM   analysisprofile WHERE aprofileID = p_id FOR UPDATE;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the record does not exist';
        LEAVE body;
      END IF;
      SELECT MAX( rowVersion ) INTO l_child_rev FROM autoflowReport WHERE aprofileID = p_id FOR UPDATE;
      SET l_cur_rev = GREATEST( l_cur_rev, COALESCE( l_child_rev, 0 ) );
      SELECT MAX( i.rowVersion ) INTO l_child_rev
      FROM   autoflowReportItem i JOIN autoflowReport r ON ( r.reportID = i.reportID )
      WHERE  r.aprofileID = p_id FOR UPDATE;
      SET l_cur_rev = GREATEST( l_cur_rev, COALESCE( l_child_rev, 0 ) );
    END IF;

    IF ( l_cur_rev <> p_expected_revision ) THEN
      SET l_outcome = 'STALE_REVISION';
      SET @US3_LAST_ERROR = 'the record changed since expected_revision';
      LEAVE body;
    END IF;

    -- A protocol a GMP run names, in a current or a finished run, is in use, as the desktop checks; a profile a run or its analysis names by GUID is in use too.
    -- The rows are read under a shared lock, so a run added by another session waits for this delete.
    SET @s1_stage = 'uses';
    IF ( p_kind = 'protocol' ) THEN
      SELECT COUNT(*) INTO l_uses  FROM autoflow        WHERE protName = l_name LOCK IN SHARE MODE;
      SELECT COUNT(*) INTO l_count FROM autoflowHistory WHERE protName = l_name LOCK IN SHARE MODE;
      IF ( l_uses + l_count > 0 ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERRNO = @PROTOCOL_IN_USE;
        SET @US3_LAST_ERROR = 'The protocol is in use in a GMP run';
        LEAVE body;
      END IF;
    ELSE
      SELECT COUNT(*) INTO l_uses  FROM autoflow                  WHERE aprofileGUID = l_guid LOCK IN SHARE MODE;
      SELECT COUNT(*) INTO l_count FROM autoflowHistory           WHERE aprofileGUID = l_guid LOCK IN SHARE MODE;
      SET l_uses = l_uses + l_count;
      SELECT COUNT(*) INTO l_count FROM autoflowAnalysis          WHERE aprofileGUID = l_guid LOCK IN SHARE MODE;
      SET l_uses = l_uses + l_count;
      SELECT COUNT(*) INTO l_count FROM autoflowAnalysisHistory   WHERE aprofileGUID = l_guid LOCK IN SHARE MODE;
      IF ( l_uses + l_count > 0 ) THEN
        SET l_outcome = 'IN_USE';
        SET @US3_LAST_ERRNO = @PROTOCOL_IN_USE;
        SET @US3_LAST_ERROR = 'The analysis profile is in use in a GMP run';
        LEAVE body;
      END IF;
    END IF;

    -- Writes: the dependent rows, then the record
    SET @s1_stage = 'delete';
    IF ( p_kind = 'protocol' ) THEN
      DELETE FROM protocolAprofile WHERE protocolID = p_id;
      DELETE FROM protocolPerson   WHERE protocolID = p_id;
      DELETE FROM protocol         WHERE protocolID = p_id;
    ELSE
      DELETE i
      FROM   autoflowReportItem i
      JOIN   autoflowReport r ON ( r.reportID = i.reportID )
      WHERE  r.aprofileID = p_id;
      DELETE FROM autoflowReport WHERE aprofileID = p_id;
      DELETE FROM analysisprofile WHERE aprofileID = p_id;
    END IF;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', IF( p_kind = 'protocol', 'protocol', 'analysisprofile' ), 'id', CAST( p_id AS SIGNED ) ) ),
      receipt = JSON_OBJECT( 'id', CAST( p_id AS SIGNED ), 'revision', CAST( l_cur_rev AS UNSIGNED ) )
    WHERE operationID = l_key;

    SET l_target   = p_id;
    SET l_revision = l_cur_rev;
    SET l_outcome  = 'DELETED';
  END body;

  SET @s1_stage = 'finish';
  IF ( l_outcome IN ( 'DELETED', 'REPLAYED' ) ) THEN
    IF ( l_own = 1 ) THEN
      COMMIT;
    ELSEIF ( l_sp = 1 ) THEN
      RELEASE SAVEPOINT pw_delete;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT pw_delete;
      RELEASE SAVEPOINT pw_delete;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'DELETED', 'REPLAYED' ) ) THEN
    SET l_target   = NULL;
    SET l_revision = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_target AS target_id, l_revision AS revision;

END$$

-- Deletes one protocol with its owner links; the analysis profile with the same GUID is not touched
DROP PROCEDURE IF EXISTS delete_protocol_atomic$$
CREATE PROCEDURE delete_protocol_atomic( p_person_guid       CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_expected_revision BIGINT UNSIGNED,
                                         p_protocol_id       INT )
  MODIFIES SQL DATA

BEGIN
  CALL run_protocol_delete_core( 'protocol', p_person_guid, p_credential, p_contract_version,
                                 p_request_key, p_expected_revision, p_protocol_id );
END$$

-- Deletes one analysis profile with its reports and their items
DROP PROCEDURE IF EXISTS delete_aprofile_atomic$$
CREATE PROCEDURE delete_aprofile_atomic( p_person_guid       CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_expected_revision BIGINT UNSIGNED,
                                         p_aprofile_id       INT )
  MODIFIES SQL DATA

BEGIN
  CALL run_protocol_delete_core( 'aprofile', p_person_guid, p_credential, p_contract_version,
                                 p_request_key, p_expected_revision, p_aprofile_id );
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS protocol_write_capabilities$$
CREATE PROCEDURE protocol_write_capabilities( p_person_guid CHAR(36),
                                              p_credential  VARCHAR(80) )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET @US3_ID = NULL;
  SET l_status = verify_user( p_person_guid, p_credential );
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status = @OK ) THEN
    SELECT 'OK' AS outcome, 'save_run_protocol' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'delete_protocol_atomic', 1
    UNION ALL
    SELECT 'OK', 'delete_aprofile_atomic', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

-- The stored revision of one protocol, for the caller to pass as expected_revision. Same access as get_protocol_info.
DROP PROCEDURE IF EXISTS get_protocol_revision$$
CREATE PROCEDURE get_protocol_revision( p_person_guid CHAR(36),
                                        p_credential  VARCHAR(80),
                                        p_protocol_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_rev        BIGINT UNSIGNED;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET l_status = verify_protocol_permission( p_person_guid, p_credential, p_protocol_id );
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status = @NO_PROTOCOL AND verify_userlevel( p_person_guid, p_credential, @US3_ADMIN ) = @OK ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSEIF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSE
    SELECT GREATEST( p.rowVersion,
                     COALESCE( ( SELECT MAX( rowVersion ) FROM protocolPerson   WHERE protocolID = p.protocolID ), 0 ),
                     COALESCE( ( SELECT MAX( rowVersion ) FROM protocolAprofile WHERE protocolID = p.protocolID ), 0 ) )
    INTO   l_rev
    FROM   protocol p WHERE p.protocolID = p_protocol_id;
    SELECT 'OK' AS outcome, l_rev AS revision;
  END IF;
END$$

-- The stored revision of one analysis profile, for the caller to pass as expected_revision.
-- Access is the delete's: the owners of the protocol that shares the profile's GUID, or an administrator.
DROP PROCEDURE IF EXISTS get_aprofile_revision$$
CREATE PROCEDURE get_aprofile_revision( p_person_guid CHAR(36),
                                        p_credential  VARCHAR(80),
                                        p_aprofile_id INT )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_prot_id    INT DEFAULT NULL;
  DECLARE l_exists     INT;
  DECLARE l_rev        BIGINT UNSIGNED;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SELECT COUNT(*) INTO l_exists FROM analysisprofile WHERE aprofileID = p_aprofile_id;
  SELECT MIN( p.protocolID ) INTO l_prot_id
  FROM   analysisprofile a JOIN protocol p ON ( p.protocolGUID = a.aprofileGUID )
  WHERE  a.aprofileID = p_aprofile_id;
  IF ( l_prot_id IS NULL ) THEN
    SET l_status = verify_userlevel( p_person_guid, p_credential, @US3_ADMIN );
  ELSE
    SET l_status = verify_protocol_permission( p_person_guid, p_credential, l_prot_id );
  END IF;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS revision;
  ELSEIF ( l_exists = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS revision;
  ELSE
    SELECT GREATEST( a.rowVersion,
                     COALESCE( ( SELECT MAX( rowVersion ) FROM autoflowReport WHERE aprofileID = a.aprofileID ), 0 ),
                     COALESCE( ( SELECT MAX( i.rowVersion ) FROM autoflowReportItem i
                                 JOIN autoflowReport r ON ( r.reportID = i.reportID )
                                 WHERE r.aprofileID = a.aprofileID ), 0 ) )
    INTO   l_rev
    FROM   analysisprofile a WHERE a.aprofileID = p_aprofile_id;
    SELECT 'OK' AS outcome, l_rev AS revision;
  END IF;
END$$

DELIMITER ;
