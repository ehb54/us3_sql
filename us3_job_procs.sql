-- HPC jobs and dispatch: who a job's people are, and who may view, cancel, submit and be dispatched.
-- Pages and the dispatch worker ask these routines instead of applying their own rules. A decision uses the
-- person's effective level (groups included) read now, never a level the caller carries.

DELIMITER $$

-- The level a person works at, or NULL when there is no such person
DROP FUNCTION IF EXISTS us3_person_authority$$
CREATE FUNCTION us3_person_authority( p_personID INT )
  RETURNS INT
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_base INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_base = NULL;

  SELECT userlevel INTO l_base FROM people WHERE personID = p_personID;
  IF ( l_base IS NULL ) THEN
    RETURN NULL;
  END IF;
  RETURN us3_effective_level( p_personID, l_base );
END$$

-- What the dispatch worker rechecks for a request's submitter. No row when the person does not exist.
DROP PROCEDURE IF EXISTS dispatch_person_authority$$
CREATE PROCEDURE dispatch_person_authority( p_personID INT )
  READS SQL DATA

BEGIN
  SELECT us3_person_authority( personID ) AS effective_level, activated, account_enabled, clusterAuthorizations
  FROM   people
  WHERE  personID = p_personID;
END$$

-- How a person takes part in a job, by id: 'submitter', 'investigator' or NULL. The HPC request names its
-- people by GUID and the dispatch request by id; either or both may be given.
DROP FUNCTION IF EXISTS us3_job_participant$$
CREATE FUNCTION us3_job_participant( p_personID INT, p_HPCAnalysisRequestID INT, p_dispatchRequestID INT )
  RETURNS VARCHAR(12)
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  DECLARE l_guid CHAR(36) DEFAULT NULL;
  DECLARE l_sub  INT DEFAULT 0;
  DECLARE l_inv  INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_guid = l_guid;

  IF ( p_personID IS NULL ) THEN
    RETURN NULL;
  END IF;
  SELECT personGUID INTO l_guid FROM people WHERE personID = p_personID;

  IF ( p_HPCAnalysisRequestID IS NOT NULL AND l_guid IS NOT NULL AND l_guid <> '' ) THEN
    SELECT COUNT(*) INTO l_sub FROM HPCAnalysisRequest
    WHERE  HPCAnalysisRequestID = p_HPCAnalysisRequestID AND submitterGUID = l_guid;
    SELECT COUNT(*) INTO l_inv FROM HPCAnalysisRequest
    WHERE  HPCAnalysisRequestID = p_HPCAnalysisRequestID AND investigatorGUID = l_guid;
  END IF;
  IF ( p_dispatchRequestID IS NOT NULL ) THEN
    SELECT l_sub + COUNT(*) INTO l_sub FROM dispatch_request
    WHERE  dispatchRequestID = p_dispatchRequestID AND submitterID = p_personID;
    SELECT l_inv + COUNT(*) INTO l_inv FROM dispatch_request
    WHERE  dispatchRequestID = p_dispatchRequestID AND investigatorID = p_personID;
  END IF;

  IF ( l_sub > 0 ) THEN
    RETURN 'submitter';
  END IF;
  IF ( l_inv > 0 ) THEN
    RETURN 'investigator';
  END IF;
  RETURN NULL;
END$$

-- Whether the signed-in person may cancel a job of this instance. Give the HPC request, the dispatch
-- request or both. One rule for every page:
--   level 2 cancels a job they submitted or are the investigator of (by id, never by email);
--   level 3 and 4 cancel any job of this instance; level 5 also, and scope 'host' tells the page that the
--   host operator may go beyond this instance on a multi-tenant host; levels 0 and 1 never.
-- A dispatch request that is finished or already being cancelled is refused. The result is the status,
-- the scope ('own', 'instance' or 'host'), the person's part in the job and, for a refusal, the reason.
-- p_audit = 1 records the decision (use it when the page is about to act); 0 only answers.
DROP PROCEDURE IF EXISTS job_cancel_decision$$
CREATE PROCEDURE job_cancel_decision( p_token VARCHAR(128), p_HPCAnalysisRequestID INT, p_dispatchRequestID INT,
                                      p_audit TINYINT )
  MODIFIES SQL DATA

job_cancel_decision: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_part  VARCHAR(12) DEFAULT NULL;
  DECLARE l_scope VARCHAR(8) DEFAULT NULL;
  DECLARE l_state VARCHAR(24) DEFAULT NULL;
  DECLARE l_canc  INT DEFAULT 0;
  DECLARE l_link  INT DEFAULT NULL;
  DECLARE l_n     INT DEFAULT 0;
  DECLARE l_target VARCHAR(64);
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_state = l_state;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'no_session' AS reason;
    LEAVE job_cancel_decision;
  END IF;
  SET l_level = us3_person_authority( l_actor );
  IF ( l_level IS NULL OR l_level < 2 OR l_level > 5 ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'level' AS reason;
    LEAVE job_cancel_decision;
  END IF;

  -- The job must be one of this instance
  IF ( p_HPCAnalysisRequestID IS NULL AND p_dispatchRequestID IS NULL ) THEN
    SELECT @NOROWS AS status, NULL AS scope, NULL AS part, 'not_found' AS reason;
    LEAVE job_cancel_decision;
  END IF;
  IF ( p_HPCAnalysisRequestID IS NOT NULL ) THEN
    SELECT COUNT(*) INTO l_n FROM HPCAnalysisRequest WHERE HPCAnalysisRequestID = p_HPCAnalysisRequestID;
    IF ( l_n = 0 ) THEN
      SELECT @NOROWS AS status, NULL AS scope, NULL AS part, 'not_found' AS reason;
      LEAVE job_cancel_decision;
    END IF;
  END IF;
  IF ( p_dispatchRequestID IS NOT NULL ) THEN
    SELECT state, cancelRequested, HPCAnalysisRequestID INTO l_state, l_canc, l_link
    FROM   dispatch_request WHERE dispatchRequestID = p_dispatchRequestID;
    IF ( l_state IS NULL
         OR ( p_HPCAnalysisRequestID IS NOT NULL AND ( l_link IS NULL OR l_link <> p_HPCAnalysisRequestID ) ) ) THEN
      SELECT @NOROWS AS status, NULL AS scope, NULL AS part, 'not_found' AS reason;
      LEAVE job_cancel_decision;
    END IF;
    IF ( l_state IN ( 'CLOSED', 'FAILED', 'EXPIRED', 'CANCELLED' ) ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'finished' AS reason;
      LEAVE job_cancel_decision;
    END IF;
    IF ( l_canc <> 0 ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'already_cancelling' AS reason;
      LEAVE job_cancel_decision;
    END IF;
  END IF;

  SET l_part = us3_job_participant( l_actor, p_HPCAnalysisRequestID, p_dispatchRequestID );
  IF ( l_level = 2 ) THEN
    IF ( l_part IS NULL ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS part, 'not_participant' AS reason;
      LEAVE job_cancel_decision;
    END IF;
    SET l_scope = 'own';
  ELSEIF ( l_level = 5 ) THEN
    SET l_scope = 'host';
  ELSE
    SET l_scope = 'instance';
  END IF;

  IF ( p_audit = 1 ) THEN
    SET l_target = CONCAT_WS( ',', IF( p_HPCAnalysisRequestID IS NULL, NULL, CONCAT( 'hpc:', p_HPCAnalysisRequestID ) ),
                                   IF( p_dispatchRequestID IS NULL, NULL, CONCAT( 'dispatch:', p_dispatchRequestID ) ) );
    CALL us3_access_audit( 'JOB_CANCEL_DECISION', l_actor, 'job', l_target, NULL,
                           JSON_OBJECT( 'level', l_level, 'scope', l_scope, 'part', l_part ), NULL );
  END IF;
  SELECT @OK AS status, l_scope AS scope, l_part AS part, NULL AS reason;
END$$

-- The jobs the signed-in person may list: 'own' (jobs they submitted or are investigator of), 'instance'
-- (every job of this instance, level 3 and 4) or 'host' (level 5: this instance, and others where the host
-- is multi-tenant). Levels 0 and 1 have none.
DROP PROCEDURE IF EXISTS job_view_scope$$
CREATE PROCEDURE job_view_scope( p_token VARCHAR(128) )
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SET l_level = us3_person_authority( l_actor );
  END IF;
  IF ( l_level IS NULL OR l_level < 2 OR l_level > 5 ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS scope, NULL AS personID;
  ELSE
    SELECT @OK AS status, CASE l_level WHEN 2 THEN 'own' WHEN 5 THEN 'host' ELSE 'instance' END AS scope,
           l_actor AS personID;
  END IF;
END$$

-- Whether the signed-in person may submit an analysis for an investigator's data. Returns the actor to
-- record as the submitter. Levels 2 to 5 only. The investigator is the person themselves, someone who
-- shares with them (permits), or any investigator for level 3 and above; the experiment, when given,
-- must belong to the investigator.
DROP PROCEDURE IF EXISTS job_submit_authorize$$
CREATE PROCEDURE job_submit_authorize( p_token VARCHAR(128), p_investigatorID INT, p_experimentID INT )
  READS SQL DATA

job_submit_authorize: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_level INT DEFAULT NULL;
  DECLARE l_n     INT DEFAULT 0;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NOT NULL ) THEN
    SET l_level = us3_person_authority( l_actor );
  END IF;
  IF ( l_level IS NULL OR l_level < 2 OR l_level > 5 ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS submitterID, NULL AS effective_level, 'level' AS reason;
    LEAVE job_submit_authorize;
  END IF;

  SELECT COUNT(*) INTO l_n FROM people WHERE personID = p_investigatorID;
  IF ( l_n = 0 ) THEN
    SELECT @NOROWS AS status, NULL AS submitterID, NULL AS effective_level, 'investigator' AS reason;
    LEAVE job_submit_authorize;
  END IF;

  IF ( l_actor <> p_investigatorID AND l_level < 3 ) THEN
    SELECT COUNT(*) INTO l_n FROM permits WHERE personID = p_investigatorID AND collaboratorID = l_actor;
    IF ( l_n = 0 ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS submitterID, NULL AS effective_level, 'investigator' AS reason;
      LEAVE job_submit_authorize;
    END IF;
  END IF;

  IF ( p_experimentID IS NOT NULL ) THEN
    SELECT COUNT(*) INTO l_n FROM experimentPerson WHERE experimentID = p_experimentID AND personID = p_investigatorID;
    IF ( l_n = 0 ) THEN
      SELECT @NOTPERMITTED AS status, NULL AS submitterID, NULL AS effective_level, 'experiment' AS reason;
      LEAVE job_submit_authorize;
    END IF;
  END IF;

  SELECT @OK AS status, l_actor AS submitterID, l_level AS effective_level, NULL AS reason;
END$$

-- The signed-in person's effective level and state, for a page that keeps a level for the session
DROP PROCEDURE IF EXISTS account_effective_level$$
CREATE PROCEDURE account_effective_level( p_token VARCHAR(128) )
  READS SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status, NULL AS effective_level, NULL AS stored_level, NULL AS activated,
           NULL AS account_enabled;
  ELSE
    SELECT @OK AS status, us3_person_authority( personID ) AS effective_level, userlevel AS stored_level,
           activated, account_enabled
    FROM   people WHERE personID = l_actor;
  END IF;
END$$
