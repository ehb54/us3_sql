-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Access administration: the institution entitlement, flat groups, policy revisions, and the owner's
-- shares (protocol runs, delegation, component reuse). Every change is made by a definer procedure that
-- takes a sign-in token the database verifies (us3_session_actor) and is audited in access_audit.
-- Reading is always allowed to the roles that manage access; changing needs a valid entitlement, so an
-- expired site keeps its data and sees it read-only. The baseline applies at and after expiry.

DELIMITER $$

DROP FUNCTION IF EXISTS us3_utc_now$$
CREATE FUNCTION us3_utc_now()
  RETURNS DATETIME
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN claim_clock_utc();
END$$

DROP FUNCTION IF EXISTS us3_access_valid$$
CREATE FUNCTION us3_access_valid()
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_now DATETIME;
  DECLARE l_n   INT DEFAULT 0;

  SET l_now = us3_utc_now();
  SELECT COUNT(*) INTO l_n
  FROM   access_entitlement
  WHERE  entitlementID = 1 AND valid_from_utc <= l_now AND valid_until_utc > l_now;

  RETURN ( l_n > 0 );
END$$

-- The level a person works at: the stored level, raised by the groups while the entitlement is valid.
-- Account administrators (0) and levels 4 and above are never changed by a group.
DROP FUNCTION IF EXISTS us3_effective_level$$
CREATE FUNCTION us3_effective_level( p_personID INT, p_base INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_group INT DEFAULT NULL;

  IF ( p_base IS NULL OR p_base < 1 OR p_base >= 4 OR us3_access_valid() = 0 ) THEN
    RETURN p_base;
  END IF;

  SELECT MAX( g.userlevel ) INTO l_group
  FROM   access_group_member m
  JOIN   access_group g ON g.groupID = m.groupID
  WHERE  m.personID = p_personID;

  RETURN GREATEST( p_base, COALESCE( l_group, p_base ) );
END$$

-- Whether a level holds an editable action: the baseline, or the active revision's override while the
-- entitlement is valid. NULL for an action the baseline does not know, which no caller may read as a grant.
DROP FUNCTION IF EXISTS us3_policy_allows$$
CREATE FUNCTION us3_policy_allows( p_action VARCHAR(64), p_level INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_allowed  TINYINT DEFAULT NULL;
  DECLARE l_editable TINYINT DEFAULT 0;
  DECLARE l_over     TINYINT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_over = l_over;

  -- A level the baseline has no row for holds nothing for a known action
  IF ( NOT EXISTS ( SELECT 1 FROM access_policy_baseline WHERE action_key = p_action ) ) THEN
    RETURN NULL;
  END IF;

  SELECT MAX( allowed ), MAX( editable ) INTO l_allowed, l_editable
  FROM   access_policy_baseline
  WHERE  action_key = p_action AND userlevel = p_level;
  SET l_allowed = COALESCE( l_allowed, 0 );

  IF ( l_editable = 1 AND us3_access_valid() = 1 ) THEN
    SELECT MAX( o.allowed ) INTO l_over
    FROM   access_policy_override o
    JOIN   access_policy_revision r ON r.revisionID = o.revisionID AND r.active = 1
    WHERE  o.action_key = p_action AND o.userlevel = p_level;
    IF ( l_over IS NOT NULL ) THEN
      RETURN l_over;
    END IF;
  END IF;

  RETURN l_allowed;
END$$

DROP PROCEDURE IF EXISTS us3_access_audit$$
CREATE PROCEDURE us3_access_audit( p_action VARCHAR(40), p_actor INT, p_type VARCHAR(40), p_id VARCHAR(64),
                                   p_old LONGTEXT, p_new LONGTEXT, p_reason VARCHAR(255) )
  MODIFIES SQL DATA

BEGIN
  INSERT INTO access_audit ( action, actor_personID, target_type, target_id, old_values, new_values, reason, created_at_utc )
  VALUES ( p_action, p_actor, p_type, p_id, p_old, p_new, p_reason, us3_utc_now() );
END$$

-- The status of the entitlement: 1 when it is valid now, and when it ends
DROP PROCEDURE IF EXISTS access_entitlement_status$$
CREATE PROCEDURE access_entitlement_status()
  READS SQL DATA

BEGIN
  CALL config();
  SELECT @OK AS status, us3_access_valid() AS valid,
         ( SELECT valid_from_utc  FROM access_entitlement WHERE entitlementID = 1 ) AS valid_from_utc,
         ( SELECT valid_until_utc FROM access_entitlement WHERE entitlementID = 1 ) AS valid_until_utc;
END$$

-- The one writer of the entitlement. The web tier calls it after its verifier accepted the certificate;
-- the caller is a superuser or host operator. Renewal replaces the row; nothing else changes.
DROP PROCEDURE IF EXISTS access_entitlement_publish$$
CREATE PROCEDURE access_entitlement_publish( p_token VARCHAR(128), p_from DATETIME, p_until DATETIME, p_digest CHAR(64) )
  MODIFIES SQL DATA

access_entitlement_publish: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_old   VARCHAR(255) DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_level IS NULL OR l_level < 4 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_entitlement_publish;
  END IF;
  IF ( p_from IS NULL OR p_until IS NULL OR p_until <= p_from OR p_digest IS NULL OR CHAR_LENGTH( p_digest ) <> 64 ) THEN
    SELECT @CONSTRAINT_FAILED AS status;
    LEAVE access_entitlement_publish;
  END IF;

  SELECT CONCAT( valid_from_utc, ' to ', valid_until_utc ) INTO l_old FROM access_entitlement WHERE entitlementID = 1;
  REPLACE INTO access_entitlement ( entitlementID, valid_from_utc, valid_until_utc, digest, published_by, published_at_utc )
  VALUES ( 1, p_from, p_until, p_digest, l_actor, us3_utc_now() );
  CALL us3_access_audit( 'ENTITLEMENT_PUBLISH', l_actor, 'entitlement', '1', l_old, CONCAT( p_from, ' to ', p_until ), NULL );
  SELECT @OK AS status;
END$$

-- ------------------------------------------------------------------ groups

-- Who may manage groups: account administrators and superusers/host operators, for people they may manage
DROP FUNCTION IF EXISTS us3_access_group_manager$$
CREATE FUNCTION us3_access_group_manager( p_actor INT )
  RETURNS TINYINT
  READS SQL DATA

BEGIN
  DECLARE l_level INT DEFAULT NULL;
  SELECT userlevel INTO l_level FROM people WHERE personID = p_actor;
  RETURN ( l_level IN ( 0, 4, 5 ) );
END$$

DROP PROCEDURE IF EXISTS access_group_create$$
CREATE PROCEDURE access_group_create( p_token VARCHAR(128), p_name VARCHAR(80), p_description VARCHAR(255), p_userlevel INT )
  MODIFIES SQL DATA

access_group_create: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_new   INT DEFAULT 0;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR us3_access_group_manager( l_actor ) = 0 OR us3_access_valid() = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS groupID;
    LEAVE access_group_create;
  END IF;
  IF ( p_name IS NULL OR TRIM( p_name ) = '' OR p_userlevel IS NULL OR p_userlevel < 1 OR p_userlevel > 3 ) THEN
    SELECT @CONSTRAINT_FAILED AS status, 0 AS groupID;
    LEAVE access_group_create;
  END IF;

  INSERT INTO access_group ( name, description, userlevel, created_by, created_at_utc )
  VALUES ( TRIM( p_name ), p_description, p_userlevel, l_actor, us3_utc_now() );
  IF ( duplicate_key = 1 ) THEN
    SELECT @INSERTDUP AS status, 0 AS groupID;
    LEAVE access_group_create;
  END IF;
  SET l_new = LAST_INSERT_ID();   -- the audit insert below changes it
  CALL us3_access_audit( 'GROUP_CREATE', l_actor, 'group', l_new, NULL,
                         JSON_OBJECT( 'name', TRIM( p_name ), 'userlevel', CAST( p_userlevel AS SIGNED ) ), NULL );
  SELECT @OK AS status, l_new AS groupID;
END$$

DROP PROCEDURE IF EXISTS access_group_update$$
CREATE PROCEDURE access_group_update( p_token VARCHAR(128), p_groupID INT, p_name VARCHAR(80), p_description VARCHAR(255), p_userlevel INT )
  MODIFIES SQL DATA

access_group_update: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_old   LONGTEXT DEFAULT NULL;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR us3_access_group_manager( l_actor ) = 0 OR us3_access_valid() = 0 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_group_update;
  END IF;
  IF ( p_name IS NULL OR TRIM( p_name ) = '' OR p_userlevel IS NULL OR p_userlevel < 1 OR p_userlevel > 3 ) THEN
    SELECT @CONSTRAINT_FAILED AS status;
    LEAVE access_group_update;
  END IF;
  SELECT JSON_OBJECT( 'name', name, 'userlevel', userlevel ) INTO l_old FROM access_group WHERE groupID = p_groupID;
  IF ( l_old IS NULL ) THEN
    SELECT @NO_PERSON AS status;
    LEAVE access_group_update;
  END IF;
  UPDATE access_group SET name = TRIM( p_name ), description = p_description, userlevel = p_userlevel WHERE groupID = p_groupID;
  IF ( duplicate_key = 1 ) THEN
    SELECT @INSERTDUP AS status;
    LEAVE access_group_update;
  END IF;
  CALL us3_access_audit( 'GROUP_UPDATE', l_actor, 'group', p_groupID, l_old,
                         JSON_OBJECT( 'name', TRIM( p_name ), 'userlevel', CAST( p_userlevel AS SIGNED ) ), NULL );
  SELECT @OK AS status;
END$$

DROP PROCEDURE IF EXISTS access_group_delete$$
CREATE PROCEDURE access_group_delete( p_token VARCHAR(128), p_groupID INT )
  MODIFIES SQL DATA

access_group_delete: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_old   LONGTEXT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR us3_access_group_manager( l_actor ) = 0 OR us3_access_valid() = 0 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_group_delete;
  END IF;
  SELECT JSON_OBJECT( 'name', name, 'userlevel', userlevel,
                      'members', ( SELECT COUNT(*) FROM access_group_member WHERE groupID = p_groupID ) )
  INTO l_old FROM access_group WHERE groupID = p_groupID;
  IF ( l_old IS NULL ) THEN
    SELECT @NO_PERSON AS status;
    LEAVE access_group_delete;
  END IF;
  DELETE FROM access_group WHERE groupID = p_groupID;
  CALL us3_access_audit( 'GROUP_DELETE', l_actor, 'group', p_groupID, l_old, NULL, NULL );
  SELECT @OK AS status;
END$$

-- A person the actor may manage: level 0 manages 0 to 3, 4 manages 0 to 5, 5 manages any; never a level-0 member
DROP PROCEDURE IF EXISTS access_group_member_add$$
CREATE PROCEDURE access_group_member_add( p_token VARCHAR(128), p_groupID INT, p_personID INT )
  MODIFIES SQL DATA

access_group_member_add: BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_alevel INT DEFAULT NULL;
  DECLARE l_tlevel INT DEFAULT NULL;
  DECLARE l_group  INT DEFAULT NULL;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR us3_access_group_manager( l_actor ) = 0 OR us3_access_valid() = 0 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_group_member_add;
  END IF;
  SELECT userlevel INTO l_alevel FROM people WHERE personID = l_actor;
  SELECT userlevel INTO l_tlevel FROM people WHERE personID = p_personID;
  SELECT groupID   INTO l_group  FROM access_group WHERE groupID = p_groupID;
  IF ( l_tlevel IS NULL ) THEN
    SELECT @NO_PERSON AS status;
    LEAVE access_group_member_add;
  END IF;
  IF ( l_group IS NULL OR l_tlevel < 1
       OR NOT ( l_alevel = 5 OR ( l_alevel = 4 AND l_tlevel <= 5 ) OR ( l_alevel = 0 AND l_tlevel <= 3 ) ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_group_member_add;
  END IF;
  INSERT INTO access_group_member ( groupID, personID, added_by, added_at_utc ) VALUES ( p_groupID, p_personID, l_actor, us3_utc_now() );
  IF ( duplicate_key = 1 ) THEN
    SELECT @INSERTDUP AS status;
    LEAVE access_group_member_add;
  END IF;
  CALL us3_access_audit( 'GROUP_MEMBER_ADD', l_actor, 'group', p_groupID, NULL, JSON_OBJECT( 'personID', CAST( p_personID AS SIGNED ) ), NULL );
  SELECT @OK AS status;
END$$

DROP PROCEDURE IF EXISTS access_group_member_remove$$
CREATE PROCEDURE access_group_member_remove( p_token VARCHAR(128), p_groupID INT, p_personID INT )
  MODIFIES SQL DATA

access_group_member_remove: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_n     INT DEFAULT 0;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR us3_access_group_manager( l_actor ) = 0 OR us3_access_valid() = 0 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_group_member_remove;
  END IF;
  SELECT COUNT(*) INTO l_n FROM access_group_member WHERE groupID = p_groupID AND personID = p_personID;
  IF ( l_n = 0 ) THEN
    SELECT @NO_PERSON AS status;
    LEAVE access_group_member_remove;
  END IF;
  DELETE FROM access_group_member WHERE groupID = p_groupID AND personID = p_personID;
  CALL us3_access_audit( 'GROUP_MEMBER_REMOVE', l_actor, 'group', p_groupID, JSON_OBJECT( 'personID', CAST( p_personID AS SIGNED ) ), NULL, NULL );
  SELECT @OK AS status;
END$$

-- Reads stay available after expiry, so an administrator can see what is retained and why access changed
DROP PROCEDURE IF EXISTS access_group_list$$
CREATE PROCEDURE access_group_list( p_token VARCHAR(128) )
  READS SQL DATA

access_group_list: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_level IS NULL OR l_level NOT IN ( 0, 3, 4, 5 ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_group_list;
  END IF;
  SELECT @OK AS status;
  SELECT g.groupID, g.name, g.description, g.userlevel,
         ( SELECT COUNT(*) FROM access_group_member m WHERE m.groupID = g.groupID ) AS members
  FROM   access_group g ORDER BY g.name;
END$$

DROP PROCEDURE IF EXISTS access_group_members$$
CREATE PROCEDURE access_group_members( p_token VARCHAR(128), p_groupID INT )
  READS SQL DATA

access_group_members: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_level IS NULL OR l_level NOT IN ( 0, 3, 4, 5 ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_group_members;
  END IF;
  SELECT @OK AS status;
  SELECT p.personID, p.fname, p.lname, p.email, m.added_at_utc
  FROM   access_group_member m JOIN people p ON p.personID = m.personID
  WHERE  m.groupID = p_groupID ORDER BY p.lname, p.fname;
END$$

-- Where a person's working level comes from: the stored level and each group, and what applies now
DROP PROCEDURE IF EXISTS access_person_roles$$
CREATE PROCEDURE access_person_roles( p_token VARCHAR(128), p_personID INT )
  READS SQL DATA

access_person_roles: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_base  INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_level IS NULL OR ( l_actor <> p_personID AND l_level NOT IN ( 0, 3, 4, 5 ) ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_person_roles;
  END IF;
  SELECT userlevel INTO l_base FROM people WHERE personID = p_personID;
  SELECT @OK AS status, l_base AS stored_level, us3_effective_level( p_personID, l_base ) AS effective_level,
         us3_access_valid() AS groups_apply;
  SELECT 'direct' AS source, NULL AS groupID, NULL AS name, l_base AS userlevel
  UNION ALL
  SELECT 'group', g.groupID, g.name, g.userlevel
  FROM   access_group_member m JOIN access_group g ON g.groupID = m.groupID WHERE m.personID = p_personID;
END$$

-- ------------------------------------------------------------------ policy

-- Replaces the active override set. p_overrides is 'action:level:allowed' items separated by commas; only
-- editable baseline cells are accepted, and one refused item refuses the whole revision.
DROP PROCEDURE IF EXISTS access_policy_publish$$
CREATE PROCEDURE access_policy_publish( p_token VARCHAR(128), p_reason VARCHAR(255), p_overrides TEXT )
  MODIFIES SQL DATA

access_policy_publish: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_rest  TEXT;
  DECLARE l_item  VARCHAR(160);
  DECLARE l_key   VARCHAR(64);
  DECLARE l_lvl   VARCHAR(8);
  DECLARE l_alw   VARCHAR(8);
  DECLARE l_rev   INT;
  DECLARE l_old   LONGTEXT DEFAULT NULL;
  DECLARE l_bad   TINYINT DEFAULT 0;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_level IS NULL OR l_level < 4 OR us3_access_valid() = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS revisionID;
    LEAVE access_policy_publish;
  END IF;
  IF ( p_reason IS NULL OR TRIM( p_reason ) = '' ) THEN
    SELECT @CONSTRAINT_FAILED AS status, 0 AS revisionID;
    LEAVE access_policy_publish;
  END IF;

  -- Validate every item before changing anything
  SET l_rest = COALESCE( p_overrides, '' );
  WHILE ( l_rest <> '' AND l_bad = 0 ) DO
    SET l_item = SUBSTRING_INDEX( l_rest, ',', 1 );
    SET l_rest = IF( LOCATE( ',', l_rest ) > 0, SUBSTRING( l_rest, LOCATE( ',', l_rest ) + 1 ), '' );
    SET l_key  = SUBSTRING_INDEX( l_item, ':', 1 );
    SET l_lvl  = SUBSTRING_INDEX( SUBSTRING_INDEX( l_item, ':', 2 ), ':', -1 );
    SET l_alw  = SUBSTRING_INDEX( l_item, ':', -1 );
    IF ( l_lvl NOT REGEXP '^[0-9]$' OR l_alw NOT IN ( '0', '1' )
         OR NOT EXISTS ( SELECT 1 FROM access_policy_baseline
                         WHERE action_key = l_key AND userlevel = CAST( l_lvl AS UNSIGNED ) AND editable = 1 ) ) THEN
      SET l_bad = 1;
    END IF;
  END WHILE;
  IF ( l_bad = 1 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS revisionID;
    LEAVE access_policy_publish;
  END IF;

  SELECT GROUP_CONCAT( CONCAT( o.action_key, ':', o.userlevel, ':', o.allowed ) ORDER BY o.action_key, o.userlevel )
  INTO   l_old
  FROM   access_policy_override o JOIN access_policy_revision r ON r.revisionID = o.revisionID AND r.active = 1;

  UPDATE access_policy_revision SET active = 0 WHERE active = 1;
  INSERT INTO access_policy_revision ( published_by, reason, published_at_utc, active )
  VALUES ( l_actor, TRIM( p_reason ), us3_utc_now(), 1 );
  SET l_rev = LAST_INSERT_ID();

  SET l_rest = COALESCE( p_overrides, '' );
  WHILE ( l_rest <> '' ) DO
    SET l_item = SUBSTRING_INDEX( l_rest, ',', 1 );
    SET l_rest = IF( LOCATE( ',', l_rest ) > 0, SUBSTRING( l_rest, LOCATE( ',', l_rest ) + 1 ), '' );
    SET l_key  = SUBSTRING_INDEX( l_item, ':', 1 );
    SET l_lvl  = SUBSTRING_INDEX( SUBSTRING_INDEX( l_item, ':', 2 ), ':', -1 );
    SET l_alw  = SUBSTRING_INDEX( l_item, ':', -1 );
    INSERT INTO access_policy_override ( revisionID, action_key, userlevel, allowed )
    VALUES ( l_rev, l_key, CAST( l_lvl AS UNSIGNED ), CAST( l_alw AS UNSIGNED ) );
  END WHILE;

  CALL us3_access_audit( 'POLICY_PUBLISH', l_actor, 'policy', l_rev, l_old, COALESCE( p_overrides, '' ), TRIM( p_reason ) );
  SELECT @OK AS status, l_rev AS revisionID;
END$$

-- Every editable cell with its baseline, its effective value and where the effective value comes from
DROP PROCEDURE IF EXISTS access_policy_effective$$
CREATE PROCEDURE access_policy_effective( p_token VARCHAR(128) )
  READS SQL DATA

access_policy_effective: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_level IS NULL OR l_level NOT IN ( 0, 3, 4, 5 ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_policy_effective;
  END IF;
  SELECT @OK AS status, us3_access_valid() AS overrides_apply;
  SELECT b.action_key, b.userlevel, b.allowed AS baseline_allowed,
         us3_policy_allows( b.action_key, b.userlevel ) AS effective_allowed,
         IF( us3_policy_allows( b.action_key, b.userlevel ) <> b.allowed, 'override', 'baseline' ) AS source
  FROM   access_policy_baseline b ORDER BY b.action_key, b.userlevel;
END$$

-- ------------------------------------------------------------------ owner shares

DROP FUNCTION IF EXISTS us3_owns_protocol$$
CREATE FUNCTION us3_owns_protocol( p_personID INT, p_protocolID INT )
  RETURNS TINYINT
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1 FROM protocolPerson WHERE protocolID = p_protocolID AND personID = p_personID );
END$$

-- Whether a person has an active grant to run a protocol now: entitlement valid, grant not revoked, policy allows
DROP FUNCTION IF EXISTS access_can_run_shared$$
CREATE FUNCTION access_can_run_shared( p_personID INT, p_protocolID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_level INT DEFAULT NULL;
  SELECT userlevel INTO l_level FROM people WHERE personID = p_personID AND activated = 1 AND account_enabled = 1;
  IF ( l_level IS NULL OR us3_access_valid() = 0 ) THEN
    RETURN 0;
  END IF;
  RETURN ( COALESCE( us3_policy_allows( 'protocols.run_shared', us3_effective_level( p_personID, l_level ) ), 0 ) = 1
           AND EXISTS ( SELECT 1 FROM protocol_run_grant
                        WHERE protocolID = p_protocolID AND recipientID = p_personID AND revoked_at_utc IS NULL ) );
END$$

DROP PROCEDURE IF EXISTS access_run_grant_create$$
CREATE PROCEDURE access_run_grant_create( p_token VARCHAR(128), p_protocolID INT, p_recipientID INT )
  MODIFIES SQL DATA

access_run_grant_create: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_new   INT DEFAULT 0;
  DECLARE l_alevel INT DEFAULT NULL;
  DECLARE l_rlevel INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_alevel FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_actor IS NULL OR us3_access_valid() = 0 OR l_actor = p_recipientID
       OR us3_owns_protocol( l_actor, p_protocolID ) = 0
       OR COALESCE( us3_policy_allows( 'protocols.share_for_run', us3_effective_level( l_actor, l_alevel ) ), 0 ) = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS grantID;
    LEAVE access_run_grant_create;
  END IF;
  SELECT userlevel INTO l_rlevel FROM people WHERE personID = p_recipientID AND activated = 1 AND account_enabled = 1;
  IF ( l_rlevel IS NULL ) THEN
    SELECT @NO_PERSON AS status, 0 AS grantID;
    LEAVE access_run_grant_create;
  END IF;
  IF ( COALESCE( us3_policy_allows( 'protocols.run_shared', us3_effective_level( p_recipientID, l_rlevel ) ), 0 ) = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS grantID;
    LEAVE access_run_grant_create;
  END IF;
  IF ( EXISTS ( SELECT 1 FROM protocol_run_grant WHERE protocolID = p_protocolID AND recipientID = p_recipientID AND revoked_at_utc IS NULL ) ) THEN
    SELECT @INSERTDUP AS status, 0 AS grantID;
    LEAVE access_run_grant_create;
  END IF;
  INSERT INTO protocol_run_grant ( protocolID, recipientID, grantorID, granted_at_utc )
  VALUES ( p_protocolID, p_recipientID, l_actor, us3_utc_now() );
  SET l_new = LAST_INSERT_ID();
  CALL us3_access_audit( 'RUN_GRANT', l_actor, 'protocol', p_protocolID, NULL, JSON_OBJECT( 'recipientID', CAST( p_recipientID AS SIGNED ) ), NULL );
  SELECT @OK AS status, l_new AS grantID;
END$$

-- Revoking is always allowed to the grantor, the protocol's owners and superusers, expired or not
DROP PROCEDURE IF EXISTS access_run_grant_revoke$$
CREATE PROCEDURE access_run_grant_revoke( p_token VARCHAR(128), p_grantID INT )
  MODIFIES SQL DATA

access_run_grant_revoke: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_prot  INT DEFAULT NULL;
  DECLARE l_grantor INT DEFAULT NULL;
  DECLARE l_recip INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  SELECT protocolID, grantorID, recipientID INTO l_prot, l_grantor, l_recip
  FROM   protocol_run_grant WHERE grantID = p_grantID AND revoked_at_utc IS NULL;
  IF ( l_actor IS NULL OR l_prot IS NULL ) THEN
    SELECT IF( l_actor IS NULL, @NOTPERMITTED, @NO_PERSON ) AS status;
    LEAVE access_run_grant_revoke;
  END IF;
  IF ( NOT ( l_actor = l_grantor OR us3_owns_protocol( l_actor, l_prot ) = 1 OR l_level >= 4 ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_run_grant_revoke;
  END IF;
  UPDATE protocol_run_grant SET revoked_at_utc = us3_utc_now(), revoked_by = l_actor WHERE grantID = p_grantID;
  CALL us3_access_audit( 'RUN_REVOKE', l_actor, 'protocol', l_prot, JSON_OBJECT( 'recipientID', CAST( l_recip AS SIGNED ) ), NULL, NULL );
  SELECT @OK AS status;
END$$

-- Alice lets Bob run a protocol for her. The investigator is the actor and must own the protocol.
DROP PROCEDURE IF EXISTS access_delegation_create$$
CREATE PROCEDURE access_delegation_create( p_token VARCHAR(128), p_operatorID INT, p_protocolID INT, p_until DATETIME )
  MODIFIES SQL DATA

access_delegation_create: BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_new    INT DEFAULT 0;
  DECLARE l_alevel INT DEFAULT NULL;
  DECLARE l_olevel INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_alevel FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_actor IS NULL OR us3_access_valid() = 0 OR l_actor = p_operatorID OR us3_owns_protocol( l_actor, p_protocolID ) = 0
       OR COALESCE( us3_policy_allows( 'protocols.share_for_run', us3_effective_level( l_actor, l_alevel ) ), 0 ) = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS delegationID;
    LEAVE access_delegation_create;
  END IF;
  SELECT userlevel INTO l_olevel FROM people WHERE personID = p_operatorID AND activated = 1 AND account_enabled = 1;
  IF ( l_olevel IS NULL OR ( p_until IS NOT NULL AND p_until <= us3_utc_now() ) ) THEN
    SELECT @CONSTRAINT_FAILED AS status, 0 AS delegationID;
    LEAVE access_delegation_create;
  END IF;
  INSERT INTO run_delegation ( investigatorID, operatorID, protocolID, valid_from_utc, valid_until_utc, granted_at_utc )
  VALUES ( l_actor, p_operatorID, p_protocolID, us3_utc_now(), p_until, us3_utc_now() );
  SET l_new = LAST_INSERT_ID();
  CALL us3_access_audit( 'DELEGATION_CREATE', l_actor, 'protocol', p_protocolID,
                         NULL, JSON_OBJECT( 'operatorID', CAST( p_operatorID AS SIGNED ), 'until', p_until ), NULL );
  SELECT @OK AS status, l_new AS delegationID;
END$$

DROP PROCEDURE IF EXISTS access_delegation_revoke$$
CREATE PROCEDURE access_delegation_revoke( p_token VARCHAR(128), p_delegationID INT )
  MODIFIES SQL DATA

access_delegation_revoke: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_inv   INT DEFAULT NULL;
  DECLARE l_op    INT DEFAULT NULL;
  DECLARE l_prot  INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  SELECT investigatorID, operatorID, protocolID INTO l_inv, l_op, l_prot
  FROM   run_delegation WHERE delegationID = p_delegationID AND revoked_at_utc IS NULL;
  IF ( l_actor IS NULL OR l_inv IS NULL ) THEN
    SELECT IF( l_actor IS NULL, @NOTPERMITTED, @NO_PERSON ) AS status;
    LEAVE access_delegation_revoke;
  END IF;
  IF ( NOT ( l_actor = l_inv OR l_level >= 4 ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_delegation_revoke;
  END IF;
  UPDATE run_delegation SET revoked_at_utc = us3_utc_now(), revoked_by = l_actor WHERE delegationID = p_delegationID;
  CALL us3_access_audit( 'DELEGATION_REVOKE', l_actor, 'protocol', l_prot, JSON_OBJECT( 'operatorID', CAST( l_op AS SIGNED ) ), NULL, NULL );
  SELECT @OK AS status;
END$$

DROP FUNCTION IF EXISTS access_delegation_active$$
CREATE FUNCTION access_delegation_active( p_investigatorID INT, p_operatorID INT, p_protocolID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_now DATETIME;
  IF ( us3_access_valid() = 0 ) THEN
    RETURN 0;
  END IF;
  SET l_now = us3_utc_now();
  RETURN EXISTS ( SELECT 1 FROM run_delegation
                  WHERE investigatorID = p_investigatorID AND operatorID = p_operatorID AND protocolID = p_protocolID
                    AND revoked_at_utc IS NULL AND valid_from_utc <= l_now
                    AND ( valid_until_utc IS NULL OR valid_until_utc > l_now ) );
END$$

-- Component reuse: the owner, or a public buffer, or an active grant while the entitlement is valid
DROP FUNCTION IF EXISTS us3_component_owner$$
CREATE FUNCTION us3_component_owner( p_type VARCHAR(10), p_id INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_owner INT DEFAULT NULL;
  IF ( p_type = 'buffer' ) THEN
    SELECT personID INTO l_owner FROM bufferPerson WHERE bufferID = p_id;
  ELSEIF ( p_type = 'analyte' ) THEN
    SELECT personID INTO l_owner FROM analytePerson WHERE analyteID = p_id;
  ELSEIF ( p_type = 'solution' ) THEN
    SELECT personID INTO l_owner FROM solutionPerson WHERE solutionID = p_id;
  END IF;
  RETURN l_owner;
END$$

DROP FUNCTION IF EXISTS access_can_reuse$$
CREATE FUNCTION access_can_reuse( p_personID INT, p_type VARCHAR(10), p_id INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_owner INT DEFAULT NULL;
  DECLARE l_pub   INT DEFAULT 0;
  DECLARE l_level INT DEFAULT NULL;

  SET l_owner = us3_component_owner( p_type, p_id );
  IF ( l_owner IS NULL ) THEN
    RETURN 0;
  END IF;
  IF ( l_owner = p_personID ) THEN
    RETURN 1;
  END IF;
  IF ( p_type = 'buffer' ) THEN
    SELECT COUNT(*) INTO l_pub FROM bufferPerson WHERE bufferID = p_id AND private = 0;
    IF ( l_pub > 0 ) THEN
      RETURN 1;
    END IF;
  END IF;
  SELECT userlevel INTO l_level FROM people WHERE personID = p_personID AND activated = 1 AND account_enabled = 1;
  IF ( l_level IS NULL OR us3_access_valid() = 0 ) THEN
    RETURN 0;
  END IF;
  RETURN ( COALESCE( us3_policy_allows( 'components.reuse', us3_effective_level( p_personID, l_level ) ), 0 ) = 1
           AND EXISTS ( SELECT 1 FROM component_reuse_grant
                        WHERE componentType = p_type AND componentID = p_id AND recipientID = p_personID AND revoked_at_utc IS NULL ) );
END$$

DROP PROCEDURE IF EXISTS access_component_grant_create$$
CREATE PROCEDURE access_component_grant_create( p_token VARCHAR(128), p_type VARCHAR(10), p_id INT, p_recipientID INT )
  MODIFIES SQL DATA

access_component_grant_create: BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_new    INT DEFAULT 0;
  DECLARE l_alevel INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_alevel FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_actor IS NULL OR us3_access_valid() = 0 OR l_actor = p_recipientID OR p_type NOT IN ( 'buffer', 'analyte', 'solution' )
       OR COALESCE( us3_component_owner( p_type, p_id ), 0 ) <> l_actor
       OR COALESCE( us3_policy_allows( 'components.reuse', us3_effective_level( l_actor, l_alevel ) ), 0 ) = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS grantID;
    LEAVE access_component_grant_create;
  END IF;
  IF ( NOT EXISTS ( SELECT 1 FROM people WHERE personID = p_recipientID AND activated = 1 AND account_enabled = 1 ) ) THEN
    SELECT @NO_PERSON AS status, 0 AS grantID;
    LEAVE access_component_grant_create;
  END IF;
  IF ( EXISTS ( SELECT 1 FROM component_reuse_grant WHERE componentType = p_type AND componentID = p_id
                  AND recipientID = p_recipientID AND revoked_at_utc IS NULL ) ) THEN
    SELECT @INSERTDUP AS status, 0 AS grantID;
    LEAVE access_component_grant_create;
  END IF;
  INSERT INTO component_reuse_grant ( componentType, componentID, recipientID, grantorID, granted_at_utc )
  VALUES ( p_type, p_id, p_recipientID, l_actor, us3_utc_now() );
  SET l_new = LAST_INSERT_ID();
  CALL us3_access_audit( 'COMPONENT_GRANT', l_actor, p_type, p_id, NULL, JSON_OBJECT( 'recipientID', CAST( p_recipientID AS SIGNED ) ), NULL );
  SELECT @OK AS status, l_new AS grantID;
END$$

DROP PROCEDURE IF EXISTS access_component_grant_revoke$$
CREATE PROCEDURE access_component_grant_revoke( p_token VARCHAR(128), p_grantID INT )
  MODIFIES SQL DATA

access_component_grant_revoke: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_type  VARCHAR(10) DEFAULT NULL;
  DECLARE l_id    INT DEFAULT NULL;
  DECLARE l_recip INT DEFAULT NULL;
  DECLARE l_grantor INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  SELECT componentType, componentID, recipientID, grantorID INTO l_type, l_id, l_recip, l_grantor
  FROM   component_reuse_grant WHERE grantID = p_grantID AND revoked_at_utc IS NULL;
  IF ( l_actor IS NULL OR l_type IS NULL ) THEN
    SELECT IF( l_actor IS NULL, @NOTPERMITTED, @NO_PERSON ) AS status;
    LEAVE access_component_grant_revoke;
  END IF;
  IF ( NOT ( l_actor = l_grantor OR us3_component_owner( l_type, l_id ) = l_actor OR l_level >= 4 ) ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_component_grant_revoke;
  END IF;
  UPDATE component_reuse_grant SET revoked_at_utc = us3_utc_now(), revoked_by = l_actor WHERE grantID = p_grantID;
  CALL us3_access_audit( 'COMPONENT_REVOKE', l_actor, l_type, l_id, JSON_OBJECT( 'recipientID', CAST( l_recip AS SIGNED ) ), NULL, NULL );
  SELECT @OK AS status;
END$$

-- Who can use what the actor shares, for the sharing screens
DROP PROCEDURE IF EXISTS access_shares_list$$
CREATE PROCEDURE access_shares_list( p_token VARCHAR(128) )
  READS SQL DATA

access_shares_list: BEGIN
  DECLARE l_actor INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_shares_list;
  END IF;
  SELECT @OK AS status, us3_access_valid() AS sharing_open;
  SELECT 'run' AS kind, g.grantID AS id, g.protocolID AS target, p.description AS label, g.recipientID, g.granted_at_utc
  FROM   protocol_run_grant g JOIN protocol p ON p.protocolID = g.protocolID
  WHERE  g.grantorID = l_actor AND g.revoked_at_utc IS NULL
  UNION ALL
  SELECT 'delegation', d.delegationID, d.protocolID, p.description, d.operatorID, d.granted_at_utc
  FROM   run_delegation d JOIN protocol p ON p.protocolID = d.protocolID
  WHERE  d.investigatorID = l_actor AND d.revoked_at_utc IS NULL
  UNION ALL
  SELECT CONCAT( 'component:', c.componentType ), c.grantID, c.componentID, '', c.recipientID, c.granted_at_utc
  FROM   component_reuse_grant c WHERE c.grantorID = l_actor AND c.revoked_at_utc IS NULL;
END$$

-- Access audit for the reviewer: superusers and above
DROP PROCEDURE IF EXISTS access_audit_list$$
CREATE PROCEDURE access_audit_list( p_token VARCHAR(128) )
  READS SQL DATA

access_audit_list: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SELECT userlevel INTO l_level FROM people WHERE personID = l_actor;
  END IF;
  IF ( l_level IS NULL OR l_level < 4 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE access_audit_list;
  END IF;
  SELECT @OK AS status;
  SELECT auditID, action, actor_personID, target_type, target_id, old_values, new_values, reason, created_at_utc
  FROM   access_audit ORDER BY auditID DESC LIMIT 1000;
END$$

-- Whether the person named by a GUID holds a reuse grant for a component. The caller has already been
-- verified by the procedure that asks; this only resolves the person and applies the policy and grant.
DROP FUNCTION IF EXISTS us3_reuse_granted$$
CREATE FUNCTION us3_reuse_granted( p_personGUID CHAR(36), p_type VARCHAR(10), p_id INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_person INT DEFAULT NULL;
  SELECT personID INTO l_person FROM people WHERE personGUID = p_personGUID;
  IF ( l_person IS NULL ) THEN
    RETURN 0;
  END IF;
  RETURN access_can_reuse( l_person, p_type, p_id );
END$$

-- Protocols shared with the caller for a run, for the desktop's "Shared with me" list
DROP PROCEDURE IF EXISTS get_shared_protocol_desc$$
CREATE PROCEDURE get_shared_protocol_desc( p_personGUID CHAR(36), p_password VARCHAR(80) )
  READS SQL DATA

BEGIN
  CALL config();
  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT @OK AS status;
    SELECT p.protocolID, p.description, UNIX_TIMESTAMP( p.dateUpdated ) AS dateUpdated,
           ( SELECT MIN( pp.personID ) FROM protocolPerson pp WHERE pp.protocolID = p.protocolID ) AS ownerID
    FROM   protocol p
    WHERE  access_can_run_shared( @US3_ID, p.protocolID ) = 1
    ORDER BY p.description;
  ELSE
    SELECT @US3_LAST_ERRNO AS status;
  END IF;
END$$

-- Read of a protocol: its owner, an administrator, or a person with an active run grant. The grant gives
-- no right to change or delete the protocol; those stay with verify_protocol_permission.
DROP FUNCTION IF EXISTS verify_protocol_read$$
CREATE FUNCTION verify_protocol_read( p_personGUID CHAR(36), p_password VARCHAR(80), p_protocolID INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_status INT;
  DECLARE l_errno  INT;
  DECLARE l_error  VARCHAR(255);
  DECLARE l_verified TINYINT DEFAULT 0;
  DECLARE l_shared   TINYINT DEFAULT 0;

  SET l_status = verify_protocol_permission( p_personGUID, p_password, p_protocolID );
  IF ( l_status = @OK ) THEN
    RETURN l_status;
  END IF;
  SET l_errno = @US3_LAST_ERRNO;   -- the second check below resets them
  SET l_error = @US3_LAST_ERROR;
  -- verify_user() sets @US3_ID, so it is read in a later statement
  SET l_verified = ( verify_user( p_personGUID, p_password ) = @OK );
  SET l_shared   = IF( l_verified = 1, access_can_run_shared( @US3_ID, p_protocolID ), 0 );
  IF ( l_shared = 1 ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';
    RETURN @OK;
  END IF;
  SET @US3_LAST_ERRNO = l_errno;
  SET @US3_LAST_ERROR = l_error;
  RETURN l_status;
END$$

-- Whether every component a protocol names may be shown to the actor. The protocol names its solutions by
-- description (protocol.solution1 and solution2); the XML is not parsed. A name resolves to the solutions
-- an owner of the protocol holds, or to every solution of that name when no owner holds one. Each such
-- solution, its buffer and its analytes must be owned by the actor, the investigator or an owner of the
-- protocol (the owner's own share discloses those), or the actor must pass access_can_reuse (public buffer
-- or an active reuse grant). A component with no owner row cannot be shown to be disclosable.
DROP FUNCTION IF EXISTS us3_protocol_disclosure_ok$$
CREATE FUNCTION us3_protocol_disclosure_ok( p_actor INT, p_investigatorID INT, p_protocolID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_blocked INT DEFAULT 0;

  SELECT COUNT(*) INTO l_blocked
  FROM ( SELECT 'solution' AS ctype, s.solutionID AS cid
         FROM   solution s JOIN protocol p ON s.description IN ( p.solution1, p.solution2 )
         WHERE  p.protocolID = p_protocolID
           AND  ( EXISTS ( SELECT 1 FROM solutionPerson sp JOIN protocolPerson pp ON pp.personID = sp.personID
                           WHERE  sp.solutionID = s.solutionID AND pp.protocolID = p_protocolID )
                  OR NOT EXISTS ( SELECT 1 FROM solution s2
                                  JOIN   solutionPerson sp2 ON sp2.solutionID = s2.solutionID
                                  JOIN   protocolPerson pp2 ON pp2.personID = sp2.personID AND pp2.protocolID = p_protocolID
                                  WHERE  s2.description = s.description ) )
         UNION
         SELECT 'buffer', sb.bufferID
         FROM   solution s JOIN protocol p ON s.description IN ( p.solution1, p.solution2 )
                JOIN solutionBuffer sb ON sb.solutionID = s.solutionID
         WHERE  p.protocolID = p_protocolID
           AND  ( EXISTS ( SELECT 1 FROM solutionPerson sp JOIN protocolPerson pp ON pp.personID = sp.personID
                           WHERE  sp.solutionID = s.solutionID AND pp.protocolID = p_protocolID )
                  OR NOT EXISTS ( SELECT 1 FROM solution s2
                                  JOIN   solutionPerson sp2 ON sp2.solutionID = s2.solutionID
                                  JOIN   protocolPerson pp2 ON pp2.personID = sp2.personID AND pp2.protocolID = p_protocolID
                                  WHERE  s2.description = s.description ) )
         UNION
         SELECT 'analyte', sa.analyteID
         FROM   solution s JOIN protocol p ON s.description IN ( p.solution1, p.solution2 )
                JOIN solutionAnalyte sa ON sa.solutionID = s.solutionID
         WHERE  p.protocolID = p_protocolID
           AND  ( EXISTS ( SELECT 1 FROM solutionPerson sp JOIN protocolPerson pp ON pp.personID = sp.personID
                           WHERE  sp.solutionID = s.solutionID AND pp.protocolID = p_protocolID )
                  OR NOT EXISTS ( SELECT 1 FROM solution s2
                                  JOIN   solutionPerson sp2 ON sp2.solutionID = s2.solutionID
                                  JOIN   protocolPerson pp2 ON pp2.personID = sp2.personID AND pp2.protocolID = p_protocolID
                                  WHERE  s2.description = s.description ) ) ) c
  WHERE  COALESCE( us3_component_owner( c.ctype, c.cid ), 0 ) NOT IN ( p_actor, p_investigatorID )
    AND  NOT EXISTS ( SELECT 1 FROM protocolPerson pp
                      WHERE  pp.protocolID = p_protocolID AND pp.personID = us3_component_owner( c.ctype, c.cid ) )
    AND  access_can_reuse( p_actor, c.ctype, c.cid ) = 0;

  RETURN ( l_blocked = 0 );
END$$

-- The acceptance of a run: checks, in one transaction, that the caller may run this protocol for this
-- investigator now, that the protocol is the one the caller reviewed (digest), and stores its content
-- as evidence. A repeat of the same submission with the same digest returns the first result.
DROP PROCEDURE IF EXISTS access_run_accept$$
CREATE PROCEDURE access_run_accept( p_personGUID CHAR(36), p_password VARCHAR(80), p_protocolID INT,
                                    p_investigatorID INT, p_submissionID VARCHAR(64), p_digest CHAR(64) )
  MODIFIES SQL DATA
BEGIN
  CALL access_run_accept_core( p_personGUID, p_password, NULL, p_protocolID, p_investigatorID, p_submissionID, p_digest );
END$$

-- access_run_accept's one implementation. With p_operation_id null the signed-in person accepts. Otherwise the
-- caller must be the Optima plugin's service account and the stored operator of that dispatched submission
-- accepts its reviewed protocol (optima_submit_actor), as optima_submit_accept_run does: the canonical operation ID
-- and that submission's protocol only.
DROP PROCEDURE IF EXISTS access_run_accept_core$$
CREATE PROCEDURE access_run_accept_core( p_personGUID CHAR(36), p_password VARCHAR(80), p_operation_id CHAR(36),
                                         p_protocolID INT, p_investigatorID INT, p_submissionID VARCHAR(64),
                                         p_digest CHAR(64) )
  MODIFIES SQL DATA

access_run_accept: BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_basis  VARCHAR(12) DEFAULT NULL;
  DECLARE l_xml    LONGTEXT DEFAULT NULL;
  DECLARE l_guid   CHAR(36) DEFAULT NULL;
  DECLARE l_prev   INT DEFAULT NULL;
  DECLARE l_prevd  CHAR(64) DEFAULT NULL;
  DECLARE l_new    INT DEFAULT 0;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status, 0 AS acceptID;
    LEAVE access_run_accept;
  END IF;
  SET l_actor = @US3_ID;
  IF ( p_operation_id IS NOT NULL ) THEN
    IF ( NOT ( p_operation_id REGEXP '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
               AND BINARY p_operation_id = LOWER( p_operation_id ) ) ) THEN
      SELECT @NOTPERMITTED AS status, 0 AS acceptID;
      LEAVE access_run_accept;
    END IF;
    SET l_actor = optima_submit_actor( @US3_ID, p_operation_id );
    IF ( l_actor IS NULL OR NOT ( optima_submit_protocol( p_operation_id ) <=> p_protocolID ) ) THEN
      SELECT @NOTPERMITTED AS status, 0 AS acceptID;
      LEAVE access_run_accept;
    END IF;
  END IF;

  IF ( p_submissionID IS NULL OR TRIM( p_submissionID ) = '' OR p_digest IS NULL OR CHAR_LENGTH( p_digest ) <> 64 ) THEN
    SELECT @CONSTRAINT_FAILED AS status, 0 AS acceptID;
    LEAVE access_run_accept;
  END IF;

  -- A repeat of an accepted submission
  SELECT acceptID, digest INTO l_prev, l_prevd FROM access_accepted_run WHERE submissionID = p_submissionID;
  IF ( l_prev IS NOT NULL ) THEN
    IF ( l_prevd = p_digest AND ( SELECT accepted_by FROM access_accepted_run WHERE acceptID = l_prev ) = l_actor ) THEN
      SELECT @OK AS status, l_prev AS acceptID;
    ELSE
      SELECT @INSERTDUP AS status, 0 AS acceptID;
    END IF;
    LEAVE access_run_accept;
  END IF;

  SELECT xml, protocolGUID INTO l_xml, l_guid FROM protocol WHERE protocolID = p_protocolID;
  IF ( l_xml IS NULL ) THEN
    SELECT @NO_PROTOCOL AS status, 0 AS acceptID;
    LEAVE access_run_accept;
  END IF;

  -- Who runs for whom
  IF ( p_investigatorID = l_actor AND us3_owns_protocol( l_actor, p_protocolID ) = 1 ) THEN
    SET l_basis = 'owner';
  ELSEIF ( p_investigatorID = l_actor AND access_can_run_shared( l_actor, p_protocolID ) = 1 ) THEN
    SET l_basis = 'share';
  ELSEIF ( p_investigatorID <> l_actor AND access_delegation_active( p_investigatorID, l_actor, p_protocolID ) = 1 ) THEN
    SET l_basis = 'delegation';
  END IF;
  IF ( l_basis IS NULL ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS acceptID;
    LEAVE access_run_accept;
  END IF;

  -- A shared or delegated run discloses the protocol's components to the caller: those owned by a third
  -- party need a reuse grant or must be public. The refusal names nothing.
  IF ( l_basis <> 'owner' AND us3_protocol_disclosure_ok( l_actor, p_investigatorID, p_protocolID ) = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS acceptID;
    LEAVE access_run_accept;
  END IF;

  -- The protocol the caller reviewed must be the one stored now
  IF ( SHA2( l_xml, 256 ) <> p_digest ) THEN
    SELECT @STATUS_CHANGED AS status, 0 AS acceptID;
    LEAVE access_run_accept;
  END IF;

  INSERT INTO access_accepted_run ( submissionID, protocolID, protocolGUID, protocol_xml, digest, accepted_by,
                                    investigatorID, basis, accepted_at_utc )
  VALUES ( p_submissionID, p_protocolID, l_guid, l_xml, p_digest, l_actor, p_investigatorID, l_basis, us3_utc_now() );
  IF ( duplicate_key = 1 ) THEN
    SELECT @INSERTDUP AS status, 0 AS acceptID;
    LEAVE access_run_accept;
  END IF;
  SET l_new = LAST_INSERT_ID();
  CALL us3_access_audit( 'RUN_ACCEPT', l_actor, 'protocol', p_protocolID, NULL,
                         JSON_OBJECT( 'acceptID', CAST( l_new AS SIGNED ), 'investigatorID', CAST( p_investigatorID AS SIGNED ), 'basis', l_basis ), NULL );
  SELECT @OK AS status, l_new AS acceptID;
END$$

-- The accepted inputs of a run, for the person who accepted it, its investigator and administrators. They
-- stay readable after the source share ends or the protocol changes.
DROP PROCEDURE IF EXISTS get_accepted_run_input$$
CREATE PROCEDURE get_accepted_run_input( p_personGUID CHAR(36), p_password VARCHAR(80), p_acceptID INT )
  READS SQL DATA

get_accepted_run_input: BEGIN
  DECLARE l_ok INT DEFAULT 0;

  CALL config();
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status;
    LEAVE get_accepted_run_input;
  END IF;
  SELECT COUNT(*) INTO l_ok FROM access_accepted_run
  WHERE  acceptID = p_acceptID AND ( accepted_by = @US3_ID OR investigatorID = @US3_ID OR @USERLEVEL >= @US3_ADMIN );
  IF ( l_ok = 0 ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE get_accepted_run_input;
  END IF;
  SELECT @OK AS status;
  SELECT acceptID, submissionID, protocolID, protocolGUID, protocol_xml, digest, accepted_by, investigatorID, basis, accepted_at_utc
  FROM   access_accepted_run WHERE acceptID = p_acceptID;
END$$

-- Whether a delegate may attach data to an experiment now: a recorded import binds the experiment to an
-- accepted delegated run of this operator, and the delegation behind it is still active.
DROP FUNCTION IF EXISTS access_run_import_open$$
CREATE FUNCTION access_run_import_open( p_operatorID INT, p_experimentID INT )
  RETURNS TINYINT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN EXISTS ( SELECT 1
                  FROM   access_run_import i JOIN access_accepted_run a ON a.acceptID = i.acceptID
                  WHERE  i.experimentID = p_experimentID AND i.operatorID = p_operatorID
                    AND  a.basis = 'delegation'
                    AND  access_delegation_active( i.investigatorID, i.operatorID, a.protocolID ) = 1 );
END$$

-- The run-bound import for a delegated run. The caller must be the delegate who accepted the run, the
-- delegation must still be active, the experiment must be the investigator's own, run on an instrument the
-- caller holds a permit for, and hold no data yet. One import per accepted run: a repeat for the same
-- experiment returns the first result (also after the delegation ended), any other is refused. This records
-- and authorizes the binding; it does not write the data.
DROP PROCEDURE IF EXISTS access_run_import$$
CREATE PROCEDURE access_run_import( p_personGUID CHAR(36), p_password VARCHAR(80), p_acceptID INT, p_experimentID INT )
  MODIFIES SQL DATA

access_run_import: BEGIN
  DECLARE l_actor  INT DEFAULT NULL;
  DECLARE l_by     INT DEFAULT NULL;
  DECLARE l_inv    INT DEFAULT NULL;
  DECLARE l_prot   INT DEFAULT NULL;
  DECLARE l_basis  VARCHAR(12) DEFAULT NULL;
  DECLARE l_prev   INT DEFAULT NULL;
  DECLARE l_prevx  INT DEFAULT NULL;
  DECLARE l_instr  INT DEFAULT NULL;
  DECLARE l_deleg  INT DEFAULT NULL;
  DECLARE l_new    INT DEFAULT 0;
  DECLARE l_now    DATETIME;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  IF ( verify_user( p_personGUID, p_password ) != @OK ) THEN
    SELECT @US3_LAST_ERRNO AS status, 0 AS importID;
    LEAVE access_run_import;
  END IF;
  SET l_actor = @US3_ID;

  SELECT accepted_by, investigatorID, protocolID, basis INTO l_by, l_inv, l_prot, l_basis
  FROM   access_accepted_run WHERE acceptID = p_acceptID;
  IF ( l_by IS NULL OR l_by <> l_actor OR l_basis <> 'delegation' ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS importID;
    LEAVE access_run_import;
  END IF;

  -- A repeat of the import already made: the first result, kept as evidence after revocation
  SELECT importID, experimentID INTO l_prev, l_prevx FROM access_run_import WHERE acceptID = p_acceptID;
  IF ( l_prev IS NOT NULL ) THEN
    IF ( l_prevx = p_experimentID ) THEN
      SELECT @OK AS status, l_prev AS importID;
    ELSE
      SELECT @INSERTDUP AS status, 0 AS importID;
    END IF;
    LEAVE access_run_import;
  END IF;

  -- A new import needs the delegation now
  IF ( access_delegation_active( l_inv, l_actor, l_prot ) = 0 ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS importID;
    LEAVE access_run_import;
  END IF;

  SELECT instrumentID INTO l_instr FROM experiment WHERE experimentID = p_experimentID AND operatorID = l_actor;
  IF ( l_instr IS NULL
       OR NOT EXISTS ( SELECT 1 FROM experimentPerson WHERE experimentID = p_experimentID AND personID = l_inv )
       OR NOT EXISTS ( SELECT 1 FROM permits WHERE personID = l_actor AND instrumentID = l_instr )
       OR EXISTS ( SELECT 1 FROM rawData WHERE experimentID = p_experimentID ) ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS importID;
    LEAVE access_run_import;
  END IF;

  SET l_now = us3_utc_now();
  SELECT MAX( delegationID ) INTO l_deleg FROM run_delegation
  WHERE  investigatorID = l_inv AND operatorID = l_actor AND protocolID = l_prot
    AND  revoked_at_utc IS NULL AND valid_from_utc <= l_now AND ( valid_until_utc IS NULL OR valid_until_utc > l_now );

  INSERT INTO access_run_import ( acceptID, experimentID, operatorID, investigatorID, delegationID, imported_at_utc )
  VALUES ( p_acceptID, p_experimentID, l_actor, l_inv, l_deleg, l_now );
  IF ( duplicate_key = 1 ) THEN
    SELECT @INSERTDUP AS status, 0 AS importID;
    LEAVE access_run_import;
  END IF;
  SET l_new = LAST_INSERT_ID();
  CALL us3_access_audit( 'RUN_IMPORT', l_actor, 'protocol', l_prot, NULL,
                         JSON_OBJECT( 'importID', CAST( l_new AS SIGNED ), 'acceptID', CAST( p_acceptID AS SIGNED ), 'experimentID', CAST( p_experimentID AS SIGNED ),
                                      'investigatorID', CAST( l_inv AS SIGNED ), 'delegationID', CAST( l_deleg AS SIGNED ) ), NULL );
  SELECT @OK AS status, l_new AS importID;
END$$
