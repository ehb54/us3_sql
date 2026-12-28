<?php
// Test helpers: a disposable database loaded from this checkout, the real logins, and assertions.
// Environment:
//   US3_TEST_HOST, US3_TEST_PORT, US3_TEST_ROOT_PASSWORD  the disposable server (root is used only to set up)
//   US3_TEST_SQL_DIR    directory to load the SQL from (default: this checkout)
//   US3_TEST_MYSQL      the mysql client command (default: mysql), for example "mysql --skip-ssl"
//   US3_TEST_MYSQLDUMP  the mysqldump command (default: mysqldump)
//   US3_TEST_DB_COLLATION  a utf8mb4 or latin1 collation for the disposable database, such as utf8mb4_unicode_ci as
//                          the provisioning roles create instance databases (default: the server's)
//   US3_TEST_BASE_SQL_DIR  the SQL this branch started from; when set, routines not on the
//                          changed list must be identical to it

mysqli_report( MYSQLI_REPORT_ERROR | MYSQLI_REPORT_STRICT );

class TestFailure extends Exception {}

function env( $name, $default )
{
  $v = getenv( $name );
  return ( $v === false || $v === '' ) ? $default : $v;
}

function cfg( $key )
{
  static $cfg = null;
  if ( $cfg === null )
    $cfg = array(
      'host'   => env( 'US3_TEST_HOST', '127.0.0.1' ),
      'port'   => (int) env( 'US3_TEST_PORT', '3306' ),
      'rootpw' => env( 'US3_TEST_ROOT_PASSWORD', '' ),
      'sqldir' => env( 'US3_TEST_SQL_DIR', dirname( __DIR__ ) ),
      'mysql'  => env( 'US3_TEST_MYSQL', 'mysql' ),
      'db'     => 'us3_test_' . getmypid(),
    );
  return $cfg[ $key ];
}

// Logins used by the tests. Root only creates the database and the accounts.
function logins()
{
  return array(
    'secure' => array( 'user' => 'us3t_secure', 'pass' => 'secure-pw',
                       'grant' => 'SELECT, INSERT, UPDATE, DELETE, EXECUTE' ),
    'app'    => array( 'user' => 'us3t_app',    'pass' => 'app-pw', 'grant' => 'ALL' ),
  );
}

// People the tests act as: [personGUID, password, personID]
function person( $name )
{
  static $people = array(
    'analyst'  => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2 ),
    'analyst2' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3 ),
    'admin'    => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4 ),
  );
  return $people[ $name ];
}

function acct_guid( $id )
{
  return sprintf( '00000000-0000-4000-8000-%012d', $id );
}

function acct_pw( $id )
{
  return "pw-$id";
}

// Inserts an active account at the given level on a root connection, with the fixture GUID and password
function make_person( $db, $id, $level, $email = null )
{
  $email = $email === null ? "u$id@example.org" : $email;
  $db->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated, account_enabled,
                                    userlevel, userNamePAM, phone )
               VALUES ( $id, '" . acct_guid( $id ) . "', 'F$id', 'L$id', '$email', MD5( '" . acct_pw( $id ) . "' ), 1, 1,
                        $level, 'u$id', '555' )" );
}

function connect( $login = 'secure' )
{
  if ( $login === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), '', cfg( 'port' ) );
  else
  {
    $l  = logins()[ $login ];
    $db = new mysqli( cfg( 'host' ), $l['user'], $l['pass'], cfg( 'db' ), cfg( 'port' ) );
  }
  return $db;
}

function mysql_cli( $args, $input_file = null )
{
  $cmd = cfg( 'mysql' ) . ' -h' . escapeshellarg( cfg( 'host' ) ) . ' -P' . (int) cfg( 'port' )
       . ' -uroot -p' . escapeshellarg( cfg( 'rootpw' ) ) . ' ' . $args;
  if ( $input_file !== null )
    $cmd = 'cd ' . escapeshellarg( dirname( $input_file ) ) . ' && ' . $cmd . ' < ' . escapeshellarg( basename( $input_file ) );
  exec( $cmd . ' 2>&1', $out, $rc );
  if ( $rc !== 0 )
    throw new RuntimeException( "mysql failed ($rc): " . implode( "\n", $out ) );
}

// Loads an instance in the documented order: schema, routines, [data], counter reset, triggers.
// $data, when given, is called between the routines and the counter reset.
function load_instance( $name, $data = null, $dir = null, $procedure_dir = null )
{
  $dir  = $dir ?: cfg( 'sqldir' );
  $root = connect( 'root' );
  $root->query( "DROP DATABASE IF EXISTS `$name`" );
  $collation = env( 'US3_TEST_DB_COLLATION', '' );
  if ( $collation !== '' && !preg_match( '/^(utf8mb4|latin1)_[a-z0-9_]+$/D', $collation, $m ) )
    throw new Exception( 'US3_TEST_DB_COLLATION must be a utf8mb4 or latin1 collation' );
  $root->query( "CREATE DATABASE `$name`" . ( $collation !== '' ? " DEFAULT CHARACTER SET $m[1] COLLATE $collation" : '' ) );
  $root->close();

  $schema = "$dir/us3.sql";
  if ( $collation !== '' && $m[1] === 'latin1' )
  {
    // A site not yet converted: keep the latin1 database us3.sql would otherwise move to the standard
    $schema = "$dir/.us3_latin1_" . getmypid() . '.sql';
    file_put_contents( $schema, preg_replace( '/^ALTER DATABASE CHARACTER SET .*$/m', '', file_get_contents( "$dir/us3.sql" ) ) );
  }
  try
  {
    mysql_cli( "--init-command='SET FOREIGN_KEY_CHECKS=0' $name", $schema );
  }
  finally
  {
    if ( $schema !== "$dir/us3.sql" )
      unlink( $schema );
  }
  $procedure_dir = $procedure_dir ?: $dir;
  mysql_cli( $name, "$procedure_dir/us3_procedures.sql" );
  if ( $data )
    $data( $name );
  if ( file_exists( "$dir/us3_counter_reset.sql" ) )
    mysql_cli( $name, "$dir/us3_counter_reset.sql" );
  if ( file_exists( "$dir/us3_row_version_triggers.sql" ) )
    mysql_cli( $name, "$dir/us3_row_version_triggers.sql" );
}

// Creates the disposable database: schema, routines, triggers, logins and people.
function setup_database()
{
  $name = cfg( 'db' );
  load_instance( $name );
  $root = connect( 'root' );

  foreach ( logins() as $l )
  {
    $root->query( "CREATE USER IF NOT EXISTS '{$l['user']}'@'%' IDENTIFIED BY '{$l['pass']}'" );
    $root->query( "GRANT {$l['grant']} ON `$name`.* TO '{$l['user']}'@'%'" );
  }

  $root->select_db( $name );
  foreach ( array( 'analyst' => 2, 'analyst2' => 2, 'admin' => 3 ) as $who => $level )
  {
    list( $guid, $pw, $id ) = person( $who );
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( $id, '$guid', '$who', 'Test', '$who@example.org', MD5( '$pw' ), 1,
                            $level, 'NONE', '$who' )" );
  }
  $root->close();
}

function teardown_database()
{
  $root = connect( 'root' );
  $root->query( 'DROP DATABASE IF EXISTS `' . cfg( 'db' ) . '`' );
  $root->close();
}

function sql_literal( $db, $v )
{
  if ( $v === null )
    return 'NULL';
  if ( is_int( $v ) || is_float( $v ) )
    return (string) $v;
  return "'" . $db->real_escape_string( $v ) . "'";
}

// Calls a procedure as a person and returns every result set, each as a list of rows.
function call_proc( $db, $proc, $who, $args = array() )
{
  list( $guid, $pw ) = person( $who );
  $all = array_merge( array( $guid, $pw ), $args );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")";
  return multi( $db, $sql );
}

function multi( $db, $sql )
{
  $sets = array();
  $db->multi_query( $sql );
  do
  {
    $r = $db->store_result();
    if ( $r instanceof mysqli_result )
    {
      $sets[] = $r->fetch_all( MYSQLI_ASSOC );
      $r->free();
    }
  } while ( $db->more_results() && $db->next_result() );
  return $sets;
}

function q( $db, $sql )
{
  $r = $db->query( $sql );
  return $r instanceof mysqli_result ? $r->fetch_all( MYSQLI_ASSOC ) : array();
}

function q1( $db, $sql )
{
  $rows = q( $db, $sql );
  return $rows ? reset( $rows[0] ) : null;
}

function assert_eq( $expected, $actual, $msg = '' )
{
  if ( $expected != $actual )
    throw new TestFailure( ( $msg ? "$msg: " : '' ) . 'expected ' . var_export( $expected, true )
                           . ', got ' . var_export( $actual, true ) );
}

function assert_true( $cond, $msg )
{
  if ( ! $cond )
    throw new TestFailure( $msg );
}

function config_code( $name )
{
  static $codes = null;
  if ( $codes === null )
  {
    $db = connect();
    $db->query( 'CALL config()' );
    $codes = array();
    foreach ( q( $db, "SELECT @OK OK, @NOTPERMITTED NOTPERMITTED, @NO_AUTOFLOW_RECORD NO_AUTOFLOW_RECORD,
                              @CLAIM_BUSY CLAIM_BUSY, @CLAIM_EXPIRED CLAIM_EXPIRED, @CLAIM_LEGACY CLAIM_LEGACY,
                              @CLAIM_NOT_HELD CLAIM_NOT_HELD, @CLAIM_BAD_STAGE CLAIM_BAD_STAGE,
                              @STATUS_CHANGED STATUS_CHANGED, @INSERTDUP INSERTDUP, @NO_PERSON NO_PERSON, @NO_EXPERIMENT NO_EXPERIMENT" )[0] as $k => $v )
      $codes[ $k ] = $v === null ? null : (int) $v;
    $db->close();
  }
  return $codes[ $name ];
}

function uuid()
{
  $b = random_bytes( 16 );
  $b[6] = chr( ord( $b[6] ) & 0x0f | 0x40 );
  $b[8] = chr( ord( $b[8] ) & 0x3f | 0x80 );
  return vsprintf( '%s%s-%s-%s-%s-%s%s%s', str_split( bin2hex( $b ), 4 ) );
}

// Compares a save's create decision with the legacy create procedure's for every caller and owner.
// $legacy and $save return the legacy status (0 is accepted) and the save outcome; returns the case and accepted counts.
function compare_create_decisions( $callers, $owners, callable $legacy, callable $save )
{
  $n = 0;
  $accepted = 0;
  foreach ( $callers as $who )
    foreach ( $owners as $owner )
    {
      try
      {
        $ok = $legacy( $who, $owner ) === 0;
      }
      catch ( Throwable $e )
      {
        $ok = false;
      }
      $expected = $ok ? 'SAVED' : 'NOT_PERMITTED';
      assert_eq( $expected, $save( $who, $owner ), "$who creates for person $owner: the same decision as the legacy create" );
      $n++;
      $accepted += $ok ? 1 : 0;
    }
  assert_true( $accepted > 0 && $accepted < $n, 'the matrix holds both accepted and refused cases' );
  return array( $n, $accepted );
}
