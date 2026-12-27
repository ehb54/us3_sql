--
-- us3_procedures.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
-- Run as us3admin
--

-- Text in the routines takes the standard whatever client loads them
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- check_user needs these, so loading the procedures alone is a whole upgrade
SOURCE us3_sessions.sql

DELIMITER $$

-- Called by other procedures to set up environment
DROP PROCEDURE IF EXISTS config$$
CREATE PROCEDURE config()
BEGIN
  SET @SQL_MODE       = 'traditional';
  SET @ADMIN_EMAIL    = 'dzollars@gmail.com';
  SET @USERNAME       = LEFT( USER(), CHAR_LENGTH( USER() ) - LOCATE( '@', REVERSE( USER() ) ) );

  SELECT timediff( UTC_TIMESTAMP(), CURRENT_TIMESTAMP() ) INTO @UTC_DIFF;

-- Some error codes
  SET @OK             = 0;
  SET @ERROR          = -1;
  SET @NOT_CONNECTED  = 1;

  SET @DUP_EMAIL      = 101;
  SET @NO_ACCT        = 102;
  SET @INACTIVE       = 103;
  SET @BADPASS        = 104;
  SET @EMPTY          = 105;
  SET @BAD_CHECKSUM   = 106;

  SET @NOTPERMITTED   = 201;
  SET @BADOPERATOR    = 202;
  SET @BADLABLOCATION = 203;
  SET @BADGUID        = 204;

  SET @NOROWS         = 301;

  SET @INSERTNULL     = 401;
  SET @INSERTDUP      = 402;
  SET @DUPFIELD       = 403;
  SET @CONSTRAINT_FAILED = 404;

  SET @NO_BUFFER      = 501;
  SET @NO_COMPONENT   = 502;
  SET @NO_ROTOR       = 503;
  SET @NO_ANALYTE     = 504;
  SET @NO_LAB         = 505;
  SET @NO_PERSON      = 506;
  SET @NO_MODEL       = 507;
  SET @NO_EXPERIMENT  = 508;
  SET @NO_RAWDATA     = 509;
  SET @NO_EDITDATA    = 510;
  SET @NO_SOLUTION    = 511;
  SET @CALIB_IN_USE   = 512;    -- the rotor calibration profile is in use
  SET @ROTOR_IN_USE   = 513;    -- the rotor is in use
  SET @NO_NOISE       = 514;
  SET @NO_PROJECT     = 515;
  SET @BUFFER_IN_USE  = 516;
  SET @ANALYTE_IN_USE = 517;
  SET @SOLUTION_IN_USE = 518;
  SET @NO_CALIB        = 519;
  SET @NO_REPORT       = 520;
  SET @NO_REPORT_TRIPLE     = 521;
  SET @NO_REPORT_DOCUMENT   = 522;
  SET @NO_DOCUMENT_LINK     = 523;
  SET @MORE_THAN_SINGLE_ROW = 524;
  SET @NO_MRECS       = 525;
  SET @NO_PROTOCOL    = 526;
  SET @NO_ROTOR_CAL   = 527;
  SET @INSTRUMENT_IN_USE = 553;
  SET @PROTOCOL_IN_USE   = 554;
  SET @NO_AUTOFLOW_RECORD = 555;  
  SET @PROJECT_IN_USE    = 556;  -- the project has experiments linked to it
  SET @STATUS_CHANGED    = 561;  -- the run is not at the status the caller expected
  SET @REPORT_LINKED_ELSEWHERE = 562;  -- a report the profile names is linked to another profile
  SET @DATA_IN_USE       = 564;  -- the data is required by a GMP run
  SET @STALE_REVISION    = 565;  -- the record changed since the caller read it
  SET @LAB_IN_USE        = 566;  -- the lab still has instruments, rotors or experiments
  SET @CLAIM_BUSY        = 567;  -- the stage is held by another owner's unexpired claim
  SET @CLAIM_EXPIRED     = 568;  -- the stage is held by an expired claim
  SET @CLAIM_LEGACY      = 569;  -- the stage holds a value with no owner, such as STARTED
  SET @CLAIM_NOT_HELD    = 570;  -- the caller does not hold the claim
  SET @CLAIM_BAD_STAGE   = 571;  -- unknown claim stage or action
 
  -- Some user levels
  SET @US3_USER       = 0;
  SET @US3_PRIV       = 1;
  SET @US3_ANALYST    = 2;
  SET @US3_ADMIN      = 3;
  SET @US3_SUPER      = 4;

END$$

-- Returns the most recent error number
DROP FUNCTION IF EXISTS last_errno$$
CREATE FUNCTION last_errno()
  RETURNS INT
  NO SQL

BEGIN
  RETURN( @US3_LAST_ERRNO );

END$$

-- Returns the most recent error text message
DROP FUNCTION IF EXISTS last_error$$
CREATE FUNCTION last_error()
  RETURNS TEXT
  NO SQL

BEGIN
  RETURN( @US3_LAST_ERROR );

END$$

-- Returns the first automatically generated value successfully
--  inserted for an AUTO_INCREMENT column in the most recent
--  INSERT statement, or 0 if no rows were inserted
DROP FUNCTION IF EXISTS last_insertID$$
CREATE FUNCTION last_insertID()
  RETURNS TEXT
  NO SQL

BEGIN
  RETURN( @LAST_INSERT_ID );

END$$

-- Returns the most recent @DEBUG statement
DROP FUNCTION IF EXISTS last_debug$$
CREATE FUNCTION last_debug()
  RETURNS TEXT
  NO SQL

BEGIN
  RETURN( @DEBUG );

END$$


-- New timestamp2UCT, ensure time gaps are treated 
DROP FUNCTION IF EXISTS timestamp2UTC$$
CREATE FUNCTION timestamp2UTC( p_ts DATETIME ) 
  RETURNS DATETIME
  NO SQL
BEGIN
  DECLARE count_gmt INT;
  DECLARE utcTime   DATETIME;

  -- 1. Check for timezone table support; a named-zone CONVERT_TZ avoids reading mysql.time_zone_name,
  --    which on MariaDB 10.11 is an Aria table that makes a later SAVEPOINT in the transaction fail (1178)
  SET count_gmt = ( COALESCE( CONVERT_TZ( '2000-01-01 00:00:00', '+00:00', 'UTC' ),
                              CONVERT_TZ( '2000-01-01 00:00:00', '+00:00', 'GMT' ) ) IS NOT NULL );

  IF ( count_gmt > 0 ) THEN
    -- Try the conversion
    SET utcTime = CONVERT_TZ( p_ts, @@global.time_zone, 'UTC');

    -- 2. GAP CHECK: If input was valid but result is NULL, it's a DST gap
    IF (utcTime IS NULL AND p_ts IS NOT NULL) THEN
      -- Shift forward by 1 hour to get past the gap, then convert
      SET utcTime = CONVERT_TZ( DATE_ADD(p_ts, INTERVAL 1 HOUR), @@global.time_zone, 'UTC');
    END IF;

  ELSE
    -- 3. Fallback to manual offset if tables are missing
    SET utcTime = ADDTIME( p_ts, @UTC_DIFF );
  END IF;

  RETURN( utcTime );
END$$


-- Checks the user with the passed GUID and either a live session token or the
-- password. Every procedure's permission check comes through here.
DROP FUNCTION IF EXISTS check_user$$
CREATE FUNCTION check_user( p_personGUID CHAR(36),
                            p_password   VARCHAR(80) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_session INT;

  CALL config();
  -- Only a registered service may name a person it acts for; a value the
  -- client set itself is cleared before any procedure can use it.
  IF ( NOT caller_is_session_issuer() ) THEN
    SET @US3_ACTING_ID = NULL;
  END IF;

  SELECT COUNT(*)
  INTO   count_session
  FROM   authSession s JOIN people p ON p.personID = s.personID
  WHERE  p.personGUID  = p_personGUID
  AND    s.tokenHash   = SHA2( p_password, 256 )
  AND    s.expires     > claim_clock_utc()
  AND    s.hardExpires > claim_clock_utc()
  AND    s.method NOT IN ( 'web', 'webpam' )
  AND    p.userlevel  >= 2
  AND    COALESCE( p.activated, 0 ) = 1
  AND    COALESCE( p.account_enabled, 0 ) = 1;

  IF ( count_session = 0 ) THEN
    -- A session token that has ended is not a password guess, so it is not
    -- counted towards the lockout.
    RETURN( check_user_password_as( p_personGUID, p_password,
                                    NOT ( p_password REGEXP BINARY '^[0-9a-f]{64}$' ) ) );
  END IF;

  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;
  SELECT personID, fname, lname, phone, email, userlevel, personGUID
  INTO   @US3_ID, @FNAME, @LNAME, @PHONE, @EMAIL, @USERLEVEL, @personGUID
  FROM   people
  WHERE  personGUID = p_personGUID;

  RETURN( @OK );

END$$

-- Checks the user with the passed GUID and password; a session token does not
-- pass. account_enabled = 0 blocks login even if activated = 1
DROP FUNCTION IF EXISTS check_user_password$$
CREATE FUNCTION check_user_password( p_personGUID CHAR(36),
                            p_password   VARCHAR(80) )
  RETURNS INT
  MODIFIES SQL DATA

BEGIN
  RETURN( check_user_password_as( p_personGUID, p_password, 1 ) );
END$$

-- check_user_password, counting a wrong password towards the person's lockout
-- when p_count is 1. Ten wrong passwords within fifteen minutes refuse every
-- password for fifteen minutes; a correct one clears the count.
DROP FUNCTION IF EXISTS check_user_password_as$$
CREATE FUNCTION check_user_password_as( p_personGUID CHAR(36),
                            p_password   VARCHAR(80),
                            p_count      TINYINT )
  RETURNS INT
  MODIFIES SQL DATA

BEGIN
  DECLARE l_now             DATETIME;
  DECLARE count_user        INT;
  DECLARE md5_pw            VARCHAR(80);
  DECLARE l_password        VARCHAR(80);
  DECLARE l_activated       INT;
  DECLARE l_account_enabled INT;

  call config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;
  SET @US3_ID         = NULL;
  SET @FNAME          = NULL;
  SET @LNAME          = NULL;
  SET @PHONE          = NULL;
  SET @EMAIL          = NULL;
  SET @personGUID     = NULL;
  SET @USERLEVEL      = NULL;

  -- The hash is of the UTF-8 bytes, as the web pages store it
  SET md5_pw          = MD5( CONVERT( p_password USING utf8mb4 ) );

  SELECT COUNT(*)
  INTO   count_user
  FROM   people
  WHERE  personGUID = p_personGUID;

  IF ( TRIM( p_personGUID ) = '' ) THEN
    SET @US3_LAST_ERRNO = @EMPTY;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: The personGUID parameter to the ',
                                  'check_user function cannot be empty' );

  ELSEIF ( count_user = 0 ) THEN
    SET @US3_LAST_ERRNO = @NO_ACCT;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: The account identified by personGUID ',
                                  p_personGUID,
                                  ' is not set up correctly. ',
                                  'Please contact the administrator: ',
                                  @ADMIN_EMAIL );

  ELSE
    /* At this point we should have exactly 1 record */
    SELECT personID, password, fname, lname, phone, email, userlevel,
           activated, account_enabled, authenticatePAM, userNamePAM
    INTO   @US3_ID, l_password, @FNAME, @LNAME, @PHONE, @EMAIL, @USERLEVEL,
           l_activated, l_account_enabled, @authenticatePAM, @userNamePAM
    FROM   people
    WHERE  personGUID = p_personGUID;

    SET @personGUID   = p_personGUID;

    -- Groups raise the working level while the access entitlement is valid
    SET @USERLEVEL    = us3_effective_level( @US3_ID, @USERLEVEL );

    IF ( @USERLEVEL < 2 ) THEN
      -- disallow userlevel < 2
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: Invalid user level';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    END IF;

    IF ( @authenticatePAM != 1 AND EXISTS( SELECT 1 FROM authPasswordFailure
                                           WHERE personID = @US3_ID AND lockedUntil > claim_clock_utc() ) ) THEN
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: Too many wrong passwords. Try again in 15 minutes.';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    END IF;

    IF ( @authenticatePAM = 1
         AND EXISTS( SELECT 1 FROM authSetting WHERE name = 'procedure_only' AND value = '1' ) ) THEN
      -- Once the instance is procedure-only, a PAM person signs in only
      -- through a session made by create_session_pam.
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: PAM accounts sign in with a session on this instance';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    END IF;

    IF ( @authenticatePAM = 1 AND @USERNAME != @userNamePAM ) THEN
      -- for authenticatePAM users, the user name must match the userNamePAM
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: Invalid user name';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    END IF;

    -- A NULL password makes md5_pw NULL, which would skip the comparison, so it is refused here
    IF ( COALESCE( @authenticatePAM, 0 ) != 1 AND ( p_password IS NULL OR l_password != md5_pw ) ) THEN
      -- only check user email password if not authenticatePAM
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: Invalid password';

      IF ( p_count = 1 ) THEN
        SET l_now = claim_clock_utc();
        -- Assignments run in order, so lockedUntil sees the new count.
        INSERT INTO authPasswordFailure ( personID, failures, firstFailure )
        VALUES ( @US3_ID, 1, l_now )
        ON DUPLICATE KEY UPDATE
          failures     = IF( firstFailure < l_now - INTERVAL 15 MINUTE, 1, failures + 1 ),
          firstFailure = IF( firstFailure < l_now - INTERVAL 15 MINUTE, l_now, firstFailure ),
          lockedUntil  = IF( failures >= 10, l_now + INTERVAL 15 MINUTE, lockedUntil );
      END IF;

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    ELSEIF ( COALESCE(l_activated, 0) = 0 ) THEN
      SET @US3_LAST_ERRNO = @INACTIVE;
      IF ( COALESCE( @authenticatePAM, 0 ) != 1 ) THEN
         SET @US3_LAST_ERROR = CONCAT( 'MySQL: This account has not been activated yet. ',
                                       'Please activate your account first. ',
                                       'The activation code was sent to your e-mail address: ',
                                        @EMAIL);
      ELSE
         SET @US3_LAST_ERROR = CONCAT( 'MySQL: This account has not been activated yet. ',
                                       'Please contact your administrator' );
      END IF;

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    ELSEIF ( COALESCE(l_account_enabled, 1) = 0 ) THEN
      -- Administrator has disabled this account
      SET @US3_LAST_ERRNO = @INACTIVE;
      SET @US3_LAST_ERROR = 'MySQL: This account has been disabled. Please contact your administrator.';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    ELSE
      -- Successful login. Inside a coordinated unit of work lastLogin is not
      -- written, so the caller's people row is not locked out of order.
      -- A read-only report session sets @US3_NO_LOGIN_UPDATE and writes nothing here.
      IF ( COALESCE( @US3_COORDINATED, 0 ) <> 1 AND @US3_NO_LOGIN_UPDATE IS NULL ) THEN
        UPDATE people
        SET    lastLogin = NOW()
        WHERE  personID = @US3_ID;
      END IF;

      IF ( @US3_NO_LOGIN_UPDATE IS NULL
           AND EXISTS( SELECT 1 FROM authPasswordFailure WHERE personID = @US3_ID ) ) THEN
        DELETE FROM authPasswordFailure WHERE personID = @US3_ID;
      END IF;

      SET @US3_LAST_ERROR = '';
      SET @US3_LAST_ERRNO = @OK;

    END IF;
  END IF;

  RETURN( @US3_LAST_ERRNO );

END$$

-- Checks the user with the passed email and password
-- account_enabled = 0 blocks login even if activated = 1
DROP FUNCTION IF EXISTS check_user_email$$
CREATE FUNCTION check_user_email( p_email    VARCHAR(63),
                                  p_password VARCHAR(80) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_user        INT;
  DECLARE md5_pw            VARCHAR(80);
  DECLARE l_password        VARCHAR(80);
  DECLARE l_activated       INT;
  DECLARE l_account_enabled INT;

  call config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;
  SET @US3_ID         = NULL;
  SET @FNAME          = NULL;
  SET @LNAME          = NULL;
  SET @PHONE          = NULL;
  SET @EMAIL          = NULL;
  SET @personGUID     = NULL;
  SET @USERLEVEL      = NULL;

  -- The hash is of the UTF-8 bytes, as the web pages store it
  SET md5_pw          = MD5( CONVERT( p_password USING utf8mb4 ) );

  SELECT COUNT(*)
  INTO   count_user
  FROM   people
  WHERE  email = p_email;

  IF ( TRIM( p_email ) = '' ) THEN
    SET @US3_LAST_ERRNO = @EMPTY;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: The email parameter to the check_user_email ',
                                  'function cannot be empty' );

  ELSEIF ( count_user > 1 ) THEN
    SET @US3_LAST_ERRNO = @DUP_EMAIL;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: There was a problem with duplicate email addresses. ',
                                  'Please contact the administrator: ',
                                  @ADMIN_EMAIL );

  ELSEIF ( count_user < 1 ) THEN
    SET @US3_LAST_ERRNO = @NO_ACCT;
    SET @US3_LAST_ERROR = CONCAT( 'MySQL: The account for ',
                                  p_email,
                                  ' is not set up correctly. ',
                                  'Please contact the administrator: ',
                                  @ADMIN_EMAIL );

  ELSE
    -- At this point we should have exactly 1 record
    SELECT personID, password, fname, lname, phone, personGUID, userlevel,
           activated, account_enabled, authenticatePAM, userNamePAM
    INTO   @US3_ID, l_password, @FNAME, @LNAME, @PHONE, @personGUID, @USERLEVEL,
           l_activated, l_account_enabled, @authenticatePAM, @userNamePAM
    FROM   people
    WHERE  email = p_email;

    SET @EMAIL        = p_email;

    -- Groups raise the working level while the access entitlement is valid
    SET @USERLEVEL    = us3_effective_level( @US3_ID, @USERLEVEL );

    IF ( @USERLEVEL < 2 ) THEN
      -- disallow userlevel < 2
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: Invalid user level';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    END IF;

    IF ( @authenticatePAM = 1 AND @USERNAME != @userNamePAM ) THEN
      -- for authenticatePAM users, the user name must match the userNamePAM
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: Invalid user name';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    END IF;

    -- A NULL password makes md5_pw NULL, which would skip the comparison, so it is refused here
    IF ( COALESCE( @authenticatePAM, 0 ) != 1 AND ( p_password IS NULL OR l_password != md5_pw ) ) THEN
      -- only check user email password if not authenticatePAM
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: Invalid password';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    ELSEIF ( COALESCE(l_activated, 0) = 0 ) THEN
      SET @US3_LAST_ERRNO = @INACTIVE;
      IF ( COALESCE( @authenticatePAM, 0 ) != 1 ) THEN
         SET @US3_LAST_ERROR = CONCAT( 'MySQL: This account has not been activated yet. ',
                                       'Please activate your account first. ',
                                       'The activation code was sent to your e-mail address: ',
                                        p_email);
      ELSE
         SET @US3_LAST_ERROR = CONCAT( 'MySQL: This account has not been activated yet. ',
                                       'Please contact your administrator' );
      END IF;

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    ELSEIF ( COALESCE(l_account_enabled, 1) = 0 ) THEN
      -- Administrator has disabled this account
      SET @US3_LAST_ERRNO = @INACTIVE;
      SET @US3_LAST_ERROR = 'MySQL: This account has been disabled. Please contact your administrator.';

      SET @US3_ID     = NULL;
      SET @FNAME      = NULL;
      SET @LNAME      = NULL;
      SET @PHONE      = NULL;
      SET @EMAIL      = NULL;
      SET @personGUID = NULL;
      SET @USERLEVEL  = NULL;

      RETURN( @US3_LAST_ERRNO );

    ELSE
      -- Successful login. Inside a coordinated unit of work lastLogin is not
      -- written, so the caller's people row is not locked out of order.
      -- A read-only report session sets @US3_NO_LOGIN_UPDATE and writes nothing here.
      IF ( COALESCE( @US3_COORDINATED, 0 ) <> 1 AND @US3_NO_LOGIN_UPDATE IS NULL ) THEN
        UPDATE people
        SET    lastLogin = NOW()
        WHERE  personID  = @US3_ID;
      END IF;

      SET @US3_LAST_ERRNO = @OK;
      SET @US3_LAST_ERROR = '';

    END IF;

  END IF;

  RETURN( @US3_LAST_ERRNO );

END$$

-- Verifies that user identified by guid is the same as the
--  logged in user
DROP FUNCTION IF EXISTS verify_user$$
CREATE FUNCTION verify_user( p_personGUID CHAR(36),
                             p_password   VARCHAR(80) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE status       INT;

  CALL config();

  SET status = check_user( p_personGUID, p_password );

  RETURN( status );

END$$

-- Same as verify_user(), but also verifies userlevel
DROP FUNCTION IF EXISTS verify_userlevel$$
CREATE FUNCTION verify_userlevel( p_personGUID CHAR(36),
                                  p_password   VARCHAR(80),
                                  p_userlevel  INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE status       INT;

  CALL config();
  SET status = verify_user( p_personGUID, p_password );

  IF ( status = @OK && @USERLEVEL < p_userlevel ) THEN
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';

    SET status = @NOTPERMITTED;

  END IF;

  RETURN( status );

END$$

-- Verifies that the caller may save a record owned by p_ownerID: the caller is the
--  owner, an administrator, or holds an operator permit for p_instrumentID (for any
--  instrument when p_instrumentID is NULL). The procedures pass NULL, as the desktop lets an
--  operator permitted on any instrument save for an investigator
DROP FUNCTION IF EXISTS verify_owner_permission$$
CREATE FUNCTION verify_owner_permission( p_personGUID   CHAR(36),
                                         p_password     VARCHAR(80),
                                         p_ownerID      INT,
                                         p_instrumentID INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_callerID INT;
  DECLARE count_permits INT DEFAULT 0;

  CALL config();

  SELECT personID INTO l_callerID FROM people WHERE personGUID = p_personGUID;

  SELECT COUNT(*)
  INTO   count_permits
  FROM   permits
  WHERE  personID = l_callerID
  AND    instrumentID IS NOT NULL
  AND    ( p_instrumentID IS NULL OR instrumentID = p_instrumentID );

  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    RETURN( @US3_LAST_ERRNO );

  ELSEIF ( l_callerID <=> p_ownerID OR count_permits > 0
           OR verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';

  ELSE
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: you may not save a record for another investigator';

  END IF;

  RETURN( @US3_LAST_ERRNO );

END$$

-- Verifies that user identified by email is the same as the
--  logged in user
DROP FUNCTION IF EXISTS verify_user_email$$
CREATE FUNCTION verify_user_email( p_email    VARCHAR(63),
                                   p_password VARCHAR(80) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_user   INT;
  DECLARE status       INT;

  CALL config();

  SET status = check_user_email( p_email, p_password );

  RETURN( status );

END$$

-- Validates the user either by personGUID or email and password
-- Returns status, personGUID and email
DROP PROCEDURE IF EXISTS validate_user$$
CREATE PROCEDURE validate_user( p_personGUID CHAR(36),
                                p_email      VARCHAR(63),
                                p_password   VARCHAR(80) )
  READS SQL DATA

BEGIN
  DECLARE status       INT;

  call config();

  -- Let's see if we can validate with the guid
  SET status = check_user( p_personGUID, p_password );
  IF ( @US3_ID IS NOT NULL ) THEN
    -- We've validated with the guid
    SELECT @OK AS status;
    SELECT @personGUID AS personGUID, @EMAIL AS email;

  ELSEIF ( TRIM( p_email ) = '' ) THEN
    -- Then we were trying to validate with the guid, but failed
    SELECT @US3_LAST_ERRNO AS status;
    SELECT p_personGUID AS personGUID, p_email AS email;

  ELSE
    -- Email is not empty; can we validate using it?
    SET status = check_user_email( p_email, p_password );
    IF ( @US3_ID IS NOT NULL ) THEN
      -- We've validated with the email
      SELECT @OK AS status;
      SELECT @personGUID AS personGUID, @EMAIL AS email;

    ELSE
      -- No, can't validate either way
      SELECT @US3_LAST_ERRNO AS status;
      SELECT p_personGUID AS personGUID, p_email AS email;

    END IF;

  END IF;

END$$

DROP FUNCTION IF EXISTS check_GUID$$
CREATE FUNCTION check_GUID( p_personGUID CHAR(36),
                            p_password   VARCHAR(80),
                            p_tableGUID  CHAR(36) )
  RETURNS INT
  READS SQL DATA

BEGIN

  DECLARE pattern       CHAR(100);
  DECLARE GUID_formatOK INT;
  CALL config();

  SET @US3_LAST_ERRNO   = @OK;
  SET @US3_LAST_ERROR   = '';
  SET pattern = '^(([0-9a-fA-F]){8}-([0-9a-fA-F]){4}-([0-9a-fA-F]){4}-([0-9a-fA-F]){4}-([0-9a-fA-F]){12})$';

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    -- Does the GUID fit the pattern?
    SET p_tableGUID = TRIM( p_tableGUID );
    SELECT p_tableGUID REGEXP pattern
    INTO GUID_formatOK;

    -- Now calculate return status
    IF ( p_tableGUID = '' ) THEN
      SET @US3_LAST_ERRNO = @EMPTY;
      SET @US3_LAST_ERROR = CONCAT( 'MySQL: The GUID parameter to the check_GUID ',
                                    'function cannot be empty' );

    ELSEIF ( NOT GUID_formatOK ) THEN
      SET @US3_LAST_ERRNO = @BADGUID;
      SET @US3_LAST_ERROR = 'MySQL: The specified GUID is not the correct format';

    ELSE
      SET @US3_LAST_ERRNO = @OK;
      SET @US3_LAST_ERROR = '';

    END IF;

  END IF;

  RETURN( @US3_LAST_ERRNO );

END$$

-- Atomic procedures return one row whose first column is the outcome: SAVED, DELETED, REPLACED, REPLAYED, NOT_PERMITTED, NOT_FOUND,
-- INVALID_PAYLOAD, INCOMPATIBLE_CONTRACT, STALE_REVISION, KEY_CONFLICT, IN_USE, DUPLICATE_GUID, DUPLICATE_NAME, TRANSACTION_ACTIVE, TRANSACTION_REQUIRED, TRANSACTION_LOST, WRITE_FAILED.
SOURCE us3_people_procs.sql
SOURCE us3_access_procs.sql
SOURCE us3_investigator_save_procs.sql
SOURCE us3_buffer_procs.sql
SOURCE us3_analyte_procs.sql
SOURCE us3_exp_procs.sql
SOURCE us3_expdata_procs.sql
SOURCE us3_proj_procs.sql
SOURCE us3_hardware_procs.sql
SOURCE us3_solution_procs.sql
SOURCE us3_solution_save_procs.sql
SOURCE us3_buffer_save_procs.sql
SOURCE us3_analyte_save_procs.sql
SOURCE us3_project_save_procs.sql
SOURCE us3_delete_atomic_procs.sql
SOURCE us3_spectrum_procs.sql
SOURCE us3_model_procs.sql
SOURCE us3_mrecs_procs.sql
SOURCE us3_noise_procs.sql
SOURCE us3_model_save_procs.sql
SOURCE us3_report_procs.sql
SOURCE us3_import_run_procs.sql
SOURCE us3_timestate_procs.sql
SOURCE us3_eprofile_procs.sql
SOURCE us3_protocol_procs.sql
SOURCE us3_aprofile_procs.sql
SOURCE us3_autoflow_procs.sql
SOURCE us3_protocol_write_procs.sql
SOURCE us3_data_delete_procs.sql
SOURCE us3_refscan_procs.sql
SOURCE us3_session_procs.sql
SOURCE us3_claim_procs.sql
SOURCE us3_autoflow_txn_procs.sql
SOURCE us3_gmp_esign_procs.sql
SOURCE us3_gmp_run_procs.sql
SOURCE us3_gmp_fitmen_procs.sql
SOURCE us3_optima_import_procs.sql

DELIMITER ;
