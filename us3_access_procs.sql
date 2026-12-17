-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

-- Desktop and LIMS share the same roles, policy, protocol grants, run evidence
-- and audit trail. Administration is installed separately.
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
