-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_people_procs.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
--   These are procedures related to information about people
-- Run as us3admin
--

DELIMITER $$

-- Finds the user with the passed email and password,
--  returns ID, firstName, lastName, phone, and userLevel
DROP PROCEDURE IF EXISTS get_user_info$$
CREATE PROCEDURE get_user_info( p_personGUID CHAR(36),
                                p_password   VARCHAR(80) )
  READS SQL DATA

BEGIN
  CALL config();

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    SELECT @OK AS status;

    SELECT @US3_ID    AS ID, 
           @FNAME     AS firstName, 
           @LNAME     AS lastName, 
           @PHONE     AS phone, 
           @EMAIL     AS email,
           @USERLEVEL AS userLevel;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;


  END IF;

END$$

-- Returns of count of all records in the database, optionally
--   matching some text in the last name field
DROP FUNCTION IF EXISTS count_people$$
CREATE FUNCTION count_people( p_personGUID CHAR(36),
                              p_password   VARCHAR(80),
                              p_template   VARCHAR(30) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE template    VARCHAR(40);
  DECLARE count_names INT;

  CALL config();
  SET p_template = TRIM( p_template );

  IF ( LENGTH(p_template) = 0 ) THEN
    SELECT     COUNT(*)
    INTO       count_names
    FROM       people;

  ELSE
    SET template = CONCAT('%', p_template, '%');

    SELECT     COUNT(*)
    INTO       count_names
    FROM       people
    WHERE      lname LIKE template
    OR         fname LIKE template;

  END IF;

  RETURN( count_names );
END$$

-- Lists all ID's and names in the database, optionally matching
--   some text in the last name field
DROP PROCEDURE IF EXISTS get_people$$
CREATE PROCEDURE get_people( p_personGUID CHAR(36),
                             p_password   VARCHAR(80),
                             p_template   VARCHAR(30) )
  READS SQL DATA

BEGIN
  DECLARE template VARCHAR(40);

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET p_template      = TRIM( p_template );

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_people( p_personGUID, p_password, p_template )  < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSEIF ( LENGTH(p_template) = 0 ) THEN
      SELECT @OK AS status;

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization
      FROM     people
      ORDER BY lname;

    ELSE
      SELECT @OK AS status;

      SET template = CONCAT('%', p_template, '%');

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization
      FROM     people
      WHERE    lname LIKE template
      OR       fname LIKE template
      ORDER BY lname, fname;
    
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Lists all ID's and names in the database [global reviewers] optionally matching
--   some text in the last name field
DROP PROCEDURE IF EXISTS get_people_grev$$
CREATE PROCEDURE get_people_grev( p_personGUID CHAR(36),
                             	  p_password   VARCHAR(80),
                             	  p_template   VARCHAR(30) )
  READS SQL DATA

BEGIN
  DECLARE template VARCHAR(40);

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET p_template      = TRIM( p_template );

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_people( p_personGUID, p_password, p_template )  < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSEIF ( LENGTH(p_template) = 0 ) THEN
      SELECT @OK AS status;

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization
      FROM     people
      WHERE    gmpReviewerRole = 'REVIEWER'
      ORDER BY lname;

    ELSE
      SELECT @OK AS status;

      SET template = CONCAT('%', p_template, '%');

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization
      FROM     people
      WHERE    (gmpReviewerRole = 'REVIEWER')
      AND      (lname LIKE template OR fname LIKE template) 
      ORDER BY lname, fname;
    
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- Lists all ID's and names in the database [global approver] optionally matching
--   some text in the last name field
DROP PROCEDURE IF EXISTS get_people_gappr$$
CREATE PROCEDURE get_people_gappr( p_personGUID CHAR(36),
                             	  p_password   VARCHAR(80),
                             	  p_template   VARCHAR(30) )
  READS SQL DATA

BEGIN
  DECLARE template VARCHAR(40);

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET p_template      = TRIM( p_template );

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_people( p_personGUID, p_password, p_template )  < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSEIF ( LENGTH(p_template) = 0 ) THEN
      SELECT @OK AS status;

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization
      FROM     people
      WHERE    gmpReviewerRole = 'APPROVER'
      ORDER BY lname;

    ELSE
      SELECT @OK AS status;

      SET template = CONCAT('%', p_template, '%');

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization
      FROM     people
      WHERE    (gmpReviewerRole = 'APPROVER')
      AND      (lname LIKE template OR fname LIKE template) 
      ORDER BY lname, fname;
    
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- Lists all ID's and names in the database [ ![NOT] global reviewers] optionally matching
--   some text in the last name field
DROP PROCEDURE IF EXISTS get_people_inv$$
CREATE PROCEDURE get_people_inv(  p_personGUID CHAR(36),
                             	  p_password   VARCHAR(80),
                             	  p_template   VARCHAR(30) )
  READS SQL DATA

BEGIN
  DECLARE template VARCHAR(40);

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET p_template      = TRIM( p_template );

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_people( p_personGUID, p_password, p_template )  < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSEIF ( LENGTH(p_template) = 0 ) THEN
      SELECT @OK AS status;

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization,
	       userlevel
      FROM     people
      WHERE    gmpReviewerRole = 'NONE'
      ORDER BY lname;

    ELSE
      SELECT @OK AS status;

      SET template = CONCAT('%', p_template, '%');

      SELECT   personID,
               lname AS lastName,
               fname AS firstName,
               organization,
	       userlevel
      FROM     people
      WHERE    (gmpReviewerRole = 'NONE')
      AND      (lname LIKE template OR fname LIKE template) 
      ORDER BY lname, fname;
    
    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$







 
-- Returns a more complete list of information about one user
DROP PROCEDURE IF EXISTS get_person_info$$
CREATE PROCEDURE get_person_info( p_personGUID CHAR(36),
                                  p_password   VARCHAR(80),
                                  p_ID         INT )
  READS SQL DATA

BEGIN
  DECLARE count_person INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_person
  FROM       people
  WHERE      personID = p_ID;

  IF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( count_person = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   fname AS firstName,
               lname AS lastName,
               address,
               city,
               state,
               zip,
               phone,
               organization,
               email,
               personGUID,
	       userlevel,
	       gmpReviewerRole
      FROM     people
      WHERE    personID = p_ID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$



-- The four *_person_*_status procedures below set the actor so the people triggers decide who may change another
-- account's eligibility: levels 4 and 5, never the account's own.
-- set GReviewer based in ID ------------------------------------
DROP PROCEDURE IF EXISTS set_person_grev_status$$
CREATE PROCEDURE set_person_grev_status( p_personGUID CHAR(36),
                                  	 p_password   VARCHAR(80),
                                  	 p_ID         INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_person INT;
  DECLARE refused INT DEFAULT 0;
  DECLARE l_msg   TEXT;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
  BEGIN
    GET DIAGNOSTICS CONDITION 1 l_msg = MESSAGE_TEXT;
    IF ( us3_is_authority_refusal( l_msg ) ) THEN
      SET refused = 1;
    ELSE
      RESIGNAL;
    END IF;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_person
  FROM       people
  WHERE      personID = p_ID;

  -- Only administrators assign GMP roles
  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    IF ( count_person = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SET @US3_ACTOR_ID = @US3_ID;
      UPDATE   people
      SET      gmpReviewerRole = 'REVIEWER'
      WHERE    personID = p_ID;
      SET @US3_ACTOR_ID = NULL;

      IF ( refused = 1 ) THEN
        SET @US3_LAST_ERRNO = @NOTPERMITTED;
        SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';
        SELECT @US3_LAST_ERRNO AS status;
      ELSE
        SELECT @OK AS status;
      END IF;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- [UN]set GReviewer based in ID ------------------------------------
DROP PROCEDURE IF EXISTS unset_person_grev_status$$
CREATE PROCEDURE unset_person_grev_status( p_personGUID CHAR(36),
                                  	   p_password   VARCHAR(80),
                                  	   p_ID         INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_person INT;
  DECLARE refused INT DEFAULT 0;
  DECLARE l_msg   TEXT;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
  BEGIN
    GET DIAGNOSTICS CONDITION 1 l_msg = MESSAGE_TEXT;
    IF ( us3_is_authority_refusal( l_msg ) ) THEN
      SET refused = 1;
    ELSE
      RESIGNAL;
    END IF;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_person
  FROM       people
  WHERE      personID = p_ID;

  -- Only administrators assign GMP roles
  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    IF ( count_person = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SET @US3_ACTOR_ID = @US3_ID;
      UPDATE   people
      SET      gmpReviewerRole = 'NONE'
      WHERE    personID = p_ID;
      SET @US3_ACTOR_ID = NULL;

      IF ( refused = 1 ) THEN
        SET @US3_LAST_ERRNO = @NOTPERMITTED;
        SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';
        SELECT @US3_LAST_ERRNO AS status;
      ELSE
        SELECT @OK AS status;
      END IF;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- set GApprover based in ID ------------------------------------
DROP PROCEDURE IF EXISTS set_person_gappr_status$$
CREATE PROCEDURE set_person_gappr_status( p_personGUID CHAR(36),
                                  	 p_password   VARCHAR(80),
                                  	 p_ID         INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_person INT;
  DECLARE refused INT DEFAULT 0;
  DECLARE l_msg   TEXT;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
  BEGIN
    GET DIAGNOSTICS CONDITION 1 l_msg = MESSAGE_TEXT;
    IF ( us3_is_authority_refusal( l_msg ) ) THEN
      SET refused = 1;
    ELSE
      RESIGNAL;
    END IF;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_person
  FROM       people
  WHERE      personID = p_ID;

  -- Only administrators assign GMP roles
  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    IF ( count_person = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SET @US3_ACTOR_ID = @US3_ID;
      UPDATE   people
      SET      gmpReviewerRole = 'APPROVER'
      WHERE    personID = p_ID;
      SET @US3_ACTOR_ID = NULL;

      IF ( refused = 1 ) THEN
        SET @US3_LAST_ERRNO = @NOTPERMITTED;
        SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';
        SELECT @US3_LAST_ERRNO AS status;
      ELSE
        SELECT @OK AS status;
      END IF;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$


-- [UN]set GReviewer based in ID ------------------------------------
DROP PROCEDURE IF EXISTS unset_person_gappr_status$$
CREATE PROCEDURE unset_person_gappr_status( p_personGUID CHAR(36),
                                  	   p_password   VARCHAR(80),
                                  	   p_ID         INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_person INT;
  DECLARE refused INT DEFAULT 0;
  DECLARE l_msg   TEXT;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
  BEGIN
    GET DIAGNOSTICS CONDITION 1 l_msg = MESSAGE_TEXT;
    IF ( us3_is_authority_refusal( l_msg ) ) THEN
      SET refused = 1;
    ELSE
      RESIGNAL;
    END IF;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_person
  FROM       people
  WHERE      personID = p_ID;

  -- Only administrators assign GMP roles
  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    IF ( count_person = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SET @US3_ACTOR_ID = @US3_ID;
      UPDATE   people
      SET      gmpReviewerRole = 'NONE'
      WHERE    personID = p_ID;
      SET @US3_ACTOR_ID = NULL;

      IF ( refused = 1 ) THEN
        SET @US3_LAST_ERRNO = @NOTPERMITTED;
        SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';
        SELECT @US3_LAST_ERRNO AS status;
      ELSE
        SELECT @OK AS status;
      END IF;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$




-- Account authority: us3_people_authorize() is called by the people AFTER triggers whenever @US3_ACTOR_ID is set.
--
--   Actor level   May change                                   Role ceiling   Targets
--   0, 4, 5       contact fields, email, other fields, status  0:3  4,5:4      0: levels 0-3. 4: 0-5. 5: any
--   3             contact fields only                          none           levels 0-3
--   any           own contact fields, email, password          never own role, status or other fields
--   Level 5 accounts: only a level 5 actor changes their role or status or deletes them.
--   Nobody grants level 5. Nobody changes another account's password or GUID.
-- "Other fields": advancelevel, reviewer role, cluster authorizations, PAM identity, username.
DROP PROCEDURE IF EXISTS us3_people_authorize$$
CREATE PROCEDURE us3_people_authorize( p_op          VARCHAR(8),
                                       p_actor_id    INT,
                                       p_target_id   INT,
                                       p_old_level   INT,
                                       p_new_level   INT,
                                       p_role_chg    TINYINT,
                                       p_status_chg  TINYINT,
                                       p_cred_chg    TINYINT,
                                       p_contact_chg TINYINT,
                                       p_email_chg   TINYINT,
                                       p_other_chg   TINYINT )
  READS SQL DATA

BEGIN
  DECLARE a_level   INT DEFAULT NULL;
  DECLARE a_live    TINYINT DEFAULT 0;
  DECLARE ceiling_  INT;
  DECLARE manageable TINYINT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET a_level = NULL;

  SELECT userlevel, ( activated = 1 AND account_enabled = 1 )
  INTO   a_level, a_live
  FROM   people
  WHERE  personID = p_actor_id;

  IF ( a_level IS NULL OR a_live = 0 ) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: the acting account is not active';
  END IF;

  IF ( p_op = 'INSERT' ) THEN
    IF ( a_level NOT IN ( 0, 4, 5 ) ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: this level cannot create accounts';
    END IF;
    IF ( p_new_level < 0 OR p_new_level > IF( a_level = 0, 3, 4 ) ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: role above the grantor ceiling';
    END IF;

  ELSEIF ( p_actor_id = p_target_id ) THEN
    IF ( p_role_chg = 1 OR p_status_chg = 1 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: own role and status cannot be changed';
    END IF;
    IF ( p_other_chg = 1 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: own reviewer, cluster, PAM and level fields cannot be changed';
    END IF;
    IF ( p_op = 'DELETE' ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: own account cannot be deleted';
    END IF;

  ELSE
    IF ( p_cred_chg = 1 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: credentials of another account cannot be changed';
    END IF;

    IF ( a_level IN ( 5 ) ) THEN
      SET manageable = 1;
    ELSEIF ( a_level = 4 ) THEN
      SET manageable = ( p_old_level BETWEEN 0 AND 5 );
    ELSEIF ( a_level IN ( 0, 3 ) ) THEN
      SET manageable = ( p_old_level BETWEEN 0 AND 3 );
    END IF;
    IF ( manageable = 0 ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: target outside the acting level';
    END IF;

    IF ( a_level = 3 AND ( p_role_chg = 1 OR p_status_chg = 1 OR p_email_chg = 1 OR p_other_chg = 1 OR p_op = 'DELETE' ) ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: this level may edit contact fields only';
    END IF;

    IF ( p_old_level = 5 AND a_level <> 5 AND ( p_role_chg = 1 OR p_status_chg = 1 OR p_op = 'DELETE' ) ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: reserved host account';
    END IF;

    IF ( p_role_chg = 1 ) THEN
      SET ceiling_ = IF( a_level = 0, 3, 4 );
      IF ( p_new_level < 0 OR p_new_level > ceiling_ ) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: role above the grantor ceiling';
      END IF;
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS people_ai_authz$$
CREATE TRIGGER people_ai_authz AFTER INSERT ON people FOR EACH ROW
BEGIN
  IF ( @US3_ACTOR_ID IS NOT NULL ) THEN
    CALL us3_people_authorize( 'INSERT', @US3_ACTOR_ID, 0, NULL, NEW.userlevel, 1, 0, 0, 0, 0, 0 );
  END IF;
END$$

DROP TRIGGER IF EXISTS people_au_authz$$
CREATE TRIGGER people_au_authz AFTER UPDATE ON people FOR EACH ROW
BEGIN
  DECLARE l_role    TINYINT;
  DECLARE l_status  TINYINT;
  DECLARE l_cred    TINYINT;
  DECLARE l_contact TINYINT;
  DECLARE l_email   TINYINT;
  DECLARE l_other   TINYINT;

  IF ( @US3_ACTOR_ID IS NOT NULL ) THEN
    IF ( NOT ( NEW.personGUID <=> OLD.personGUID ) ) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'us3 account authority: the GUID of an account cannot be changed';
    END IF;
    SET l_role    = NOT ( NEW.userlevel <=> OLD.userlevel );
    SET l_status  = NOT ( NEW.account_enabled <=> OLD.account_enabled AND NEW.activated <=> OLD.activated );
    SET l_cred    = NOT ( NEW.password <=> OLD.password );
    SET l_contact = NOT ( NEW.fname <=> OLD.fname AND NEW.lname <=> OLD.lname AND NEW.address <=> OLD.address
                          AND NEW.city <=> OLD.city AND NEW.state <=> OLD.state AND NEW.zip <=> OLD.zip
                          AND NEW.country <=> OLD.country AND NEW.phone <=> OLD.phone
                          AND NEW.organization <=> OLD.organization );
    SET l_email   = NOT ( NEW.email <=> OLD.email );
    SET l_other   = NOT ( NEW.username <=> OLD.username
                          AND NEW.clusterAuthorizations <=> OLD.clusterAuthorizations
                          AND NEW.advancelevel <=> OLD.advancelevel AND NEW.gmpReviewerRole <=> OLD.gmpReviewerRole
                          AND NEW.authenticatePAM <=> OLD.authenticatePAM AND NEW.userNamePAM <=> OLD.userNamePAM );

    IF ( l_role + l_status + l_cred + l_contact + l_email + l_other > 0 ) THEN
      CALL us3_people_authorize( 'UPDATE', @US3_ACTOR_ID, OLD.personID, OLD.userlevel, NEW.userlevel,
                                 l_role, l_status, l_cred, l_contact, l_email, l_other );
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS people_ad_authz$$
CREATE TRIGGER people_ad_authz AFTER DELETE ON people FOR EACH ROW
BEGIN
  IF ( @US3_ACTOR_ID IS NOT NULL ) THEN
    CALL us3_people_authorize( 'DELETE', @US3_ACTOR_ID, OLD.personID, OLD.userlevel, NULL, 0, 0, 0, 0, 0, 0 );
  END IF;
END$$

-- Audit of every role, status, authority-field, creation and deletion change, written by the
-- database for every writer. It cannot be switched off from the connection. A statement the
-- triggers refuse is rolled back whole, so a refusal leaves no row here.
DROP PROCEDURE IF EXISTS us3_people_audit$$
CREATE PROCEDURE us3_people_audit( p_target_id INT,
                                   p_email     VARCHAR(63),
                                   p_name      VARCHAR(80),
                                   p_action    VARCHAR(24),
                                   p_old       LONGTEXT,
                                   p_new       LONGTEXT )
  MODIFIES SQL DATA

BEGIN
  DECLARE a_email VARCHAR(63) DEFAULT NULL;
  DECLARE a_name  VARCHAR(80) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET a_email = NULL;

  IF ( @US3_ACTOR_ID IS NOT NULL ) THEN
    SELECT email, TRIM( CONCAT( COALESCE( fname, '' ), ' ', COALESCE( lname, '' ) ) )
    INTO   a_email, a_name
    FROM   people
    WHERE  personID = @US3_ACTOR_ID;
  END IF;

  -- A dump restore (dbupgrade's stage2) loads rows with foreign key checks off and no actor; those rows
  -- are existing accounts, not new ones. The web runtime account cannot insert, delete or change an
  -- authority column, so this does not open a way past the audit for it.
  IF ( @US3_ACTOR_ID IS NOT NULL OR @@session.foreign_key_checks = 1 ) THEN
    INSERT INTO people_audit
         ( personID, user_email, user_name, changed_by_personID, changed_by_email, changed_by_name,
           action, old_values, new_values, notes, created_at, created_at_utc )
    VALUES
         ( p_target_id, p_email, p_name, @US3_ACTOR_ID, a_email, a_name,
           p_action, p_old, p_new,
           IF( @US3_ACTOR_ID IS NULL, 'no acting account declared', NULL ), UTC_TIMESTAMP(), 1 );
  END IF;
END$$

DROP TRIGGER IF EXISTS people_ai_authz_audit$$
CREATE TRIGGER people_ai_authz_audit AFTER INSERT ON people FOR EACH ROW
BEGIN
  IF ( @US3_ACTOR_ID IS NOT NULL OR NEW.userlevel <> 1 ) THEN
    CALL us3_people_audit( NEW.personID, NEW.email, TRIM( CONCAT( COALESCE( NEW.fname, '' ), ' ', COALESCE( NEW.lname, '' ) ) ),
                           'CREATE', NULL,
                           JSON_OBJECT( 'lname', NEW.lname, 'fname', NEW.fname, 'organization', NEW.organization,
                                        'email', NEW.email, 'activated', NEW.activated,
                                        'account_enabled', NEW.account_enabled, 'userlevel', NEW.userlevel,
                                        'advancelevel', NEW.advancelevel, 'clusterAuthorizations', NEW.clusterAuthorizations,
                                        'gmpReviewerRole', NEW.gmpReviewerRole, 'authenticatePAM', NEW.authenticatePAM,
                                        'userNamePAM', NEW.userNamePAM ) );
  END IF;
END$$

DROP TRIGGER IF EXISTS people_au_authz_audit$$
CREATE TRIGGER people_au_authz_audit AFTER UPDATE ON people FOR EACH ROW
BEGIN
  DECLARE l_action VARCHAR(24) DEFAULT NULL;

  IF ( NOT ( NEW.account_enabled <=> OLD.account_enabled ) ) THEN
    SET l_action = IF( NEW.account_enabled = 1, 'ACCOUNT_ENABLE', 'ACCOUNT_DISABLE' );
  ELSEIF ( NOT ( NEW.userlevel <=> OLD.userlevel ) ) THEN
    SET l_action = 'USERLEVEL_CHANGE';
  ELSEIF ( NOT ( NEW.activated <=> OLD.activated AND NEW.advancelevel <=> OLD.advancelevel
                 AND NEW.gmpReviewerRole <=> OLD.gmpReviewerRole
                 AND NEW.clusterAuthorizations <=> OLD.clusterAuthorizations
                 AND NEW.authenticatePAM <=> OLD.authenticatePAM AND NEW.userNamePAM <=> OLD.userNamePAM
                 AND NEW.username <=> OLD.username ) ) THEN
    SET l_action = 'UPDATE';
  END IF;

  IF ( l_action IS NOT NULL ) THEN
    CALL us3_people_audit( NEW.personID, NEW.email, TRIM( CONCAT( COALESCE( NEW.fname, '' ), ' ', COALESCE( NEW.lname, '' ) ) ),
                           l_action,
                           JSON_OBJECT( 'userlevel', OLD.userlevel, 'activated', OLD.activated,
                                        'account_enabled', OLD.account_enabled, 'advancelevel', OLD.advancelevel,
                                        'gmpReviewerRole', OLD.gmpReviewerRole,
                                        'clusterAuthorizations', OLD.clusterAuthorizations,
                                        'authenticatePAM', OLD.authenticatePAM, 'userNamePAM', OLD.userNamePAM ),
                           JSON_OBJECT( 'userlevel', NEW.userlevel, 'activated', NEW.activated,
                                        'account_enabled', NEW.account_enabled, 'advancelevel', NEW.advancelevel,
                                        'gmpReviewerRole', NEW.gmpReviewerRole,
                                        'clusterAuthorizations', NEW.clusterAuthorizations,
                                        'authenticatePAM', NEW.authenticatePAM, 'userNamePAM', NEW.userNamePAM ) );
  END IF;
END$$

DROP TRIGGER IF EXISTS people_ad_authz_audit$$
CREATE TRIGGER people_ad_authz_audit AFTER DELETE ON people FOR EACH ROW
BEGIN
  CALL us3_people_audit( OLD.personID, OLD.email, TRIM( CONCAT( COALESCE( OLD.fname, '' ), ' ', COALESCE( OLD.lname, '' ) ) ),
                         'DELETE',
                         JSON_OBJECT( 'lname', OLD.lname, 'fname', OLD.fname, 'organization', OLD.organization,
                                      'email', OLD.email, 'activated', OLD.activated,
                                      'account_enabled', OLD.account_enabled, 'userlevel', OLD.userlevel,
                                      'advancelevel', OLD.advancelevel, 'clusterAuthorizations', OLD.clusterAuthorizations,
                                      'gmpReviewerRole', OLD.gmpReviewerRole, 'authenticatePAM', OLD.authenticatePAM,
                                      'userNamePAM', OLD.userNamePAM ),
                         NULL );
END$$

-- The LIMS account editor's write path. Each procedure takes the signed-in person's ID, which the
-- page reads from its verified session (never from the request), and returns a status row:
-- @OK, @NOTPERMITTED, @INSERTDUP, @NO_PERSON. Authority is decided by the triggers above.

-- Updates one account. p_instruments is a colon-separated list of instrument IDs, or NULL to leave
-- the instrument permits alone; only instrument permits are replaced, never collaborator rows.
-- Instrument permits are authority over scientific equipment, so their change follows the same
-- rule as the other authority fields.
DROP PROCEDURE IF EXISTS account_update$$
CREATE PROCEDURE account_update( p_token        VARCHAR(128),
                                 p_target       INT,
                                 p_lname        VARCHAR(30),
                                 p_fname        VARCHAR(30),
                                 p_organization VARCHAR(45),
                                 p_address      VARCHAR(255),
                                 p_city         VARCHAR(30),
                                 p_state        VARCHAR(20),
                                 p_zip          VARCHAR(10),
                                 p_country      VARCHAR(64),
                                 p_phone        VARCHAR(24),
                                 p_email        VARCHAR(63),
                                 p_activated    TINYINT,
                                 p_enabled      TINYINT,
                                 p_userlevel    INT,
                                 p_advancelevel TINYINT,
                                 p_cluster      VARCHAR(255),
                                 p_set_gmp      TINYINT,
                                 p_gmp          VARCHAR(12),
                                 p_set_pam      TINYINT,
                                 p_auth_pam     TINYINT,
                                 p_user_pam     VARCHAR(63),
                                 p_instruments  VARCHAR(2000) )
  MODIFIES SQL DATA

account_update: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_status    INT DEFAULT 0;
  DECLARE l_old_level INT DEFAULT NULL;
  DECLARE l_rest      VARCHAR(2000);
  DECLARE l_id        VARCHAR(20);
  DECLARE l_old_inst  VARCHAR(2000) DEFAULT '';
  DECLARE l_new_inst  VARCHAR(2000) DEFAULT '';
  DECLARE l_changed   TINYINT DEFAULT 0;
  DECLARE l_name      VARCHAR(80);
  DECLARE l_email     VARCHAR(63);
  DECLARE refused     TINYINT DEFAULT 0;
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE missing     TINYINT DEFAULT 0;
  DECLARE bad_instrument TINYINT DEFAULT 0;
  DECLARE bad_pam     TINYINT DEFAULT 0;
  DECLARE l_old_pam   VARCHAR(63);

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' SET refused = 1;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE account_update;
  END IF;
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT userlevel, email, TRIM( CONCAT( COALESCE( fname, '' ), ' ', COALESCE( lname, '' ) ) ), userNamePAM
  INTO   l_old_level, l_email, l_name, l_old_pam
  FROM   people
  WHERE  personID = p_target;

  IF ( l_old_level IS NULL ) THEN
    SET missing = 1;
  ELSEIF ( p_set_pam = 1 AND NOT ( p_user_pam <=> l_old_pam ) AND us3_pam_name_ok( p_user_pam ) = 0 ) THEN
    -- A new PAM name is what the host later puts in CREATE USER, GRANT and DROP USER: refuse an unusable one
    SET bad_pam = 1;
  ELSE
    SET @US3_ACTOR_ID = l_actor;

    -- Work out the permit change first, so a refusal leaves the account untouched
    IF ( p_instruments IS NOT NULL ) THEN
      SELECT COALESCE( GROUP_CONCAT( DISTINCT instrumentID ORDER BY instrumentID SEPARATOR ':' ), '' )
      INTO   l_old_inst
      FROM   permits
      WHERE  personID = p_target AND instrumentID IS NOT NULL AND collaboratorID IS NULL;

      SET l_rest     = p_instruments;
      SET l_new_inst = '';
      WHILE ( l_rest <> '' ) DO
        SET l_id   = SUBSTRING_INDEX( l_rest, ':', 1 );
        SET l_rest = IF( LOCATE( ':', l_rest ) > 0, SUBSTRING( l_rest, LOCATE( ':', l_rest ) + 1 ), '' );
        -- BINARY: an exact match whatever the database collation
        IF ( l_id REGEXP '^[0-9]+$' AND FIND_IN_SET( BINARY CAST( CAST( l_id AS UNSIGNED ) AS CHAR ), REPLACE( l_new_inst, ':', ',' ) ) = 0 ) THEN
          SET l_new_inst = CONCAT_WS( ':', NULLIF( l_new_inst, '' ), CAST( CAST( l_id AS UNSIGNED ) AS CHAR ) );
        END IF;
      END WHILE;

      -- A permit names an instrument that exists; a permit already held is left as it is
      SET l_rest = l_new_inst;
      WHILE ( l_rest <> '' AND bad_instrument = 0 ) DO
        SET l_id   = SUBSTRING_INDEX( l_rest, ':', 1 );
        SET l_rest = IF( LOCATE( ':', l_rest ) > 0, SUBSTRING( l_rest, LOCATE( ':', l_rest ) + 1 ), '' );
        IF ( FIND_IN_SET( l_id, REPLACE( l_old_inst, ':', ',' ) ) = 0
             AND NOT EXISTS ( SELECT 1 FROM instrument WHERE instrumentID = CAST( l_id AS UNSIGNED ) ) ) THEN
          SET bad_instrument = 1;
        END IF;
      END WHILE;

      -- Changed when the sizes differ or a requested ID is not already permitted
      SET l_changed = ( CHAR_LENGTH( l_new_inst ) - CHAR_LENGTH( REPLACE( l_new_inst, ':', '' ) )
                        <> CHAR_LENGTH( l_old_inst ) - CHAR_LENGTH( REPLACE( l_old_inst, ':', '' ) )
                        OR ( l_new_inst = '' ) <> ( l_old_inst = '' ) );
      SET l_rest = l_new_inst;
      WHILE ( l_changed = 0 AND l_rest <> '' ) DO
        SET l_id   = SUBSTRING_INDEX( l_rest, ':', 1 );
        SET l_rest = IF( LOCATE( ':', l_rest ) > 0, SUBSTRING( l_rest, LOCATE( ':', l_rest ) + 1 ), '' );
        IF ( FIND_IN_SET( l_id, REPLACE( l_old_inst, ':', ',' ) ) = 0 ) THEN
          SET l_changed = 1;
        END IF;
      END WHILE;

      IF ( l_changed = 1 ) THEN
        -- Instrument permits are authority fields: a person never changes their own, a Data manager changes none
        CALL us3_people_authorize( 'UPDATE', l_actor, p_target, l_old_level, l_old_level, 0, 0, 0, 0, 0, 1 );
      END IF;
    END IF;

    IF ( refused = 0 AND bad_instrument = 0 ) THEN
      UPDATE people SET
             lname                 = p_lname,
             fname                 = p_fname,
             organization          = p_organization,
             address               = p_address,
             city                  = p_city,
             state                 = p_state,
             zip                   = p_zip,
             country               = p_country,
             phone                 = p_phone,
             email                 = p_email,
             activated             = p_activated,
             account_enabled       = p_enabled,
             userlevel             = p_userlevel,
             advancelevel          = p_advancelevel,
             clusterAuthorizations = p_cluster,
             gmpReviewerRole       = IF( p_set_gmp = 1, p_gmp, gmpReviewerRole ),
             authenticatePAM       = IF( p_set_pam = 1, p_auth_pam, authenticatePAM ),
             userNamePAM           = IF( p_set_pam = 1, p_user_pam, userNamePAM )
      WHERE  personID = p_target;
    END IF;

    IF ( refused = 0 AND bad_instrument = 0 AND duplicate_key = 0 AND l_changed = 1 ) THEN
      DELETE FROM permits
      WHERE  personID = p_target AND instrumentID IS NOT NULL AND collaboratorID IS NULL;
      SET l_rest = l_new_inst;
      WHILE ( l_rest <> '' ) DO
        SET l_id   = SUBSTRING_INDEX( l_rest, ':', 1 );
        SET l_rest = IF( LOCATE( ':', l_rest ) > 0, SUBSTRING( l_rest, LOCATE( ':', l_rest ) + 1 ), '' );
        INSERT INTO permits ( personID, instrumentID ) VALUES ( p_target, CAST( l_id AS UNSIGNED ) );
      END WHILE;
      CALL us3_people_audit( p_target, l_email, l_name, 'UPDATE',
                             JSON_OBJECT( 'instrumentPermissions', l_old_inst ),
                             JSON_OBJECT( 'instrumentPermissions', l_new_inst ) );
    END IF;

    SET @US3_ACTOR_ID = NULL;
  END IF;

  IF ( refused = 1 ) THEN
    SET l_status = @NOTPERMITTED;
  ELSEIF ( bad_instrument = 1 OR bad_pam = 1 ) THEN
    SET l_status = @CONSTRAINT_FAILED;
  ELSEIF ( duplicate_key = 1 ) THEN
    SET l_status = @INSERTDUP;
  ELSEIF ( missing = 1 ) THEN
    SET l_status = @NO_PERSON;
  ELSE
    SET l_status = @OK;
  END IF;
  SET @US3_LAST_ERRNO = l_status;
  SELECT l_status AS status;
END$$

-- Creates a registered user (level 1) the administrator has already vetted: activated, with an unusable
-- password until the person sets one. Returns the status and the new personID.
DROP PROCEDURE IF EXISTS account_create$$
CREATE PROCEDURE account_create( p_token        VARCHAR(128),
                                 p_lname        VARCHAR(30),
                                 p_fname        VARCHAR(30),
                                 p_organization VARCHAR(45),
                                 p_address      VARCHAR(255),
                                 p_city         VARCHAR(30),
                                 p_state        VARCHAR(20),
                                 p_zip          VARCHAR(10),
                                 p_country      VARCHAR(64),
                                 p_phone        VARCHAR(24),
                                 p_email        VARCHAR(63),
                                 p_user_pam     VARCHAR(63),
                                 p_set_gmp      TINYINT,
                                 p_gmp          VARCHAR(12),
                                 p_set_pam      TINYINT,
                                 p_auth_pam     TINYINT )
  MODIFIES SQL DATA

account_create: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_status INT DEFAULT 0;
  DECLARE l_id     INT DEFAULT 0;
  DECLARE refused  TINYINT DEFAULT 0;
  DECLARE duplicate_key TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' SET refused = 1;
  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS personID;
    LEAVE account_create;
  END IF;
  IF ( p_set_pam = 1 AND us3_pam_name_ok( p_user_pam ) = 0 ) THEN
    SELECT @CONSTRAINT_FAILED AS status, 0 AS personID;
    LEAVE account_create;
  END IF;
  SET @US3_ACTOR_ID = l_actor;

  INSERT INTO people SET
         lname           = p_lname,
         fname           = p_fname,
         personGUID      = UUID(),
         organization    = p_organization,
         address         = p_address,
         city            = p_city,
         state           = p_state,
         zip             = p_zip,
         country         = p_country,
         phone           = p_phone,
         email           = p_email,
         userlevel       = 1,
         advancelevel    = 0,
         activated       = 1,
         userNamePAM     = p_user_pam,
         password        = '__invalid__',
         signup          = NOW(),
         gmpReviewerRole = IF( p_set_gmp = 1, p_gmp, 'NONE' ),
         authenticatePAM = IF( p_set_pam = 1, p_auth_pam, 0 );

  IF ( refused = 0 AND duplicate_key = 0 ) THEN
    SET l_id = LAST_INSERT_ID();
  END IF;
  SET @US3_ACTOR_ID = NULL;

  SET l_status = IF( refused = 1, @NOTPERMITTED, IF( duplicate_key = 1, @INSERTDUP, @OK ) );
  SELECT l_status AS status, l_id AS personID;
END$$

-- Deletes one account unless its email is in the colon-separated protected list
DROP PROCEDURE IF EXISTS account_delete$$
CREATE PROCEDURE account_delete( p_token     VARCHAR(128),
                                 p_target    INT,
                                 p_protected VARCHAR(2000) )
  MODIFIES SQL DATA

account_delete: BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_status  INT DEFAULT 0;
  DECLARE l_email   VARCHAR(63) DEFAULT NULL;
  DECLARE l_deleted INT DEFAULT 0;
  DECLARE refused   TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000' SET refused = 1;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL ) THEN
    SELECT @NOTPERMITTED AS status;
    LEAVE account_delete;
  END IF;
  SELECT email INTO l_email FROM people WHERE personID = p_target;

  IF ( l_email IS NULL ) THEN
    SET l_status = @NO_PERSON;
  ELSEIF ( p_protected IS NOT NULL AND FIND_IN_SET( l_email, REPLACE( p_protected, ':', ',' ) ) > 0 ) THEN
    SET l_status = @NOTPERMITTED;
  ELSE
    SET @US3_ACTOR_ID = l_actor;
    DELETE FROM people WHERE personID = p_target;
    SET l_deleted = ROW_COUNT();
    SET @US3_ACTOR_ID = NULL;
    SET l_status = IF( refused = 1, @NOTPERMITTED, IF( l_deleted = 1, @OK, @NO_PERSON ) );
  END IF;
  SELECT l_status AS status;
END$$


-- Sign-in tokens. The web tier makes a random token when a person signs in (32 bytes written as 64
-- lower-case hex digits, the same form the desktop's session tokens have) and keeps it in the PHP
-- session; the database keeps only its SHA-256 in authSession, the one sign-in table. An account_*
-- procedure that changes accounts takes the token and acts as the person it belongs to: a request that
-- cannot show a live token for a person cannot act as that person, whatever ID it names. The web account
-- has no privilege on the table. A web sign-in has method 'web' or 'webpam' and is not accepted by
-- check_user in place of a password; a session made for the desktop is accepted here as that person.

DROP FUNCTION IF EXISTS us3_session_actor$$
CREATE FUNCTION us3_session_actor( p_token VARCHAR(128) )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE l_id INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  IF ( p_token IS NULL OR NOT ( p_token REGEXP BINARY '^[0-9a-f]{64}$' ) ) THEN
    RETURN NULL;
  END IF;

  SELECT s.personID INTO l_id
  FROM   authSession s
  JOIN   people p ON p.personID = s.personID
  WHERE  s.tokenHash = SHA2( p_token, 256 )
    AND  s.expires     > claim_clock_utc()
    AND  s.hardExpires > claim_clock_utc()
    AND  p.activated = 1
    AND  p.account_enabled = 1;

  RETURN l_id;
END$$

-- 1 when a trigger's message is one of the account authority refusals.
DROP FUNCTION IF EXISTS us3_is_authority_refusal$$
CREATE FUNCTION us3_is_authority_refusal( p_msg TEXT )
  RETURNS TINYINT
  DETERMINISTIC
  NO SQL

BEGIN
  RETURN IF( p_msg LIKE 'us3 account authority:%', 1, 0 );
END$$

-- How long a web sign-in stays valid
DROP FUNCTION IF EXISTS us3_session_expiry$$
CREATE FUNCTION us3_session_expiry()
  RETURNS DATETIME
  NOT DETERMINISTIC
  READS SQL DATA

BEGIN
  RETURN claim_clock_utc() + INTERVAL 12 HOUR;
END$$

-- Records a web sign-in for a person already authenticated. A token that is already in use is refused.
DROP PROCEDURE IF EXISTS us3_web_session_start$$
CREATE PROCEDURE us3_web_session_start( p_token  VARCHAR(128),
                                        p_person INT,
                                        p_method VARCHAR(16) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_now DATETIME;
  DECLARE l_end DATETIME;
  DECLARE EXIT HANDLER FOR 1062 SELECT @NOTPERMITTED AS status, 0 AS personID;

  SET l_now = claim_clock_utc();
  SET l_end = us3_session_expiry();
  DELETE FROM authSession WHERE hardExpires < l_now;
  INSERT INTO authSession ( tokenHash, personID, method, created, expires, hardExpires, idleSeconds )
  VALUES ( SHA2( p_token, 256 ), p_person, p_method, l_now, l_end, l_end, 43200 );
  SELECT @OK AS status, p_person AS personID;
END$$

-- Opens a sign-in for an account with its own password. The database checks the password hash itself,
-- the same comparison the login page makes; the token is the caller's own random value (64 lower-case
-- hex digits). Any activated, enabled person may sign in, whatever the user level. Returns the status
-- and the person.
DROP PROCEDURE IF EXISTS account_session_open$$
CREATE PROCEDURE account_session_open( p_token    VARCHAR(128),
                                       p_email    VARCHAR(63),
                                       p_password VARCHAR(80) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_id  INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  CALL config();
  IF ( p_token IS NULL OR NOT ( p_token REGEXP BINARY '^[0-9a-f]{64}$' ) OR p_password IS NULL OR p_password = '' ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS personID;
  ELSE
    SELECT personID INTO l_id
    FROM   people
    WHERE  email = p_email AND password = p_password AND authenticatePAM = 0
      AND  activated = 1 AND account_enabled = 1;

    IF ( l_id IS NULL ) THEN
      SELECT @NOTPERMITTED AS status, 0 AS personID;
    ELSE
      CALL us3_web_session_start( p_token, l_id, 'web' );
    END IF;
  END IF;
END$$

-- Opens a sign-in for an account the web tier has just authenticated through PAM. The database cannot
-- check a PAM credential, so this trusts the web tier, but only for accounts that are set to PAM.
DROP PROCEDURE IF EXISTS account_session_open_pam$$
CREATE PROCEDURE account_session_open_pam( p_token    VARCHAR(128),
                                           p_personID INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_id  INT DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  CALL config();
  IF ( p_token IS NULL OR NOT ( p_token REGEXP BINARY '^[0-9a-f]{64}$' ) ) THEN
    SELECT @NOTPERMITTED AS status, 0 AS personID;
  ELSE
    SELECT personID INTO l_id
    FROM   people
    WHERE  personID = p_personID AND authenticatePAM = 1 AND activated = 1 AND account_enabled = 1;

    IF ( l_id IS NULL ) THEN
      SELECT @NOTPERMITTED AS status, 0 AS personID;
    ELSE
      CALL us3_web_session_start( p_token, l_id, 'webpam' );
    END IF;
  END IF;
END$$

DROP PROCEDURE IF EXISTS account_session_close$$
CREATE PROCEDURE account_session_close( p_token VARCHAR(128) )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  DELETE FROM authSession WHERE tokenHash = SHA2( p_token, 256 );
  SELECT @OK AS status;
END$$

-- A person changes their own password. The value is the hash the login page compares.
DROP PROCEDURE IF EXISTS account_set_password$$
CREATE PROCEDURE account_set_password( p_token    VARCHAR(128),
                                       p_password VARCHAR(80) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_actor INT DEFAULT NULL;
  DECLARE l_email VARCHAR(63) DEFAULT NULL;
  DECLARE l_name  VARCHAR(80) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_email = NULL;

  CALL config();
  SET l_actor = us3_session_actor( p_token );
  IF ( l_actor IS NULL OR p_password IS NULL OR p_password = '' ) THEN
    SELECT @NOTPERMITTED AS status;
  ELSE
    SELECT email, TRIM( CONCAT( COALESCE( fname, '' ), ' ', COALESCE( lname, '' ) ) ) INTO l_email, l_name
    FROM   people WHERE personID = l_actor;
    -- A password change ends the person's sessions; the one making the change keeps its own
    SET @US3_KEEP_SESSION = SHA2( p_token, 256 );
    UPDATE people SET password = p_password WHERE personID = l_actor;
    SET @US3_KEEP_SESSION = NULL;
    SET @US3_ACTOR_ID = l_actor;
    CALL us3_people_audit( l_actor, l_email, l_name, 'UPDATE', NULL, NULL );
    SET @US3_ACTOR_ID = NULL;
    SELECT @OK AS status;
  END IF;
END$$

-- The forgotten-password page sets a new password for an activated account by its email address,
-- and mails the new value to that address. There is no sign-in to name, so the audit row says so.
DROP PROCEDURE IF EXISTS account_reset_password$$
CREATE PROCEDURE account_reset_password( p_email    VARCHAR(63),
                                         p_password VARCHAR(80) )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_id   INT DEFAULT NULL;
  DECLARE l_name VARCHAR(80) DEFAULT NULL;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET l_id = NULL;

  CALL config();
  SELECT personID, TRIM( CONCAT( COALESCE( fname, '' ), ' ', COALESCE( lname, '' ) ) ) INTO l_id, l_name
  FROM   people WHERE email = p_email AND activated = 1;

  IF ( l_id IS NULL OR p_password IS NULL OR p_password = '' ) THEN
    SELECT @NOTPERMITTED AS status;
  ELSE
    UPDATE people SET password = p_password WHERE personID = l_id;
    INSERT INTO people_audit ( personID, user_email, user_name, action, notes, created_at, created_at_utc )
    VALUES ( l_id, p_email, l_name, 'UPDATE', 'password reset by email', UTC_TIMESTAMP(), 1 );
    SELECT @OK AS status;
  END IF;
END$$

-- Self-registration: a registered user (level 1) who must still activate by the emailed code
DROP PROCEDURE IF EXISTS account_register$$
CREATE PROCEDURE account_register( p_guid         CHAR(36),
                                   p_lname        VARCHAR(30),
                                   p_fname        VARCHAR(30),
                                   p_organization VARCHAR(45),
                                   p_address      VARCHAR(255),
                                   p_city         VARCHAR(30),
                                   p_state        VARCHAR(20),
                                   p_zip          VARCHAR(10),
                                   p_country      VARCHAR(64),
                                   p_phone        VARCHAR(24),
                                   p_email        VARCHAR(63),
                                   p_password     VARCHAR(80),
                                   p_set_gmp      TINYINT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_status INT DEFAULT 0;
  DECLARE l_id     INT DEFAULT 0;
  DECLARE duplicate_key TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062 SET duplicate_key = 1;

  CALL config();
  INSERT INTO people SET
         personGUID      = p_guid,
         lname           = p_lname,
         fname           = p_fname,
         organization    = p_organization,
         address         = p_address,
         city            = p_city,
         state           = p_state,
         zip             = p_zip,
         country         = p_country,
         phone           = p_phone,
         email           = p_email,
         password        = p_password,
         userlevel       = 1,
         activated       = 0,
         userNamePAM     = p_email,
         signup          = NOW(),
         gmpReviewerRole = IF( p_set_gmp = 1, 'NONE', 'NONE' );
  IF ( duplicate_key = 0 ) THEN
    SET l_id = LAST_INSERT_ID();
  END IF;
  SET l_status = IF( duplicate_key = 1, @INSERTDUP, @OK );
  SELECT l_status AS status, l_id AS personID;
END$$

-- Activation by the emailed code: only the person holding the code, only once, only while enabled.
-- Returns the number of accounts activated (0 or 1).
DROP PROCEDURE IF EXISTS account_activate$$
CREATE PROCEDURE account_activate( p_personID INT,
                                   p_code     VARCHAR(80) )
  MODIFIES SQL DATA

BEGIN
  CALL config();
  UPDATE people SET activated = 1
  WHERE  personID = p_personID AND password = p_code AND activated = 0 AND account_enabled = 1;
  SELECT ROW_COUNT() AS activated;
END$$

-- INSERTs a new person with the specified information. The account starts as a registered user
--  (level 1) and a level 4 or 5 caller creates it; a role is granted afterwards.
DROP PROCEDURE IF EXISTS new_person$$
CREATE PROCEDURE new_person ( p_personGUID   CHAR(36),
                              p_password     VARCHAR(80),
                              p_fname        VARCHAR(30),
                              p_lname        VARCHAR(30),
                              p_address      VARCHAR(255),
                              p_city         VARCHAR(30),
                              p_state        VARCHAR(20),
                              p_zip          VARCHAR(10),
                              p_phone        VARCHAR(24),
                              p_new_email    VARCHAR(63),
                              p_new_guid     CHAR(36),
                              p_organization VARCHAR(45),
                              p_new_password VARCHAR(80) )
  MODIFIES SQL DATA

BEGIN
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE null_field    TINYINT DEFAULT 0;
  DECLARE refused       TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  DECLARE CONTINUE HANDLER FOR 1048
    SET null_field = 1;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
    SET refused = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  IF ( ( verify_userlevel( p_personGUID, p_password, @US3_SUPER ) = @OK ) &&
       ( check_GUID      ( p_personGUID, p_password, p_new_guid ) = @OK ) ) THEN

    SET @US3_ACTOR_ID = @US3_ID;

    INSERT INTO people SET
           fname        = p_fname,
           lname        = p_lname,
           address      = p_address,
           city         = p_city,
           state        = p_state,
           zip          = p_zip,
           phone        = p_phone,
           email        = p_new_email,
           userNamePAM  = p_new_email,
           personGUID   = p_new_guid,
           organization = p_organization,
           password     = MD5( CONVERT( p_new_password USING utf8mb4 ) ),
           activated    = true,
           signup       = NOW(),
           lastLogin    = NOW(),
           clusterAuthorizations = 'lonestar5:stampede2:comet:alamo:jetstream',
           userlevel    = 1;

    SET @US3_ACTOR_ID = NULL;

    IF ( refused = 1 ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';

    ELSEIF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for email or personGUID field";

    ELSEIF ( null_field = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTNULL;
      SET @US3_LAST_ERROR = "MySQL: NULL value for a field that cannot be NULL";

    ELSE
      SET @LAST_INSERT_ID = LAST_INSERT_ID();

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs a person's profile with the specified information. A caller editing their own record
--  also marks the account activated and records the login time. A password changes only on the
--  caller's own non-PAM account.
--  The caller is a person editing their own record or a level 3 or higher caller; which other
--  accounts and fields the caller may change is decided by the people triggers.
DROP PROCEDURE IF EXISTS update_person$$
CREATE PROCEDURE update_person ( p_personGUID   CHAR(36),
                                 p_password     VARCHAR(80),
                                 p_ID           INT,
                                 p_fname        VARCHAR(30),
                                 p_lname        VARCHAR(30),
                                 p_address      VARCHAR(255),
                                 p_city         VARCHAR(30),
                                 p_state        VARCHAR(20),
                                 p_zip          VARCHAR(10),
                                 p_phone        VARCHAR(24),
                                 p_new_email    VARCHAR(63),
                                 p_organization VARCHAR(45),
                                 p_new_password VARCHAR(80) )
  MODIFIES SQL DATA

BEGIN
  DECLARE duplicate_key TINYINT DEFAULT 0;
  DECLARE null_field    TINYINT DEFAULT 0;
  DECLARE not_found     TINYINT DEFAULT 0;
  DECLARE refused       TINYINT DEFAULT 0;
  DECLARE l_status      INT;
  DECLARE l_self        TINYINT DEFAULT 0;
  DECLARE l_permitted   TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  DECLARE CONTINUE HANDLER FOR 1048
    SET null_field = 1;

  DECLARE CONTINUE HANDLER FOR NOT FOUND
    SET not_found = 1;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
    SET refused = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;

  -- Verify first and compare the caller's ID afterwards: verify_user() sets @US3_ID, so a
  --  comparison written in the same condition reads it before it is set on a fresh connection
  SET l_status = verify_user( p_personGUID, p_password );
  IF ( l_status = @OK ) THEN
    SET l_self      = ( p_ID = @US3_ID );
    SET l_permitted = ( l_self = 1 OR @USERLEVEL >= @US3_ADMIN );
  END IF;

  IF ( l_permitted = 1 ) THEN
    SET @US3_ACTOR_ID = @US3_ID;

    UPDATE people SET
           fname        = p_fname,
           lname        = p_lname,
           address      = p_address,
           city         = p_city,
           state        = p_state,
           zip          = p_zip,
           phone        = p_phone,
           email        = p_new_email,
           organization = p_organization,
           -- Only the caller's own record takes a new password; a NULL or empty one keeps the stored one,
           --  and a PAM account's password is not used to sign in so it is kept
           password     = IF( l_self = 1 AND authenticatePAM = 0
                              AND p_new_password IS NOT NULL AND p_new_password <> '',
                              MD5( CONVERT( p_new_password USING utf8mb4 ) ), password ),
           activated    = IF( l_self = 1, true, activated ),
           lastLogin    = IF( l_self = 1, NOW(), lastLogin )
    WHERE  personID     = p_ID;

    SET @US3_ACTOR_ID = NULL;

    IF ( refused = 1 ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';

    ELSEIF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for email field";

    ELSEIF ( null_field = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTNULL;
      SET @US3_LAST_ERROR = "MySQL: NULL value for email field is not allowed";

    ELSEIF ( not_found = 1 ) THEN
      SET @US3_LAST_ERRNO = @NO_PERSON;
      SET @US3_LAST_ERROR = "MySQL: No person with that ID exists";

    ELSE
      SET @LAST_INSERT_ID = LAST_INSERT_ID();

    END IF;

  ELSEIF ( l_status = @OK ) THEN
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- DELETEs a person (marks inactive). The caller is level 4 or higher and the target is one the
--  people triggers allow the caller to deactivate.
DROP PROCEDURE IF EXISTS delete_person$$
CREATE PROCEDURE delete_person ( p_personGUID     CHAR(36),
                                 p_password     VARCHAR(80),
                                 p_ID           INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE refused TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR SQLSTATE '45000'
    SET refused = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_SUPER ) = @OK ) THEN

    SET @US3_ACTOR_ID = @US3_ID;

    UPDATE people SET
           activated    = false
    WHERE  personID     = p_ID;

    SET @US3_ACTOR_ID = NULL;

    IF ( refused = 1 ) THEN
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: Not permitted at that userlevel';
    END IF;

    SET @LAST_INSERT_ID = LAST_INSERT_ID();

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Translate a personGUID into a personID
DROP PROCEDURE IF EXISTS get_personID_from_GUID$$
CREATE PROCEDURE get_personID_from_GUID ( p_personGUID   CHAR(36),
                                          p_password     VARCHAR(80),
                                          p_lookupGUID   CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE count_person  INT;
  DECLARE l_personID    INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_person
  FROM       people
  WHERE      personGUID = p_lookupGUID;

  IF ( count_person = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    SELECT personID
    INTO   l_personID
    FROM   people
    WHERE  personGUID = p_lookupGUID
    LIMIT  1;                           -- should be only 1

    SELECT @OK AS status;

    SELECT l_personID AS personID;

  END IF;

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

-- Host operations: the PAM identity name that host database grants are made for, and the audit
-- procedures the host pages call. The web account cannot write access_audit, so each action the host
-- pages take is recorded here, as the person the sign-in token names.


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
