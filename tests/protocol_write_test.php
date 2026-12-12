<?php
require_once __DIR__ . '/save_lib.php';
// Atomic save of a run protocol with its analysis profile and reports, and the atomic deletes of a protocol and a profile.
// Run: php tests/run.php pw_
// Uses its own database (tests/fixtures/protocol_write_hooks.sql); assertions on stored state read through a SELECT-only login.

function pw_name()
{
  return cfg( 'db' ) . '_pw';
}

function pw_logins()
{
  return array( 'app'     => array( 'us3t_pw_app',     'pw-app-pw' ),
                'reader'  => array( 'us3t_pw_reader',  'pw-reader-pw' ),
                'fixture' => array( 'us3t_pw_fixture', 'pw-fixture-pw' ),
                'legacy'  => array( 'us3t_pw_legacy',  'pw-legacy-pw' ) );
}

function pw_allowlist()
{
  return array( 'protocol_write_capabilities', 'save_run_protocol', 'delete_protocol_atomic', 'delete_aprofile_atomic',
                'get_protocol_revision', 'get_aprofile_revision' );
}

function pw_connect( $who = 'app', $name = null )
{
  return tl_connect( 'pw', $who, $name );
}

function pw_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
    'oper'  => array( '00000000-0000-4000-8000-000000000006', 'oper-pw', 6, 2 ),
  );
}

function pw_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name = pw_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/protocol_write_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  tl_insert_people( 'pw', $root );
  foreach ( pw_logins() as $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . pw_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . pw_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . pw_logins()['legacy'][0] . "'@'%'" );
  foreach ( pw_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . pw_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . pw_name() . '`' );
    foreach ( pw_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function pw_guid( $n )
{
  return sprintf( '00000000-0000-4000-8000-0000000d%04d', $n );
}

// Seed: protocols 1 and 2 (alice), 3 (carol), 4 (alice); profiles 1 to 4 with the same GUIDs as protocols 1 to 3 (profile 3 has none: GUID 9);
// protocol 2 and profile 3 are named by a GMP run, protocol 4 and profile 4 by a finished one. Profile 1 has two reports with 3 items, profile 2 one with 1, profile 4 one with none.
function pw_seed()
{
  pw_boot();
  $f = pw_connect( 'fixture' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'protocolPerson', 'protocolAprofile', 'protocol', 'analysisprofile', 'autoflowReport', 'autoflowReportItem', 'autoflow',
                   'autoflowHistory', 'autoflowAnalysis', 'autoflowAnalysisHistory', 'operationRecord', 'permits', 'pw_obs', 'pw_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );

  foreach ( array( 1 => array( 'proto-1', 2 ), 2 => array( 'proto-2', 2 ), 3 => array( 'proto-3', 3 ), 4 => array( 'proto-4', 2 ) ) as $id => $p )
  {
    $f->query( "INSERT INTO protocol ( protocolID, protocolGUID, description, xml, optimaHost, rotorID, speed1, duration, usedcells, estscans, solution1, solution2, wavelengths )
                VALUES ( $id, '" . pw_guid( $id ) . "', '{$p[0]}', '<protocol/>', 'host', 1, 3000, 1.5, 2, 10, 'S1', 'S2', 3 )" );
    $f->query( "INSERT INTO protocolPerson ( protocolID, personID ) VALUES ( $id, {$p[1]} )" );
  }
  foreach ( array( 1 => pw_guid( 1 ), 2 => pw_guid( 2 ), 3 => pw_guid( 9 ), 4 => pw_guid( 3 ) ) as $id => $g )
    $f->query( "INSERT INTO analysisprofile ( aprofileID, aprofileGUID, name, xml, reportMask, combinedPlots )
                VALUES ( $id, '$g', 'profile-$id', '<analysis_profile/>', '{}', '{}' )" );
  foreach ( array( 1 => array( 1, 2 ), 2 => array( 1, 1 ), 3 => array( 2, 1 ), 4 => array( 4, 0 ) ) as $rid => $r )
  {
    $f->query( "INSERT INTO autoflowReport ( reportID, reportGUID, channelName, totalConc, aprofileID ) VALUES ( $rid, 'rg-$rid', '1A', 1.5, {$r[0]} )" );
    for ( $i = 0; $i < $r[1]; $i++ )
      $f->query( "INSERT INTO autoflowReportItem ( reportGUID, reportID, type, method, rangeLow, rangeHi ) VALUES ( 'rg-$rid', $rid, 's', '2DSA-IT', 1, 10 )" );
  }
  $f->query( "INSERT INTO autoflow ( protName, aprofileGUID ) VALUES ( 'proto-2', '" . pw_guid( 9 ) . "' )" );
  $f->query( "INSERT INTO autoflowHistory ( ID, protName, aprofileGUID ) VALUES ( 1, 'proto-4', '" . pw_guid( 3 ) . "' )" );
  $f->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 6, 1 )' );
  $f->query( 'DELETE FROM pw_obs' );
  $f->query( 'DELETE FROM pw_fail' );
  $f->close();
}

function pw_call( $db, $proc, $who, $args = array() )
{
  return tl_call( 'pw', $db, $proc, $who, $args );
}

// The payload of a save: protocol, profile, and three reports (items 2, 1 and 1) named -1, -2 and -3 in the profile XML
function pw_payload( $over = array() )
{
  $item   = function ( $type = 's', $method = '2DSA-IT' ) {
    return array( 'type' => $type, 'method' => $method, 'range_low' => '1', 'range_hi' => '10', 'integration' => '0.5',
                  'tolerance' => '5', 'total_percent' => '1e-05', 'combined_plot' => 1, 'ind_combined_plot' => 0 );
  };
  $report = function ( $guid, $items ) {
    return array( 'guid' => $guid, 'channel_name' => '1A', 'total_conc' => '1.25', 'rmsd_limit' => '0.01', 'av_intensity' => '900.5',
                  'exp_duration' => 3600, 'wavelength' => 280, 'total_conc_tol' => '10', 'exp_duration_tol' => '5',
                  'mask_json' => '{"a":"1"}', 'items' => $items );
  };
  $body = array(
    'protocol' => array( 'guid' => pw_guid( 20 ), 'owner_id' => 2, 'description' => 'new-proto', 'xml' => '<protocol description="new-proto"/>',
                         'optima_host' => 'opt1', 'rotor_id' => 1, 'speed1' => 40000, 'duration' => '2.5', 'used_cells' => 2, 'est_scans' => 20,
                         'solution1' => 'S1', 'solution2' => 'S2', 'wavelengths' => 4 ),
    'profile'  => array( 'guid' => pw_guid( 20 ), 'name' => 'new-proto',
                         'xml' => '<analysis_profile><channel_general chan="1A" report_id="-1,-2" report_guid="g1,g2"/>'
                                . '<channel_general chan="2A" report_id="-3" report_guid="g3"/></analysis_profile>',
                         'report_mask' => '{"m":"1"}', 'combined_plots' => '{"c":"1"}' ),
    'reports'  => array( $report( 'g1', array( $item( 's' ), $item( 'D', 'raw' ) ) ), $report( 'g2', array( $item( 'MW', '2DSA-MC' ) ) ),
                         $report( 'g3', array( $item( 'f/f0', 'PCSA-SL/DS/IS' ) ) ) ),
  );
  return array_replace_recursive( $body, $over );
}

function pw_save_sql( $db, $who, $key, $payload, $version = 1, $password = null )
{
  $p = pw_people()[ $who ];
  return 'CALL save_run_protocol(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
    array( $p[0], $password ?? $p[1], $version, $key, is_string( $payload ) ? $payload : tl_json( $payload ) ) ) ) . ')';
}

function pw_save( $db, $who, $key, $payload, $version = 1, $password = null )
{
  $sets = multi( $db, pw_save_sql( $db, $who, $key, $payload, $version, $password ) );
  assert_eq( 1, count( $sets ), 'one result set' );
  assert_eq( 1, count( $sets[0] ), 'one row' );
  return $sets[0][0];
}

function pw_entry( $kind )
{
  return $kind === 'protocol' ? 'delete_protocol_atomic' : 'delete_aprofile_atomic';
}

function pw_delete_sql( $db, $kind, $who, $key, $revision, $id, $version = 1, $password = null )
{
  $p = pw_people()[ $who ];
  return 'CALL ' . pw_entry( $kind ) . '(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
    array( $p[0], $password ?? $p[1], $version, $key, $revision, $id ) ) ) . ')';
}

function pw_delete( $db, $kind, $who, $key, $revision, $id, $version = 1, $password = null )
{
  $sets = multi( $db, pw_delete_sql( $db, $kind, $who, $key, $revision, $id, $version, $password ) );
  assert_eq( 1, count( $sets ), 'one result set' );
  assert_eq( 1, count( $sets[0] ), 'one row' );
  return $sets[0][0];
}

// The revision a caller would read, through the revision procedure as an administrator
function pw_rev( $kind, $id )
{
  $db  = pw_connect();
  $row = pw_call( $db, $kind === 'protocol' ? 'get_protocol_revision' : 'get_aprofile_revision', 'admin', array( $id ) )[0][0];
  $db->close();
  assert_eq( 'OK', $row['outcome'], "revision of $kind $id" );
  return (int) $row['revision'];
}

function pw_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: pw_connect( 'reader' );
  $state  = array();
  $reader->query( 'COMMIT' );
  foreach ( array(
    'protocol'           => 'SELECT * FROM protocol ORDER BY protocolID',
    'protocolPerson'     => 'SELECT * FROM protocolPerson ORDER BY protocolID, personID',
    'protocolAprofile'   => 'SELECT * FROM protocolAprofile ORDER BY protocolID',
    'analysisprofile'    => 'SELECT * FROM analysisprofile ORDER BY aprofileID',
    'autoflowReport'     => 'SELECT * FROM autoflowReport ORDER BY reportID',
    'autoflowReportItem' => 'SELECT * FROM autoflowReportItem ORDER BY reportItemID',
    'autoflow'           => 'SELECT ID, protName, aprofileGUID FROM autoflow ORDER BY ID',
    'autoflowHistory'    => 'SELECT ID, protName, aprofileGUID FROM autoflowHistory ORDER BY ID',
    'operationRecord'    => 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID',
  ) as $t => $sql )
    $state[ $t ] = q( $reader, $sql );
  if ( $own )
    $reader->close();
  return $state;
}

// The state without the columns the server stamps, for comparison with another path
function pw_content( $state )
{
  unset( $state['operationRecord'] );
  foreach ( $state as $t => $rows )
    foreach ( $rows as $i => $r )
      foreach ( array( 'rowVersion', 'rowUpdatedAt', 'rowUpdatedBy', 'rowUpdatedVia', 'dateUpdated' ) as $c )
        unset( $state[ $t ][ $i ][ $c ] );
  return $state;
}

function pw_count( $sql )
{
  return tl_count( 'pw', $sql, true );
}

function pw_obs( $where = '1' )
{
  return tl_obs( 'pw', $where );
}

function pw_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  tl_arm( 'pw', $tbl, $n, $action, $sleep );
}

function pw_disarm()
{
  tl_disarm( 'pw' );
}

function pw_wait_state( $like, $secs = 10 )
{
  $deadline = microtime( true ) + $secs;
  $n        = 0;
  while ( microtime( true ) < $deadline && $n < 1 )
  {
    usleep( 100000 );
    $root = pw_connect( 'root' );
    $n    = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state LIKE '$like' AND db = '" . pw_name() . "'" );
    $root->close();
  }
  return $n;
}

function pw_wait_lock( $secs = 10 )
{
  $deadline = microtime( true ) + $secs;
  $n        = 0;
  while ( microtime( true ) < $deadline && $n < 1 )
  {
    usleep( 100000 );
    $root = pw_connect( 'root' );
    $n    = (int) q1( $root, 'SELECT COUNT(*) FROM information_schema.INNODB_LOCK_WAITS' );
    $root->close();
  }
  return $n;
}

function pw_without_claim_trigger( callable $fn )
{
  tl_without_claim_trigger( 'pw', $fn );
}

// Runs $fn with the hook triggers of the given tables dropped: an insert that waits for another session's row lock
// would otherwise hold the hook's MyISAM table locks and block the session it waits for.
function pw_without_triggers( array $tables, callable $fn )
{
  $root = pw_connect( 'root' );
  $ops  = array( 'ai' => array( 'INSERT', 'I' ), 'au' => array( 'UPDATE', 'U' ), 'ad' => array( 'DELETE', 'D' ) );
  foreach ( $tables as $t )
    foreach ( $ops as $a => $o )
      $root->query( "DROP TRIGGER IF EXISTS pw_{$a}_$t" );
  try
  {
    $fn();
  }
  finally
  {
    foreach ( $tables as $t )
      foreach ( $ops as $a => $o )
        $root->query( "CREATE TRIGGER pw_{$a}_$t AFTER {$o[0]} ON $t FOR EACH ROW CALL pw_hook( '$t', '{$o[1]}' )" );
  }
}

// Capabilities and revisions

function test_pw_capabilities_list_the_three_operations_and_refuse_a_bad_credential()
{
  pw_seed();
  $db   = pw_connect();
  $rows = pw_call( $db, 'protocol_write_capabilities', 'alice' )[0];
  $ops  = array();
  foreach ( $rows as $r )
    $ops[ $r['operation'] ] = array( $r['outcome'], (int) $r['contract_version'] );
  assert_eq( array( 'save_run_protocol' => array( 'OK', 1 ), 'delete_protocol_atomic' => array( 'OK', 1 ),
                    'delete_aprofile_atomic' => array( 'OK', 1 ) ), $ops, 'operations and versions' );
  $p   = pw_people()['alice'];
  $bad = multi( $db, 'CALL protocol_write_capabilities(' . sql_literal( $db, $p[0] ) . ", 'wrong')" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'bad credential' );
  assert_eq( null, $bad[0][0]['operation'], 'no operation listed' );
}

function test_pw_revision_reads_follow_the_access_of_the_delete()
{
  pw_seed();
  $db = pw_connect();
  foreach ( array( 'protocol' => array( 1, 2, 3 ), 'aprofile' => array( 1, 3, 4 ) ) as $kind => $ids )
  {
    $proc = $kind === 'protocol' ? 'get_protocol_revision' : 'get_aprofile_revision';
    foreach ( $ids as $id )
    {
      $row = pw_call( $db, $proc, 'admin', array( $id ) )[0][0];
      assert_eq( 'OK', $row['outcome'], "$kind $id as admin" );
      assert_true( (int) $row['revision'] > 0, "$kind $id has a revision" );
    }
    assert_eq( 'NOT_FOUND', pw_call( $db, $proc, 'admin', array( 999 ) )[0][0]['outcome'], "$kind missing as admin" );
    assert_eq( 'NOT_PERMITTED', pw_call( $db, $proc, 'carol', array( 999 ) )[0][0]['outcome'], "$kind missing as another person" );
    assert_eq( 'NOT_PERMITTED', pw_call( $db, $proc, 'carol', array( 1 ) )[0][0]['outcome'], "$kind of another person" );
    assert_eq( 'OK', pw_call( $db, $proc, 'alice', array( 1 ) )[0][0]['outcome'], "$kind as the owner" );
  }
  assert_eq( 'NOT_PERMITTED', pw_call( $db, 'get_aprofile_revision', 'alice', array( 3 ) )[0][0]['outcome'], 'a profile without a protocol needs an administrator' );
  $p = pw_people()['alice'];
  assert_eq( 'NOT_PERMITTED', multi( $db, 'CALL get_protocol_revision(' . sql_literal( $db, $p[0] ) . ", 'wrong', 1)" )[0][0]['outcome'], 'bad credential' );
}

function test_pw_the_profile_revision_follows_a_change_to_a_report_or_item()
{
  pw_seed();
  $before = pw_rev( 'aprofile', 1 );
  $f      = pw_connect( 'fixture' );
  $f->query( "UPDATE autoflowReport SET tripleDropped = 'x' WHERE reportID = 1" );
  $mid = pw_rev( 'aprofile', 1 );
  assert_true( $mid > $before, 'a report change advances the profile revision' );
  $f->query( 'UPDATE autoflowReportItem SET tolerance = 3 WHERE reportID = 2' );
  assert_true( pw_rev( 'aprofile', 1 ) > $mid, 'an item change advances it' );
  $f->close();
}

// Save

function test_pw_a_save_writes_what_the_legacy_calls_write()
{
  pw_seed();
  $payload = pw_payload();
  $db      = pw_connect();
  $row     = pw_save( $db, 'alice', uuid(), $payload );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $atomic = pw_state();
  $ids    = json_decode( $row['report_ids'], true );
  assert_eq( array( 5, 6, 7 ), $ids, 'new report IDs follow the seeded ones' );
  assert_eq( 5, (int) $row['protocol_id'], 'protocol ID' );
  assert_eq( 5, (int) $row['aprofile_id'], 'profile ID' );

  // The legacy sequence from the desktop, with the report IDs it would have put in the XML
  pw_seed();
  $l  = pw_connect( 'legacy' );
  $p  = pw_people()['alice'];
  $q  = function ( $v ) use ( $l ) { return sql_literal( $l, $v ); };
  $lid = array();
  foreach ( $payload['reports'] as $rep )
  {
    $id = (int) q1( $l, 'SELECT new_report(' . implode( ', ', array_map( $q, array( $p[0], $p[1], $rep['guid'], $rep['channel_name'], $rep['total_conc'],
          $rep['rmsd_limit'], $rep['av_intensity'], $rep['exp_duration'], $rep['wavelength'], $rep['total_conc_tol'], $rep['exp_duration_tol'], $rep['mask_json'] ) ) ) . ')' );
    foreach ( $rep['items'] as $it )
      q1( $l, 'SELECT new_report_item(' . implode( ', ', array_map( $q, array( $p[0], $p[1], $rep['guid'], $id, $it['type'], $it['method'], $it['range_low'],
            $it['range_hi'], $it['integration'], $it['tolerance'], $it['total_percent'], $it['combined_plot'], $it['ind_combined_plot'] ) ) ) . ')' );
    $lid[] = $id;
  }
  $xml = str_replace( array( '"-1,-2"', '"-3"' ), array( "\"{$lid[0]},{$lid[1]}\"", "\"{$lid[2]}\"" ), $payload['profile']['xml'] );
  $pr  = $payload['profile'];
  assert_eq( 0, (int) multi( $l, 'CALL new_aprofile(' . implode( ', ', array_map( $q, array( $p[0], $p[1], $pr['guid'], $pr['name'], $xml, $pr['report_mask'], $pr['combined_plots'] ) ) ) . ')' )[0][0]['status'], 'legacy profile' );
  $pt = $payload['protocol'];
  assert_eq( 0, (int) multi( $l, 'CALL new_protocol(' . implode( ', ', array_map( $q, array( $p[0], $p[1], $pt['owner_id'], $pt['guid'], $pt['description'], $pt['xml'],
        $pt['optima_host'], $pt['rotor_id'], $pt['speed1'], $pt['duration'], $pt['used_cells'], $pt['est_scans'], $pt['solution1'], $pt['solution2'], $pt['wavelengths'] ) ) ) . ')' )[0][0]['status'], 'legacy protocol' );
  assert_eq( pw_content( pw_state() ), pw_content( $atomic ), 'the same rows as the legacy sequence, including the profile XML and the report links' );
  $xmlStored = pw_count( "SELECT COUNT(*) FROM analysisprofile WHERE aprofileID = 5 AND xml LIKE '%report_id=\"5,6\"%' AND xml LIKE '%report_id=\"7\"%'" );
  assert_eq( 1, $xmlStored, 'the XML names the new report IDs' );
}

function test_pw_a_save_returns_the_stored_revisions_and_a_receipt()
{
  pw_seed();
  $db  = pw_connect();
  $row = pw_save( $db, 'alice', $key = uuid(), pw_payload() );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( pw_rev( 'protocol', $row['protocol_id'] ), (int) $row['protocol_revision'], 'protocol revision is the readable one' );
  assert_eq( pw_rev( 'aprofile', $row['aprofile_id'] ), (int) $row['aprofile_revision'], 'profile revision is the readable one' );
  $rec = q( pw_connect( 'reader' ), 'SELECT * FROM operationRecord' );
  assert_eq( 1, count( $rec ), 'one operation record' );
  assert_eq( 'protocol.save', $rec[0]['kind'], 'kind' );
  assert_eq( 2, (int) $rec[0]['actingPersonID'], 'actor' );
  assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), 'no transaction left open' );
}

function test_pw_a_save_with_no_reports_and_unusual_values_is_stored_as_given()
{
  pw_seed();
  $db      = pw_connect();
  $payload = pw_payload( array( 'profile' => array( 'xml' => '<analysis_profile><channel_general chan="1A" report_id="" report_guid=""/></analysis_profile>',
                                                     'report_mask' => null, 'combined_plots' => null ),
                                'protocol' => array( 'duration' => '-0.5', 'rotor_id' => -1, 'speed1' => 0, 'solution1' => '', 'solution2' => '' ) ) );
  $payload['reports'] = array();
  $row = pw_save( $db, 'alice', uuid(), $payload );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( '[]', $row['report_ids'], 'no reports' );
  assert_eq( 1, pw_count( 'SELECT COUNT(*) FROM analysisprofile WHERE aprofileID = 5 AND reportMask IS NULL AND combinedPlots IS NULL' ), 'null masks stored' );
  assert_eq( 1, pw_count( 'SELECT COUNT(*) FROM protocol WHERE protocolID = 5 AND duration = -0.5 AND rotorID = -1 AND solution1 = \'\'' ), 'values as given' );
}

function test_pw_invalid_requests_are_refused_without_a_write()
{
  pw_seed();
  $db     = pw_connect();
  $before = pw_state();
  $good   = pw_payload();
  $cases  = array(
    'bad key'                  => array( 'not-a-guid', $good ),
    'not json'                 => array( uuid(), '{' ),
    'not an object'            => array( uuid(), '[]' ),
    'empty object'             => array( uuid(), '{}' ),
    'extra member'             => array( uuid(), $good + array( 'extra' => 1 ) ),
    'missing reports'          => array( uuid(), array_diff_key( $good, array( 'reports' => 1 ) ) ),
    'owner not an integer'     => array( uuid(), pw_payload( array( 'protocol' => array( 'owner_id' => '2' ) ) ) ),
    'owner zero'               => array( uuid(), pw_payload( array( 'protocol' => array( 'owner_id' => 0 ) ) ) ),
    'protocol guid malformed'  => array( uuid(), pw_payload( array( 'protocol' => array( 'guid' => 'x' ) ) ) ),
    'profile guid malformed'   => array( uuid(), pw_payload( array( 'profile' => array( 'guid' => '' ) ) ) ),
    'description too long'     => array( uuid(), pw_payload( array( 'protocol' => array( 'description' => str_repeat( 'x', 161 ) ) ) ) ),
    'host too long'            => array( uuid(), pw_payload( array( 'protocol' => array( 'optima_host' => str_repeat( 'x', 25 ) ) ) ) ),
    'duration not decimal'     => array( uuid(), pw_payload( array( 'protocol' => array( 'duration' => 'nan' ) ) ) ),
    'duration beyond float'    => array( uuid(), pw_payload( array( 'protocol' => array( 'duration' => '1e39' ) ) ) ),
    'duration a number'        => array( uuid(), pw_payload( array( 'protocol' => array( 'duration' => 2.5 ) ) ) ),
    'speed beyond int'         => array( uuid(), pw_payload( array( 'protocol' => array( 'speed1' => 2147483648 ) ) ) ),
    'profile xml null'         => array( uuid(), pw_payload( array( 'profile' => array( 'xml' => null ) ) ) ),
    'profile names a missing report' => array( uuid(), pw_payload( array( 'profile' => array( 'xml' => '<a report_id="-1,-4"/>' ) ) ) ),
    'report item type unknown' => array( uuid(), pw_payload( array( 'reports' => array( 0 => array( 'items' => array( 0 => array( 'type' => 'zz' ) ) ) ) ) ) ),
    'report item method unknown' => array( uuid(), pw_payload( array( 'reports' => array( 1 => array( 'items' => array( 0 => array( 'method' => 'x' ) ) ) ) ) ) ),
    'report conc not decimal'  => array( uuid(), pw_payload( array( 'reports' => array( 2 => array( 'total_conc' => 'abc' ) ) ) ) ),
    'report channel too long'  => array( uuid(), pw_payload( array( 'reports' => array( 0 => array( 'channel_name' => str_repeat( 'c', 81 ) ) ) ) ) ),
    'item flag beyond tinyint' => array( uuid(), pw_payload( array( 'reports' => array( 0 => array( 'items' => array( 0 => array( 'combined_plot' => 200 ) ) ) ) ) ) ),
  );
  $bad = pw_payload();
  unset( $bad['reports'][0]['items'][0]['tolerance'] );
  $cases['item member missing'] = array( uuid(), $bad );
  $bad = pw_payload();
  $bad['reports'][1]['extra'] = 1;
  $cases['report extra member'] = array( uuid(), $bad );
  $bad = pw_payload();
  $bad['reports'] = 'x';
  $cases['reports not an array'] = array( uuid(), $bad );
  foreach ( $cases as $label => $c )
    assert_eq( 'INVALID_PAYLOAD', pw_save( $db, 'alice', $c[0], $c[1] )['outcome'], $label );
  assert_eq( 'INCOMPATIBLE_CONTRACT', pw_save( $db, 'alice', uuid(), $good, 2 )['outcome'], 'contract version 2' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', pw_save( $db, 'alice', uuid(), $good, 0 )['outcome'], 'contract version 0' );
  assert_eq( 'NOT_PERMITTED', pw_save( $db, 'alice', uuid(), $good, 1, 'wrong' )['outcome'], 'bad credential' );
  assert_eq( $before, pw_state(), 'nothing changed, no operation record' );
  assert_eq( 0, count( pw_obs() ), 'no write was attempted' );
}

function test_pw_duplicates_are_refused_and_leave_nothing_behind()
{
  pw_seed();
  $db     = pw_connect();
  $before = pw_state();
  assert_eq( 'DUPLICATE_GUID', pw_save( $db, 'alice', uuid(), pw_payload( array( 'protocol' => array( 'guid' => pw_guid( 1 ) ) ) ) )['outcome'], 'protocol GUID exists' );
  assert_eq( 'DUPLICATE_NAME', pw_save( $db, 'alice', uuid(), pw_payload( array( 'protocol' => array( 'description' => 'proto-1' ) ) ) )['outcome'], 'protocol name exists' );
  assert_eq( 'DUPLICATE_GUID', pw_save( $db, 'alice', uuid(), pw_payload( array( 'profile' => array( 'guid' => pw_guid( 9 ) ) ) ) )['outcome'], 'profile GUID exists' );
  assert_eq( $before, pw_state(), 'the reports written before the refusal are gone with it' );
}

function test_pw_the_legacy_calls_leave_a_half_saved_set_when_a_later_one_fails()
{
  pw_seed();
  $l = pw_connect( 'legacy' );
  $p = pw_people()['alice'];
  $q = function ( $v ) use ( $l ) { return sql_literal( $l, $v ); };
  q1( $l, 'SELECT new_report(' . implode( ', ', array_map( $q, array( $p[0], $p[1], 'g1', '1A', '1', '1', '1', 1, 280, '1', '1', '{}' ) ) ) . ')' );
  assert_eq( 0, (int) multi( $l, 'CALL new_aprofile(' . implode( ', ', array_map( $q, array( $p[0], $p[1], pw_guid( 20 ), 'n', '<a report_id="5"/>', '{}', '{}' ) ) ) . ')' )[0][0]['status'], 'profile' );
  $s = (int) multi( $l, 'CALL new_protocol(' . implode( ', ', array_map( $q, array( $p[0], $p[1], 2, pw_guid( 20 ), 'proto-1', '<p/>', 'h', 1, 1, 1, 1, 1, '', '', 1 ) ) ) . ')' )[0][0]['status'];
  assert_true( $s !== 0, 'the protocol is refused as a duplicate name' );
  assert_eq( 1, pw_count( 'SELECT COUNT(*) FROM autoflowReport WHERE aprofileID IS NOT NULL AND reportID > 4' ), 'the legacy sequence keeps the profile and its report' );
  assert_eq( 5, pw_count( 'SELECT COUNT(*) FROM analysisprofile' ), 'a profile without a protocol' );
}

function test_pw_a_failure_at_every_write_leaves_the_complete_previous_state()
{
  $points = array( array( 'operationRecord', 1 ), array( 'protocol', 1 ), array( 'protocolPerson', 1 ), array( 'autoflowReport', 1 ), array( 'autoflowReport', 2 ),
                   array( 'autoflowReport', 3 ), array( 'autoflowReportItem', 1 ), array( 'autoflowReportItem', 2 ), array( 'autoflowReportItem', 3 ),
                   array( 'autoflowReportItem', 4 ), array( 'analysisprofile', 1 ), array( 'autoflowReport', 4 ), array( 'autoflowReport', 5 ),
                   array( 'autoflowReport', 6 ), array( 'analysisprofile', 2 ), array( 'protocol', 2 ), array( 'operationRecord', 2 ) );
  foreach ( $points as $pt )
  {
    list( $tbl, $n ) = $pt;
    pw_seed();
    $db     = pw_connect();
    $before = pw_state();
    pw_arm( $tbl, $n );
    $row = pw_save( $db, 'alice', $key = uuid(), pw_payload() );
    assert_eq( 'WRITE_FAILED', $row['outcome'], "failing write $n on $tbl" );
    assert_eq( null, $row['protocol_id'], "$tbl#$n no identity" );
    assert_eq( $before, pw_state(), "$tbl#$n: the complete previous state, no operation record" );
    assert_true( count( pw_obs( "tbl = '$tbl'" ) ) >= $n, "$tbl#$n: the observation log shows the writes that happened" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$tbl#$n: no transaction left open" );
    pw_disarm();
    assert_eq( 'SAVED', pw_save( $db, 'alice', $key, pw_payload() )['outcome'], "$tbl#$n: a clean retry with the same key saves" );
  }
}

function test_pw_every_write_is_attributed_to_the_verified_person_and_the_roots_are_written_last()
{
  pw_seed();
  $db = pw_connect();
  assert_eq( 'SAVED', pw_save( $db, 'admin', uuid(), pw_payload( array( 'protocol' => array( 'owner_id' => 2 ) ) ) )['outcome'], 'admin saves for alice' );
  $rows = pw_obs();
  assert_true( count( $rows ) >= 15, 'writes were observed' );
  foreach ( $rows as $r )
    assert_eq( 4, (int) $r['actor'], "{$r['tbl']} {$r['op']} attributed to the admin" );
  $log = array_map( function ( $r ) { return $r['tbl'] . $r['op']; }, $rows );
  assert_eq( array( 'protocolU', 'operationRecordU' ), array_slice( $log, -2 ), 'the protocol root is written last, then the record' );
  assert_eq( 'analysisprofileU', $log[ count( $log ) - 3 ], 'the profile root before it' );
}

// Replay and key conflicts

function test_pw_a_repeated_request_returns_the_original_result_and_changes_nothing()
{
  pw_seed();
  $db    = pw_connect();
  $key   = uuid();
  $first = pw_save( $db, 'alice', $key, pw_payload() );
  assert_eq( 'SAVED', $first['outcome'], 'first' );
  $state = pw_state();
  $again = pw_save( $db, 'alice', $key, pw_payload() );
  assert_eq( 'REPLAYED', $again['outcome'], 'replay' );
  foreach ( array( 'protocol_id', 'aprofile_id', 'protocol_revision', 'aprofile_revision', 'report_ids' ) as $c )
    assert_eq( $first[ $c ], $again[ $c ], "same $c" );
  assert_eq( $state, pw_state(), 'the replay changed nothing' );
  assert_eq( 1, pw_count( "SELECT COUNT(*) FROM operationRecord WHERE kind = 'protocol.save'" ), 'one record' );
}

function test_pw_the_same_key_for_other_contents_or_another_person_conflicts_and_a_replay_needs_authority()
{
  pw_seed();
  $db  = pw_connect();
  $key = uuid();
  assert_eq( 'SAVED', pw_save( $db, 'alice', $key, pw_payload() )['outcome'], 'first' );
  $state = pw_state();
  assert_eq( 'KEY_CONFLICT', pw_save( $db, 'alice', $key, pw_payload( array( 'protocol' => array( 'description' => 'other' ) ) ) )['outcome'], 'other contents' );
  assert_eq( 'KEY_CONFLICT', pw_save( $db, 'admin', $key, pw_payload() )['outcome'], 'another person' );
  assert_eq( 'NOT_PERMITTED', pw_save( $db, 'alice', $key, pw_payload(), 1, 'wrong' )['outcome'], 'a wrong password is not given the earlier result' );
  assert_eq( $state, pw_state(), 'conflicts changed nothing' );
  $f = pw_connect( 'fixture' );
  $f->query( 'DELETE FROM protocolPerson WHERE protocolID = 5' );
  $f->query( 'DELETE FROM protocol WHERE protocolID = 5' );
  $f->close();
  assert_eq( 'NOT_FOUND', pw_save( $db, 'alice', $key, pw_payload() )['outcome'], 'a replay after the protocol was deleted' );
}

// Authority: the same decisions as new_protocol

function test_pw_the_owner_decision_equals_new_protocol()
{
  pw_seed();
  $db     = pw_connect();
  $legacy = pw_connect( 'legacy' );
  $n      = 0;
  list( $n, $accepted ) = compare_create_decisions( array( 'alice', 'carol', 'admin', 'oper', 'zero' ), array( 2, 3, 4, 99 ),
    function ( $who, $owner ) use ( $legacy ) {
      $p = pw_people()[ $who ];
      return (int) multi( $legacy, 'CALL new_protocol(' . implode( ', ', array_map( function ( $v ) use ( $legacy ) { return sql_literal( $legacy, $v ); },
        array( $p[0], $p[1], $owner, uuid(), 'legacy-' . uuid(), '<p/>', 'h', 1, 1, 1, 1, 1, '', '', 1 ) ) ) . ')' )[0][0]['status'];
    },
    function ( $who, $owner ) use ( $db ) {
      return pw_save( $db, $who, uuid(), pw_payload( array( 'protocol' => array( 'guid' => uuid(), 'description' => 'p-' . uuid(), 'owner_id' => $owner ),
                                                            'profile' => array( 'guid' => uuid() ) ) ) )['outcome'];
    } );
  assert_eq( 20, $n, 'the whole matrix ran' );
  assert_eq( 8, $accepted, 'a person for themselves, and an administrator and an operator with a permit for each existing person' );
}

function test_pw_a_save_by_a_person_who_may_save_for_a_missing_owner_is_refused_not_half_done()
{
  pw_seed();
  $db     = pw_connect();
  $before = pw_state();
  assert_eq( 'NOT_PERMITTED', pw_save( $db, 'admin', uuid(), pw_payload( array( 'protocol' => array( 'owner_id' => 99 ) ) ) )['outcome'], 'admin for a person who does not exist' );
  assert_eq( $before, pw_state(), 'nothing written' );
}

function test_pw_the_execute_only_account_saves_and_deletes_and_cannot_write_directly()
{
  pw_seed();
  $db = pw_connect();
  assert_eq( 'SAVED', pw_save( $db, 'alice', uuid(), pw_payload() )['outcome'], 'save under the allowlist' );
  $before = pw_state();
  foreach ( array( 'DELETE FROM protocol', 'DELETE FROM analysisprofile', 'DELETE FROM autoflowReport', 'INSERT INTO protocolPerson ( protocolID, personID ) VALUES ( 1, 3 )',
                   'UPDATE analysisprofile SET xml = \'x\'', 'DELETE FROM operationRecord' ) as $stmt )
    assert_eq( 1142, tl_error_code( function () use ( $db, $stmt ) { $db->query( $stmt ); } ), "direct write refused: $stmt" );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { pw_call( $db, 'run_protocol_save_core', 'alice', array( 1, 'k', 'p' ) ); } ), 'the shared save body is not callable' );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { pw_call( $db, 'run_protocol_delete_core', 'alice', array( 'protocol', 1, 'k', 1, 1 ) ); } ), 'the shared delete body is not callable' );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { pw_call( $db, 'delete_protocol', 'alice', array( 1 ) ); } ), 'the legacy delete is not on the allowlist' );
  assert_eq( $before, pw_state(), 'refused calls changed nothing' );
}

// Races

function test_pw_concurrent_identical_saves_store_once()
{
  pw_without_claim_trigger( function () {
    for ( $round = 0; $round < 3; $round++ )
    {
      pw_seed();
      $a   = pw_connect();
      $b   = pw_connect();
      $sql = pw_save_sql( $a, 'alice', uuid(), pw_payload() );
      tl_async( $a, $sql );
      tl_async( $b, $sql );
      $ra = tl_reap( $a )[0];
      $rb = tl_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
      assert_eq( $ra['protocol_id'], $rb['protocol_id'], "round $round same protocol" );
      assert_eq( 5, pw_count( 'SELECT COUNT(*) FROM protocol' ), "round $round one new protocol" );
      assert_eq( 7, pw_count( 'SELECT COUNT(*) FROM autoflowReport' ), "round $round three new reports" );
    }
  } );
}

function test_pw_concurrent_saves_of_one_name_or_guid_with_different_keys_store_one_and_do_not_deadlock()
{
  pw_boot();
  pw_without_triggers( array( 'operationRecord', 'protocol' ), function () {
    foreach ( array( 'name' => array( array( 'protocol' => array( 'guid' => uuid() ) ), array( 'protocol' => array( 'guid' => uuid() ) ), 'DUPLICATE_NAME' ),
                     'guid' => array( array( 'protocol' => array( 'description' => 'x1' ) ), array( 'protocol' => array( 'description' => 'x2' ) ), 'DUPLICATE_GUID' ) ) as $what => $c )
    {
      for ( $round = 0; $round < 3; $round++ )
      {
        pw_seed();
        $a = pw_connect();
        $b = pw_connect();
        tl_async( $a, pw_save_sql( $a, 'alice', uuid(), pw_payload( $c[0] ) ) );
        tl_async( $b, pw_save_sql( $b, 'alice', uuid(), pw_payload( $c[1] ) ) );
        $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
        sort( $o );
        assert_eq( array( $c[2], 'SAVED' ), $o, "$what round $round" );
        assert_eq( 5, pw_count( 'SELECT COUNT(*) FROM protocol' ), "$what round $round one new protocol" );
        assert_eq( 7, pw_count( 'SELECT COUNT(*) FROM autoflowReport' ), "$what round $round only the winner's reports" );
      }
    }
  } );
}

function test_pw_inside_a_callers_transaction_the_save_and_delete_join_it()
{
  pw_seed();
  $db = pw_connect();
  $db->query( 'START TRANSACTION' );
  $key    = uuid();
  $before = pw_state();
  assert_eq( 'SAVED', pw_save( $db, 'alice', $key, pw_payload() )['outcome'], 'saved inside the transaction' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  assert_eq( 'DUPLICATE_NAME', pw_save( $db, 'alice', uuid(), pw_payload( array( 'protocol' => array( 'guid' => uuid() ) ) ) )['outcome'], 'a refusal does not end it' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'still open' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, pw_state(), 'a rollback by the caller restores everything, including the key' );

  $db->query( 'START TRANSACTION' );
  pw_arm( 'protocolPerson', 1 );
  assert_eq( 'DELETED', pw_delete( $db, 'aprofile', 'admin', uuid(), pw_rev( 'aprofile', 2 ), 2 )['outcome'], 'first delete' );
  assert_eq( 'WRITE_FAILED', pw_save( $db, 'alice', uuid(), pw_payload() )['outcome'], 'a failing save' );
  pw_disarm();
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  $db->query( 'COMMIT' );
  assert_eq( 0, pw_count( 'SELECT COUNT(*) FROM analysisprofile WHERE aprofileID = 2' ), 'the earlier delete is kept' );
  assert_eq( 4, pw_count( 'SELECT COUNT(*) FROM protocol' ), 'the failed save is undone' );
}

// Deletes

function pw_kinds()
{
  return array( 'protocol' => 1, 'aprofile' => 1 );
}

function test_pw_each_delete_removes_the_record_and_its_dependent_rows_and_nothing_else()
{
  foreach ( pw_kinds() as $kind => $id )
  {
    pw_seed();
    $db     = pw_connect();
    $before = pw_state();
    $rev    = pw_rev( $kind, $id );
    $row    = pw_delete( $db, $kind, 'alice', uuid(), $rev, $id );
    assert_eq( 'DELETED', $row['outcome'], "$kind outcome" );
    assert_eq( $id, (int) $row['target_id'], "$kind target" );
    assert_eq( $rev, (int) $row['revision'], "$kind revision is the one deleted" );
    $after    = pw_state();
    $expected = $before;
    if ( $kind === 'protocol' )
    {
      $expected['protocol']       = array_values( array_filter( $expected['protocol'], function ( $r ) { return (int) $r['protocolID'] !== 1; } ) );
      $expected['protocolPerson'] = array_values( array_filter( $expected['protocolPerson'], function ( $r ) { return (int) $r['protocolID'] !== 1; } ) );
    }
    else
    {
      $expected['analysisprofile']    = array_values( array_filter( $expected['analysisprofile'], function ( $r ) { return (int) $r['aprofileID'] !== 1; } ) );
      $expected['autoflowReport']     = array_values( array_filter( $expected['autoflowReport'], function ( $r ) { return (int) $r['aprofileID'] !== 1; } ) );
      $expected['autoflowReportItem'] = array_values( array_filter( $expected['autoflowReportItem'], function ( $r ) { return (int) $r['reportID'] > 2; } ) );
    }
    $rec = array_pop( $after['operationRecord'] );
    assert_eq( $expected, $after, "$kind: the record and its dependent rows are gone and every other row is unchanged" );
    assert_eq( "$kind.delete", $rec['kind'], "$kind operation kind" );
    assert_eq( 2, (int) $rec['actingPersonID'], "$kind operation actor" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$kind: no transaction left open" );
  }
}

function test_pw_the_legacy_deletes_remove_the_same_rows()
{
  pw_seed();
  $legacy = pw_connect( 'legacy' );
  assert_eq( 0, (int) pw_call( $legacy, 'delete_aprofile', 'alice', array( 1 ) )[0][0]['status'], 'legacy profile delete' );
  assert_eq( 0, (int) pw_call( $legacy, 'delete_protocol', 'alice', array( 1 ) )[0][0]['status'], 'legacy protocol delete' );
  $legacyState = pw_content( pw_state() );
  pw_seed();
  $db = pw_connect();
  assert_eq( 'DELETED', pw_delete( $db, 'aprofile', 'alice', uuid(), pw_rev( 'aprofile', 1 ), 1 )['outcome'], 'profile' );
  assert_eq( 'DELETED', pw_delete( $db, 'protocol', 'alice', uuid(), pw_rev( 'protocol', 1 ), 1 )['outcome'], 'protocol' );
  assert_eq( $legacyState, pw_content( pw_state() ), 'the same rows are left' );
}

function test_pw_a_stale_revision_is_refused_and_the_current_one_deletes()
{
  foreach ( array( 'protocol' => "UPDATE protocol SET description = 'changed elsewhere' WHERE protocolID = 1",
                   'aprofile' => 'UPDATE autoflowReportItem SET tolerance = 9 WHERE reportID = 1' ) as $kind => $change )
  {
    pw_seed();
    $db  = pw_connect();
    $old = pw_rev( $kind, 1 );
    $f   = pw_connect( 'fixture' );
    $f->query( $change );
    $f->close();
    assert_true( pw_rev( $kind, 1 ) > $old, "$kind: the change advanced the revision" );
    $before = pw_state();
    $row    = pw_delete( $db, $kind, 'alice', uuid(), $old, 1 );
    assert_eq( 'STALE_REVISION', $row['outcome'], "$kind stale" );
    assert_eq( null, $row['target_id'], "$kind no target on refusal" );
    assert_eq( $before, pw_state(), "$kind: a refused delete changed nothing and left no operation record" );
    assert_eq( 'DELETED', pw_delete( $db, $kind, 'alice', uuid(), pw_rev( $kind, 1 ), 1 )['outcome'], "$kind: the current revision deletes" );
  }
}

function test_pw_a_missing_record_is_not_found_for_an_administrator_and_not_permitted_for_others()
{
  pw_seed();
  $db     = pw_connect();
  $before = pw_state();
  foreach ( array( 'protocol', 'aprofile' ) as $kind )
  {
    assert_eq( 'NOT_FOUND', pw_delete( $db, $kind, 'admin', uuid(), 1, 999 )['outcome'], "$kind missing as admin" );
    assert_eq( 'NOT_PERMITTED', pw_delete( $db, $kind, 'alice', uuid(), 1, 999 )['outcome'], "$kind missing as another person" );
  }
  assert_eq( $before, pw_state(), 'nothing changed' );
}

function test_pw_an_unauthorized_caller_is_refused_for_existing_and_missing_ids_without_locking()
{
  pw_seed();
  $before = pw_state();
  $db     = pw_connect();
  $db->query( 'SET innodb_lock_wait_timeout = 2' );
  $b = pw_connect( 'fixture' );
  $b->query( 'START TRANSACTION' );
  $b->query( 'SELECT * FROM protocol WHERE protocolID = 1 FOR UPDATE' );
  $b->query( 'SELECT * FROM analysisprofile WHERE aprofileID = 1 FOR UPDATE' );
  foreach ( array( 'protocol', 'aprofile' ) as $kind )
    foreach ( array( 1, 999 ) as $target )
      assert_eq( 'NOT_PERMITTED', pw_delete( $db, $kind, 'carol', uuid(), 1, $target )['outcome'], "$kind $target as another person" );
  $b->query( 'COMMIT' );
  assert_eq( $before, pw_state(), 'nothing changed' );
}

function test_pw_a_protocol_named_by_a_gmp_run_is_in_use_and_nothing_changes()
{
  foreach ( array( 'a current run' => 2, 'a finished run' => 4 ) as $label => $id )
  {
    pw_seed();
    $db     = pw_connect();
    $before = pw_state();
    $row    = pw_delete( $db, 'protocol', 'alice', uuid(), pw_rev( 'protocol', $id ), $id );
    assert_eq( 'IN_USE', $row['outcome'], $label );
    assert_eq( $before, pw_state(), "$label: nothing changed, no operation record" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$label: no transaction left open" );
  }
  pw_seed();
  $db = pw_connect();
  $f  = pw_connect( 'fixture' );
  $f->query( 'DELETE FROM autoflow' );
  $f->close();
  assert_eq( 'DELETED', pw_delete( $db, 'protocol', 'alice', uuid(), pw_rev( 'protocol', 2 ), 2 )['outcome'], 'deletable once the run is gone' );
}

function test_pw_an_analysis_profile_named_by_a_gmp_table_is_in_use_and_nothing_changes()
{
  $cases = array(
    'autoflow'                => array( 3, '' ),
    'autoflowHistory'         => array( 4, '' ),
    'autoflowAnalysis'        => array( 1, "INSERT INTO autoflowAnalysis ( tripleName, filename, aprofileGUID, invID, autoflowID ) VALUES ( '1A', 'f', '" . pw_guid( 1 ) . "', 1, 1 )" ),
    'autoflowAnalysisHistory' => array( 1, "INSERT INTO autoflowAnalysisHistory ( requestID, tripleName, filename, aprofileGUID, invID, autoflowID ) VALUES ( 1, '1A', 'f', '" . pw_guid( 1 ) . "', 1, 1 )" ),
  );
  foreach ( $cases as $table => $c )
  {
    pw_seed();
    $f = pw_connect( 'fixture' );
    if ( $c[1] !== '' )
      $f->query( $c[1] );
    $f->close();
    $db     = pw_connect();
    $before = pw_state();
    $row    = pw_delete( $db, 'aprofile', $c[0] === 3 ? 'admin' : ( $c[0] === 4 ? 'carol' : 'alice' ), uuid(), pw_rev( 'aprofile', $c[0] ), $c[0] );
    assert_eq( 'IN_USE', $row['outcome'], "named in $table" );
    assert_eq( $before, pw_state(), "$table: nothing changed, no operation record" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$table: no transaction left open" );
  }
  pw_seed();
  $db = pw_connect();
  assert_eq( 'DELETED', pw_delete( $db, 'aprofile', 'alice', uuid(), pw_rev( 'aprofile', 1 ), 1 )['outcome'], 'a profile no run names is deleted' );
}

function test_pw_a_repeated_delete_returns_the_original_result_and_keys_conflict()
{
  foreach ( pw_kinds() as $kind => $id )
  {
    pw_seed();
    $db    = pw_connect();
    $key   = uuid();
    $rev   = pw_rev( $kind, $id );
    $first = pw_delete( $db, $kind, 'alice', $key, $rev, $id );
    assert_eq( 'DELETED', $first['outcome'], "$kind first" );
    $state = pw_state();
    $again = pw_delete( $db, $kind, 'alice', $key, $rev, $id );
    assert_eq( 'REPLAYED', $again['outcome'], "$kind replay" );
    assert_eq( array( $first['target_id'], $first['revision'] ), array( $again['target_id'], $again['revision'] ), "$kind same identity and revision" );
    assert_eq( $state, pw_state(), "$kind: the replay changed nothing" );
    assert_eq( 'KEY_CONFLICT', pw_delete( $db, $kind, 'alice', $key, $rev + 1, $id )['outcome'], "$kind another revision" );
    assert_eq( 'KEY_CONFLICT', pw_delete( $db, $kind, 'alice', $key, $rev, 3 )['outcome'], "$kind another record" );
    assert_eq( 'KEY_CONFLICT', pw_delete( $db, $kind, 'admin', $key, $rev, $id )['outcome'], "$kind another person" );
    assert_eq( 'KEY_CONFLICT', pw_delete( $db, $kind === 'protocol' ? 'aprofile' : 'protocol', 'alice', $key, $rev, $id )['outcome'], "$kind another kind" );
    assert_eq( 'NOT_PERMITTED', pw_delete( $db, $kind, 'alice', $key, $rev, $id, 1, 'wrong' )['outcome'], "$kind a wrong password gets no result" );
    assert_eq( $state, pw_state(), "$kind: conflicts changed nothing" );
  }
}

function pw_legacy_class( $status )
{
  if ( $status === 0 )
    return 'DELETED';
  if ( in_array( $status, array( 301, 526 ), true ) )
    return 'NOT_FOUND';
  return 'NOT_PERMITTED';
}

function test_pw_delete_permissions_equal_the_legacy_procedures()
{
  $targets = array( 'protocol' => array( 1, 2, 3, 4, 999 ), 'aprofile' => array( 1, 2, 3, 4, 999 ) );
  $cases   = 0;
  $classes = array();
  foreach ( $targets as $kind => $ids )
    foreach ( $ids as $id )
      foreach ( array( 'alice', 'carol', 'admin', 'zero', 'alice-bad-password' ) as $person )
      {
        $actor = $person === 'alice-bad-password' ? 'alice' : $person;
        $pw    = $person === 'alice-bad-password' ? 'wrong' : null;
        $p     = pw_people()[ $actor ];

        pw_seed();
        $legacy = pw_connect( 'legacy' );
        $sets   = multi( $legacy, "CALL delete_$kind(" . sql_literal( $legacy, $p[0] ) . ', ' . sql_literal( $legacy, $pw ?? $p[1] ) . ", $id)" );
        $expect = pw_legacy_class( (int) $sets[0][0]['status'] );
        $legacy->close();

        pw_seed();
        $db  = pw_connect();
        $rev = $id === 999 ? 1 : pw_rev( $kind, $id );
        $row = pw_delete( $db, $kind, $actor, uuid(), $rev, $id, 1, $pw );
        // Only an administrator is told that a record does not exist; the legacy check tells every caller
        if ( $id === 999 && $actor !== 'admin' && $expect === 'NOT_FOUND' )
          $expect = 'NOT_PERMITTED';
        // The legacy procedure has no use check; the desktop refuses a protocol a GMP run names
        if ( $kind === 'protocol' && $expect === 'DELETED' && in_array( $id, array( 2, 4 ), true ) )
          $expect = 'IN_USE';
        // The profile delete refuses a profile a GMP run names, as the protocol delete does
        if ( $kind === 'aprofile' && $expect === 'DELETED' && in_array( $id, array( 3, 4 ), true ) )
          $expect = 'IN_USE';
        assert_eq( $expect, $row['outcome'], "$kind $id as $person" );
        $classes[ $expect ] = true;
        $cases++;
        $db->close();
      }
  assert_eq( 50, $cases, 'the whole matrix ran' );
  foreach ( array( 'DELETED', 'IN_USE', 'NOT_FOUND', 'NOT_PERMITTED' ) as $c )
    assert_true( isset( $classes[ $c ] ), "the matrix holds a $c case" );
}

function test_pw_invalid_delete_requests_are_refused_without_a_write()
{
  pw_seed();
  $db     = pw_connect();
  $before = pw_state();
  $rev    = pw_rev( 'protocol', 1 );
  assert_eq( 'INVALID_PAYLOAD', pw_delete( $db, 'protocol', 'alice', 'not-a-guid', $rev, 1 )['outcome'], 'bad key' );
  assert_eq( 'INVALID_PAYLOAD', pw_delete( $db, 'protocol', 'alice', null, $rev, 1 )['outcome'], 'no key' );
  assert_eq( 'INVALID_PAYLOAD', pw_delete( $db, 'protocol', 'alice', uuid(), null, 1 )['outcome'], 'no revision' );
  assert_eq( 'INVALID_PAYLOAD', pw_delete( $db, 'aprofile', 'alice', uuid(), $rev, 0 )['outcome'], 'zero ID' );
  assert_eq( 'INVALID_PAYLOAD', pw_delete( $db, 'aprofile', 'alice', uuid(), $rev, null )['outcome'], 'no ID' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', pw_delete( $db, 'protocol', 'alice', uuid(), $rev, 1, 2 )['outcome'], 'contract version 2' );
  assert_eq( $before, pw_state(), 'nothing changed' );
  assert_eq( 0, count( pw_obs( "tbl <> 'operationRecord'" ) ), 'no write to any record table' );
}

function pw_delete_failure_points()
{
  return array(
    'protocol' => array( array( 'operationRecord', 1 ), array( 'protocolPerson', 1 ), array( 'protocol', 1 ), array( 'operationRecord', 2 ) ),
    'aprofile' => array( array( 'operationRecord', 1 ), array( 'autoflowReportItem', 1 ), array( 'autoflowReportItem', 2 ), array( 'autoflowReportItem', 3 ),
                         array( 'autoflowReport', 1 ), array( 'autoflowReport', 2 ), array( 'analysisprofile', 1 ), array( 'operationRecord', 2 ) ),
  );
}

function test_pw_a_failure_at_every_delete_write_leaves_the_complete_previous_state()
{
  foreach ( pw_delete_failure_points() as $kind => $points )
    foreach ( $points as $pt )
    {
      list( $tbl, $n ) = $pt;
      pw_seed();
      $db     = pw_connect();
      $rev    = pw_rev( $kind, 1 );
      $before = pw_state();
      pw_arm( $tbl, $n );
      $row = pw_delete( $db, $kind, 'alice', uuid(), $rev, 1 );
      assert_eq( 'WRITE_FAILED', $row['outcome'], "$kind failing write $n on $tbl" );
      assert_eq( null, $row['target_id'], "$kind $tbl#$n no identity" );
      assert_eq( $before, pw_state(), "$kind $tbl#$n: the complete previous state, no operation record" );
      assert_true( count( pw_obs( "tbl = '$tbl'" ) ) >= $n, "$kind $tbl#$n: the observation log shows the writes that happened" );
      assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$kind $tbl#$n: no transaction left open" );
      pw_disarm();
      assert_eq( 'DELETED', pw_delete( $db, $kind, 'alice', uuid(), $rev, 1 )['outcome'], "$kind $tbl#$n: a clean retry deletes" );
    }
}

function test_pw_a_run_added_while_a_protocol_is_being_deleted_makes_it_in_use()
{
  pw_seed();
  $a   = pw_connect();
  $f   = pw_connect( 'fixture' );
  $rev = pw_rev( 'protocol', 1 );
  $f->query( 'START TRANSACTION' );
  $f->query( "INSERT INTO autoflow ( protName ) VALUES ( 'proto-1' )" );
  tl_async( $a, pw_delete_sql( $a, 'protocol', 'alice', uuid(), $rev, 1 ) );
  assert_true( pw_wait_lock() >= 1, 'the delete waits for the run being added' );
  $f->query( 'COMMIT' );
  $row = tl_reap( $a )[0];
  assert_eq( 'IN_USE', $row['outcome'], 'the delete sees the committed run' );
  assert_eq( 1, pw_count( 'SELECT COUNT(*) FROM protocol WHERE protocolID = 1' ), 'the protocol is kept' );
}

function test_pw_a_delete_racing_an_edit_from_one_revision_has_one_winner()
{
  pw_without_claim_trigger( function () {
    foreach ( array( 'protocol' => "UPDATE protocol SET description = 'edited' WHERE protocolID = 1",
                     'aprofile' => 'UPDATE autoflowReportItem SET tolerance = 9 WHERE reportID = 1' ) as $kind => $edit )
    {
      pw_seed();
      $a   = pw_connect();
      $f   = pw_connect( 'fixture' );
      $rev = pw_rev( $kind, 1 );
      $f->query( 'START TRANSACTION' );
      $f->query( $edit );
      tl_async( $a, pw_delete_sql( $a, $kind, 'alice', uuid(), $rev, 1 ) );
      assert_true( pw_wait_lock() >= 1, "$kind: the delete waits for the edit" );
      $f->query( 'COMMIT' );
      assert_eq( 'STALE_REVISION', tl_reap( $a )[0]['outcome'], "$kind: the delete sees the edit and refuses" );
    }
  } );
}

function test_pw_concurrent_identical_deletes_delete_once_and_different_keys_delete_once()
{
  pw_without_claim_trigger( function () {
    foreach ( pw_kinds() as $kind => $id )
    {
      pw_seed();
      $a   = pw_connect();
      $b   = pw_connect();
      $sql = pw_delete_sql( $a, $kind, 'alice', uuid(), pw_rev( $kind, $id ), $id );
      tl_async( $a, $sql );
      tl_async( $b, $sql );
      $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
      sort( $o );
      assert_eq( array( 'DELETED', 'REPLAYED' ), $o, "$kind same key" );

      pw_seed();
      $rev = pw_rev( $kind, $id );
      tl_async( $a, pw_delete_sql( $a, $kind, 'alice', uuid(), $rev, $id ) );
      tl_async( $b, pw_delete_sql( $b, $kind, 'alice', uuid(), $rev, $id ) );
      $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
      sort( $o );
      assert_eq( 'DELETED', $o[0], "$kind: one deletes" );
      assert_true( in_array( $o[1], array( 'NOT_FOUND', 'NOT_PERMITTED' ), true ), "$kind: the other finds it gone ({$o[1]})" );
    }
  } );
}

function test_pw_every_delete_write_is_attributed_to_the_verified_person()
{
  pw_seed();
  $db = pw_connect();
  assert_eq( 'DELETED', pw_delete( $db, 'aprofile', 'admin', uuid(), pw_rev( 'aprofile', 1 ), 1 )['outcome'], 'admin deletes alice\'s profile' );
  $rows = pw_obs();
  assert_true( count( $rows ) >= 5, 'writes were observed' );
  foreach ( $rows as $r )
    assert_eq( 4, (int) $r['actor'], "{$r['tbl']} {$r['op']} attributed to the admin" );
}
