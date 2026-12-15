-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_claim_procs.sql
--
-- Claims on GMP stages, for use inside a caller's transaction.
-- These procedures never start, commit or roll back a transaction and declare no handlers.
-- The caller takes the run lock (the run's autoflowStages row) first.
--
-- Stages and where they live:
--   liveUpdate, import, editing, reporting, esigning  autoflowStages               key: run ID
--   analysisFitmen                                    autoflowAnalysisStages       key: analysis request ID
--   analysisABDE                                      autoflowAnalysisABDEStages   key: run ID
--   analysisVelMwl                                    autoflowAnalysisVelMwlStages key: run ID
--
-- A free stage holds 'unknown'. A claim is a JSON object:
--   {"owner", "kind", "person", "host", "program", "since", "renewed", "expires"}
-- with times in UTC from the database clock. Any other value (such as a 'STARTED' written
-- before claims existed, or 'COMPLETED') is a legacy hold with no owner, which only
-- claim_break clears.
--
-- Every procedure returns one row: status, error, claim (the stage's value after the call)
-- and holder (the value that blocked or was replaced by the call, if any). A claim's owner ID is
-- returned only to the call that holds it. Renewing, releasing, verifying or retaking a claim
-- needs its owner ID and the same person it was taken for.
--

DELIMITER $$

DROP FUNCTION IF EXISTS claim_lifetime_seconds$$
CREATE FUNCTION claim_lifetime_seconds()
  RETURNS INT
  DETERMINISTIC NO SQL
BEGIN
  RETURN 300;
END$$

-- The server's real UTC time.  UTC_TIMESTAMP() follows a caller's SET timestamp and
-- SYSDATE() follows the caller's time_zone, so read SYSDATE() with the zone pinned to
-- UTC and put the caller's zone back.
DROP FUNCTION IF EXISTS claim_clock_utc$$
CREATE FUNCTION claim_clock_utc()
  RETURNS DATETIME
  NOT DETERMINISTIC NO SQL
BEGIN
  DECLARE l_zone VARCHAR(64) DEFAULT @@session.time_zone;
  DECLARE l_now  DATETIME;

  SET @@session.time_zone = '+00:00';
  SET l_now = SYSDATE();
  SET @@session.time_zone = l_zone;

  RETURN l_now;
END$$

DROP FUNCTION IF EXISTS claim_stage_valid$$
CREATE FUNCTION claim_stage_valid( p_stage VARCHAR(32) )
  RETURNS TINYINT
  DETERMINISTIC NO SQL
BEGIN
  RETURN p_stage IN ( 'liveUpdate', 'import', 'editing', 'reporting', 'esigning',
                      'analysisFitmen', 'analysisABDE', 'analysisVelMwl' );
END$$

DROP FUNCTION IF EXISTS claim_is_free$$
CREATE FUNCTION claim_is_free( p_value TEXT )
  RETURNS TINYINT
  DETERMINISTIC NO SQL
BEGIN
  RETURN p_value IS NULL OR p_value = 'unknown';
END$$

-- 1 for a claim written by these procedures, 0 for a free stage or a legacy value
DROP FUNCTION IF EXISTS claim_is_owned$$
CREATE FUNCTION claim_is_owned( p_value TEXT )
  RETURNS TINYINT
  DETERMINISTIC NO SQL
BEGIN
  RETURN p_value IS NOT NULL AND JSON_VALID( p_value )
         AND JSON_EXTRACT( p_value, '$.owner' ) IS NOT NULL;
END$$

DROP FUNCTION IF EXISTS claim_is_expired$$
CREATE FUNCTION claim_is_expired( p_value TEXT )
  RETURNS TINYINT
  NOT DETERMINISTIC NO SQL
BEGIN
  RETURN CAST( JSON_UNQUOTE( JSON_EXTRACT( p_value, '$.expires' ) ) AS DATETIME ) <= claim_clock_utc();
END$$

DROP FUNCTION IF EXISTS claim_owner$$
CREATE FUNCTION claim_owner( p_value TEXT )
  RETURNS VARCHAR(64)
  DETERMINISTIC NO SQL
BEGIN
  RETURN JSON_UNQUOTE( JSON_EXTRACT( p_value, '$.owner' ) );
END$$

-- The person a claim was taken for (null for an unattended job).
DROP FUNCTION IF EXISTS claim_person$$
CREATE FUNCTION claim_person( p_value TEXT )
  RETURNS INT
  DETERMINISTIC NO SQL
BEGIN
  RETURN CAST( NULLIF( JSON_UNQUOTE( JSON_EXTRACT( p_value, '$.person' ) ), 'null' ) AS SIGNED );
END$$

-- Reads a stage's value with a row lock. p_found is 0 when the stage row does not exist.
DROP PROCEDURE IF EXISTS claim_read_for_update$$
CREATE PROCEDURE claim_read_for_update( p_stage VARCHAR(32), p_key INT,
                                        OUT p_value TEXT, OUT p_found TINYINT )
  READS SQL DATA
BEGIN
  SET p_value = NULL;
  SET p_found = 0;

  IF ( p_stage IN ( 'liveUpdate', 'import', 'editing', 'reporting', 'esigning' ) ) THEN
    SELECT CASE p_stage WHEN 'liveUpdate' THEN liveUpdate
                        WHEN 'import'     THEN `import`
                        WHEN 'editing'    THEN editing
                        WHEN 'reporting'  THEN reporting
                        ELSE esigning END, 1
    INTO   p_value, p_found
    FROM   autoflowStages WHERE autoflowID = p_key FOR UPDATE;

  ELSEIF ( p_stage = 'analysisFitmen' ) THEN
    SELECT analysisFitmen, 1 INTO p_value, p_found
    FROM   autoflowAnalysisStages WHERE requestID = p_key FOR UPDATE;

  ELSEIF ( p_stage = 'analysisABDE' ) THEN
    SELECT analysisABDE, 1 INTO p_value, p_found
    FROM   autoflowAnalysisABDEStages WHERE autoflowID = p_key FOR UPDATE;

  ELSEIF ( p_stage = 'analysisVelMwl' ) THEN
    SELECT analysisVelMwl, 1 INTO p_value, p_found
    FROM   autoflowAnalysisVelMwlStages WHERE autoflowID = p_key FOR UPDATE;

  END IF;
END$$

DROP PROCEDURE IF EXISTS claim_write$$
CREATE PROCEDURE claim_write( p_stage VARCHAR(32), p_key INT, p_value TEXT )
  MODIFIES SQL DATA
BEGIN
  IF ( p_stage IN ( 'liveUpdate', 'import', 'editing', 'reporting', 'esigning' ) ) THEN
    UPDATE autoflowStages
    SET    liveUpdate = IF( p_stage = 'liveUpdate', p_value, liveUpdate ),
           `import`   = IF( p_stage = 'import',     p_value, `import` ),
           editing    = IF( p_stage = 'editing',    p_value, editing ),
           reporting  = IF( p_stage = 'reporting',  p_value, reporting ),
           esigning   = IF( p_stage = 'esigning',   p_value, esigning )
    WHERE  autoflowID = p_key;

  ELSEIF ( p_stage = 'analysisFitmen' ) THEN
    UPDATE autoflowAnalysisStages SET analysisFitmen = p_value WHERE requestID = p_key;

  ELSEIF ( p_stage = 'analysisABDE' ) THEN
    UPDATE autoflowAnalysisABDEStages SET analysisABDE = p_value WHERE autoflowID = p_key;

  ELSEIF ( p_stage = 'analysisVelMwl' ) THEN
    UPDATE autoflowAnalysisVelMwlStages SET analysisVelMwl = p_value WHERE autoflowID = p_key;

  END IF;
END$$

-- The one implementation behind the public claim procedures. It authenticates the caller.
-- p_action: take, renew, release, takeover, break or verify.
DROP PROCEDURE IF EXISTS claim_action$$
CREATE PROCEDURE claim_action( p_personGUID CHAR(36),
                               p_password   VARCHAR(80),
                               p_action     VARCHAR(16),
                               p_stage      VARCHAR(32),
                               p_key        INT,
                               p_owner      CHAR(36),
                               p_kind       VARCHAR(16),
                               p_host       VARCHAR(255),
                               p_program    VARCHAR(255) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_value  TEXT;
  DECLARE l_found  TINYINT DEFAULT 0;
  DECLARE l_holder TEXT    DEFAULT NULL;
  DECLARE l_clock  DATETIME;
  DECLARE l_now    VARCHAR(19);
  DECLARE l_exp    VARCHAR(19);
  DECLARE l_person INT;
  DECLARE l_ok     TINYINT DEFAULT 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( p_action = 'break' ) THEN
    SET l_ok = ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK );
  ELSE
    SET l_ok = ( verify_user( p_personGUID, p_password ) = @OK );
  END IF;

  IF ( NOT l_ok ) THEN
    SET l_value = NULL;

  ELSEIF ( NOT claim_stage_valid( p_stage ) ) THEN
    SET @US3_LAST_ERRNO = @CLAIM_BAD_STAGE;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: unknown claim stage ', COALESCE( p_stage, 'NULL' ) );

  ELSEIF ( p_action IN ( 'take', 'renew', 'release', 'takeover', 'verify' )
           AND ( p_owner IS NULL OR CHAR_LENGTH( p_owner ) <> 36 ) ) THEN
    SET @US3_LAST_ERRNO = @EMPTY;
    SET @US3_LAST_ERROR = 'MySQL: a claim needs a 36-character owner ID';

  ELSEIF ( p_action IN ( 'take', 'takeover' )
           AND COALESCE( p_kind, '' ) NOT IN ( 'desktop', 'plugin', 'job' ) ) THEN
    SET @US3_LAST_ERRNO = @EMPTY;
    SET @US3_LAST_ERROR = 'MySQL: a claim kind is desktop, plugin or job';

  ELSE
    CALL claim_read_for_update( p_stage, p_key, l_value, l_found );

    IF ( l_found = 0 ) THEN
      SET @US3_LAST_ERRNO = @NO_AUTOFLOW_RECORD;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: no ', p_stage, ' stage row for ', p_key );

    ELSE
      SET l_clock  = claim_clock_utc();
      SET l_now    = DATE_FORMAT( l_clock, '%Y-%m-%d %H:%i:%s' );
      SET l_exp    = DATE_FORMAT( l_clock + INTERVAL claim_lifetime_seconds() SECOND,
                                  '%Y-%m-%d %H:%i:%s' );
      SET l_person = NULLIF( COALESCE( @US3_ACTING_ID, @US3_ID ), 0 );

      IF ( p_action IN ( 'take', 'takeover' ) ) THEN
        IF ( claim_is_owned( l_value ) AND claim_owner( l_value ) = p_owner
             AND claim_person( l_value ) <=> l_person ) THEN
          -- Already ours: refresh it
          SET l_value = JSON_SET( l_value, '$.renewed', l_now, '$.expires', l_exp );
          CALL claim_write( p_stage, p_key, l_value );

        ELSEIF ( claim_is_free( l_value )
                 OR ( p_action = 'takeover' AND claim_is_owned( l_value ) AND claim_is_expired( l_value ) ) ) THEN
          SET l_holder = IF( claim_is_free( l_value ), NULL, l_value );
          SET l_value  = JSON_OBJECT( 'owner', p_owner, 'kind', p_kind, 'person', CAST( l_person AS SIGNED ),
                                      'host', p_host, 'program', p_program,
                                      'since', l_now, 'renewed', l_now, 'expires', l_exp );
          CALL claim_write( p_stage, p_key, l_value );

        ELSEIF ( NOT claim_is_owned( l_value ) ) THEN
          SET l_holder = l_value;
          SET @US3_LAST_ERRNO = @CLAIM_LEGACY;
          SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', p_stage, ' is held by a legacy value; an administrator must break it' );

        ELSEIF ( claim_is_expired( l_value ) ) THEN
          SET l_holder = l_value;
          SET @US3_LAST_ERRNO = @CLAIM_EXPIRED;
          SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', p_stage, ' is held by an expired claim; take it over to continue' );

        ELSE
          SET l_holder = l_value;
          SET @US3_LAST_ERRNO = @CLAIM_BUSY;
          SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', p_stage, ' is held by ', claim_owner( l_value ) );

        END IF;

      ELSEIF ( p_action IN ( 'renew', 'release', 'verify' ) ) THEN
        -- The owner ID and the person it was taken for: an owner ID alone is not enough
        IF ( NOT ( claim_is_owned( l_value ) AND claim_owner( l_value ) = p_owner
                   AND claim_person( l_value ) <=> l_person ) ) THEN
          SET l_holder = l_value;
          SET @US3_LAST_ERRNO = @CLAIM_NOT_HELD;
          SET @US3_LAST_ERROR = CONCAT( 'MySQL: ', p_stage, ' is not held by ', p_owner );

        ELSEIF ( p_action = 'renew' ) THEN
          SET l_value = JSON_SET( l_value, '$.renewed', l_now, '$.expires', l_exp );
          CALL claim_write( p_stage, p_key, l_value );

        ELSEIF ( p_action = 'release' ) THEN
          SET l_value = 'unknown';
          CALL claim_write( p_stage, p_key, l_value );

        ELSEIF ( claim_is_expired( l_value ) ) THEN
          -- verify: an expired claim may be taken over at any time, so it no longer counts
          SET l_holder = l_value;
          SET @US3_LAST_ERRNO = @CLAIM_EXPIRED;
          SET @US3_LAST_ERROR = CONCAT( 'MySQL: the claim on ', p_stage, ' has expired' );

        END IF;

      ELSEIF ( p_action = 'break' ) THEN
        SET l_holder = l_value;
        SET l_value  = 'unknown';
        CALL claim_write( p_stage, p_key, l_value );
        IF ( NOT claim_is_free( l_holder ) ) THEN
          CALL us3_stage_recover_audit( p_key, p_stage, l_holder, 1 );
        END IF;

      ELSE
        SET @US3_LAST_ERRNO = @CLAIM_BAD_STAGE;
        SET @US3_LAST_ERROR = CONCAT( 'MySQL: unknown claim action ', COALESCE( p_action, 'NULL' ) );

      END IF;
    END IF;
  END IF;

  -- Another holder is named by person, host and program; its owner ID stays private
  SELECT @US3_LAST_ERRNO AS status, @US3_LAST_ERROR AS error,
         IF( @US3_LAST_ERRNO = @OK OR NOT claim_is_owned( l_value ), l_value, JSON_REMOVE( l_value, '$.owner' ) ) AS claim,
         IF( claim_is_owned( l_holder ), JSON_REMOVE( l_holder, '$.owner' ), l_holder ) AS holder;

END$$

-- Takes a free stage. Busy, expired and legacy holds are refused and named in holder.
DROP PROCEDURE IF EXISTS claim_take$$
CREATE PROCEDURE claim_take( p_personGUID CHAR(36), p_password VARCHAR(80),
                             p_stage VARCHAR(32), p_key INT, p_owner CHAR(36),
                             p_kind VARCHAR(16), p_host VARCHAR(255), p_program VARCHAR(255) )
  MODIFIES SQL DATA
BEGIN
  CALL claim_action( p_personGUID, p_password, 'take', p_stage, p_key, p_owner, p_kind, p_host, p_program );
END$$

-- Takes a free stage or one whose claim has expired. The replaced claim is returned in holder.
DROP PROCEDURE IF EXISTS claim_takeover$$
CREATE PROCEDURE claim_takeover( p_personGUID CHAR(36), p_password VARCHAR(80),
                                 p_stage VARCHAR(32), p_key INT, p_owner CHAR(36),
                                 p_kind VARCHAR(16), p_host VARCHAR(255), p_program VARCHAR(255) )
  MODIFIES SQL DATA
BEGIN
  CALL claim_action( p_personGUID, p_password, 'takeover', p_stage, p_key, p_owner, p_kind, p_host, p_program );
END$$

-- Extends the owner's claim by the claim lifetime.
DROP PROCEDURE IF EXISTS claim_renew$$
CREATE PROCEDURE claim_renew( p_personGUID CHAR(36), p_password VARCHAR(80),
                              p_stage VARCHAR(32), p_key INT, p_owner CHAR(36) )
  MODIFIES SQL DATA
BEGIN
  CALL claim_action( p_personGUID, p_password, 'renew', p_stage, p_key, p_owner, NULL, NULL, NULL );
END$$

-- Frees the stage if the owner holds it.
DROP PROCEDURE IF EXISTS claim_release$$
CREATE PROCEDURE claim_release( p_personGUID CHAR(36), p_password VARCHAR(80),
                                p_stage VARCHAR(32), p_key INT, p_owner CHAR(36) )
  MODIFIES SQL DATA
BEGIN
  CALL claim_action( p_personGUID, p_password, 'release', p_stage, p_key, p_owner, NULL, NULL, NULL );
END$$

-- Confirms, with a row lock, that the owner holds an unexpired claim.
DROP PROCEDURE IF EXISTS claim_verify$$
CREATE PROCEDURE claim_verify( p_personGUID CHAR(36), p_password VARCHAR(80),
                               p_stage VARCHAR(32), p_key INT, p_owner CHAR(36) )
  MODIFIES SQL DATA
BEGIN
  CALL claim_action( p_personGUID, p_password, 'verify', p_stage, p_key, p_owner, NULL, NULL, NULL );
END$$

-- Administrators only: frees the stage whatever holds it. The broken value is returned in holder.
DROP PROCEDURE IF EXISTS claim_break$$
CREATE PROCEDURE claim_break( p_personGUID CHAR(36), p_password VARCHAR(80),
                              p_stage VARCHAR(32), p_key INT )
  MODIFIES SQL DATA
BEGIN
  CALL claim_action( p_personGUID, p_password, 'break', p_stage, p_key, NULL, NULL, NULL, NULL );
END$$

DELIMITER ;
