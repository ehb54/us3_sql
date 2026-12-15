<?php
require_once __DIR__ . '/save_lib.php';
// A transaction that already read timestamp2UTC must still be able to take a savepoint (MariaDB 10.11 error 1178 otherwise).
// Run: php tests/run.php test_tz_

function tz_read( $db, $px = null )
{
  if ( $px !== null )
  {
    $root = connect( 'root' );
    $root->query( 'GRANT EXECUTE ON FUNCTION `' . call_user_func( $px . '_name' ) . "`.timestamp2UTC TO '" . call_user_func( $px . '_logins' )['app'][0] . "'@'%'" );
    $root->close();
  }
  assert_true( q1( $db, 'SELECT timestamp2UTC( NOW() )' ) !== null, 'timestamp2UTC returns a value' );
}

function test_tz_savepoint_after_timestamp2utc()
{
  ir_boot();
  $db = ir_connect();
  $db->query( 'START TRANSACTION' );
  tz_read( $db, 'ir' );
  assert_true( $db->query( 'SAVEPOINT tz_sp' ) !== false, 'SAVEPOINT after timestamp2UTC: ' . $db->error );
  $db->query( 'ROLLBACK' );
}

function test_tz_timestamp2utc_result_is_unchanged()
{
  ir_boot();
  $db = ir_connect( 'fixture' );
  $got  = q1( $db, "SELECT timestamp2UTC( '2026-06-01 12:00:00' )" );
  $want = q1( $db, "SELECT COALESCE( CONVERT_TZ( '2026-06-01 12:00:00', @@global.time_zone, 'UTC' ), ADDTIME( '2026-06-01 12:00:00', @UTC_DIFF ) )" );
  assert_eq( $want, $got, 'same value as the conversion' );
}

function test_tz_replace_run_after_get_experiment_info()
{
  ir_seed();
  $db = ir_connect( 'fixture' );
  $db->query( 'START TRANSACTION' );
  $p = ir_people()['alice'];
  $db->query( "CALL get_experiment_info( '{$p[0]}', '{$p[1]}', 10 )" );
  while ( $db->more_results() && $db->next_result() ) { $r = $db->store_result(); if ( $r ) $r->free(); }
  tz_read( $db );
  assert_eq( 'REPLACED', ir_replace( $db, 'alice', 10 )['outcome'], 'replace after the experiment read' );
  $db->query( 'ROLLBACK' );
}

function test_tz_save_buffer_in_import_after_timestamp2utc()
{
  bs_seed();
  $db = bs_connect();
  $db->query( 'START TRANSACTION' );
  tz_read( $db, 'bs' );
  assert_eq( 'SAVED', bs_save( $db, 'alice', uuid(), null, bs_create_body( uuid() ), 1, 'save_buffer_in_import' )['outcome'] );
  $db->query( 'ROLLBACK' );
}

function test_tz_save_analyte_in_import_after_timestamp2utc()
{
  an_seed();
  $db = an_connect();
  $db->query( 'START TRANSACTION' );
  tz_read( $db, 'an' );
  assert_eq( 'SAVED', an_save( $db, 'alice', uuid(), null, an_create_body( uuid() ), 1, 'save_analyte_in_import' )['outcome'] );
  $db->query( 'ROLLBACK' );
}

function test_tz_save_project_in_import_after_timestamp2utc()
{
  ps_seed();
  $db = ps_connect();
  $db->query( 'START TRANSACTION' );
  tz_read( $db, 'ps' );
  assert_eq( 'SAVED', ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ), 1, 'save_project_in_import' )['outcome'] );
  $db->query( 'ROLLBACK' );
}

function test_tz_save_solution_in_import_after_timestamp2utc()
{
  s1_seed();
  $db = s1_connect();
  $db->query( 'START TRANSACTION' );
  tz_read( $db, 's1' );
  assert_eq( 'SAVED', s1_save( $db, 'alice', uuid(), null, s1_create_body( uuid() ), 1, 'save_solution_in_import' )['outcome'] );
  $db->query( 'ROLLBACK' );
}

function test_tz_save_investigator_in_import_after_timestamp2utc()
{
  iv_seed();
  $db = iv_connect();
  $db->query( 'START TRANSACTION' );
  tz_read( $db, 'iv' );
  assert_eq( 'SAVED', iv_save( $db, 'alice', uuid(), iv_rev( 'alice' ), iv_body( 'alice', array( 'phone' => 'tz' ) ), 1, 'save_investigator_in_import' )['outcome'] );
  $db->query( 'ROLLBACK' );
}

function test_tz_joined_atomic_delete_after_timestamp2utc()
{
  da_seed();
  $db = da_connect();
  $db->query( 'START TRANSACTION' );
  tz_read( $db, 'da' );
  assert_eq( 'DELETED', da_delete( $db, 'buffer', 'alice', uuid(), da_rev( 'buffer', 1 ), 1 )['outcome'] );
  $db->query( 'ROLLBACK' );
}

function test_tz_joined_experiment_data_delete_after_timestamp2utc()
{
  dd_seed();
  $f = dd_connect( 'fixture' );
  $f->query( 'START TRANSACTION' );
  tz_read( $f );
  assert_eq( 0, dd_call( $f, 'delete_rawData', 'alice', array( 10 ) ), 'joined delete' );
  $f->query( 'ROLLBACK' );
}
