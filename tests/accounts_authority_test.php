<?php
// Account authority: who may change which account, field and role, enforced by the people triggers
// and the *_person procedures. Each test fails against the people procedures before this change.

// Level of each fixture account (personID => level)
function acct_levels()
{
  return array( 101 => 0, 102 => 1, 103 => 2, 104 => 3, 105 => 4, 106 => 5, 107 => 9, 108 => 0 );
}

// Recreates the fixture accounts, written without a declared actor (provisioning path)
function acct_fixture()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'DELETE FROM people WHERE personID >= 101' );
  $root->query( 'DELETE FROM people_audit WHERE personID >= 101' );
  foreach ( acct_levels() as $id => $level )
    make_person( $root, $id, $level );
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
  // dbutils upgrades the schema before reloading procedures. Exercise that
  // boundary with the previous routines and the release's tables and columns.
  load_instance( $name, null, null, $base );
  $root = connect( 'root' );
  $root->select_db( $name );
  $levels = acct_levels() + array( 109 => -1, 110 => 127 );
  foreach ( $levels as $id => $level )
    make_person( $root, $id, $level );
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


// ---------------------------------------------------------------------------
// The runtime account of the LIMS web pages, with the grants tools/web_runtime_grants.sh prints
// ---------------------------------------------------------------------------

function runtime_db()
{
  static $made = false;
  $name  = cfg( 'db' );
  $owner = 'us3t_owner';
  $key   = 'owner-secret';
  if ( ! $made )
  {
    $root = connect( 'root' );
    $root->query( "CREATE USER IF NOT EXISTS '$owner'@'%' IDENTIFIED BY '$key'" );
    $root->close();
    // The generator splits this on spaces, so it carries no shell quoting
    $mysql = cfg( 'mysql' ) . ' -h' . cfg( 'host' ) . ' -P' . (int) cfg( 'port' ) . ' -uroot -p' . cfg( 'rootpw' );
    $file  = sys_get_temp_dir() . '/us3t_rt_grants_' . getmypid() . '.sql';
    exec( 'MYSQL=' . escapeshellarg( $mysql ) . ' ' . escapeshellarg( cfg( 'sqldir' ) . '/tools/web_runtime_account.sh' )
          . " $name $owner $key > " . escapeshellarg( $file ) . ' 2>&1', $out, $rc );
    assert_eq( 0, $rc, 'account generator: ' . implode( ' ', $out ) . ' ' . file_get_contents( $file ) );
    mysql_cli( '', $file );
    unlink( $file );
    $made = true;
  }
  $pw = trim( shell_exec( escapeshellarg( cfg( 'sqldir' ) . '/tools/web_runtime_account.sh' ) . " --password $name " . escapeshellarg( $key ) ) );
  return new mysqli( cfg( 'host' ), $owner . '_web', $pw, $name, cfg( 'port' ) );
}

// A live sign-in for a person: the authSession row account_session_open writes, made as the loader so
// the tests can name any person, including ones that must be refused.
function token_for( $personID, $hours = 12, $method = 'web' )
{
  $token = bin2hex( random_bytes( 32 ) );
  $root  = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO authSession ( tokenHash, personID, method, created, expires, hardExpires, idleSeconds )
                 VALUES ( SHA2( '$token', 256 ), " . (int) $personID . ", '$method', UTC_TIMESTAMP(),
                          UTC_TIMESTAMP() + INTERVAL $hours HOUR, UTC_TIMESTAMP() + INTERVAL $hours HOUR, 43200 )" );
  $root->close();
  return $token;
}

function test_an_expired_sign_in_stays_expired_when_the_session_clock_is_moved_back()
{
  acct_fixture();
  $db = connect( 'app' );
  $expired = token_for( 101, -1 );
  assert_true( q1( $db, "SELECT us3_session_actor( '$expired' )" ) === null, 'expired' );
  $db->query( 'SET timestamp = ' . ( time() - 3 * 3600 ) );
  assert_true( q1( $db, "SELECT us3_session_actor( '$expired' )" ) === null, 'a session clock set into the past does not revive a sign-in' );
  $db->query( 'SET timestamp = DEFAULT' );
}

function try_sql( $db, $sql )
{
  try
  {
    $db->query( $sql );
    return null;
  }
  catch ( mysqli_sql_exception $e )
  {
    return $e->getMessage();
  }
}

function acct_update( $db, $actor, $target, $over = array(), $instruments = null )
{
  $r = q( connect( 'app' ), "SELECT * FROM people WHERE personID = $target" )[0];
  $v = array_merge( array( 'lname' => $r['lname'], 'fname' => $r['fname'], 'organization' => $r['organization'],
    'address' => $r['address'], 'city' => $r['city'], 'state' => $r['state'], 'zip' => $r['zip'],
    'country' => $r['country'], 'phone' => $r['phone'], 'email' => $r['email'],
    'activated' => (int) $r['activated'], 'enabled' => (int) $r['account_enabled'], 'userlevel' => (int) $r['userlevel'],
    'advancelevel' => (int) $r['advancelevel'], 'cluster' => $r['clusterAuthorizations'] ), $over );
  $args = array( is_int( $actor ) ? token_for( $actor ) : $actor, $target, $v['lname'], $v['fname'], $v['organization'], $v['address'], $v['city'], $v['state'],
    $v['zip'], $v['country'], $v['phone'], $v['email'], $v['activated'], $v['enabled'], $v['userlevel'],
    $v['advancelevel'], $v['cluster'], isset( $v['gmp'] ) ? 1 : 0, $v['gmp'] ?? null,
    isset( $v['pam'] ) ? 1 : 0, $v['pam'] ?? 0, $v['pamname'] ?? null, $instruments );
  $sql = 'CALL account_update(' . implode( ', ', array_map( function ( $x ) use ( $db ) { return sql_literal( $db, $x ); }, $args ) ) . ')';
  return (int) multi( $db, $sql )[0][0]['status'];
}

function test_the_runtime_account_cannot_write_authority_columns_or_the_audit_trail_directly()
{
  acct_fixture();
  $rt = runtime_db();
  $checks = array(
    'role'          => 'UPDATE people SET userlevel = 4 WHERE personID = 102',
    'activation'    => 'UPDATE people SET activated = 0 WHERE personID = 102',
    'enabled'       => 'UPDATE people SET account_enabled = 0 WHERE personID = 102',
    'reviewer role' => "UPDATE people SET gmpReviewerRole = 'APPROVER' WHERE personID = 102",
    'cluster'       => "UPDATE people SET clusterAuthorizations = 'x' WHERE personID = 102",
    'PAM identity'  => "UPDATE people SET userNamePAM = 'x' WHERE personID = 102",
    'GUID'          => "UPDATE people SET personGUID = UUID() WHERE personID = 102",
    'delete'        => 'DELETE FROM people WHERE personID = 102',
    'insert'        => "INSERT INTO people ( personGUID, email, password, userNamePAM, userlevel ) VALUES ( UUID(), 'e@x', 'p', 'e@x', 4 )",
    'audit change'  => "UPDATE people_audit SET notes = 'x'",
    'audit removal' => 'DELETE FROM people_audit',
    'instrument permit' => 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 102, 1 )',
  );
  foreach ( $checks as $what => $sql )
  {
    // Naming an actor, or any other connection setting, makes no difference to a missing privilege
    $rt->query( 'SET @US3_ACTOR_ID = 106, @US3_AUDIT_BY_APP = 1' );
    $err = try_sql( $rt, $sql );
    assert_true( $err !== null && preg_match( '/denied|command denied/i', $err ), "$what is refused by the grants: " . var_export( $err, true ) );
  }
  assert_eq( 1, acct_row( 102 )['userlevel'], 'the account is unchanged' );
  $rt->query( 'SET @US3_ACTOR_ID = NULL' );
  assert_eq( null, try_sql( $rt, "UPDATE people SET phone = '12', email = 'new102@example.org' WHERE personID = 102" ), 'contact edit is allowed' );
  assert_eq( null, try_sql( $rt, "UPDATE people SET lastLogin = NOW() WHERE personID = 102" ), 'last login is allowed' );
  assert_eq( null, try_sql( $rt, 'INSERT INTO permits ( personID, collaboratorID ) VALUES ( 102, 103 )' ), 'a collaborator row is allowed' );
}

function test_role_changes_through_the_runtime_account_need_a_real_active_actor_and_are_always_audited()
{
  acct_fixture();
  $rt = runtime_db();
  $ok = config_code( 'OK' );
  $no = config_code( 'NOTPERMITTED' );

  assert_eq( $ok, acct_update( $rt, 101, 102, array( 'userlevel' => 2, 'phone' => '77' ) ), 'level 0 grants analyst' );
  $audit = audit_rows( 102 );
  assert_eq( 1, count( $audit ) );
  assert_eq( 101, $audit[0]['changed_by_personID'] );
  assert_eq( 1, json_decode( $audit[0]['old_values'], true )['userlevel'] );
  assert_eq( 2, json_decode( $audit[0]['new_values'], true )['userlevel'] );

  // A connection setting from the earlier flag has no effect on the audit
  $rt->query( 'SET @US3_AUDIT_BY_APP = 1' );
  assert_eq( $ok, acct_update( $rt, 101, 102, array( 'userlevel' => 3 ) ) );
  assert_eq( 2, count( audit_rows( 102 ) ), 'the audit row is written whatever the connection says' );
  $rt->query( 'SET @US3_AUDIT_BY_APP = 0' );

  // Above the ceiling, out of scope, nobody, a disabled actor
  assert_eq( $no, acct_update( $rt, 101, 102, array( 'userlevel' => 4 ) ), 'above ceiling' );
  assert_eq( $no, acct_update( $rt, 101, 105, array( 'phone' => '1' ) ), 'out of scope' );
  assert_eq( $no, acct_update( $rt, 999999, 102, array( 'phone' => '1' ) ), 'unknown actor' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 108' );
  $root->close();
  assert_eq( $no, acct_update( $rt, 108, 102, array( 'phone' => '1' ) ), 'disabled actor' );
  assert_eq( 3, acct_row( 102 )['userlevel'], 'refused calls changed nothing' );
  assert_eq( 2, count( audit_rows( 102 ) ), 'and wrote no audit row' );

  // Create and delete
  $r = multi( $rt, "CALL account_create( '" . token_for( 101 ) . "', 'N', 'M', 'o', 'a', 'c', 's', 'z', 'k', 'p', 'created@example.org', 'created@example.org', 0, NULL, 0, 0 )" );
  assert_eq( $ok, (int) $r[0][0]['status'] );
  $new = (int) $r[0][0]['personID'];
  assert_eq( 1, acct_row( $new )['userlevel'], 'created as a registered user' );
  assert_eq( 'CREATE', audit_rows( $new )[0]['action'] );
  assert_eq( 101, audit_rows( $new )[0]['changed_by_personID'] );
  assert_eq( $ok, (int) multi( $rt, "CALL account_delete( '" . token_for( 101 ) . "', $new, '' )" )[0][0]['status'] );
  assert_eq( 'DELETE', audit_rows( $new )[1]['action'] );
  assert_eq( $no, (int) multi( $rt, 'CALL account_delete( \'' . token_for( 101 ) . '\', 101, \'\' )' )[0][0]['status'], 'no self-delete' );
  assert_eq( $no, (int) multi( $rt, "CALL account_delete( '" . token_for( 101 ) . "', 103, 'u103@example.org' )" )[0][0]['status'], 'protected address' );
}

function permit_fixture()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( 'DELETE FROM permits WHERE personID >= 101' );
  // A permit names an instrument that exists
  $root->query( "REPLACE INTO instrument ( instrumentID, labID, name ) VALUES ( 11, 1, 'i11' ), ( 12, 1, 'i12' ), ( 13, 1, 'i13' ), ( 14, 1, 'i14' )" );
  $root->query( 'INSERT INTO permits ( personID, collaboratorID ) VALUES ( 103, 102 )' );
  $root->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 103, 11 ), ( 103, 12 )' );
  $root->close();
}

function permit_rows( $id )
{
  return q( connect( 'app' ), "SELECT COALESCE( collaboratorID, 0 ) c, COALESCE( instrumentID, 0 ) i FROM permits
                               WHERE personID = $id ORDER BY c, i" );
}

function test_saving_an_account_keeps_collaborator_rows_and_changes_only_the_instrument_permits_asked_for()
{
  acct_fixture();
  permit_fixture();
  $rt = runtime_db();
  $ok = config_code( 'OK' );
  $before = permit_rows( 103 );
  assert_eq( 3, count( $before ) );

  // A contact-only edit, sending the permits as they are
  assert_eq( $ok, acct_update( $rt, 101, 103, array( 'phone' => '999' ), '11:12' ) );
  assert_eq( $before, permit_rows( 103 ), 'a contact edit keeps every permit row' );
  assert_eq( '999', acct_row( 103 )['phone'] );
  assert_eq( 0, count( array_filter( audit_rows( 103 ), function ( $r ) { return strpos( $r['new_values'], 'instrumentPermissions' ) !== false; } ) ),
             'no permit audit when nothing changed' );

  // The same edit leaving the permits alone
  assert_eq( $ok, acct_update( $rt, 101, 103, array( 'phone' => '998' ), null ) );
  assert_eq( $before, permit_rows( 103 ) );

  // An intentional change: drop 11, add 13. The collaborator row stays.
  assert_eq( $ok, acct_update( $rt, 101, 103, array(), '12:13' ) );
  $after = permit_rows( 103 );
  assert_eq( array( array( 'c' => 0, 'i' => 12 ), array( 'c' => 0, 'i' => 13 ), array( 'c' => 102, 'i' => 0 ) ), $after );
  $audit = array_values( array_filter( audit_rows( 103 ), function ( $r ) { return strpos( $r['new_values'], 'instrumentPermissions' ) !== false; } ) );
  assert_eq( 1, count( $audit ) );
  assert_eq( '11:12', json_decode( $audit[0]['old_values'], true )['instrumentPermissions'] );
  assert_eq( '12:13', json_decode( $audit[0]['new_values'], true )['instrumentPermissions'] );

  // Clearing every instrument still leaves the collaborator row
  assert_eq( $ok, acct_update( $rt, 101, 103, array(), '' ) );
  assert_eq( array( array( 'c' => 102, 'i' => 0 ) ), permit_rows( 103 ) );
}

function test_instrument_permits_follow_the_authority_rules()
{
  acct_fixture();
  permit_fixture();
  $rt = runtime_db();
  $no = config_code( 'NOTPERMITTED' );
  $before = permit_rows( 103 );
  assert_eq( $no, acct_update( $rt, 103, 103, array(), '11:12:14' ), 'a person grants themselves an instrument' );
  assert_eq( $no, acct_update( $rt, 104, 103, array(), '11' ), 'a data manager changes permits' );
  assert_eq( $no, acct_update( $rt, 101, 105, array(), '11' ), 'out of scope' );
  assert_eq( $before, permit_rows( 103 ), 'nothing changed' );
  // Saving the same list is not a change, so a person's own ordinary edit goes through
  assert_eq( config_code( 'OK' ), acct_update( $rt, 103, 103, array( 'phone' => '5' ), '11:12' ) );
}

function test_a_person_cannot_change_their_own_authority_fields()
{
  acct_fixture();
  $app = connect( 'app' );
  $fields = array(
    "gmpReviewerRole = 'APPROVER'", "clusterAuthorizations = 'extra:cluster'", 'authenticatePAM = 1',
    "userNamePAM = 'someone-else'", 'advancelevel = 1', "username = 'x'", 'personGUID = UUID()',
  );
  foreach ( array( 101, 103, 105, 106 ) as $id )
  {
    $before = q( $app, "SELECT * FROM people WHERE personID = $id" )[0];
    foreach ( $fields as $set )
    {
      $err = as_actor( $app, $id, "UPDATE people SET $set WHERE personID = $id" );
      assert_true( $err !== null && strpos( $err, 'us3 account authority' ) !== false, "account $id: $set refused" );
    }
    assert_eq( $before, q( $app, "SELECT * FROM people WHERE personID = $id" )[0], "account $id unchanged" );
    assert_eq( array(), audit_rows( $id ), "account $id: no audit row for refused changes" );
  }
  // Own contact details, email and password stay open to the person
  assert_eq( null, as_actor( $app, 103, "UPDATE people SET phone = '1', email = 'self103@example.org', password = MD5( 'n' ) WHERE personID = 103" ) );

  // Through the procedure: a changed authority field is refused, an ordinary edit keeps them
  $rt = runtime_db();
  $no = config_code( 'NOTPERMITTED' );
  assert_eq( $no, acct_update( $rt, 103, 103, array( 'cluster' => 'extra:cluster' ) ), 'cluster' );
  assert_eq( $no, acct_update( $rt, 103, 103, array( 'gmp' => 'APPROVER' ) ), 'reviewer role' );
  assert_eq( $no, acct_update( $rt, 103, 103, array( 'pam' => 1, 'pamname' => 'x' ) ), 'PAM' );
  assert_eq( $no, acct_update( $rt, 103, 103, array( 'advancelevel' => 1 ) ), 'advance level' );
  $kept = q( $app, 'SELECT gmpReviewerRole, clusterAuthorizations, authenticatePAM, userNamePAM, advancelevel FROM people WHERE personID = 103' )[0];
  assert_eq( config_code( 'OK' ), acct_update( $rt, 103, 103, array( 'phone' => '6', 'gmp' => $kept['gmpReviewerRole'],
             'pam' => (int) $kept['authenticatePAM'], 'pamname' => $kept['userNamePAM'] ) ), 'an ordinary self edit' );
  assert_eq( $kept, q( $app, 'SELECT gmpReviewerRole, clusterAuthorizations, authenticatePAM, userNamePAM, advancelevel FROM people WHERE personID = 103' )[0] );
}

function test_activation_and_deactivation_each_leave_one_attributable_record_through_every_writer()
{
  acct_fixture();
  $app = connect( 'app' );
  $rt  = runtime_db();
  $ok  = config_code( 'OK' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'UPDATE people SET activated = 0 WHERE personID IN ( 102, 103 )' );
  $root->query( 'DELETE FROM people_audit WHERE personID >= 101' );

  // Direct SQL naming an actor: 0 -> 1, then 1 -> 0
  assert_eq( null, as_actor( $app, 101, 'UPDATE people SET activated = 1 WHERE personID = 102' ) );
  assert_eq( null, as_actor( $app, 101, 'UPDATE people SET activated = 0 WHERE personID = 102' ) );
  $a = audit_rows( 102 );
  assert_eq( 2, count( $a ), 'one record per change' );
  foreach ( array( array( 0, 1 ), array( 1, 0 ) ) as $i => $pair )
  {
    assert_eq( 'UPDATE', $a[ $i ]['action'] );
    assert_eq( 101, $a[ $i ]['changed_by_personID'] );
    assert_eq( $pair[0], json_decode( $a[ $i ]['old_values'], true )['activated'] );
    assert_eq( $pair[1], json_decode( $a[ $i ]['new_values'], true )['activated'] );
  }

  // The editor's procedure: 0 -> 1, 1 -> 0
  assert_eq( $ok, acct_update( $rt, 101, 103, array( 'activated' => 1 ) ) );
  assert_eq( $ok, acct_update( $rt, 101, 103, array( 'activated' => 0 ) ) );
  $a = audit_rows( 103 );
  assert_eq( 2, count( $a ) );
  assert_eq( 1, json_decode( $a[0]['new_values'], true )['activated'] );
  assert_eq( 0, json_decode( $a[1]['new_values'], true )['activated'] );
  assert_eq( 101, $a[1]['changed_by_personID'] );

  // The desktop procedure deactivates a person: one record naming the caller
  $root->query( 'UPDATE people SET activated = 1 WHERE personID = 103' );
  $root->query( 'DELETE FROM people_audit WHERE personID = 103' );
  $db = connect();
  assert_eq( $ok, call_acct( $db, 'delete_person', 105, array( 103 ) ) );
  $a = audit_rows( 103 );
  assert_eq( 1, count( $a ) );
  assert_eq( 105, $a[0]['changed_by_personID'] );
  assert_eq( 1, json_decode( $a[0]['old_values'], true )['activated'] );
  assert_eq( 0, json_decode( $a[0]['new_values'], true )['activated'] );

  // A refused change leaves the account and the trail as they were
  $root->query( 'UPDATE people SET activated = 1 WHERE personID IN ( 103, 105 )' );
  $root->query( 'DELETE FROM people_audit WHERE personID >= 101' );
  assert_true( as_actor( $app, 103, 'UPDATE people SET activated = 0 WHERE personID = 103' ) !== null, 'own activation' );
  assert_true( as_actor( $app, 101, 'UPDATE people SET activated = 0 WHERE personID = 105' ) !== null, 'out of scope' );
  assert_eq( array(), audit_rows( 103 ) );
  assert_eq( array(), audit_rows( 105 ) );
  assert_eq( 1, acct_row( 105 )['activated'] );
  $root->close();
}

function test_self_registration_and_code_activation_go_through_procedures()
{
  acct_fixture();
  $rt = runtime_db();
  $ok = config_code( 'OK' );
  $r  = multi( $rt, "CALL account_register( '" . uuid() . "', 'L', 'F', 'o', 'a', 'c', 's', 'z', 'k', 'p', 'reg@example.org', 'codehash', 0 )" );
  assert_eq( $ok, (int) $r[0][0]['status'] );
  $id  = (int) $r[0][0]['personID'];
  $row = acct_row( $id );
  assert_eq( 1, $row['userlevel'], 'a registered user' );
  assert_eq( 0, $row['activated'] );
  assert_eq( 0, (int) multi( $rt, "CALL account_activate( $id, 'wrong' )" )[0][0]['activated'] );
  assert_eq( 1, (int) multi( $rt, "CALL account_activate( $id, 'codehash' )" )[0][0]['activated'] );
  assert_eq( 1, acct_row( $id )['activated'] );
  assert_eq( 0, (int) multi( $rt, "CALL account_activate( $id, 'codehash' )" )[0][0]['activated'], 'only once' );
  assert_eq( (int) config_code( 'INSERTDUP' ), (int) multi( $rt, "CALL account_register( '" . uuid() . "', 'L', 'F', 'o', 'a', 'c', 's', 'z', 'k', 'p', 'reg@example.org', 'x', 0 )" )[0][0]['status'], 'duplicate address' );
}


function test_a_dump_restore_with_foreign_key_checks_off_is_not_audited_as_new_accounts()
{
  acct_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'DELETE FROM people_audit' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( "INSERT INTO people ( personID, personGUID, email, password, userNamePAM, userlevel ) VALUES ( 301, UUID(), 'r301@example.org', 'p', 'r301@example.org', 4 )" );
  assert_eq( array(), audit_rows( 301 ), 'a restore writes no audit rows' );
  // The same insert with checks on, or with an actor named, is audited
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $root->query( "INSERT INTO people ( personID, personGUID, email, password, userNamePAM, userlevel ) VALUES ( 302, UUID(), 'r302@example.org', 'p', 'r302@example.org', 4 )" );
  assert_eq( 1, count( audit_rows( 302 ) ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( 'SET @US3_ACTOR_ID = 106' );
  $root->query( "UPDATE people SET userlevel = 3 WHERE personID = 301" );
  assert_eq( 1, count( audit_rows( 301 ) ), 'a named actor is always audited' );
  $root->close();
}


function test_provisioning_an_account_administrator_without_an_actor_is_audited_but_a_registration_is_not()
{
  acct_fixture();
  $app = connect( 'app' );
  q( $app, 'DELETE FROM people_audit' );
  $app->query( "INSERT INTO people ( personID, personGUID, email, password, userNamePAM, userlevel ) VALUES ( 311, UUID(), 'a311@example.org', 'p', 'a311@example.org', 0 )" );
  $app->query( "INSERT INTO people ( personID, personGUID, email, password, userNamePAM, userlevel ) VALUES ( 312, UUID(), 'a312@example.org', 'p', 'a312@example.org', 1 )" );
  assert_eq( 1, count( audit_rows( 311 ) ), 'a new account administrator is recorded' );
  assert_eq( null, audit_rows( 311 )[0]['changed_by_personID'] );
  assert_eq( array(), audit_rows( 312 ), 'a plain registration is not' );
}


// ---------------------------------------------------------------------------
// Sign-in tokens
// ---------------------------------------------------------------------------

function test_the_runtime_account_cannot_read_or_write_the_sign_in_table()
{
  acct_fixture();
  $rt = runtime_db();
  foreach ( array( 'SELECT * FROM authSession', "DELETE FROM authSession", 'SELECT * FROM authSessionIssuer',
                   "INSERT INTO authSession ( tokenHash, personID, method, created, expires, hardExpires, idleSeconds ) VALUES ( 'x', 101, 'web', NOW(), NOW(), NOW(), 1 )",
                   "INSERT INTO authSessionIssuer ( dbUser ) VALUES ( 'us3t_owner_web' )",
                   "INSERT INTO authSigningGrant ( personID, tokenHash, expires ) VALUES ( 101, 'x', NOW() )",
                   'DELETE FROM authPasswordFailure',
                   "INSERT INTO authSetting ( name, value ) VALUES ( 'procedure_only', '0' )" ) as $sql )
  {
    $err = try_sql( $rt, $sql );
    assert_true( $err !== null && preg_match( '/denied/i', $err ), "$sql: " . var_export( $err, true ) );
  }
}

function test_account_changes_need_a_live_token_and_an_id_alone_acts_as_nobody()
{
  acct_fixture();
  $rt = runtime_db();
  $no = config_code( 'NOTPERMITTED' );
  // A person's ID, or a made-up token, is not an identity
  foreach ( array( '101', '', str_repeat( 'a', 48 ), bin2hex( random_bytes( 32 ) ) ) as $fake )
  {
    assert_eq( $no, acct_update( $rt, $fake, 102, array( 'phone' => '1' ) ), "token '$fake'" );
  }
  assert_eq( $no, (int) multi( $rt, "CALL account_create( 'x', 'N', 'M', 'o', 'a', 'c', 's', 'z', 'k', 'p', 'tok@example.org', 'tok@example.org', 0, NULL, 0, 0 )" )[0][0]['status'] );
  assert_eq( $no, (int) multi( $rt, "CALL account_delete( '101', 102, '' )" )[0][0]['status'] );
  assert_true( acct_row( 102 )['phone'] !== '1', 'nothing changed' );
  assert_eq( 0, (int) q( connect( 'app' ), "SELECT COUNT(*) c FROM people WHERE email = 'tok@example.org'" )[0]['c'] );

  // A token for one person does not act as another, and expired or closed tokens do nothing
  $t101 = token_for( 101 );
  assert_eq( config_code( 'OK' ), acct_update( $rt, $t101, 102, array( 'phone' => '2' ) ) );
  $expired = token_for( 101, -1 );
  assert_eq( $no, acct_update( $rt, $expired, 102, array( 'phone' => '3' ) ), 'expired' );
  multi( $rt, "CALL account_session_close( '$t101' )" );
  assert_eq( $no, acct_update( $rt, $t101, 102, array( 'phone' => '4' ) ), 'closed' );
  assert_eq( '2', acct_row( 102 )['phone'] );

  // A token stops working when its person is disabled or no longer active
  $t108 = token_for( 108 );
  assert_eq( config_code( 'OK' ), acct_update( $rt, $t108, 102, array( 'phone' => '5' ) ) );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 108' );
  assert_eq( $no, acct_update( $rt, $t108, 102, array( 'phone' => '6' ) ), 'disabled' );
  $root->query( 'UPDATE people SET account_enabled = 1, activated = 0 WHERE personID = 108' );
  assert_eq( $no, acct_update( $rt, $t108, 102, array( 'phone' => '7' ) ), 'not activated' );
  $root->close();
  assert_eq( '5', acct_row( 102 )['phone'] );
}

function test_the_audit_names_the_person_the_token_belongs_to()
{
  acct_fixture();
  $rt = runtime_db();
  $t = token_for( 101 );
  assert_eq( config_code( 'OK' ), acct_update( $rt, $t, 102, array( 'userlevel' => 2 ) ) );
  $a = audit_rows( 102 );
  assert_eq( 101, (int) $a[0]['changed_by_personID'] );
  // Naming a different actor in the session variable changes nothing: the procedure resolves it
  $rt->query( 'SET @US3_ACTOR_ID = 106' );
  assert_eq( config_code( 'OK' ), acct_update( $rt, $t, 102, array( 'userlevel' => 3 ) ) );
  $a = audit_rows( 102 );
  assert_eq( 101, (int) $a[ count( $a ) - 1 ]['changed_by_personID'] );
}

function test_signing_in_opens_one_token_in_authSession_and_no_other_session_table()
{
  acct_fixture();
  $rt = runtime_db();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE people SET password = MD5( 'pw-one' ), email = 'one101@example.org', authenticatePAM = 0 WHERE personID = 101" );
  $tables = array();
  foreach ( q( $root, "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE()"
                    . " AND TABLE_NAME LIKE '%session%' AND TABLE_NAME NOT LIKE '\\_dbutils%'" ) as $r )
    $tables[] = $r['TABLE_NAME'];
  $count = function () use ( $root, $tables ) {
    $n = array();
    foreach ( $tables as $t )
      $n[ $t ] = (int) q1( $root, "SELECT COUNT(*) FROM `$t`" );
    return $n;
  };
  $before = $count();
  multi( $rt, "CALL account_session_open( '" . bin2hex( random_bytes( 32 ) ) . "', 'one101@example.org', '" . md5( 'pw-one' ) . "' )" );
  $after = $count();
  $changed = array_keys( array_diff_assoc( $after, $before ) );
  assert_eq( array( 'authSession' ), $changed, 'a sign-in changes only authSession' );
  assert_true( !in_array( 'account_session', $tables ), 'there is no second sign-in table' );
}

function test_signing_in_checks_the_credential_in_the_database()
{
  acct_fixture();
  $rt = runtime_db();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE people SET password = MD5( 'pw-one' ), email = 'one101@example.org', authenticatePAM = 0 WHERE personID = 101" );
  $root->query( "UPDATE people SET authenticatePAM = 1, email = 'pam103@example.org' WHERE personID = 103" );
  $ok = config_code( 'OK' );
  $no = config_code( 'NOTPERMITTED' );
  $tok = bin2hex( random_bytes( 32 ) );
  $md5 = md5( 'pw-one' );

  assert_eq( $no, (int) multi( $rt, "CALL account_session_open( '$tok', 'one101@example.org', '" . md5( 'wrong' ) . "' )" )[0][0]['status'], 'wrong password' );
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open( 'short', 'one101@example.org', '$md5' )" )[0][0]['status'], 'short token' );
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open( '" . str_repeat( 'A', 64 ) . "', 'one101@example.org', '$md5' )" )[0][0]['status'], 'upper-case token' );
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open( '" . str_repeat( 'a', 40 ) . "', 'one101@example.org', '$md5' )" )[0][0]['status'], 'a token that is not 64 hex digits' );
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open( '$tok', 'one101@example.org', '' )" )[0][0]['status'], 'empty password' );
  assert_eq( $no, acct_update( $rt, $tok, 102, array( 'phone' => '9' ) ), 'no session was made' );

  $r = multi( $rt, "CALL account_session_open( '$tok', 'one101@example.org', '$md5' )" );
  assert_eq( $ok, (int) $r[0][0]['status'] );
  assert_eq( 101, (int) $r[0][0]['personID'] );
  assert_eq( $ok, acct_update( $rt, $tok, 102, array( 'phone' => '9' ) ), 'the new session acts as person 101' );
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open( '$tok', 'one101@example.org', '$md5' )" )[0][0]['status'], 'a token already in use is refused, not an error' );

  // A PAM account cannot sign in with a stored password, and the PAM path refuses a non-PAM account
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open( '" . bin2hex( random_bytes( 32 ) ) . "', 'pam103@example.org', '" . md5( 'x' ) . "' )" )[0][0]['status'], 'PAM account by password' );
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open_pam( '" . bin2hex( random_bytes( 32 ) ) . "', 101 )" )[0][0]['status'], 'PAM path for a non-PAM account' );
  $pamtok = bin2hex( random_bytes( 32 ) );
  assert_eq( $ok, (int) multi( $rt, "CALL account_session_open_pam( '$pamtok', 103 )" )[0][0]['status'] );
  $root->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 103' );
  assert_eq( $no, (int) multi( $rt, "CALL account_session_open_pam( '" . bin2hex( random_bytes( 32 ) ) . "', 103 )" )[0][0]['status'], 'disabled PAM account' );
  $root->close();
}

function test_passwords_change_only_through_procedures()
{
  acct_fixture();
  $rt = runtime_db();
  $ok = config_code( 'OK' );
  $no = config_code( 'NOTPERMITTED' );
  $err = try_sql( $rt, "UPDATE people SET password = MD5( 'owned' ) WHERE personID = 105" );
  assert_true( $err !== null && preg_match( '/denied/i', $err ), 'direct password write refused' );

  $t = token_for( 103 );
  assert_eq( $ok, (int) multi( $rt, "CALL account_set_password( '$t', '" . md5( 'mine' ) . "' )" )[0][0]['status'] );
  assert_eq( md5( 'mine' ), acct_row( 103 )['password'] );
  assert_eq( 1, count( array_filter( audit_rows( 103 ), function ( $r ) { return $r['action'] === 'UPDATE' && (int) $r['changed_by_personID'] === 103; } ) ), 'audited with the person' );
  assert_eq( $no, (int) multi( $rt, "CALL account_set_password( 'nothing-nothing-nothing-nothing-nothing', '" . md5( 'x' ) . "' )" )[0][0]['status'], 'no sign-in' );
  assert_eq( $no, (int) multi( $rt, "CALL account_set_password( '$t', '' )" )[0][0]['status'], 'empty' );
  assert_eq( md5( 'mine' ), acct_row( 103 )['password'] );

  // The forgotten-password page: an activated account by its address
  $email = acct_row( 104 )['email'];
  assert_eq( $ok, (int) multi( $rt, "CALL account_reset_password( '$email', '" . md5( 'reset' ) . "' )" )[0][0]['status'] );
  assert_eq( md5( 'reset' ), acct_row( 104 )['password'] );
  assert_eq( 'password reset by email', audit_rows( 104 )[0]['notes'] );
  assert_eq( $no, (int) multi( $rt, "CALL account_reset_password( 'nobody@example.org', '" . md5( 'x' ) . "' )" )[0][0]['status'] );
}


function test_a_web_sign_in_works_at_every_user_level_but_is_not_a_desktop_password()
{
  acct_fixture();
  $rt   = runtime_db();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $ok = config_code( 'OK' );
  // Level 0 and level 1 people sign in on the web; the desktop's level 2 minimum does not apply to it
  foreach ( array( 101 => 0, 102 => 1 ) as $id => $level )
  {
    $root->query( "UPDATE people SET password = MD5( 'pw-$id' ), email = 'web$id@example.org', authenticatePAM = 0 WHERE personID = $id" );
    $t = bin2hex( random_bytes( 32 ) );
    $r = multi( $rt, "CALL account_session_open( '$t', 'web$id@example.org', '" . md5( "pw-$id" ) . "' )" );
    assert_eq( $ok, (int) $r[0][0]['status'], "level $level signs in" );
    assert_eq( 'web', q1( $root, "SELECT method FROM authSession WHERE tokenHash = SHA2( '$t', 256 )" ) );
    assert_eq( 12 * 3600, (int) q1( $root, "SELECT TIMESTAMPDIFF( SECOND, created, hardExpires ) FROM authSession WHERE tokenHash = SHA2( '$t', 256 )" ) );
  }
  // A web token is not accepted by check_user in the password slot, at any level
  $db = connect( 'app' );
  $t103 = token_for( 103 );
  assert_true( (int) q1( $db, "SELECT check_user( '" . acct_guid( 103 ) . "', '$t103' )" ) !== $ok, 'a web token is not a password' );
  // A desktop session for the same person is a sign-in the account procedures accept
  $d = token_for( 103, 12, 'oidc' );
  assert_eq( $ok, (int) q1( $db, "SELECT check_user( '" . acct_guid( 103 ) . "', '$d' )" ), 'the desktop session works as a password' );
  assert_eq( 103, (int) q1( $db, "SELECT us3_session_actor( '$d' )" ), 'and as a sign-in' );
  // A PAM sign-in is stored the same way
  $root->query( 'UPDATE people SET authenticatePAM = 1 WHERE personID = 103' );
  $p = bin2hex( random_bytes( 32 ) );
  multi( $rt, "CALL account_session_open_pam( '$p', 103 )" );
  assert_eq( 'webpam', q1( $root, "SELECT method FROM authSession WHERE tokenHash = SHA2( '$p', 256 )" ) );
  assert_eq( 103, (int) q1( $db, "SELECT us3_session_actor( '$p' )" ) );
}

function test_a_password_change_or_a_disabled_account_ends_the_web_sign_ins()
{
  acct_fixture();
  $rt   = runtime_db();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $ok = config_code( 'OK' );
  $no = config_code( 'NOTPERMITTED' );
  $a = token_for( 103 );
  $b = token_for( 103 );
  $c = token_for( 104 );
  // Setting one's own password keeps the token that made the change and ends the person's others
  assert_eq( $ok, (int) multi( $rt, "CALL account_set_password( '$a', '" . md5( 'fresh' ) . "' )" )[0][0]['status'] );
  assert_eq( 103, (int) q1( $root, "SELECT us3_session_actor( '$a' )" ), 'the caller keeps its sign-in' );
  assert_eq( null, q1( $root, "SELECT us3_session_actor( '$b' )" ), 'the person\'s other sign-in ends' );
  assert_eq( 104, (int) q1( $root, "SELECT us3_session_actor( '$c' )" ), 'another person is unaffected' );
  // A password written any other way ends them all, and so does disabling the account
  $root->query( "UPDATE people SET password = MD5( 'other' ) WHERE personID = 103" );
  assert_eq( null, q1( $root, "SELECT us3_session_actor( '$a' )" ), 'a changed password ends the sign-in' );
  assert_eq( 0, (int) q1( $root, "SELECT COUNT(*) FROM authSession WHERE personID = 103" ), 'the rows are gone' );
  $root->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 104' );
  assert_eq( 0, (int) q1( $root, "SELECT COUNT(*) FROM authSession WHERE personID = 104" ), 'a disabled account has no sign-in rows' );
  assert_eq( $no, acct_update( $rt, $c, 102, array( 'phone' => '8' ) ) );
}

function test_the_desktop_issuer_cannot_make_a_web_method_session()
{
  acct_fixture();
  tok_setup();
  $t = bin2hex( random_bytes( 32 ) );
  assert_true( tok_issue( acct_guid( 103 ), $t, 600, 'web' ) !== config_code( 'OK' ), 'method web refused' );
  assert_true( tok_issue( acct_guid( 103 ), $t, 600, 'webpam' ) !== config_code( 'OK' ), 'method webpam refused' );
  assert_eq( config_code( 'OK' ), tok_issue( acct_guid( 103 ), $t, 600, 'plugin' ), 'another method is issued' );
}
