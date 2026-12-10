<?php
// Account authority: who may change which account, field and role, enforced by the people triggers
// and the *_person procedures. Each test fails against the people procedures before this change.

// Level of each fixture account (personID => level)
function acct_levels()
{
  return array( 101 => 0, 102 => 1, 103 => 2, 104 => 3, 105 => 4, 106 => 5, 107 => 9, 108 => 0 );
}

function acct_guid( $id )
{
  return sprintf( '00000000-0000-4000-8000-%012d', $id );
}

function acct_pw( $id )
{
  return "pw-$id";
}

// Recreates the fixture accounts, written without a declared actor (provisioning path)
function acct_fixture()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'DELETE FROM people WHERE personID >= 101' );
  $root->query( 'DELETE FROM people_audit WHERE personID >= 101' );
  foreach ( acct_levels() as $id => $level )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        account_enabled, userlevel, userNamePAM, phone )
                   VALUES ( $id, '" . acct_guid( $id ) . "', 'F$id', 'L$id', 'u$id@example.org',
                            MD5( '" . acct_pw( $id ) . "' ), 1, 1, $level, 'u$id', '555' )" );
  $root->query( 'DELETE FROM people_audit WHERE personID >= 101' );
  $root->close();
}

// Runs a statement on the application's connection as a declared actor. Returns the error text, or null.
function as_actor( $db, $actor, $sql )
{
  $db->query( $actor === null ? 'SET @US3_ACTOR_ID = NULL' : "SET @US3_ACTOR_ID = $actor" );
  $err = null;
  try
  {
    $db->query( $sql );
  }
  catch ( mysqli_sql_exception $e )
  {
    $err = $e->getMessage();
  }
  $db->query( 'SET @US3_ACTOR_ID = NULL' );
  return $err;
}

function acct_row( $id )
{
  return q( connect( 'app' ), "SELECT userlevel, activated, account_enabled, email, phone, password, fname
                               FROM people WHERE personID = $id" )[0];
}

function audit_rows( $id )
{
  return q( connect( 'app' ), "SELECT * FROM people_audit WHERE personID = $id ORDER BY auditID" );
}

function call_acct( $db, $proc, $actor, $args )
{
  $all = array_merge( array( acct_guid( $actor ), acct_pw( $actor ) ), $args );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")";
  return (int) multi( $db, $sql )[0][0]['status'];
}

function test_an_account_administrator_edits_an_eligible_account_and_assigns_a_role()
{
  acct_fixture();
  $app = connect( 'app' );

  $err = as_actor( $app, 101, "UPDATE people SET phone = '777', userlevel = 2 WHERE personID = 102" );
  assert_eq( null, $err, 'level 0 edits a registered user and grants analyst' );
  $row = acct_row( 102 );
  assert_eq( 2, $row['userlevel'], 'role granted' );
  assert_eq( '777', $row['phone'], 'field changed' );

  $audit = audit_rows( 102 );
  assert_eq( 1, count( $audit ), 'one audit row' );
  assert_eq( 'USERLEVEL_CHANGE', $audit[0]['action'] );
  assert_eq( 101, $audit[0]['changed_by_personID'], 'actor recorded' );
  assert_eq( 'u101@example.org', $audit[0]['changed_by_email'] );
  assert_eq( 1, json_decode( $audit[0]['old_values'], true )['userlevel'], 'before' );
  assert_eq( 2, json_decode( $audit[0]['new_values'], true )['userlevel'], 'after' );

  // The ceiling for level 0 is Data manager
  assert_eq( null, as_actor( $app, 101, 'UPDATE people SET userlevel = 3 WHERE personID = 102' ), 'to level 3' );
  assert_eq( 3, acct_row( 102 )['userlevel'] );
}

function test_status_changes_within_scope_are_audited_and_leave_the_role_alone()
{
  acct_fixture();
  $app = connect( 'app' );
  assert_eq( null, as_actor( $app, 101, 'UPDATE people SET account_enabled = 0 WHERE personID = 103' ), 'disable' );
  assert_eq( 0, acct_row( 103 )['account_enabled'] );
  assert_eq( 2, acct_row( 103 )['userlevel'], 'role kept' );
  assert_eq( 'ACCOUNT_DISABLE', audit_rows( 103 )[0]['action'] );
  assert_eq( null, as_actor( $app, 101, 'UPDATE people SET account_enabled = 1 WHERE personID = 103' ), 'enable' );
  assert_eq( 'ACCOUNT_ENABLE', audit_rows( 103 )[1]['action'] );
}

function test_a_target_outside_the_actors_level_is_refused_and_unchanged()
{
  acct_fixture();
  $app = connect( 'app' );
  foreach ( array( 105, 106, 107 ) as $target )
  {
    $before = acct_row( $target );
    $err    = as_actor( $app, 101, "UPDATE people SET phone = '1' WHERE personID = $target" );
    assert_true( $err !== null && strpos( $err, 'us3 account authority' ) !== false, "level 0 on $target refused" );
    assert_eq( $before, acct_row( $target ), "target $target unchanged" );
    assert_eq( array(), audit_rows( $target ), "no audit row for a refused change on $target" );
  }
  $err = as_actor( $app, 101, 'DELETE FROM people WHERE personID = 105' );
  assert_true( $err !== null, 'level 0 cannot delete a superuser' );
  assert_eq( 1, q1( $app, 'SELECT COUNT(*) FROM people WHERE personID = 105' ) );
}

function test_nobody_changes_their_own_role_or_status()
{
  acct_fixture();
  $app = connect( 'app' );
  foreach ( array( 101 => 3, 105 => 3, 106 => 3, 104 => 4 ) as $id => $level )
  {
    $err = as_actor( $app, $id, "UPDATE people SET userlevel = $level WHERE personID = $id" );
    assert_true( $err !== null, "account $id cannot set its own level to $level" );
    assert_eq( acct_levels()[ $id ], acct_row( $id )['userlevel'], "account $id keeps its level" );
  }
  $err = as_actor( $app, 105, 'UPDATE people SET account_enabled = 0 WHERE personID = 105' );
  assert_true( $err !== null, 'no self-disable' );
  $err = as_actor( $app, 101, 'DELETE FROM people WHERE personID = 101' );
  assert_true( $err !== null, 'no self-delete' );
  // Own contact details are fine
  assert_eq( null, as_actor( $app, 101, "UPDATE people SET phone = '42' WHERE personID = 101" ), 'own contact edit' );
}

function test_a_grant_above_the_grantors_ceiling_or_of_a_host_level_is_refused()
{
  acct_fixture();
  $app = connect( 'app' );
  $cases = array(
    array( 101, 102, 4, 'level 0 grants superuser' ),
    array( 101, 102, 5, 'level 0 grants host operator' ),
    array( 105, 102, 5, 'level 4 grants host operator' ),
    array( 106, 102, 5, 'level 5 grants host operator' ),
    array( 105, 102, 6, 'nonstandard value' ),
    array( 105, 102, -1, 'negative value' ),
  );
  foreach ( $cases as $c )
  {
    $err = as_actor( $app, $c[0], "UPDATE people SET userlevel = {$c[2]} WHERE personID = {$c[1]}" );
    assert_true( $err !== null, $c[3] . ' refused' );
    assert_eq( 1, acct_row( $c[1] )['userlevel'], $c[3] . ': unchanged' );
  }
  assert_eq( null, as_actor( $app, 105, 'UPDATE people SET userlevel = 4 WHERE personID = 102' ), 'level 4 grants superuser' );
  assert_eq( null, as_actor( $app, 106, 'UPDATE people SET userlevel = 4 WHERE personID = 103' ), 'level 5 grants superuser' );
}

function test_only_a_host_operator_changes_a_host_account()
{
  acct_fixture();
  $app = connect( 'app' );
  assert_true( as_actor( $app, 105, 'UPDATE people SET userlevel = 2 WHERE personID = 106' ) !== null, 'level 4 cannot demote level 5' );
  assert_true( as_actor( $app, 105, 'UPDATE people SET account_enabled = 0 WHERE personID = 106' ) !== null, 'level 4 cannot disable level 5' );
  assert_true( as_actor( $app, 105, 'DELETE FROM people WHERE personID = 106' ) !== null, 'level 4 cannot delete level 5' );
  assert_eq( 5, acct_row( 106 )['userlevel'] );
  assert_eq( null, as_actor( $app, 105, "UPDATE people SET phone = '9' WHERE personID = 106" ), 'level 4 edits contact fields' );
}

function test_a_nonstandard_level_is_kept_and_only_a_host_operator_manages_it()
{
  acct_fixture();
  $app = connect( 'app' );
  assert_true( as_actor( $app, 105, "UPDATE people SET phone = '9' WHERE personID = 107" ) !== null, 'level 4 does not manage level 9' );
  assert_eq( null, as_actor( $app, 106, "UPDATE people SET phone = '9' WHERE personID = 107" ), 'a contact edit by a host operator' );
  assert_eq( 9, acct_row( 107 )['userlevel'], 'the value stays' );
  assert_eq( null, as_actor( $app, 106, 'UPDATE people SET userlevel = 2 WHERE personID = 107' ), 'a host operator resets it' );
}

function test_an_inactive_acting_account_has_no_authority()
{
  acct_fixture();
  $app  = connect( 'app' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 101' );
  assert_true( as_actor( $app, 101, "UPDATE people SET phone = '1' WHERE personID = 102" ) !== null, 'disabled actor' );
  $root->query( 'UPDATE people SET account_enabled = 1, activated = 0 WHERE personID = 101' );
  assert_true( as_actor( $app, 101, "UPDATE people SET phone = '1' WHERE personID = 102" ) !== null, 'unactivated actor' );
  assert_true( as_actor( $app, 999999, "UPDATE people SET phone = '1' WHERE personID = 102" ) !== null, 'unknown actor' );
  $root->close();
}

function test_an_account_administrator_has_no_scientific_access_through_the_procedures()
{
  acct_fixture();
  $db  = connect();
  $app = connect( 'app' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  // Even holding every other grant a person can have: administrator-level flags and a GMP role
  $root->query( "UPDATE people SET advancelevel = 1, gmpReviewerRole = 'APPROVER' WHERE personID = 101" );
  $root->close();
  $bad = config_code( 'NOTPERMITTED' );
  foreach ( array( array( 'get_person_info', array( 103 ) ), array( 'get_people', array( '%' ) ),
                   array( 'update_person', array( 103, 'X', 'Y', '', '', '', '', '', 'u103@example.org', '', null ) ) ) as $c )
  {
    $sets = multi( $db, "CALL {$c[0]}('" . acct_guid( 101 ) . "', '" . acct_pw( 101 ) . "'"
                        . ( $c[1] ? ', ' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $c[1] ) ) : '' ) . ')' );
    assert_eq( 104, (int) $sets[0][0]['status'], $c[0] . ' refused at the authentication floor' );
  }
  assert_eq( 'F103', acct_row( 103 )['fname'], 'nothing changed' );
}

function test_the_account_procedures_follow_the_same_rules()
{
  acct_fixture();
  $db  = connect();
  $app = connect( 'app' );
  $ok  = config_code( 'OK' );
  $no  = config_code( 'NOTPERMITTED' );
  $f   = function ( $id, $phone, $email ) { return array( $id, 'N', 'M', '', '', '', '', $phone, $email, 'org', null ); };

  // Level 3: contact fields of a level 0-3 account
  assert_eq( $ok, call_acct( $db, 'update_person', 104, $f( 103, '1', 'u103@example.org' ) ), 'level 3 contact edit' );
  assert_eq( 'N', acct_row( 103 )['fname'] );
  // not the email, not a level 4 target, not a password
  assert_eq( $no, call_acct( $db, 'update_person', 104, $f( 103, '1', 'changed@example.org' ) ), 'level 3 email' );
  assert_eq( 'u103@example.org', acct_row( 103 )['email'] );
  assert_eq( $no, call_acct( $db, 'update_person', 104, $f( 105, '1', 'u105@example.org' ) ), 'level 3 on level 4' );
  $pw = acct_row( 103 )['password'];
  $args = $f( 103, '1', 'u103@example.org' );
  $args[10] = 'takeover';
  call_acct( $db, 'update_person', 104, $args );
  assert_eq( $pw, acct_row( 103 )['password'], 'password of another account untouched' );
  $pw5 = acct_row( 105 )['password'];
  $args = $f( 105, '1', 'u105@example.org' );
  $args[10] = 'takeover';
  call_acct( $db, 'update_person', 104, $args );
  assert_eq( $pw5, acct_row( 105 )['password'], 'a level 4 password is untouched' );
  assert_eq( $no, call_acct( $db, 'delete_person', 104, array( 103 ) ), 'level 3 delete' );
  assert_eq( $no, call_acct( $db, 'new_person', 104, array( 'A', 'B', '', '', '', '', '', 'np@example.org', uuid(), 'org', 'pw' ) ), 'level 3 create' );

  // Level 4 creates a registered user (level 1) and deactivates a level 2 account; not a level 5
  assert_eq( $ok, call_acct( $db, 'new_person', 105, array( 'A', 'B', '', '', '', '', '', 'np@example.org', $g = uuid(), 'org', 'pw' ) ), 'level 4 create' );
  assert_eq( 1, q1( $app, "SELECT userlevel FROM people WHERE email = 'np@example.org'" ), 'new accounts are registered users' );
  assert_eq( $ok, call_acct( $db, 'delete_person', 105, array( 103 ) ), 'level 4 deactivates' );
  assert_eq( 0, acct_row( 103 )['activated'] );
  assert_eq( $no, call_acct( $db, 'delete_person', 105, array( 106 ) ), 'level 4 on level 5' );
  assert_eq( 1, acct_row( 106 )['activated'] );

  // The procedures name the actor in the audit row
  $audit = q( $app, "SELECT action, changed_by_personID FROM people_audit WHERE personID = 103 ORDER BY auditID" );
  assert_eq( 105, $audit[ count( $audit ) - 1 ]['changed_by_personID'], 'procedure actor recorded' );
  assert_eq( null, q1( $app, 'SELECT @US3_ACTOR_ID' ), 'the actor does not outlive the call' );
}

function test_a_profile_edit_keeps_credentials_and_status()
{
  acct_fixture();
  $db   = connect();
  $app  = connect( 'app' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  // An account waiting for activation, with a last login on record
  $root->query( "UPDATE people SET activated = 0, lastLogin = '2001-02-03 04:05:06' WHERE personID = 103" );
  $root->query( 'DELETE FROM people_audit' );
  $root->close();
  $before = q( $app, 'SELECT password, activated, account_enabled, lastLogin, userlevel FROM people WHERE personID = 103' )[0];

  $ok = config_code( 'OK' );
  assert_eq( $ok, call_acct( $db, 'update_person', 105, array( 103, 'Zed', 'Q', 'a', 'c', 'st', '1', '9', 'u103@example.org', 'org', 'ignored' ) ) );
  assert_eq( 'Zed', acct_row( 103 )['fname'], 'the profile changed' );
  $after = q( $app, 'SELECT password, activated, account_enabled, lastLogin, userlevel FROM people WHERE personID = 103' )[0];
  assert_eq( $before, $after, 'credentials, status, last login and role are as they were' );
}

function test_the_owner_changes_their_own_password_and_profile_on_a_fresh_connection()
{
  acct_fixture();
  $ok = config_code( 'OK' );
  $f  = array( 103, 'Self', 'Edit', '', '', '', '', '5', 'u103@example.org', 'org', 'fresh-pw' );
  assert_eq( $ok, call_acct( connect(), 'update_person', 103, $f ), 'self edit' );
  assert_eq( md5( 'fresh-pw' ), acct_row( 103 )['password'] );
  assert_eq( 'Self', acct_row( 103 )['fname'] );
}

function test_a_write_without_an_acting_account_is_audited_when_it_changes_a_role()
{
  acct_fixture();
  $app = connect( 'app' );
  assert_eq( null, as_actor( $app, null, 'UPDATE people SET userlevel = 2 WHERE personID = 102' ), 'allowed for provisioning' );
  $audit = audit_rows( 102 );
  assert_eq( 1, count( $audit ) );
  assert_eq( null, $audit[0]['changed_by_personID'] );
  assert_eq( 'no acting account declared', $audit[0]['notes'] );
}

function test_an_application_that_writes_its_own_audit_row_gets_no_second_one()
{
  acct_fixture();
  $app = connect( 'app' );
  $app->query( 'SET @US3_AUDIT_BY_APP = 1' );
  assert_eq( null, as_actor( $app, 101, 'UPDATE people SET userlevel = 2 WHERE personID = 102' ) );
  $app->query( 'SET @US3_AUDIT_BY_APP = 0' );
  assert_eq( array(), audit_rows( 102 ), 'left to the application' );
}

function test_reloading_the_procedures_keeps_every_account_as_it_was()
{
  acct_fixture();
  $app    = connect( 'app' );
  $before = q( $app, 'SELECT personID, userlevel, activated, account_enabled, password, gmpReviewerRole FROM people ORDER BY personID' );
  mysql_cli( cfg( 'db' ), cfg( 'sqldir' ) . '/us3_procedures.sql' );
  $after  = q( connect( 'app' ), 'SELECT personID, userlevel, activated, account_enabled, password, gmpReviewerRole FROM people ORDER BY personID' );
  assert_eq( $before, $after, 'existing assignments preserved' );
  // and the rules still hold afterwards
  assert_true( as_actor( connect( 'app' ), 101, 'UPDATE people SET userlevel = 4 WHERE personID = 102' ) !== null, 'ceiling after reload' );
}

// Needs the SQL this branch started from in US3_TEST_BASE_SQL_DIR
function test_upgrading_from_the_previous_procedures_preserves_assignments()
{
  $base = getenv( 'US3_TEST_BASE_SQL_DIR' );
  if ( ! $base )
  {
    echo "     (skipped: US3_TEST_BASE_SQL_DIR not set)\n";
    return;
  }
  $name = cfg( 'db' ) . '_up';
  load_instance( $name, null, $base );
  $root = connect( 'root' );
  $root->select_db( $name );
  $levels = acct_levels() + array( 109 => -1, 110 => 127 );
  foreach ( $levels as $id => $level )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated, account_enabled,
                                        userlevel, userNamePAM )
                   VALUES ( $id, '" . acct_guid( $id ) . "', 'F$id', 'L$id', 'u$id@example.org', MD5( 'x' ), 1, 1, $level, 'u$id' )" );
  $before = q( $root, 'SELECT personID, userlevel, activated, account_enabled, password FROM people ORDER BY personID' );
  $root->close();

  // The release's own loaders: schema is unchanged, routines and triggers are loaded over the old ones
  mysql_cli( $name, cfg( 'sqldir' ) . '/us3_procedures.sql' );
  if ( file_exists( cfg( 'sqldir' ) . '/us3_row_version_triggers.sql' ) )
    mysql_cli( $name, cfg( 'sqldir' ) . '/us3_row_version_triggers.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  $after = q( $root, 'SELECT personID, userlevel, activated, account_enabled, password FROM people ORDER BY personID' );
  assert_eq( $before, $after, 'every account keeps its level, status and credentials' );
  assert_eq( 0, q1( $root, 'SELECT COUNT(*) FROM people_audit' ), 'the upgrade audits nothing' );
  // The upgraded database enforces the rules
  $root->query( 'SET @US3_ACTOR_ID = 101' );
  $refused = false;
  try
  {
    $root->query( 'UPDATE people SET userlevel = 4 WHERE personID = 102' );
  }
  catch ( mysqli_sql_exception $e )
  {
    $refused = true;
  }
  assert_true( $refused, 'upgraded database refuses a grant above the ceiling' );
  assert_eq( 1, q1( $root, 'SELECT userlevel FROM people WHERE personID = 102' ) );
  $root->query( 'DROP DATABASE `' . $name . '`' );
  $root->close();
}
