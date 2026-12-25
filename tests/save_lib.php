<?php
// Helpers shared by the per-feature test files. Each file has a short prefix (ps, an, bs, ...) and defines
// <prefix>_name(), <prefix>_logins(), <prefix>_people() and <prefix>_connect(); these helpers call them by prefix.

function tl_connect( $px, $who, $name = null )
{
  $name = $name ?: call_user_func( "{$px}_name" );
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), $name, cfg( 'port' ) );
  else
  {
    list( $u, $p ) = call_user_func( "{$px}_logins" )[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, $name, cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

function tl_insert_people( $px, $root )
{
  foreach ( call_user_func( "{$px}_people" ) as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
}

function tl_json( $payload )
{
  return json_encode( $payload, JSON_UNESCAPED_SLASHES );
}

function tl_call( $px, $db, $proc, $who, $args = array() )
{
  $p   = call_user_func( "{$px}_people" )[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

// One value read through the independent reader login; $commit ends the reader's snapshot first
function tl_count( $px, $sql, $commit = false )
{
  $reader = call_user_func( "{$px}_connect", 'reader' );
  if ( $commit )
    $reader->query( 'COMMIT' );
  $n = q1( $reader, $sql );
  $reader->close();
  return (int) $n;
}

function tl_obs( $px, $where = '1' )
{
  $reader = call_user_func( "{$px}_connect", 'reader' );
  $rows   = q( $reader, "SELECT * FROM {$px}_obs WHERE $where ORDER BY seq" );
  $reader->close();
  return $rows;
}

function tl_clear_obs( $px )
{
  $f = call_user_func( "{$px}_connect", 'fixture' );
  $f->query( "DELETE FROM {$px}_obs" );
  $f->close();
}

function tl_arm( $px, $tbl, $n, $action = 'signal', $sleep = 0 )
{
  $f = call_user_func( "{$px}_connect", 'fixture' );
  $f->query( "INSERT INTO {$px}_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function tl_disarm( $px )
{
  $f = call_user_func( "{$px}_connect", 'fixture' );
  $f->query( "DELETE FROM {$px}_fail" );
  $f->close();
}

function tl_without_claim_trigger( $px, callable $fn )
{
  $root = call_user_func( "{$px}_connect", 'root' );
  $root->query( "DROP TRIGGER IF EXISTS {$px}_ai_operationRecord" );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( "CREATE TRIGGER {$px}_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL {$px}_hook( 'operationRecord', 'I' )" );
  }
}

function tl_async( $db, $sql )
{
  $db->query( $sql, MYSQLI_ASYNC );
}

function tl_reap( $db )
{
  $r    = $db->reap_async_query();
  $rows = $r instanceof mysqli_result ? $r->fetch_all( MYSQLI_ASSOC ) : array();
  if ( $r instanceof mysqli_result )
    $r->free();
  while ( $db->more_results() && $db->next_result() )
  {
    $x = $db->store_result();
    if ( $x instanceof mysqli_result )
      $x->free();
  }
  return $rows;
}

function tl_error_code( callable $fn )
{
  try
  {
    $fn();
  }
  catch ( mysqli_sql_exception $e )
  {
    return $e->getCode();
  }
  return 0;
}
