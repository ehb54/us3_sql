-- Host operations: the PAM identity name that host database grants are made for, and the audit
-- procedures the host pages call. The web account cannot write access_audit, so each action the host
-- pages take is recorded here, as the person the sign-in token names.

DELIMITER $$

-- Whether a PAM identity name may be used in CREATE USER, GRANT and DROP USER by the host tools:
-- a login or email without quotes, spaces or wildcards, within the column, that is not a service account
-- or one of the accounts an instance creates for itself.
DROP FUNCTION IF EXISTS us3_pam_name_ok$$
CREATE FUNCTION us3_pam_name_ok( p_name VARCHAR(255) )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  IF ( p_name IS NULL OR CHAR_LENGTH( p_name ) < 1 OR CHAR_LENGTH( p_name ) > 63 ) THEN
    RETURN 0;
  END IF;
  IF ( p_name NOT REGEXP '^[A-Za-z0-9][A-Za-z0-9._@+|-]*$' ) THEN
    RETURN 0;
  END IF;
  IF ( LOWER( p_name ) IN ( 'root', 'mysql', 'mariadb.sys', 'us3php', 'gfac', 'lims3_admin', 'limsadmin', 'grants',
                            'superuser', 'new_us3user', 'us3_notice', 'public' )
       OR LOWER( p_name ) REGEXP '_(web|sec|user)$' ) THEN
    RETURN 0;
  END IF;
  RETURN 1;
END$$

-- The person a token names when they are a host operator (stored level 5), else NULL
DROP FUNCTION IF EXISTS us3_host_actor$$
CREATE FUNCTION us3_host_actor( p_token VARCHAR(128) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
    IF ( l_level = 5 ) THEN
      RETURN l_actor;
    END IF;
  END IF;

  RETURN NULL;
END$$

-- One statement run in the support SQL page: its SHA-256 digest and whether it was a read, a write or refused.
-- The statement text is not stored.
DROP PROCEDURE IF EXISTS host_sql_audit$$
CREATE PROCEDURE host_sql_audit( p_token VARCHAR(128), p_statement_sha VARCHAR(64), p_kind VARCHAR(16) )
  MODIFIES SQL DATA

host_sql_audit: BEGIN
  DECLARE l_actor INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_host_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE host_sql_audit;
  END IF;
  IF ( p_statement_sha IS NULL OR p_statement_sha NOT REGEXP '^[0-9a-f]{64}$' OR p_kind IS NULL OR p_kind NOT IN ( 'READ', 'WRITE', 'REFUSED' ) ) THEN
    SELECT @CONSTRAINT_FAILED AS status;
    LEAVE host_sql_audit;
  END IF;

  CALL us3_access_audit( 'HOST_SQL', l_actor, 'host_sql', p_statement_sha, NULL, JSON_OBJECT( 'kind', p_kind ), p_kind );
  SELECT @OK AS status;
END$$

-- One step of a global statistics rebuild: START, DONE or REFUSED, with a short note
DROP PROCEDURE IF EXISTS host_stats_audit$$
CREATE PROCEDURE host_stats_audit( p_token VARCHAR(128), p_phase VARCHAR(16), p_detail VARCHAR(255) )
  MODIFIES SQL DATA

host_stats_audit: BEGIN
  DECLARE l_actor INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_host_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE host_stats_audit;
  END IF;
  IF ( p_phase IS NULL OR p_phase NOT IN ( 'START', 'DONE', 'REFUSED' ) ) THEN
    SELECT @CONSTRAINT_FAILED AS status;
    LEAVE host_stats_audit;
  END IF;

  CALL us3_access_audit( 'HOST_STATS', l_actor, 'global_stats', 'rebuild', NULL, JSON_OBJECT( 'phase', p_phase ), p_detail );
  SELECT @OK AS status;
END$$

-- A host database grant made, removed, left for the host command or refused for a PAM identity name.
-- Account editors (levels 0, 4 and 5) edit PAM identities. A refused name is recorded as typed.
DROP PROCEDURE IF EXISTS host_pam_audit$$
CREATE PROCEDURE host_pam_audit( p_token VARCHAR(128), p_kind VARCHAR(16), p_name VARCHAR(255), p_detail VARCHAR(255) )
  MODIFIES SQL DATA

host_pam_audit: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_actor IS NULL OR l_level NOT IN ( 0, 4, 5 ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE host_pam_audit;
  END IF;
  IF ( p_kind IS NULL OR p_kind NOT IN ( 'ADD', 'REMOVE', 'PENDING', 'REFUSED' )
       OR ( p_kind <> 'REFUSED' AND us3_pam_name_ok( p_name ) = 0 ) ) THEN
    SELECT @CONSTRAINT_FAILED AS status;
    LEAVE host_pam_audit;
  END IF;

  CALL us3_access_audit( 'PAM_GRANT', l_actor, 'pam_user', LEFT( p_name, 64 ), NULL, JSON_OBJECT( 'kind', p_kind ), p_detail );
  SELECT @OK AS status;
END$$

DELIMITER ;
