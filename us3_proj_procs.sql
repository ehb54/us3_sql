-- Text in these routines takes the standard whatever client loads them
DELIMITER ;
SET NAMES utf8mb4 COLLATE utf8mb4_unicode_ci;

--
-- us3_proj_procs.sql
--
-- Script to set up the MySQL stored procedures for the US3 system
--   These are procedures related to the project
-- Run as us3admin
--

DELIMITER $$

-- Verifies that the user has permission to view or modify
--  the specified project
DROP FUNCTION IF EXISTS verify_project_permission$$
CREATE FUNCTION verify_project_permission( p_personGUID  CHAR(36),
                                           p_password    VARCHAR(80),
                                           p_projectID   INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  DECLARE count_projects   INT;
  DECLARE count_permissions INT;
  DECLARE status            INT;

  CALL config();
  SET status   = @ERROR;
  SET @US3_LAST_ERROR = 'MySQL: error verifying project permission';

  SELECT COUNT(*)
  INTO   count_projects
  FROM   project
  WHERE  projectID = p_projectID;

  -- Take the caller from p_personGUID, which verify_user checks below.
  --  @US3_ID is not set yet, and the session could have set it to anything
  SELECT COUNT(*)
  INTO   count_permissions
  FROM   projectPerson
  WHERE  projectID = p_projectID
  AND    personID = ( SELECT personID FROM people
                      WHERE  personGUID = p_personGUID );

  IF ( count_projects = 0 ) THEN
    SET @US3_LAST_ERRNO = @NO_PROJECT;
    SET @US3_LAST_ERROR = 'MySQL: the specified project does not exist';

    SET status = @NO_PROJECT;

  ELSEIF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';

    SET status = @OK;

  ELSEIF ( ( verify_user( p_personGUID, p_password ) = @OK ) &&
           ( count_permissions > 0                         ) ) THEN
    SET @US3_LAST_ERRNO = @OK;
    SET @US3_LAST_ERROR = '';

    SET status = @OK;

  ELSE
    SET @US3_LAST_ERRNO = @NOTPERMITTED;
    SET @US3_LAST_ERROR = 'MySQL: you do not have permission to view or modify this project';

    SET status = @NOTPERMITTED;

  END IF;

  RETURN( status );

END$$

-- Returns the count of projects associated with p_ID
--  If p_ID = 0, retrieves count of all projects in db
--  Regular user can only get count of his own projects
DROP FUNCTION IF EXISTS count_projects$$
CREATE FUNCTION count_projects( p_personGUID     CHAR(36),
                                p_password       VARCHAR(80),
                                p_ID             INT )
  RETURNS INT
  READS SQL DATA

BEGIN
  
  DECLARE count_projects INT;

  CALL config();
  SET count_projects = 0;

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    -- This is an admin; he can get more info
    IF ( p_ID > 0 ) THEN
      SELECT COUNT(*)
      INTO   count_projects
      FROM   projectPerson
      WHERE  personID = p_ID;

    ELSE
      SELECT COUNT(*)
      INTO   count_projects
      FROM   projectPerson;

    END IF;

  ELSEIF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( (p_ID != 0) && (p_ID != @US3_ID) ) THEN
      -- Uh oh, can't do that
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: you do not have permission to view those projects';
     
    ELSE
      -- This person is asking about his own projects
      -- Ignore p_projectID and return user's own
      SELECT COUNT(*)
      INTO   count_projects
      FROM   projectPerson
      WHERE  personID = @US3_ID;

    END IF;
    
  END IF;

  RETURN( count_projects );

END$$

-- INSERTs a new project with the specified information
DROP PROCEDURE IF EXISTS new_project$$
CREATE PROCEDURE new_project ( p_personGUID       CHAR(36),
                               p_password         VARCHAR(80),
                               p_projectGUID      CHAR(36),
                               p_goals            TEXT,
                               p_molecules        TEXT,
                               p_purity           TEXT,
                               p_expense          TEXT,
                               p_bufferComponents TEXT,
                               p_saltInformation  TEXT,
                               p_AUC_questions    TEXT,
                               p_notes            TEXT,
                               p_description      TEXT,
                               p_status           ENUM('submitted', 'designed', 
                                                       'scheduled', 'uploaded', 
                                                       'anlyzed',   'invoiced', 
                                                       'paid',      'other'),
                               p_ownerID          INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_projectID INT;
  DECLARE duplicate_key  TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;
 
  IF ( ( verify_user( p_personGUID, p_password ) = @OK               )   &&
       ( check_GUID( p_personGUID, p_password, p_projectGUID ) = @OK ) ) THEN
    INSERT INTO project SET
      projectGUID      = p_projectGUID,
      goals            = p_goals,
      molecules        = p_molecules,
      purity           = p_purity,
      expense          = p_expense,
      bufferComponents = p_bufferComponents,
      saltInformation  = p_saltInformation,
      AUC_questions    = p_AUC_questions,
      notes            = p_notes,
      description      = p_description,
      status           = p_status ;

    IF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for projectGUID field";

    ELSE
      SET @LAST_INSERT_ID  = LAST_INSERT_ID();
    
      INSERT INTO projectPerson SET
        projectID = @LAST_INSERT_ID,
        personID  = p_ownerID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- INSERTs a new project with the specified information
DROP PROCEDURE IF EXISTS new_project2$$
CREATE PROCEDURE new_project2 ( p_personGUID       CHAR(36),
                               p_password         VARCHAR(80),
                               p_projectGUID      CHAR(36),
                               p_goals            TEXT,
                               p_molecules        TEXT,
                               p_purity           TEXT,
                               p_expense          TEXT,
                               p_bufferComponents TEXT,
                               p_saltInformation  TEXT,
                               p_AUC_questions    TEXT,
                               p_expDesign        TEXT,
                               p_notes            TEXT,
                               p_description      TEXT,
                               p_status           ENUM('submitted', 'designed', 
                                                       'scheduled', 'uploaded', 
                                                       'anlyzed',   'invoiced', 
                                                       'paid',      'other'),
                               p_ownerID          INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE l_projectID INT;
  DECLARE duplicate_key  TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';
  SET @LAST_INSERT_ID = 0;
 
  IF ( ( verify_user( p_personGUID, p_password ) = @OK               )   &&
       ( check_GUID( p_personGUID, p_password, p_projectGUID ) = @OK )   &&
       ( verify_owner_permission( p_personGUID, p_password, p_ownerID, NULL ) = @OK ) ) THEN
    INSERT INTO project SET
      projectGUID      = p_projectGUID,
      goals            = p_goals,
      molecules        = p_molecules,
      purity           = p_purity,
      expense          = p_expense,
      bufferComponents = p_bufferComponents,
      saltInformation  = p_saltInformation,
      AUC_questions    = p_AUC_questions,
      expDesign        = p_expDesign,
      notes            = p_notes,
      description      = p_description,
      status           = p_status ;

    IF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for projectGUID field";

    ELSE
      SET @LAST_INSERT_ID  = LAST_INSERT_ID();
    
      INSERT INTO projectPerson SET
        projectID = @LAST_INSERT_ID,
        personID  = p_ownerID;

    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs an existing project with the specified information
DROP PROCEDURE IF EXISTS update_project$$
CREATE PROCEDURE update_project ( p_personGUID       CHAR(36),
                                  p_password         VARCHAR(80),
                                  p_projectID        INT,
                                  p_projectGUID      CHAR(36),
                                  p_goals            TEXT,
                                  p_molecules        TEXT,
                                  p_purity           TEXT,
                                  p_expense          TEXT,
                                  p_bufferComponents TEXT, 
                                  p_saltInformation  TEXT,
                                  p_AUC_questions    TEXT,
                                  p_notes            TEXT,
                                  p_description      TEXT,
                                  p_status           ENUM('submitted', 'designed', 
                                                          'scheduled', 'uploaded', 
                                                          'anlyzed',   'invoiced', 
                                                          'paid',      'other') )
  MODIFIES SQL DATA               
                                  
BEGIN                             
  DECLARE duplicate_key  TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;
                                  
  CALL config();                  
  SET @US3_LAST_ERRNO = @OK;      
  SET @US3_LAST_ERROR = '';

  IF ( ( verify_project_permission( p_personGUID, p_password, p_projectID ) = @OK ) &&
       ( check_GUID( p_personGUID, p_password, p_projectGUID )              = @OK ) ) THEN
    UPDATE project SET
           projectGUID      = p_projectGUID,
           goals            = p_goals,
           molecules        = p_molecules,
           purity           = p_purity,
           expense          = p_expense,
           bufferComponents = p_bufferComponents,
           saltInformation  = p_saltInformation,
           AUC_questions    = p_AUC_questions,
           notes            = p_notes,
           description      = p_description,
           status           = p_status 
    WHERE  projectID        = p_projectID;

    IF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for projectGUID field";

    END IF;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- UPDATEs an existing project with the specified information
DROP PROCEDURE IF EXISTS update_project2$$
CREATE PROCEDURE update_project2 ( p_personGUID       CHAR(36),
                                  p_password         VARCHAR(80),
                                  p_projectID        INT,
                                  p_projectGUID      CHAR(36),
                                  p_goals            TEXT,
                                  p_molecules        TEXT,
                                  p_purity           TEXT,
                                  p_expense          TEXT,
                                  p_bufferComponents TEXT, 
                                  p_saltInformation  TEXT,
                                  p_AUC_questions    TEXT,
                                  p_expDesign        TEXT,
                                  p_notes            TEXT,
                                  p_description      TEXT,
                                  p_status           ENUM('submitted', 'designed', 
                                                          'scheduled', 'uploaded', 
                                                          'anlyzed',   'invoiced', 
                                                          'paid',      'other') )
  MODIFIES SQL DATA               
                                  
BEGIN                             
  DECLARE duplicate_key  TINYINT DEFAULT 0;

  DECLARE CONTINUE HANDLER FOR 1062
    SET duplicate_key = 1;
                                  
  CALL config();                  
  SET @US3_LAST_ERRNO = @OK;      
  SET @US3_LAST_ERROR = '';

  IF ( ( verify_project_permission( p_personGUID, p_password, p_projectID ) = @OK ) &&
       ( check_GUID( p_personGUID, p_password, p_projectGUID )              = @OK ) ) THEN
    UPDATE project SET
           projectGUID      = p_projectGUID,
           goals            = p_goals,
           molecules        = p_molecules,
           purity           = p_purity,
           expense          = p_expense,
           bufferComponents = p_bufferComponents,
           saltInformation  = p_saltInformation,
           AUC_questions    = p_AUC_questions,
           expDesign        = p_expDesign,
           notes            = p_notes,
           description      = p_description,
           status           = p_status 
    WHERE  projectID        = p_projectID;

    IF ( duplicate_key = 1 ) THEN
      SET @US3_LAST_ERRNO = @INSERTDUP;
      SET @US3_LAST_ERROR = "MySQL: Duplicate entry for projectGUID field";

    END IF;

  END IF;
      
  SELECT @US3_LAST_ERRNO AS status;

END$$

-- Returns the projectID, description, and status of all projects associated with p_ID
--  If p_ID = 0, retrieves information about all projects in db
--  Regular user can only get info about his own projects
DROP PROCEDURE IF EXISTS get_project_desc$$
CREATE PROCEDURE get_project_desc ( p_personGUID CHAR(36),
                                    p_password   VARCHAR(80),
                                    p_ID         INT )
  READS SQL DATA

BEGIN

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_userlevel( p_personGUID, p_password, @US3_ADMIN ) = @OK ) THEN
    -- This is an admin; he can get more info
    IF ( count_projects( p_personGUID, p_password, p_ID ) < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
   
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;
  
      IF ( p_ID > 0 ) THEN
        SELECT   j.projectID, description, status,
                 timestamp2UTC( lastUpdated ) AS UTC_lastUpdated
        FROM     project j, projectPerson p
        WHERE    j.projectID = p.projectID
        AND      p.personID = p_ID
        ORDER BY description;
   
      ELSE
        SELECT   j.projectID, description, status,
                 timestamp2UTC( lastUpdated ) AS UTC_lastUpdated
        FROM     project j, projectPerson p
        WHERE    j.projectID = p.projectID
        ORDER BY description;

      END IF;

    END IF;

  ELSEIF ( verify_user( p_personGUID, p_password ) = @OK ) THEN
    IF ( (p_ID != 0) && (p_ID != @US3_ID) ) THEN
      -- Uh oh, can't do that
      SET @US3_LAST_ERRNO = @NOTPERMITTED;
      SET @US3_LAST_ERROR = 'MySQL: you do not have permission to view this project';
     
      SELECT @US3_LAST_ERRNO AS status;

    ELSEIF ( count_projects( p_personGUID, p_password, @US3_ID ) < 1 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';
   
      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      -- Ok, user wants his own info
      SELECT @OK AS status;

      SELECT   j.projectID, description, status,
               timestamp2UTC( lastUpdated ) AS UTC_lastUpdated
      FROM     project j, projectPerson p
      WHERE    j.projectID = p.projectID
      AND      p.personID = @US3_ID
      ORDER BY description;

    END IF;

  END IF;

END$$

-- Returns a more complete list of information about one project
DROP PROCEDURE IF EXISTS get_project_info$$
CREATE PROCEDURE get_project_info ( p_personGUID  CHAR(36),
                                    p_password    VARCHAR(80),
                                    p_projectID   INT )
  READS SQL DATA

BEGIN
  DECLARE count_projects INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_projects
  FROM       project
  WHERE      projectID = p_projectID;

  IF ( verify_project_permission( p_personGUID, p_password, p_projectID ) = @OK ) THEN
    IF ( count_projects = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   j.projectID, projectGUID, goals, molecules, purity, expense, bufferComponents,
               saltInformation, AUC_questions, notes, description, status, personID, expDesign,
               timestamp2UTC( lastUpdated ) AS UTC_lastUpdated
      FROM     project j, projectPerson p
      WHERE    j.projectID = p.projectID
      AND      j.projectID = p_projectID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- Translate a projectGUID into a projectID
DROP PROCEDURE IF EXISTS get_projectID_from_GUID$$
CREATE PROCEDURE get_projectID_from_GUID ( p_personGUID   CHAR(36),
                                           p_password     VARCHAR(80),
                                           p_projectGUID  CHAR(36) )
  READS SQL DATA

BEGIN
  DECLARE count_project  INT;
  DECLARE l_projectID    INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  SELECT     COUNT(*)
  INTO       count_project
  FROM       project
  WHERE      projectGUID = p_projectGUID;

  IF ( count_project = 0 ) THEN
    SET @US3_LAST_ERRNO = @NOROWS;
    SET @US3_LAST_ERROR = 'MySQL: no rows returned';

    SELECT @US3_LAST_ERRNO AS status;

  ELSE
    -- Let's get the projectID so we can verify permission
    SELECT projectID
    INTO   l_projectID
    FROM   project
    WHERE  projectGUID = p_projectGUID
    LIMIT  1;                           -- should be only 1

    IF ( verify_project_permission( p_personGUID, p_password, l_projectID ) = @OK ) THEN
      SELECT @OK AS status;

      SELECT l_projectID AS projectID;

    ELSE
      SELECT @US3_LAST_ERRNO AS status;

    END IF;

  END IF;

END$$

-- Returns the experimentID and runID of every experiment linked to the
--  specified project, whoever owns the experiment
DROP PROCEDURE IF EXISTS get_project_experiments$$
CREATE PROCEDURE get_project_experiments ( p_personGUID  CHAR(36),
                                           p_password    VARCHAR(80),
                                           p_projectID   INT )
  READS SQL DATA

BEGIN
  DECLARE count_linked INT;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( verify_project_permission( p_personGUID, p_password, p_projectID ) = @OK ) THEN

    SELECT COUNT(*) INTO count_linked
    FROM experiment
    WHERE projectID = p_projectID;

    IF ( count_linked = 0 ) THEN
      SET @US3_LAST_ERRNO = @NOROWS;
      SET @US3_LAST_ERROR = 'MySQL: no rows returned';

      SELECT @US3_LAST_ERRNO AS status;

    ELSE
      SELECT @OK AS status;

      SELECT   experimentID, runID
      FROM     experiment
      WHERE    projectID = p_projectID
      ORDER BY runID;

    END IF;

  ELSE
    SELECT @US3_LAST_ERRNO AS status;

  END IF;

END$$

-- DELETEs an project, plus information in related tables
--  Refuses while any experiment is linked to the project, since deleting
--  the project would set projectID to NULL in all of those experiments.
--  The check and the deletes are one transaction that holds the project
--  row, so an experiment save that links to the project either finishes
--  first and is counted, or waits and then fails on the foreign key.
--  Refuses to run inside a transaction the caller has open, since its own
--  START TRANSACTION would commit the caller's pending work, unless the
--  caller is a coordinated action (@US3_COORDINATED = 1), whose transaction it joins
DROP PROCEDURE IF EXISTS delete_project$$
CREATE PROCEDURE delete_project ( p_personGUID  CHAR(36),
                                  p_password    VARCHAR(80),
                                  p_projectID   INT )
  MODIFIES SQL DATA

BEGIN
  DECLARE count_projects INT;
  DECLARE count_linked   INT;
  DECLARE l_own          TINYINT DEFAULT 0;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    -- An error must not leave this procedure's own transaction open, holding its locks
    IF l_own = 1 THEN
      ROLLBACK;
    END IF;
    RESIGNAL;
  END;

  CALL config();
  SET @US3_LAST_ERRNO = @OK;
  SET @US3_LAST_ERROR = '';

  IF ( @@in_transaction = 1 AND COALESCE( @US3_COORDINATED, 0 ) <> 1 ) THEN
    SET @US3_LAST_ERRNO = @ERROR;
    SET @US3_LAST_ERROR = 'MySQL: delete_project cannot run inside an open transaction';

  ELSEIF ( verify_project_permission( p_personGUID, p_password, p_projectID ) = @OK ) THEN

    IF ( @@in_transaction = 0 ) THEN
      START TRANSACTION;
      SET l_own = 1;
    END IF;

    -- Lock the project row first. Linking an experiment to the project
    --  reads this row for the foreign key, so a save already in progress
    --  commits before the lock is granted, and a later save waits for
    --  this transaction to end
    SELECT COUNT(*) INTO count_projects
    FROM project
    WHERE projectID = p_projectID
    FOR UPDATE;

    -- A locking read, so the count includes a link committed while this
    --  call waited for the project row
    SELECT COUNT(*) INTO count_linked
    FROM experiment
    WHERE projectID = p_projectID
    LOCK IN SHARE MODE;

    IF ( count_linked = 0 ) THEN

      DELETE FROM projectPerson
      WHERE projectID = p_projectID;

      DELETE FROM project
      WHERE projectID = p_projectID;

    ELSE
      SET @US3_LAST_ERRNO = @PROJECT_IN_USE;
      SET @US3_LAST_ERROR = CONCAT( 'The project is in use by ', count_linked,
                                    ' experiment(s)' );

    END IF;

    IF ( l_own = 1 ) THEN
      COMMIT;
      SET l_own = 0;
    END IF;

  END IF;

  SELECT @US3_LAST_ERRNO AS status;

END$$
