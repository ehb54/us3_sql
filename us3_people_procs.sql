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



-- set GReviewer based in ID ------------------------------------
DROP PROCEDURE IF EXISTS set_person_grev_status$$
CREATE PROCEDURE set_person_grev_status( p_personGUID CHAR(36),
                                  	 p_password   VARCHAR(80),
                                  	 p_ID         INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_person INT;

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
      UPDATE   people
      SET      gmpReviewerRole = 'REVIEWER' 
      WHERE    personID = p_ID;

      SELECT @OK AS status;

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
      UPDATE   people
      SET      gmpReviewerRole = 'NONE' 
      WHERE    personID = p_ID;

      SELECT @OK AS status;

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
      UPDATE   people
      SET      gmpReviewerRole = 'APPROVER' 
      WHERE    personID = p_ID;

      SELECT @OK AS status;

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
      UPDATE   people
      SET      gmpReviewerRole = 'NONE' 
      WHERE    personID = p_ID;

      SELECT @OK AS status;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$




-- Account authority (4.3 accounts slice).
--
-- The people table's AFTER triggers below call us3_people_authorize() whenever a connection has
-- declared who is acting, in @US3_ACTOR_ID. The procedures here set it from the verified caller; the
-- LIMS pages set it from the signed-in person. The triggers run AFTER the row change and refuse by
-- SIGNAL, which rolls the statement back; they are not BEFORE triggers because the row-version
-- preflight rejects any other BEFORE INSERT/UPDATE trigger on a versioned table. The actor's level is read from people on every
-- operation, never taken from the caller. A write that declares no actor is not checked in this
-- release and is audited when it changes a role or status (see people_au_authz_audit).
--
--   Actor level   May change                                   Role ceiling   Targets
--   0, 4, 5       contact fields, email, PAM link, status      0:3  4,5:4      0: levels 0-3. 4, 5: 0-5
--   3             contact fields only                          none           levels 0-3
--   any           own contact fields, email, password          never own role or status, never own delete
--   Level 5 accounts: only a level 5 actor changes their role or status or deletes them.
--   Nobody grants level 5. Nobody changes another account's password or GUID.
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

    IF ( a_level = 3 AND ( p_role_chg = 1 OR p_status_chg = 1 OR p_other_chg = 1 OR p_op = 'DELETE' ) ) THEN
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
    CALL us3_people_authorize( 'INSERT', @US3_ACTOR_ID, 0, NULL, NEW.userlevel, 1, 0, 0, 0, 0 );
  END IF;
END$$

DROP TRIGGER IF EXISTS people_au_authz$$
CREATE TRIGGER people_au_authz AFTER UPDATE ON people FOR EACH ROW
BEGIN
  DECLARE l_role    TINYINT;
  DECLARE l_status  TINYINT;
  DECLARE l_cred    TINYINT;
  DECLARE l_contact TINYINT;
  DECLARE l_other   TINYINT;

  IF ( @US3_ACTOR_ID IS NOT NULL ) THEN
    SET l_role    = NOT ( NEW.userlevel <=> OLD.userlevel );
    SET l_status  = NOT ( NEW.account_enabled <=> OLD.account_enabled AND NEW.activated <=> OLD.activated );
    SET l_cred    = NOT ( NEW.password <=> OLD.password AND NEW.personGUID <=> OLD.personGUID );
    SET l_contact = NOT ( NEW.fname <=> OLD.fname AND NEW.lname <=> OLD.lname AND NEW.address <=> OLD.address
                          AND NEW.city <=> OLD.city AND NEW.state <=> OLD.state AND NEW.zip <=> OLD.zip
                          AND NEW.country <=> OLD.country AND NEW.phone <=> OLD.phone
                          AND NEW.organization <=> OLD.organization );
    SET l_other   = NOT ( NEW.email <=> OLD.email AND NEW.username <=> OLD.username
                          AND NEW.clusterAuthorizations <=> OLD.clusterAuthorizations
                          AND NEW.advancelevel <=> OLD.advancelevel AND NEW.gmpReviewerRole <=> OLD.gmpReviewerRole
                          AND NEW.authenticatePAM <=> OLD.authenticatePAM AND NEW.userNamePAM <=> OLD.userNamePAM );

    IF ( l_role + l_status + l_cred + l_contact + l_other > 0 ) THEN
      CALL us3_people_authorize( 'UPDATE', @US3_ACTOR_ID, OLD.personID, OLD.userlevel, NEW.userlevel,
                                 l_role, l_status, l_cred, l_contact, l_other );
    END IF;
  END IF;
END$$

DROP TRIGGER IF EXISTS people_ad_authz$$
CREATE TRIGGER people_ad_authz AFTER DELETE ON people FOR EACH ROW
BEGIN
  IF ( @US3_ACTOR_ID IS NOT NULL ) THEN
    CALL us3_people_authorize( 'DELETE', @US3_ACTOR_ID, OLD.personID, OLD.userlevel, NULL, 0, 0, 0, 0, 0 );
  END IF;
END$$

-- Audit of role, status, creation and deletion for writers that do not write people_audit themselves
-- (the desktop procedures and direct SQL). The LIMS editor sets @US3_AUDIT_BY_APP while it writes its own row.
-- A statement the triggers refuse is rolled back whole, so a refusal leaves no row here.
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

  IF ( COALESCE( @US3_AUDIT_BY_APP, 0 ) <> 1 ) THEN
    IF ( @US3_ACTOR_ID IS NOT NULL ) THEN
      SELECT email, TRIM( CONCAT( COALESCE( fname, '' ), ' ', COALESCE( lname, '' ) ) )
      INTO   a_email, a_name
      FROM   people
      WHERE  personID = @US3_ACTOR_ID;
    END IF;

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
  IF ( @US3_ACTOR_ID IS NOT NULL OR NEW.userlevel > 1 ) THEN
    CALL us3_people_audit( NEW.personID, NEW.email, TRIM( CONCAT( COALESCE( NEW.fname, '' ), ' ', COALESCE( NEW.lname, '' ) ) ),
                           'CREATE', NULL,
                           CONCAT( '{"userlevel":', NEW.userlevel, ',"activated":', NEW.activated,
                                   ',"account_enabled":', NEW.account_enabled, '}' ) );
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
  ELSEIF ( NOT ( NEW.activated <=> OLD.activated ) AND NEW.activated = 0 ) THEN
    SET l_action = 'UPDATE';
  END IF;

  IF ( l_action IS NOT NULL ) THEN
    CALL us3_people_audit( NEW.personID, NEW.email, TRIM( CONCAT( COALESCE( NEW.fname, '' ), ' ', COALESCE( NEW.lname, '' ) ) ),
                           l_action,
                           CONCAT( '{"userlevel":', OLD.userlevel, ',"activated":', OLD.activated,
                                   ',"account_enabled":', OLD.account_enabled, '}' ),
                           CONCAT( '{"userlevel":', NEW.userlevel, ',"activated":', NEW.activated,
                                   ',"account_enabled":', NEW.account_enabled, '}' ) );
  END IF;
END$$

DROP TRIGGER IF EXISTS people_ad_authz_audit$$
CREATE TRIGGER people_ad_authz_audit AFTER DELETE ON people FOR EACH ROW
BEGIN
  CALL us3_people_audit( OLD.personID, OLD.email, TRIM( CONCAT( COALESCE( OLD.fname, '' ), ' ', COALESCE( OLD.lname, '' ) ) ),
                         'DELETE',
                         CONCAT( '{"userlevel":', OLD.userlevel, ',"activated":', OLD.activated,
                                 ',"account_enabled":', OLD.account_enabled, '}' ),
                         NULL );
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
                              p_state        CHAR(2),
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
           password     = MD5(p_new_password),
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

-- UPDATEs a person's profile with the specified information. The account's status and last login
--  are left alone. A password changes only on the caller's own account.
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
                                 p_state        CHAR(2),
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
           -- Only the caller's own record takes a new password; a NULL or empty one keeps the stored one
           password     = IF( l_self = 1 AND p_new_password IS NOT NULL AND p_new_password <> '',
                              MD5(p_new_password), password )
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

