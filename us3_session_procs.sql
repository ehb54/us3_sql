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

DELIMITER $$

-- Only a password starts a session, so a token cannot make another.
DROP PROCEDURE IF EXISTS create_session$$
CREATE PROCEDURE create_session( p_personGUID CHAR(36), p_password VARCHAR(80),
                                 p_token VARCHAR(80), p_idleSeconds INT )
  MODIFIES SQL DATA
BEGIN
  DECLARE idle    INT;
  DECLARE l_now   DATETIME;

  CALL config();
  SET idle  = GREATEST( 1, LEAST( p_idleSeconds, 3600 ) );
  SET l_now = claim_clock_utc();
  IF ( check_user_password( p_personGUID, p_password ) = @OK ) THEN
    IF ( p_token REGEXP BINARY '^[0-9a-f]{64}$' ) THEN
      DELETE FROM authSession WHERE hardExpires < claim_clock_utc();
      INSERT INTO authSession ( tokenHash, personID, method, created, expires, hardExpires, idleSeconds )
      VALUES ( SHA2( p_token, 256 ), @US3_ID, 'password', l_now,
               l_now + INTERVAL idle SECOND, l_now + INTERVAL 12 HOUR, idle );
    ELSE
      SET @US3_LAST_ERRNO = @BADPASS;
      SET @US3_LAST_ERROR = 'MySQL: not a session token';
    END IF;
  END IF;

  SELECT @US3_LAST_ERRNO AS status;
END$$

-- A session for a person a registered service has verified itself. The shared
-- desktop login can execute every procedure, so this one checks its caller.
DROP PROCEDURE IF EXISTS create_session_for$$
CREATE PROCEDURE create_session_for( p_personGUID CHAR(36), p_token VARCHAR(80),
                                     p_method VARCHAR(16), p_idleSeconds INT )
  MODIFIES SQL DATA
BEGIN
  DECLARE idle    INT;
  DECLARE created INT DEFAULT 0;
  DECLARE l_now   DATETIME;

  CALL config();
  SET idle  = GREATEST( 1, LEAST( p_idleSeconds, 3600 ) );
  SET l_now = claim_clock_utc();
  -- USER() is the account the caller authenticated as. Only a person who is enabled,
  -- activated and an analyst or above gets a session, the same test check_user applies on use.
  IF ( EXISTS( SELECT 1 FROM authSessionIssuer WHERE dbUser = LEFT( USER(), LOCATE( '@', USER() ) - 1 ) )
       AND p_token REGEXP BINARY '^[0-9a-f]{64}$'
       AND p_method REGEXP BINARY '^[a-z]{1,16}$'
       AND p_method NOT IN ( 'web', 'webpam' ) ) THEN   -- those two are the web login's own
    DELETE FROM authSession WHERE hardExpires < l_now;
    INSERT INTO authSession ( tokenHash, personID, method, created, expires, hardExpires, idleSeconds )
    SELECT SHA2( p_token, 256 ), personID, p_method, l_now,
           l_now + INTERVAL idle SECOND, l_now + INTERVAL 12 HOUR, idle
    FROM   people
    WHERE  personGUID = p_personGUID
    AND    userlevel >= 2
    AND    COALESCE( activated, 0 ) = 1
    AND    COALESCE( account_enabled, 0 ) = 1;
    SET created = ROW_COUNT();
  END IF;

  SET @US3_LAST_ERRNO = IF( created = 1, @OK, @NOTPERMITTED );
  SELECT @US3_LAST_ERRNO AS status;
END$$

-- Keep a live session in use from idling out, up to its hard limit.
DROP PROCEDURE IF EXISTS renew_session$$
CREATE PROCEDURE renew_session( p_personGUID CHAR(36), p_token VARCHAR(80) )
  MODIFIES SQL DATA
BEGIN
  CALL config();
  IF ( check_user( p_personGUID, p_token ) = @OK ) THEN
    UPDATE authSession
    SET    expires = LEAST( claim_clock_utc() + INTERVAL idleSeconds SECOND, hardExpires )
    WHERE  tokenHash = SHA2( p_token, 256 ) AND personID = @US3_ID;
  END IF;
  SELECT @US3_LAST_ERRNO AS status;
END$$

DROP PROCEDURE IF EXISTS end_session$$
CREATE PROCEDURE end_session( p_personGUID CHAR(36), p_token VARCHAR(80) )
  MODIFIES SQL DATA
BEGIN
  CALL config();
  IF ( check_user( p_personGUID, p_token ) = @OK ) THEN
    DELETE FROM authSession WHERE tokenHash = SHA2( p_token, 256 ) AND personID = @US3_ID;
  END IF;
  SELECT @US3_LAST_ERRNO AS status;
END$$

-- Whether p_typed is the signed-in person's own password, for a signature. A
-- token is not accepted as the password. A PAM person's password is checked by
-- the server's PAM login, not here.
DROP PROCEDURE IF EXISTS confirm_password$$
CREATE PROCEDURE confirm_password( p_personGUID CHAR(36), p_password VARCHAR(80), p_typed VARCHAR(80) )
  READS SQL DATA
BEGIN
  DECLARE result INT;

  CALL config();
  SET result = check_user( p_personGUID, p_password );
  IF ( result = @OK ) THEN
    IF ( ( SELECT authenticatePAM FROM people WHERE personGUID = p_personGUID ) = 1 ) THEN
      SET result = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: this account is confirmed through PAM';
    ELSE
      SET result = check_user_password( p_personGUID, p_typed );
    END IF;
  END IF;
  SET @US3_LAST_ERRNO = result;
  SELECT result AS status;
END$$

DELIMITER ;
