<?php
// The desktop allowlist: the us3_desktop role reaches only the listed procedures, every listed
// procedure authenticates its caller, and the grants come back when tools/desktop_grants.sh runs
// again after a routine load.
// Run with: php tests/run.php dal_

function dal_mysql_env()
{
  return 'MYSQL=' . escapeshellarg( cfg( 'mysql' ) . ' -h' . cfg( 'host' ) . ' -P' . (int) cfg( 'port' ) . ' -uroot -p' . cfg( 'rootpw' ) );
}

// Runs a tool and feeds what it prints to the server as root.
function dal_apply( $tool, $args )
{
  $dir = dirname( __DIR__ );
  $cmd = dal_mysql_env() . ' ' . escapeshellarg( "$dir/tools/$tool" ) . ' ' . $args . ' 2>&1';
  exec( $cmd, $out, $rc );
  if ( $rc !== 0 )
    throw new RuntimeException( "$tool failed ($rc): " . implode( "\n", $out ) );
  $file = tempnam( sys_get_temp_dir(), 'dal' );
  file_put_contents( $file, implode( "\n", $out ) . "\n" );
  mysql_cli( '', $file );
  unlink( $file );
}

function dal_setup()
{
  static $done = false;
  if ( $done )
    return;
  $root = connect( 'root' );
  $root->query( "CREATE USER IF NOT EXISTS 'us3t_desk'@'%' IDENTIFIED BY 'desk-pw'" );
  $root->query( "CREATE USER IF NOT EXISTS 'us3t_pamrole'@'%' IDENTIFIED BY 'pam-pw'" );
  $root->close();
  dal_apply( 'desktop_grants.sh', escapeshellarg( cfg( 'db' ) ) . " \"'us3t_desk'@'%'\"" );
  $root = connect( 'root' );
  $root->query( "GRANT us3_pam TO 'us3t_pamrole'@'%'" );
  $root->query( "SET DEFAULT ROLE us3_pam FOR 'us3t_pamrole'@'%'" );
  $root->close();
  register_shutdown_function( function () {
    $root = connect( 'root' );
    foreach ( array( "'us3t_desk'@'%'", "'us3t_pamrole'@'%'" ) as $a )
      $root->query( "DROP USER IF EXISTS $a" );
    $root->close();
  } );
  $done = true;
}

function dal_conn( $who = 'us3t_desk', $pw = 'desk-pw' )
{
  dal_setup();
  return new mysqli( cfg( 'host' ), $who, $pw, cfg( 'db' ), cfg( 'port' ) );
}

function dal_listed( $file = 'us3_desktop_routines.txt' )
{
  $lines = file( dirname( __DIR__ ) . "/$file", FILE_IGNORE_NEW_LINES );
  return array_values( array_filter( $lines, function ( $l ) { return $l !== '' && $l[0] !== '#'; } ) );
}

function dal_denied( $db, $sql )
{
  try
  {
    multi( $db, $sql );
  }
  catch ( mysqli_sql_exception $e )
  {
    return preg_match( '/denied/i', $e->getMessage() ) === 1;
  }
  return false;
}

function test_dal_every_listed_procedure_exists()
{
  exec( dal_mysql_env() . ' ' . escapeshellarg( dirname( __DIR__ ) . '/tools/desktop_grants.sh' ) . ' --check ' . escapeshellarg( cfg( 'db' ) ) . ' 2>&1', $out, $rc );
  assert_eq( 0, $rc, implode( ' ', $out ) );
}

function test_dal_the_desktop_role_reaches_only_the_listed_procedures()
{
  $db = dal_conn();
  list( $g, $p ) = person( 'analyst' );
  assert_eq( 0, (int) multi( $db, "CALL get_user_info( '$g', '$p' )" )[0][0]['status'], 'a listed procedure works' );
  assert_eq( 1, (int) multi( $db, 'CALL server_capabilities()' )[0][0]['sessionTokens'], 'the capability check is listed' );
  assert_true( dal_denied( $db, 'SELECT * FROM people' ), 'no table can be read' );
  assert_true( dal_denied( $db, "UPDATE people SET userlevel = 5 WHERE personID = 2" ), 'no table can be written' );
  assert_true( dal_denied( $db, "CALL create_session_for( '$g', '" . str_repeat( 'a', 64 ) . "', 'lims', 600 )" ), 'a service routine is not listed' );
  assert_true( dal_denied( $db, "CALL create_session_pam( '" . str_repeat( 'a', 64 ) . "', 600 )" ), 'nor the PAM routine' );
  assert_true( dal_denied( $db, "CALL session_start( 2, '" . str_repeat( 'a', 64 ) . "', 'password', 600 )" ), 'nor an internal helper' );

  $pam = dal_conn( 'us3t_pamrole', 'pam-pw' );
  $s   = multi( $pam, "CALL create_session_pam( '" . str_repeat( 'a', 64 ) . "', 600 )" );
  assert_eq( 201, (int) $s[0][0]['status'], 'the PAM role reaches its routine, which refuses a non-PAM login' );
  assert_true( dal_denied( $pam, "CALL get_user_info( '$g', '$p' )" ), 'and nothing else' );
}

// The value given to each parameter: the person, their e-mail and a wrong password where the routine
// names them, NULL elsewhere. Returns whether the routine takes a person and a password.
function dal_args( $db, $routine )
{
  $root = connect( 'root' );
  $ps   = q( $root, "SELECT PARAMETER_NAME AS n, PARAMETER_MODE AS m FROM information_schema.PARAMETERS
                     WHERE SPECIFIC_SCHEMA = '" . cfg( 'db' ) . "' AND SPECIFIC_NAME = '$routine' AND ROUTINE_TYPE = 'PROCEDURE'
                     ORDER BY ORDINAL_POSITION" );
  $root->close();
  $args   = array();
  $person = false;
  $secret = false;
  foreach ( $ps as $i => $prm )
  {
    $n = strtolower( $prm['n'] );
    if ( $prm['m'] !== 'IN' )
      $args[] = "@dal_out$i";
    elseif ( ! $person && strpos( $n, 'guid' ) !== false )
    {
      $args[] = "'" . person( 'analyst' )[0] . "'";
      $person = true;
    }
    elseif ( ! $secret && preg_match( '/pass|credential|token/', $n ) )
    {
      $args[] = "'not-the-password'";
      $secret = true;
    }
    elseif ( strpos( $n, 'email' ) !== false )
      $args[] = "'analyst@example.org'";
    else
      $args[] = 'NULL';
  }
  return array( $person && $secret, implode( ', ', $args ) );
}

// Whether the routine's own text checks its caller before acting.
function dal_body_authenticates( $routine )
{
  $root = connect( 'root' );
  $def  = q1( $root, "SELECT ROUTINE_DEFINITION FROM information_schema.ROUTINES
                      WHERE ROUTINE_SCHEMA = '" . cfg( 'db' ) . "' AND ROUTINE_NAME = '$routine' AND ROUTINE_TYPE = 'PROCEDURE'" );
  $root->close();
  return preg_match( '/\b(check_user|check_user_password|verify_user|verify_userlevel|us3_run_guard)\s*\(/i', (string) $def ) === 1;
}

function dal_fingerprint()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $tables = array_column( q( $root, "SELECT TABLE_NAME FROM information_schema.TABLES WHERE TABLE_SCHEMA = '" . cfg( 'db' ) . "'
                                       AND TABLE_TYPE = 'BASE TABLE' AND TABLE_NAME <> 'authPasswordFailure' ORDER BY TABLE_NAME" ), 'TABLE_NAME' );
  $sums = q( $root, 'CHECKSUM TABLE `' . implode( '`, `', $tables ) . '`' );
  $root->close();
  return json_encode( $sums );
}

// Procedures listed for the desktop that take no person and password, and why each is safe.
function dal_public()
{
  return array(
    'server_capabilities' => 'reports features only',
  );
}

function test_dal_every_listed_procedure_refuses_a_wrong_password_and_changes_nothing()
{
  $db      = dal_conn();
  $success = array( 'OK', 'SAVED', 'DELETED', 'REPLACED', 'REPLAYED' );
  $bad     = array();
  foreach ( dal_listed() as $r )
  {
    list( $authenticated, $args ) = dal_args( $db, $r );
    if ( ! $authenticated )
    {
      if ( ! isset( dal_public()[ $r ] ) )
        $bad[] = "$r: takes no person and password";
      continue;
    }
    tok_root_exec( 'DELETE FROM authPasswordFailure' );
    $before = dal_fingerprint();
    $why    = null;
    try
    {
      $db->query( 'SET @US3_LAST_ERRNO = 0' );
      $sets  = multi( $db, "CALL $r( $args )" );
      $first = $sets ? $sets[0] : array();
      $row   = $first ? $first[0] : null;
      if ( $row !== null && array_key_exists( 'status', $row ) )
        $why = (int) $row['status'] === 0 ? 'answered OK' : null;
      elseif ( $row !== null && array_key_exists( 'outcome', $row ) )
        $why = in_array( $row['outcome'], $success, true ) ? "answered {$row['outcome']}" : null;
      elseif ( $row !== null )
        $why = 'returned rows without a status';
      elseif ( (int) q1( $db, 'SELECT @US3_LAST_ERRNO' ) === 0 && ! dal_body_authenticates( $r ) )
        $why = 'returned nothing, set no error and does not check its caller';
    }
    catch ( mysqli_sql_exception $e )
    {
      if ( preg_match( '/denied/i', $e->getMessage() ) )
        $why = 'the role cannot call it: ' . $e->getMessage();
      $db = dal_conn();   // the error may leave the connection unusable
    }
    if ( $why === null && dal_fingerprint() !== $before )
      $why = 'refused but changed a table';
    if ( $why !== null )
      $bad[] = "$r: $why";
  }
  tok_root_exec( 'DELETE FROM authPasswordFailure' );
  assert_eq( array(), $bad, 'listed procedures that do not refuse a wrong password' );
}

function test_dal_grants_come_back_when_the_tool_runs_after_a_routine_load()
{
  $db = dal_conn();
  assert_eq( 1, (int) multi( $db, 'CALL server_capabilities()' )[0][0]['sessionTokens'], 'granted' );
  // A load with DROP PROCEDURE and CREATE PROCEDURE, of a routine no other test's account is granted
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $def = q( $root, 'SHOW CREATE PROCEDURE server_capabilities' )[0]['Create Procedure'];
  $root->query( 'DROP PROCEDURE server_capabilities' );
  $root->query( $def );
  $root->close();
  $db = dal_conn();
  assert_true( dal_denied( $db, 'CALL server_capabilities()' ), 'a reload removes the grant' );
  dal_apply( 'desktop_grants.sh', escapeshellarg( cfg( 'db' ) ) );
  $db = dal_conn();
  assert_eq( 1, (int) multi( $db, 'CALL server_capabilities()' )[0][0]['sessionTokens'], 'running the tool again restores it' );
}

function test_dal_the_analysis_counter_reset_needs_the_caller_and_still_works_for_them()
{
  $db = connect( 'secure' );
  list( $g, $p ) = person( 'analyst' );
  $s = multi( $db, "CALL set_autoflowAnalysis_auto_increment( '$g', 'not-the-password', '" . cfg( 'db' ) . "' )" );
  assert_eq( 104, (int) $s[0][0]['status'], 'a wrong password is refused' );
  // Past the check, the procedure returns its own results as before, never the refusal alone
  $s = multi( $db, "CALL set_autoflowAnalysis_auto_increment( '$g', '$p', '" . cfg( 'db' ) . "' )" );
  assert_true( count( $s ) > 1 || ( isset( $s[0][0]['status'] ) && (int) $s[0][0]['status'] !== 104 ), 'the caller gets past the check' );
}
