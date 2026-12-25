-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_session_procs.sql
--
-- Sign-in sessions. check_user, in us3_procedures.sql, is where a token is
-- accepted in place of a password.
--
-- The caller makes the token, 32 bytes from a secure random source written as
-- 64 lower-case hex digits: servers before MariaDB 10.10 have no such source.
--
-- Routines are created with CREATE OR REPLACE so that EXECUTE grants on them
-- survive a reload; DROP PROCEDURE removes them.
--

DELIMITER $$

-- How long a session made by a sign-in method may last at most, in seconds.
-- A PAM session matches the usual Kerberos ticket lifetime, so a directory
-- account that is disabled stops working within that time.
CREATE OR REPLACE FUNCTION session_hard_seconds( p_method VARCHAR(16) )
  RETURNS INT
  DETERMINISTIC
BEGIN
  RETURN( IF( p_method = 'pam', 10, 12 ) * 3600 );
END$$

-- Whether the connection's account is a registered issuer: a service that
-- verifies people itself and may act for them.
CREATE OR REPLACE FUNCTION caller_is_session_issuer()
  RETURNS TINYINT
  READS SQL DATA
BEGIN
  RETURN( EXISTS( SELECT 1 FROM authSessionIssuer
                  WHERE dbUser = LEFT( USER(), CHAR_LENGTH( USER() ) - LOCATE( '@', REVERSE( USER() ) ) ) ) );
END$$

-- Records a session for a person whose identity the caller has proved, and
-- returns the status row: status, personGUID, idleSeconds and hardSeconds.
-- The client keeps hardSeconds rather than reading its own clock.
CREATE OR REPLACE PROCEDURE session_start( p_personID INT, p_token VARCHAR(80),
                                           p_method VARCHAR(16), p_idleSeconds INT )
  MODIFIES SQL DATA
BEGIN
  DECLARE idle  INT;
  DECLARE hard  INT;
  DECLARE l_now DATETIME;

  SET idle  = GREATEST( 1, LEAST( p_idleSeconds, 3600 ) );
  SET hard  = session_hard_seconds( p_method );
  SET l_now = claim_clock_utc();
  DELETE FROM authSession      WHERE hardExpires < l_now;
  DELETE FROM authSigningGrant WHERE expires < l_now;
  INSERT INTO authSession ( tokenHash, personID, method, created, expires, hardExpires, idleSeconds )
  VALUES ( SHA2( p_token, 256 ), p_personID, p_method, l_now,
           l_now + INTERVAL idle SECOND, l_now + INTERVAL hard SECOND, idle );
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SELECT @OK AS status, personGUID, idle AS idleSeconds, hard AS hardSeconds
  FROM   people WHERE personID = p_personID;
END$$

-- Whether the connection's account is a PAM login, so that the server's PAM
-- check proved the person's password. USER() names the account the client
-- asked for; with no anonymous account and only PAM accounts of that name, it
-- is also the account that authenticated. The definer needs SELECT on
-- mysql.user; without it this refuses.
CREATE OR REPLACE FUNCTION pam_login_is_proven( p_user VARCHAR(80) )
  RETURNS TINYINT
  READS SQL DATA
BEGIN
  DECLARE n_pam   INT DEFAULT 0;
  DECLARE n_other INT DEFAULT 0;
  DECLARE n_anon  INT DEFAULT 0;
  DECLARE failed  TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET failed = 1;

  SELECT COALESCE( SUM( plugin IN ( 'pam', 'auth_pam' ) ), 0 ),
         COALESCE( SUM( plugin NOT IN ( 'pam', 'auth_pam' ) ), 0 )
  INTO   n_pam, n_other
  FROM   mysql.user
  WHERE  User = p_user;
  SELECT COUNT(*) INTO n_anon FROM mysql.user WHERE User = '';

  RETURN( failed = 0 AND COALESCE( p_user, '' ) <> '' AND n_pam > 0 AND n_other = 0 AND n_anon = 0 );
END$$

-- Only a password starts a session, so a token cannot make another.
CREATE OR REPLACE PROCEDURE create_session( p_personGUID CHAR(36), p_password VARCHAR(80),
                                            p_token VARCHAR(80), p_idleSeconds INT )
  MODIFIES SQL DATA
BEGIN
  CALL config();
  IF ( check_user_password( p_personGUID, p_password ) <> @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
  ELSEIF ( p_token REGEXP BINARY '^[0-9a-f]{64}$' ) THEN
    CALL session_start( @US3_ID, p_token, 'password', p_idleSeconds );
  ELSE
    SET @US3_LAST_ERRNO = @BADPASS;
    SET @US3_LAST_ERROR = 'MySQL: not a session token';
    SELECT @US3_LAST_ERRNO AS status;
  END IF;
END$$

-- A session for the PAM person this connection logged in as. The server's PAM
-- check has proved the password, so none is passed. Returns the person's GUID
-- with the status.
CREATE OR REPLACE PROCEDURE create_session_pam( p_token VARCHAR(80), p_idleSeconds INT )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_person INT DEFAULT NULL;
  DECLARE l_count  INT DEFAULT 0;

  CALL config();
  IF ( p_token REGEXP BINARY '^[0-9a-f]{64}$' AND pam_login_is_proven( @USERNAME ) ) THEN
    SELECT COUNT(*), MIN( personID )
    INTO   l_count, l_person
    FROM   people
    WHERE  authenticatePAM = 1
    AND    userNamePAM     = @USERNAME
    AND    userlevel      >= 2
    AND    COALESCE( activated, 0 ) = 1
    AND    COALESCE( account_enabled, 0 ) = 1;
  END IF;

  IF ( l_count = 1 ) THEN
    CALL session_start( l_person, p_token, 'pam', p_idleSeconds );
  ELSE
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: this login is not a PAM sign-in for one enabled person';
    SELECT @US3_LAST_ERRNO AS status;
  END IF;
END$$

-- A session for a person a registered service has verified itself. The shared
-- desktop login can execute every procedure, so this one checks its caller.
CREATE OR REPLACE PROCEDURE create_session_for( p_personGUID CHAR(36), p_token VARCHAR(80),
                                                p_method VARCHAR(16), p_idleSeconds INT )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_person INT DEFAULT NULL;

  CALL config();
  -- Only a person who is enabled, activated and an analyst or above gets a
  -- session, the same test check_user applies on use.
  IF ( caller_is_session_issuer()
       AND p_token REGEXP BINARY '^[0-9a-f]{64}$'
       AND p_method REGEXP BINARY '^[a-z]{1,16}$'
       AND p_method NOT IN ( 'web', 'webpam' ) ) THEN   -- those two are the web login's own
    SELECT personID
    INTO   l_person
    FROM   people
    WHERE  personGUID = p_personGUID
    AND    userlevel >= 2
    AND    COALESCE( activated, 0 ) = 1
    AND    COALESCE( account_enabled, 0 ) = 1;
  END IF;

  IF ( l_person IS NOT NULL ) THEN
    CALL session_start( l_person, p_token, p_method, p_idleSeconds );
  ELSE
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SELECT @US3_LAST_ERRNO AS status;
  END IF;
END$$

-- Keep a live session in use from idling out, up to its hard limit. Returns
-- the seconds left before it idles out and before its hard limit.
CREATE OR REPLACE PROCEDURE renew_session( p_personGUID CHAR(36), p_token VARCHAR(80) )
  MODIFIES SQL DATA
BEGIN
  DECLARE l_now DATETIME;

  CALL config();
  IF ( check_user( p_personGUID, p_token ) = @OK ) THEN
    SET l_now = claim_clock_utc();
    UPDATE authSession
    SET    expires = LEAST( l_now + INTERVAL idleSeconds SECOND, hardExpires )
    WHERE  tokenHash = SHA2( p_token, 256 ) AND personID = @US3_ID;
    SELECT @US3_LAST_ERRNO AS status,
           TIMESTAMPDIFF( SECOND, l_now, expires )     AS idleSeconds,
           TIMESTAMPDIFF( SECOND, l_now, hardExpires ) AS hardSeconds
    FROM   authSession
    WHERE  tokenHash = SHA2( p_token, 256 ) AND personID = @US3_ID;
  ELSE
    SELECT @US3_LAST_ERRNO AS status;
  END IF;
END$$

CREATE OR REPLACE PROCEDURE end_session( p_personGUID CHAR(36), p_token VARCHAR(80) )
  MODIFIES SQL DATA
BEGIN
  CALL config();
  IF ( check_user( p_personGUID, p_token ) = @OK ) THEN
    DELETE FROM authSession      WHERE tokenHash = SHA2( p_token, 256 ) AND personID = @US3_ID;
    DELETE FROM authSigningGrant WHERE tokenHash = SHA2( p_token, 256 ) AND personID = @US3_ID;
  END IF;
  SELECT @US3_LAST_ERRNO AS status;
END$$

-- Records that the person just confirmed a signature, if p_token is one of
-- their live sessions. A grant is never made for a password.
CREATE OR REPLACE PROCEDURE signing_grant_record( p_personID INT, p_token VARCHAR(80) )
  MODIFIES SQL DATA
BEGIN
  IF ( EXISTS( SELECT 1 FROM authSession
               WHERE tokenHash = SHA2( p_token, 256 ) AND personID = p_personID
               AND   expires > claim_clock_utc() AND hardExpires > claim_clock_utc() ) ) THEN
    INSERT INTO authSigningGrant ( personID, tokenHash, expires )
    VALUES ( p_personID, SHA2( p_token, 256 ), claim_clock_utc() + INTERVAL 120 SECOND );
  END IF;
END$$

-- Whether p_typed is the signed-in person's own password, for a signature. A
-- token is not accepted as the password. A PAM person confirms through
-- confirm_pam_signature instead. On success a session token in p_password gets
-- a signing grant that one signature can use within two minutes.
CREATE OR REPLACE PROCEDURE confirm_password( p_personGUID CHAR(36), p_password VARCHAR(80), p_typed VARCHAR(80) )
  MODIFIES SQL DATA
BEGIN
  DECLARE result   INT;
  DECLARE l_person INT;

  CALL config();
  SET result = check_user( p_personGUID, p_password );
  IF ( result = @OK ) THEN
    SET l_person = @US3_ID;
    IF ( ( SELECT authenticatePAM FROM people WHERE personGUID = p_personGUID ) = 1 ) THEN
      SET result = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: this account is confirmed through PAM';
    ELSE
      SET result = check_user_password( p_personGUID, p_typed );
      IF ( result = @OK ) THEN
        CALL signing_grant_record( l_person, p_password );
      END IF;
    END IF;
  END IF;
  SET @US3_LAST_ERRNO = result;
  SELECT result AS status;
END$$

-- A PAM person's signature confirmation. The client opens a new PAM login with
-- the password the person typed, which the server's PAM check proves, and
-- passes the token of the session the signature belongs to.
CREATE OR REPLACE PROCEDURE confirm_pam_signature( p_personGUID CHAR(36), p_token VARCHAR(80) )
  MODIFIES SQL DATA
BEGIN
  DECLARE result INT;

  CALL config();
  SET result = check_user( p_personGUID, p_token );
  IF ( result = @OK ) THEN
    IF ( pam_login_is_proven( @USERNAME )
         AND EXISTS( SELECT 1 FROM people
                     WHERE personID = @US3_ID AND authenticatePAM = 1 AND userNamePAM = @USERNAME )
         AND EXISTS( SELECT 1 FROM authSession
                     WHERE tokenHash = SHA2( p_token, 256 ) AND personID = @US3_ID ) ) THEN
      CALL signing_grant_record( @US3_ID, p_token );
    ELSE
      SET result = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: the signature needs a PAM login as the signed-in person';
    END IF;
  END IF;
  SET @US3_LAST_ERRNO = result;
  SELECT result AS status;
END$$

-- The person a signature is made for: the signed-in person, if their session
-- holds an unused signing grant, which this uses up; otherwise NULL. Signing
-- procedures call this after check_user, with the same GUID and token.
CREATE OR REPLACE FUNCTION take_signing_grant( p_personGUID CHAR(36), p_token VARCHAR(80) )
  RETURNS INT
  MODIFIES SQL DATA
BEGIN
  DECLARE l_grant  INT DEFAULT NULL;
  DECLARE l_person INT DEFAULT NULL;

  SELECT g.grantID, g.personID
  INTO   l_grant, l_person
  FROM   authSigningGrant g JOIN people p ON p.personID = g.personID
  WHERE  p.personGUID = p_personGUID
  AND    g.tokenHash  = SHA2( p_token, 256 )
  AND    g.used IS NULL
  AND    g.expires > claim_clock_utc()
  ORDER  BY g.grantID
  LIMIT  1
  FOR UPDATE;

  IF ( l_grant IS NULL ) THEN
    RETURN( NULL );
  END IF;
  UPDATE authSigningGrant SET used = claim_clock_utc() WHERE grantID = l_grant;
  RETURN( l_person );
END$$

-- What this instance supports, so a client can choose how to sign in.
CREATE OR REPLACE PROCEDURE server_capabilities()
  READS SQL DATA
BEGIN
  SELECT 0 AS status,
         1 AS sessionTokens,
         1 AS pamSessions,
         1 AS signingGrants,
         1 AS passwordLockout,
         COALESCE( ( SELECT value = '1' FROM authSetting WHERE name = 'procedure_only' ), 0 ) AS procedureOnly;
END$$

DELIMITER ;
