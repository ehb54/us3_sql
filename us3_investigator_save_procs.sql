--
-- us3_investigator_save_procs.sql
--
-- Atomic investigator save, contract version 1. An investigator is a people row.
-- Only the contact fields are saved here: first and last name, address, city, state, zip,
-- phone, email and organization. Passwords, userlevel, activation, account enablement,
-- PAM settings, cluster authorizations and review roles stay on the existing procedures.
-- A person is created by new_person and disabled by delete_person; this save only edits.
--   save_investigator              standalone entry: owns the transaction
--   save_investigator_in_import    entry for a caller that already holds a transaction
--   get_investigator               one person's contact fields, revision and whether the caller may edit
--   investigator_save_capabilities supported operation and version pairs
--   investigator_save_core         shared body; not for application grants
-- Run as us3admin, after us3_people_procs.sql
--

DELIMITER $$

-- OK when the caller is verified and is the person or an administrator, the rule update_person applies
DROP FUNCTION IF EXISTS verify_person_edit_permission$$
CREATE FUNCTION verify_person_edit_permission( p_personGUID CHAR(36),
                                               p_password   VARCHAR(80),
                                               p_targetID   INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_status INT;

  CALL config();
  SET l_status = verify_user( p_personGUID, p_password );
  IF ( l_status <> @OK ) THEN
    RETURN( l_status );
  END IF;

  IF ( @US3_ID <=> p_targetID OR @USERLEVEL >= @US3_ADMIN ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';
  ELSE
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: you may edit only your own record unless you are an administrator';
  END IF;

  RETURN( @US3_LAST_ERRNO );

END$$

-- Shared body of both save entries. p_mode is 'standalone' or 'import'.
-- It verifies the caller itself, so a grant on it would still not skip authentication.
--
-- Returns one row: outcome, person_id, person_guid, revision. The ID, GUID and revision are
-- NULL unless the outcome is SAVED or REPLAYED. The detail of a refusal is left in @US3_LAST_ERROR.
--   SAVED                  the person was written (in import mode, until the caller commits)
--   REPLAYED               the same request was saved before; the original result is returned
--   TRANSACTION_ACTIVE     standalone entry called inside a transaction; nothing was done
--   TRANSACTION_REQUIRED   import entry called outside a transaction; nothing was done
--   NOT_PERMITTED          bad credentials, or the caller is neither the person nor an administrator
--   INCOMPATIBLE_CONTRACT  unsupported contract version
--   INVALID_PAYLOAD        malformed request, unknown field, a value longer than its column
--   NOT_FOUND              no person with that GUID (shown only to an administrator)
--   STALE_REVISION         the person changed since expected_revision
--   DUPLICATE_EMAIL        another person already has this email
--   KEY_CONFLICT           request key reused with other contents or by another person
--   WRITE_FAILED           a database error; the changes of this save were rolled back
--   TRANSACTION_LOST       import mode only: the database ended the caller's whole transaction
--                          (a deadlock), so the importer must restart the entire import
DROP PROCEDURE IF EXISTS investigator_save_core$$
CREATE PROCEDURE investigator_save_core( p_mode              VARCHAR(10),
                                         p_personGUID        CHAR(36),
                                         p_credential        VARCHAR(80),
                                         p_contract_version  INT UNSIGNED,
                                         p_request_key       CHAR(36),
                                         p_expected_revision BIGINT UNSIGNED,
                                         p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

main: BEGIN
  DECLARE l_outcome      VARCHAR(32) DEFAULT 'WRITE_FAILED';
  DECLARE l_own          TINYINT DEFAULT 0;      -- this call began the transaction
  DECLARE l_sp           TINYINT DEFAULT 0;      -- this call set its savepoint
  DECLARE l_prev_coord   INT;
  DECLARE l_prev_acting  INT;
  DECLARE l_actor        INT;
  DECLARE l_level        INT;
  DECLARE l_status       INT;
  DECLARE l_in_txn       INT;
  DECLARE l_key          CHAR(36);
  DECLARE l_sha          CHAR(64);
  DECLARE l_canon        LONGTEXT;
  DECLARE l_target_guid  CHAR(36) DEFAULT NULL;
  DECLARE l_target_id    INT DEFAULT NULL;
  DECLARE l_revision     BIGINT UNSIGNED DEFAULT NULL;
  DECLARE l_cur_rev      BIGINT UNSIGNED;
  DECLARE l_fields       LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_text         LONGTEXT CHARACTER SET utf8mb4;
  DECLARE l_path         VARCHAR(30);
  DECLARE l_name         VARCHAR(20);
  DECLARE l_max          INT;
  DECLARE l_i            INT;
  DECLARE l_count        INT;
  DECLARE l_set_count    INT DEFAULT 0;
  DECLARE l_dup          TINYINT DEFAULT 0;
  DECLARE l_refused      TINYINT DEFAULT 0;
  DECLARE l_msg          TEXT;
  DECLARE l_id           INT;
  DECLARE l_rec_kind     VARCHAR(64);
  DECLARE l_rec_actor    INT;
  DECLARE l_rec_sha      CHAR(64);
  DECLARE l_rec_receipt  TEXT;
  DECLARE l_pending      VARCHAR(32) DEFAULT NULL;
  DECLARE l_pending_msg  VARCHAR(100) DEFAULT NULL;

  -- Field edits: *_set says whether the payload carries the field; t_* is its digest token
  DECLARE f_fname_set    TINYINT DEFAULT 0;
  DECLARE f_fname        VARCHAR(30);
  DECLARE f_lname_set    TINYINT DEFAULT 0;
  DECLARE f_lname        VARCHAR(30);
  DECLARE f_address_set  TINYINT DEFAULT 0;
  DECLARE f_address      VARCHAR(255);
  DECLARE f_city_set     TINYINT DEFAULT 0;
  DECLARE f_city         VARCHAR(30);
  DECLARE f_state_set    TINYINT DEFAULT 0;
  DECLARE f_state        VARCHAR(20);
  DECLARE f_zip_set      TINYINT DEFAULT 0;
  DECLARE f_zip          VARCHAR(10);
  DECLARE f_phone_set    TINYINT DEFAULT 0;
  DECLARE f_phone        VARCHAR(24);
  DECLARE f_email_set    TINYINT DEFAULT 0;
  DECLARE f_email        VARCHAR(63);
  DECLARE f_org_set      TINYINT DEFAULT 0;
  DECLARE f_org          VARCHAR(45);
  DECLARE t_fname        LONGTEXT DEFAULT '~';
  DECLARE t_lname        LONGTEXT DEFAULT '~';
  DECLARE t_address      LONGTEXT DEFAULT '~';
  DECLARE t_city         LONGTEXT DEFAULT '~';
  DECLARE t_state        LONGTEXT DEFAULT '~';
  DECLARE t_zip          LONGTEXT DEFAULT '~';
  DECLARE t_phone        LONGTEXT DEFAULT '~';
  DECLARE t_email        LONGTEXT DEFAULT '~';
  DECLARE t_org          LONGTEXT DEFAULT '~';

  -- Any database error: restore the session, then undo this call's writes and report it.
  -- A caller's own transaction is rolled back only as far as this call's savepoint. If InnoDB
  -- already ended the whole transaction (a deadlock), the savepoint is gone: the outcome is
  -- TRANSACTION_LOST and the importer must restart the entire import.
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
    IF l_sp = 1 THEN
      IF l_errno = 1213 THEN
        SET l_lost = 1;
      ELSE
        BEGIN
          DECLARE CONTINUE HANDLER FOR SQLEXCEPTION SET l_lost = 1;
          ROLLBACK TO SAVEPOINT s1_investigator_save;
        END;
      END IF;
    ELSEIF l_own = 1 THEN
      ROLLBACK;
    END IF;
    SELECT IF( l_lost = 1, 'TRANSACTION_LOST', 'WRITE_FAILED' ) AS outcome, NULL AS person_id,
           NULL AS person_guid, NULL AS revision;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  -- Observation-only mirrors for tests; they carry no authority
  SET @s1_verified_actor = NULL;
  SET @s1_stage = 'entry';

  -- Transaction mode comes first, before any statement that could write or commit
  SELECT @@in_transaction INTO l_in_txn;
  IF ( p_mode = 'standalone' AND l_in_txn = 1 ) THEN
    SET @US3_LAST_ERROR = 'save_investigator cannot run inside a transaction; use save_investigator_in_import';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_ACTIVE' AS outcome, NULL AS person_id, NULL AS person_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode = 'import' AND l_in_txn = 0 ) THEN
    SET @US3_LAST_ERROR = 'save_investigator_in_import needs the caller''s open transaction';
    SET @s1_stage = NULL;
    SELECT 'TRANSACTION_REQUIRED' AS outcome, NULL AS person_id, NULL AS person_guid, NULL AS revision;
    LEAVE main;
  ELSEIF ( p_mode NOT IN ( 'standalone', 'import' ) ) THEN
    SET @s1_stage = NULL;
    SELECT 'INVALID_PAYLOAD' AS outcome, NULL AS person_id, NULL AS person_guid, NULL AS revision;
    LEAVE main;
  END IF;

  -- From here on, lastLogin is not written (it would lock the person row inside the unit
  -- of work), and the session cannot supply the attributed person
  SET l_prev_coord  = @US3_COORDINATED;
  SET l_prev_acting = @US3_ACTING_ID;
  SET @US3_COORDINATED = 1;
  SET @US3_ACTING_ID = NULL;
  SET @US3_ID = NULL;

  body: BEGIN
    SET @s1_stage = 'auth';
    SET l_status = verify_user( p_personGUID, p_credential );
    SET l_actor  = @US3_ID;
    SET l_level  = @USERLEVEL;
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

    -- ---- Validate the request, without reading any state ----
    SET @s1_stage = 'validate';
    SET l_outcome = 'INVALID_PAYLOAD';

    IF ( p_request_key IS NULL OR p_request_key NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'request_key must be a GUID';
      LEAVE body;
    END IF;
    SET l_key = LOWER( p_request_key );

    IF ( p_expected_revision IS NULL ) THEN
      SET @US3_LAST_ERROR = 'an edit needs expected_revision';
      LEAVE body;
    END IF;

    IF ( p_payload IS NULL ) THEN
      SET @US3_LAST_ERROR = 'payload is missing';
      LEAVE body;
    END IF;
    IF ( JSON_VALID( p_payload ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload is not valid JSON';
      LEAVE body;
    END IF;
    IF ( JSON_TYPE( p_payload ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'payload must be a JSON object';
      LEAVE body;
    END IF;

    -- Exactly the two known members: any other member, or a repeated one, changes the count
    IF ( JSON_LENGTH( p_payload ) <> 2 OR
         JSON_CONTAINS_PATH( p_payload, 'all', '$.person_guid', '$.fields' ) = 0 ) THEN
      SET @US3_LAST_ERROR = 'payload must hold exactly person_guid and fields';
      LEAVE body;
    END IF;

    IF ( JSON_TYPE( JSON_EXTRACT( p_payload, '$.person_guid' ) ) <> 'STRING' OR
         JSON_VALUE( p_payload, '$.person_guid' ) NOT REGEXP
         '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' ) THEN
      SET @US3_LAST_ERROR = 'person_guid must be a GUID';
      LEAVE body;
    END IF;
    SET l_target_guid = LOWER( JSON_VALUE( p_payload, '$.person_guid' ) );

    SET l_fields = JSON_EXTRACT( p_payload, '$.fields' );
    IF ( JSON_TYPE( l_fields ) <> 'OBJECT' ) THEN
      SET @US3_LAST_ERROR = 'fields must be an object';
      LEAVE body;
    END IF;
    SET f_fname_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.fname' );
    SET f_lname_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.lname' );
    SET f_address_set = JSON_CONTAINS_PATH( l_fields, 'one', '$.address' );
    SET f_city_set    = JSON_CONTAINS_PATH( l_fields, 'one', '$.city' );
    SET f_state_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.state' );
    SET f_zip_set     = JSON_CONTAINS_PATH( l_fields, 'one', '$.zip' );
    SET f_phone_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.phone' );
    SET f_email_set   = JSON_CONTAINS_PATH( l_fields, 'one', '$.email' );
    SET f_org_set     = JSON_CONTAINS_PATH( l_fields, 'one', '$.organization' );
    SET l_set_count   = f_fname_set + f_lname_set + f_address_set + f_city_set + f_state_set +
                        f_zip_set + f_phone_set + f_email_set + f_org_set;
    IF ( JSON_LENGTH( l_fields ) <> l_set_count ) THEN
      SET @US3_LAST_ERROR = 'fields holds an unknown or repeated member';
      LEAVE body;
    END IF;
    IF ( l_set_count = 0 ) THEN
      SET @US3_LAST_ERROR = 'the edit changes nothing';
      LEAVE body;
    END IF;

    -- Each supplied field is text no longer than its column; the stored text is as given
    SET l_i = 0;
    props: WHILE l_i < 9 DO
      SET l_name = ELT( l_i + 1, 'fname', 'lname', 'address', 'city', 'state', 'zip', 'phone', 'email', 'organization' );
      SET l_max  = ELT( l_i + 1, 30, 30, 255, 30, 20, 10, 24, 63, 45 );
      SET l_path = CONCAT( '$.', l_name );
      IF ( JSON_CONTAINS_PATH( l_fields, 'one', l_path ) = 1 ) THEN
        IF ( JSON_TYPE( JSON_EXTRACT( l_fields, l_path ) ) <> 'STRING' ) THEN
          SET @US3_LAST_ERROR = CONCAT( l_name, ' must be text' );
          LEAVE body;
        END IF;
        SET l_text = JSON_VALUE( l_fields, l_path );
        IF ( CHAR_LENGTH( l_text ) > l_max ) THEN
          SET @US3_LAST_ERROR = CONCAT( l_name, ' must be at most ', l_max, ' characters' );
          LEAVE body;
        END IF;
        CASE l_i
          WHEN 0 THEN SET f_fname   = l_text, t_fname   = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 1 THEN SET f_lname   = l_text, t_lname   = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 2 THEN SET f_address = l_text, t_address = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 3 THEN SET f_city    = l_text, t_city    = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 4 THEN SET f_state   = l_text, t_state   = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 5 THEN SET f_zip     = l_text, t_zip     = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 6 THEN SET f_phone   = l_text, t_phone   = CONCAT( 'S', JSON_QUOTE( l_text ) );
          WHEN 7 THEN SET f_email   = l_text, t_email   = CONCAT( 'S', JSON_QUOTE( l_text ) );
          ELSE        SET f_org     = l_text, t_org     = CONCAT( 'S', JSON_QUOTE( l_text ) );
        END CASE;
      END IF;
      SET l_i = l_i + 1;
    END WHILE props;

    -- Canonical form of the intent, including the target and the expected revision
    SET l_canon = CONCAT_WS( '|', 'investigator.save', p_contract_version, l_target_guid, p_expected_revision,
                             t_fname, t_lname, t_address, t_city, t_state, t_zip, t_phone, t_email, t_org );
    SET l_sha = SHA2( l_canon, 256 );

    -- ---- Resolve the target (re-checked under lock below) ----
    -- A refusal here is held back until the request key is claimed: a retry of a request that
    -- already committed must return its original result even if the state has moved on since.
    SET @s1_stage = 'resolve';
    SELECT COUNT(*) INTO l_count FROM people WHERE personGUID = l_target_guid;
    IF ( l_count = 0 ) THEN
      -- Only an administrator is told that a person does not exist
      IF ( l_level >= @US3_ADMIN ) THEN
        SET l_pending = 'NOT_FOUND';
        SET l_pending_msg = 'the person does not exist';
      ELSE
        SET l_pending = 'NOT_PERMITTED';
        SET l_pending_msg = 'you may edit only your own record unless you are an administrator';
      END IF;
    ELSE
      SELECT personID INTO l_target_id FROM people WHERE personGUID = l_target_guid;
    END IF;

    -- ---- The unit of work ----
    SET @s1_stage = 'begin';
    IF ( p_mode = 'standalone' ) THEN
      START TRANSACTION;
      SET l_own = 1;
    ELSE
      SAVEPOINT s1_investigator_save;
      SET l_sp = 1;
    END IF;

    -- Claim the request key. A concurrent identical request waits here for this one to end.
    SET @s1_stage = 'claim';
    SET l_dup = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      INSERT INTO operationRecord ( operationID, kind, roots, actingPersonID, authPersonID,
                                    client, requestSHA256 )
      VALUES ( l_key, 'investigator.save', '[]', l_actor, l_actor,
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

      IF ( l_rec_kind <> 'investigator.save' OR NOT ( l_rec_actor <=> l_actor ) OR
           l_rec_sha <> l_sha OR l_rec_receipt IS NULL ) THEN
        SET l_outcome = 'KEY_CONFLICT';
        SET @US3_LAST_ERROR = 'the request key was used for other contents';
        LEAVE body;
      END IF;

      SET l_id = JSON_VALUE( l_rec_receipt, '$.person_id' );
      SELECT COUNT(*) INTO l_count FROM people WHERE personID = l_id;
      IF ( l_count = 0 ) THEN
        SET l_outcome = 'NOT_FOUND';
        SET @US3_LAST_ERROR = 'the saved person no longer exists';
        LEAVE body;
      END IF;
      -- Present authority is checked before the earlier result is disclosed
      IF ( verify_person_edit_permission( p_personGUID, p_credential, l_id ) <> @OK ) THEN
        SET l_outcome = 'NOT_PERMITTED';
        LEAVE body;
      END IF;
      SET l_target_id   = l_id;
      SET l_target_guid = JSON_VALUE( l_rec_receipt, '$.person_guid' );
      SET l_revision    = JSON_VALUE( l_rec_receipt, '$.revision' );
      SET l_outcome     = 'REPLAYED';
      LEAVE body;
    END IF;

    IF ( l_pending IS NOT NULL ) THEN
      SET l_outcome = l_pending;
      SET @US3_LAST_ERROR = l_pending_msg;
      LEAVE body;
    END IF;

    -- Lock the person row
    SET @s1_stage = 'lock';
    SELECT COUNT(*), MAX( rowVersion ) INTO l_count, l_cur_rev
    FROM   people WHERE personID = l_target_id AND personGUID = l_target_guid FOR UPDATE;
    IF ( l_count = 0 ) THEN
      SET l_outcome = IF( l_level >= @US3_ADMIN, 'NOT_FOUND', 'NOT_PERMITTED' );
      SET @US3_LAST_ERROR = 'the person no longer exists';
      LEAVE body;
    END IF;

    -- ---- Authority, after the lock ----
    SET @s1_stage = 'authority';
    IF ( verify_person_edit_permission( p_personGUID, p_credential, l_target_id ) <> @OK ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      LEAVE body;
    END IF;
    IF ( l_cur_rev <> p_expected_revision ) THEN
      SET l_outcome = 'STALE_REVISION';
      SET @US3_LAST_ERROR = 'the person changed since expected_revision';
      LEAVE body;
    END IF;

    -- ---- Write ----
    -- Only the supplied contact fields change. The row version moves only if a value differs.
    SET @s1_stage = 'update_person';
    SET l_dup = 0;
    SET l_refused = 0;
    BEGIN
      DECLARE CONTINUE HANDLER FOR 1062 SET l_dup = 1;
      -- The people triggers decide which accounts and fields this caller may change, as for update_person
      DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
      BEGIN
        GET DIAGNOSTICS CONDITION 1 l_msg = MESSAGE_TEXT;
        IF ( l_msg LIKE 'us3 account authority:%' ) THEN
          SET l_refused = 1;
        ELSE
          RESIGNAL;
        END IF;
      END;
      SET @US3_ACTOR_ID = @US3_ID;
      UPDATE people SET
        fname        = IF( f_fname_set   = 1, f_fname,   fname        ),
        lname        = IF( f_lname_set   = 1, f_lname,   lname        ),
        address      = IF( f_address_set = 1, f_address, address      ),
        city         = IF( f_city_set    = 1, f_city,    city         ),
        state        = IF( f_state_set   = 1, f_state,   state        ),
        zip          = IF( f_zip_set     = 1, f_zip,     zip          ),
        phone        = IF( f_phone_set   = 1, f_phone,   phone        ),
        email        = IF( f_email_set   = 1, f_email,   email        ),
        organization = IF( f_org_set     = 1, f_org,     organization )
      WHERE personID = l_target_id;
      SET @US3_ACTOR_ID = NULL;
    END;
    IF ( l_refused = 1 ) THEN
      SET l_outcome = 'NOT_PERMITTED';
      SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';
      LEAVE body;
    END IF;
    IF ( l_dup = 1 ) THEN
      SET l_outcome = 'DUPLICATE_EMAIL';
      SET @US3_LAST_ERROR = 'another person has this email';
      LEAVE body;
    END IF;

    SELECT rowVersion INTO l_revision FROM people WHERE personID = l_target_id;

    SET @s1_stage = 'record';
    UPDATE operationRecord SET
      roots   = JSON_ARRAY( JSON_OBJECT( 'aggregate', 'person', 'id', l_target_id ) ),
      receipt = JSON_OBJECT( 'person_id', l_target_id, 'person_guid', l_target_guid,
                             'revision', l_revision )
    WHERE operationID = l_key;

    SET l_outcome = 'SAVED';
  END body;

  -- ---- Finish: commit what this call owns, or undo it ----
  SET @s1_stage = 'finish';
  IF ( l_outcome = 'SAVED' ) THEN
    IF ( l_own = 1 ) THEN
      COMMIT;
    ELSEIF ( l_sp = 1 ) THEN
      RELEASE SAVEPOINT s1_investigator_save;
    END IF;
  ELSE
    IF ( l_sp = 1 ) THEN
      ROLLBACK TO SAVEPOINT s1_investigator_save;
      RELEASE SAVEPOINT s1_investigator_save;
    ELSEIF ( l_own = 1 ) THEN
      ROLLBACK;
    END IF;
  END IF;

  SET @US3_COORDINATED = l_prev_coord;
  SET @US3_ACTING_ID = l_prev_acting;
  SET @s1_verified_actor = NULL;
  SET @s1_stage = NULL;

  IF ( l_outcome NOT IN ( 'SAVED', 'REPLAYED' ) ) THEN
    SET l_target_id   = NULL;
    SET l_target_guid = NULL;
    SET l_revision    = NULL;
  END IF;
  SELECT l_outcome AS outcome, l_target_id AS person_id, l_target_guid AS person_guid,
         l_revision AS revision;

END$$

-- Saves the contact fields of one person in one transaction.
-- Refused inside an open transaction; use save_investigator_in_import there.
DROP PROCEDURE IF EXISTS save_investigator$$
CREATE PROCEDURE save_investigator( p_person_guid       CHAR(36),
                                    p_credential        VARCHAR(80),
                                    p_contract_version  INT UNSIGNED,
                                    p_request_key       CHAR(36),
                                    p_expected_revision BIGINT UNSIGNED,
                                    p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL investigator_save_core( 'standalone', p_person_guid, p_credential, p_contract_version,
                               p_request_key, p_expected_revision, p_payload );
END$$

-- The same save inside the caller's open transaction. It never commits; a SAVED result
-- stands only if the caller commits, and any other outcome means the caller should roll back.
DROP PROCEDURE IF EXISTS save_investigator_in_import$$
CREATE PROCEDURE save_investigator_in_import( p_person_guid       CHAR(36),
                                              p_credential        VARCHAR(80),
                                              p_contract_version  INT UNSIGNED,
                                              p_request_key       CHAR(36),
                                              p_expected_revision BIGINT UNSIGNED,
                                              p_payload           LONGTEXT CHARACTER SET utf8mb4 )
  MODIFIES SQL DATA

BEGIN
  CALL investigator_save_core( 'import', p_person_guid, p_credential, p_contract_version,
                               p_request_key, p_expected_revision, p_payload );
END$$

-- One person's contact fields and current revision, for any verified caller as get_person_info
-- allows. editable says whether the caller may save this person: the person or an administrator.
DROP PROCEDURE IF EXISTS get_investigator$$
CREATE PROCEDURE get_investigator( p_person_guid CHAR(36),
                                   p_credential  VARCHAR(80),
                                   p_target_guid CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE l_prev_coord INT;
  DECLARE l_status     INT;
  DECLARE l_actor      INT;
  DECLARE l_level      INT;

  CALL config();
  SET l_prev_coord = @US3_COORDINATED;
  SET @US3_COORDINATED = 1;
  SET @US3_ID = NULL;
  SET l_status = verify_user( p_person_guid, p_credential );
  SET l_actor  = @US3_ID;
  SET l_level  = @USERLEVEL;
  SET @US3_COORDINATED = l_prev_coord;

  IF ( l_status <> @OK OR l_actor IS NULL ) THEN
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS person_id, NULL AS person_guid, NULL AS fname,
           NULL AS lname, NULL AS address, NULL AS city, NULL AS state, NULL AS zip, NULL AS phone,
           NULL AS email, NULL AS organization, NULL AS revision, NULL AS editable;
  ELSEIF ( ( SELECT COUNT(*) FROM people WHERE personGUID = p_target_guid ) = 0 ) THEN
    SELECT 'NOT_FOUND' AS outcome, NULL AS person_id, NULL AS person_guid, NULL AS fname,
           NULL AS lname, NULL AS address, NULL AS city, NULL AS state, NULL AS zip, NULL AS phone,
           NULL AS email, NULL AS organization, NULL AS revision, NULL AS editable;
  ELSE
    SELECT 'OK' AS outcome, personID AS person_id, personGUID AS person_guid, fname, lname, address,
           city, state, zip, phone, email, organization, rowVersion AS revision,
           IF( personID = l_actor OR l_level >= @US3_ADMIN, 1, 0 ) AS editable
    FROM   people
    WHERE  personGUID = p_target_guid;
  END IF;
END$$

-- The operation and contract version pairs this database supports for the caller
DROP PROCEDURE IF EXISTS investigator_save_capabilities$$
CREATE PROCEDURE investigator_save_capabilities( p_person_guid CHAR(36),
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
    SELECT 'OK' AS outcome, 'save_investigator' AS operation, 1 AS contract_version
    UNION ALL
    SELECT 'OK', 'save_investigator_in_import', 1;
  ELSE
    SELECT 'NOT_PERMITTED' AS outcome, NULL AS operation, NULL AS contract_version;
  END IF;
END$$

DELIMITER ;
