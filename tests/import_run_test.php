<?php
// Atomic replace of a run's data for a re-import (replace_run_data_in_import, import_run_capabilities).
// Run with: php tests/run.php test_ir_
//
// The tests use their own database, loaded from this checkout plus tests/fixtures/import_run_hooks.sql
// (failure injection, test only), and three logins: the application account (EXECUTE on the import
// allowlist only), an independent reader (SELECT only) and a fixture account. Every assertion on durable
// state reads through the reader. Account and database names are unique to this file.

function ir_name()
{
  return cfg( 'db' ) . '_ir';
}

function ir_logins()
{
  return array( 'app'     => array( 'us3t_ir_app',     'ir-app-pw' ),
                'reader'  => array( 'us3t_ir_reader',  'ir-reader-pw' ),
                'fixture' => array( 'us3t_ir_fixture', 'ir-fixture-pw' ) );
}

function ir_allowlist()
{
  return array( 'validate_user', 'import_run_capabilities', 'replace_run_data_in_import', 'get_run_revision', 'new_rawData',
                'upload_aucData', 'new_cell_experiment', 'new_experiment_solution' );
}

function ir_connect( $who = 'app' )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), ir_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = ir_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, ir_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

function ir_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
  );
}

function ir_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = ir_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/import_run_hooks.sql' );

  $root = ir_connect( 'root' );
  foreach ( ir_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
  foreach ( ir_logins() as $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . ir_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . ir_logins()['fixture'][0] . "'@'%'" );
  foreach ( ir_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . ir_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . ir_name() . '`' );
    foreach ( ir_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

// Run 10 (Alice): two triples with edits, a model with noise and modelrecs, a report, a cell and a solution
// link. Run 11 (Alice) has a smaller set of the same and must never change. Run 12 belongs to Carol.
function ir_seed()
{
  ir_boot();
  // A failed test can leave its importer connection open inside a transaction; end those first
  $root = ir_connect( 'root' );
  foreach ( q( $root, "SELECT id FROM information_schema.processlist WHERE user = '" . ir_logins()['app'][0] . "'" ) as $r )
    $root->query( 'KILL CONNECTION ' . (int) $r['id'] );
  $root->close();
  $f = ir_connect( 'fixture' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'pcsa_modelrecs', 'noise', 'modelPerson', 'model', 'documentLink', 'reportDocument', 'reportTriple',
                   'reportPerson', 'report', 'editedData', 'rawData', 'cell', 'experimentSolutionChannel',
                   'experimentPerson', 'experiment', 'solutionPerson', 'solution', 'channel', 'operationRecord', 'ir_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );

  $f->query( "INSERT INTO channel ( channelID, channelGUID ) VALUES ( 1, '00000000-0000-4000-8000-000000110001' )" );
  $f->query( "INSERT INTO solution ( solutionID, solutionGUID, description )
              VALUES ( 1, '00000000-0000-4000-8000-000000120001', 's1' ), ( 2, '00000000-0000-4000-8000-000000120002', 's2' )" );
  $f->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 1, 2 ), ( 2, 2 )' );
  $f->query( "INSERT INTO experiment ( experimentID, runID, instrumentID, dateBegin )
              VALUES ( 10, 'run-ten', 1, '2026-01-01' ), ( 11, 'run-eleven', 1, '2026-01-02' ),
                     ( 12, 'run-twelve', 1, '2026-01-03' )" );
  $f->query( 'INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( 10, 2 ), ( 11, 2 ), ( 12, 3 )' );
  $f->query( "INSERT INTO rawData ( rawDataID, rawDataGUID, label, filename, data, experimentID, solutionID, channelID )
              VALUES ( 101, '00000000-0000-4000-8000-0000000a0101', 'old', 'run-ten.RA.1.A.280.auc', 'AAAA', 10, 1, 1 ),
                     ( 102, '00000000-0000-4000-8000-0000000a0102', 'old', 'run-ten.RA.1.B.280.auc', 'BBBB', 10, 1, 1 ),
                     ( 111, '00000000-0000-4000-8000-0000000a0111', 'other', 'run-eleven.RA.1.A.280.auc', 'CCCC', 11, 1, 1 ),
                     ( 121, '00000000-0000-4000-8000-0000000a0121', 'carol', 'run-twelve.RA.1.A.280.auc', 'DDDD', 12, 1, 1 )" );
  $f->query( "INSERT INTO editedData ( editedDataID, rawDataID, editGUID, label, data, filename )
              VALUES ( 201, 101, '00000000-0000-4000-8000-0000000b0201', 'e', 'EEEE', 'e201.xml' ),
                     ( 202, 102, '00000000-0000-4000-8000-0000000b0202', 'e', 'FFFF', 'e202.xml' ),
                     ( 211, 111, '00000000-0000-4000-8000-0000000b0211', 'e', 'GGGG', 'e211.xml' )" );
  $f->query( "INSERT INTO model ( modelID, editedDataID, modelGUID, description, xml )
              VALUES ( 301, 201, '00000000-0000-4000-8000-0000000c0301', 'm', '<m/>' ),
                     ( 311, 211, '00000000-0000-4000-8000-0000000c0311', 'm', '<m/>' )" );
  $f->query( 'INSERT INTO modelPerson ( modelID, personID ) VALUES ( 301, 2 ), ( 311, 2 )' );
  $f->query( "INSERT INTO noise ( noiseID, noiseGUID, editedDataID, modelID, xml )
              VALUES ( 401, '00000000-0000-4000-8000-0000000d0401', 201, 301, '<n/>' ),
                     ( 411, '00000000-0000-4000-8000-0000000d0411', 211, 311, '<n/>' )" );
  $f->query( "INSERT INTO pcsa_modelrecs ( mrecsID, editedDataID, modelID, mrecsGUID, description )
              VALUES ( 501, 201, 301, '00000000-0000-4000-8000-0000000e0501', 'r' ),
                     ( 511, 211, 311, '00000000-0000-4000-8000-0000000e0511', 'r' )" );
  $f->query( "INSERT INTO report ( reportID, reportGUID, experimentID, runID, title )
              VALUES ( 601, '00000000-0000-4000-8000-0000000f0601', 10, 'run-ten', 't' ),
                     ( 611, '00000000-0000-4000-8000-0000000f0611', 11, 'run-eleven', 't' )" );
  $f->query( "INSERT INTO reportTriple ( reportTripleID, reportTripleGUID, reportID, triple )
              VALUES ( 701, '00000000-0000-4000-8000-0000000f0701', 601, '1 / A / 280' ),
                     ( 711, '00000000-0000-4000-8000-0000000f0711', 611, '1 / A / 280' )" );
  $f->query( "INSERT INTO cell ( cellID, cellGUID, name, holeNumber, experimentID )
              VALUES ( 801, '00000000-0000-4000-8000-000000100801', '1', 0, 10 ),
                     ( 802, '00000000-0000-4000-8000-000000100802', '2', 1, 10 ),
                     ( 811, '00000000-0000-4000-8000-000000100811', '1', 0, 11 )" );
  $f->query( 'INSERT INTO experimentSolutionChannel ( experimentID, solutionID, channelID )
              VALUES ( 10, 1, 1 ), ( 10, 2, 1 ), ( 11, 1, 1 ), ( 12, 1, 1 )' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->close();
}

// What the reader sees of one run: row counts of every table the replace touches and a digest of the blobs.
function ir_state( $exp )
{
  $r   = ir_connect( 'reader' );
  $raw = "SELECT rawDataID FROM rawData WHERE experimentID = $exp";
  $edt = "SELECT editedDataID FROM editedData WHERE rawDataID IN ($raw)";
  $rep = "SELECT reportID FROM report WHERE experimentID = $exp";
  $s   = array(
    'experiment' => q1( $r, "SELECT COUNT(*) FROM experiment WHERE experimentID = $exp" ),
    'person'     => q1( $r, "SELECT COUNT(*) FROM experimentPerson WHERE experimentID = $exp" ),
    'raw'        => q1( $r, "SELECT COUNT(*) FROM rawData WHERE experimentID = $exp" ),
    'edit'       => q1( $r, "SELECT COUNT(*) FROM editedData WHERE editedDataID IN ($edt)" ),
    'model'      => q1( $r, "SELECT COUNT(*) FROM model WHERE editedDataID IN ($edt)" ),
    'modelPerson' => q1( $r, "SELECT COUNT(*) FROM modelPerson WHERE modelID IN ( SELECT modelID FROM model WHERE editedDataID IN ($edt) )" ),
    'noise'      => q1( $r, "SELECT COUNT(*) FROM noise WHERE editedDataID IN ($edt)" ),
    'mrecs'      => q1( $r, "SELECT COUNT(*) FROM pcsa_modelrecs WHERE editedDataID IN ($edt)" ),
    'report'     => q1( $r, "SELECT COUNT(*) FROM report WHERE experimentID = $exp" ),
    'reportTriple' => q1( $r, "SELECT COUNT(*) FROM reportTriple WHERE reportID IN ($rep)" ),
    'cell'       => q1( $r, "SELECT COUNT(*) FROM cell WHERE experimentID = $exp" ),
    'link'       => q1( $r, "SELECT COUNT(*) FROM experimentSolutionChannel WHERE experimentID = $exp" ),
    'blobs'      => q1( $r, "SELECT COALESCE( MD5( GROUP_CONCAT( MD5( data ) ORDER BY rawDataID ) ), '-' )
                             FROM rawData WHERE experimentID = $exp" ),
  );
  $r->close();
  return $s;
}

function ir_empty_state()
{
  return array( 'experiment' => 1, 'person' => 1, 'raw' => 0, 'edit' => 0, 'model' => 0, 'modelPerson' => 0, 'noise' => 0,
                'mrecs' => 0, 'report' => 0, 'reportTriple' => 0, 'cell' => 0, 'link' => 0, 'blobs' => '-' );
}

function ir_call( $db, $proc, $who, $args = array() )
{
  $p   = ir_people()[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

function ir_replace( $db, $who, $exp, $expected = null, $contract = 1 )
{
  return ir_call( $db, 'replace_run_data_in_import', $who, array( $contract, $exp, $expected ) )[0][0];
}

// The importer's own writes: the raw row and its blob, the cell and the solution link, through the same
// procedures the desktop calls.
function ir_write_new( $db, $who, $exp, $n = 1 )
{
  for ( $i = 1; $i <= $n; $i++ )
  {
    $guid = sprintf( '00000000-0000-4000-8000-0000000a%04d', 900 + $i );
    $set  = ir_call( $db, 'new_rawData', $who, array( $guid, 'new', "run.RA.1.$i.280.auc", '', $exp, 1, 1 ) );
    if ( (int) $set[0][0]['status'] !== 0 )
      return (int) $set[0][0]['status'];
    $id   = (int) q1( $db, 'SELECT LAST_INSERT_ID()' );
    $blob = "NEW$i";
    $set  = ir_call( $db, 'upload_aucData', $who, array( $id, $blob, md5( $blob ) ) );
    if ( (int) $set[0][0]['status'] !== 0 )
      return (int) $set[0][0]['status'];
  }
  $set = ir_call( $db, 'new_cell_experiment', $who, array( uuid(), '1', 0, 1, $exp ) );
  if ( (int) $set[0][0]['status'] !== 0 )
    return (int) $set[0][0]['status'];
  $set = ir_call( $db, 'new_experiment_solution', $who, array( $exp, 1, 1 ) );
  return (int) $set[0][0]['status'];
}

function ir_arm( $tbl, $n )
{
  $f = ir_connect( 'fixture' );
  $f->query( "INSERT INTO ir_fail ( tbl, n ) VALUES ( '$tbl', $n )" );
  $f->close();
}

// ---------------------------------------------------------------------------------------------

function test_ir_capabilities_name_the_operation()
{
  ir_seed();
  $db   = ir_connect();
  $rows = ir_call( $db, 'import_run_capabilities', 'alice' )[0];
  assert_eq( 1, count( $rows ), 'one pair' );
  assert_eq( 'OK', $rows[0]['outcome'] );
  assert_eq( 'replace_run_data_in_import', $rows[0]['operation'] );
  assert_eq( 1, (int) $rows[0]['contract_version'] );

  $p   = ir_people()['alice'];
  $bad = multi( $db, 'CALL import_run_capabilities( ' . sql_literal( $db, $p[0] ) . ", 'wrong' )" )[0][0];
  assert_eq( 'NOT_PERMITTED', $bad['outcome'], 'bad password' );
}

function test_ir_refused_outside_a_transaction_and_nothing_is_removed()
{
  ir_seed();
  $before = ir_state( 10 );
  $db     = ir_connect();
  $row    = ir_replace( $db, 'alice', 10 );
  assert_eq( 'TRANSACTION_REQUIRED', $row['outcome'] );
  assert_eq( $before, ir_state( 10 ), 'run 10 unchanged' );
}

function test_ir_replace_removes_the_run_data_and_keeps_the_run()
{
  ir_seed();
  $other = ir_state( 11 );
  $db    = ir_connect();
  $db->query( 'START TRANSACTION' );
  $row = ir_replace( $db, 'alice', 10 );
  assert_eq( 'REPLACED', $row['outcome'] );
  assert_eq( 10, (int) $row['experiment_id'] );
  assert_eq( 2, (int) $row['raw_removed'], 'raw rows counted' );
  assert_eq( 2, (int) $row['edits_removed'], 'edits counted' );
  $db->query( 'COMMIT' );

  assert_eq( ir_empty_state(), ir_state( 10 ), 'everything under the run is gone, the run stays' );
  assert_eq( $other, ir_state( 11 ), 'another run is untouched' );
  assert_eq( 1, (int) q1( ir_connect( 'reader' ), "SELECT COUNT(*) FROM experiment WHERE experimentID = 10 AND runID = 'run-ten'" ), 'same experimentID and run ID' );
}

function test_ir_caller_rollback_restores_the_whole_run()
{
  ir_seed();
  $before = ir_state( 10 );
  $db     = ir_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'REPLACED', ir_replace( $db, 'alice', 10 )['outcome'] );
  assert_eq( 0, ir_write_new( $db, 'alice', 10, 2 ), 'new rows written' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ir_state( 10 ), 'a rolled back re-import leaves the previous run, blobs included' );
}

function test_ir_commit_replaces_the_old_rows_with_the_new_ones()
{
  ir_seed();
  $db = ir_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'REPLACED', ir_replace( $db, 'alice', 10 )['outcome'] );
  assert_eq( 0, ir_write_new( $db, 'alice', 10, 2 ) );
  $db->query( 'COMMIT' );
  $s = ir_state( 10 );
  assert_eq( 2, (int) $s['raw'], 'new raw rows' );
  assert_eq( 1, (int) $s['cell'], 'new cell' );
  assert_eq( 1, (int) $s['link'], 'new solution link' );
  assert_eq( 0, (int) $s['edit'] + (int) $s['model'] + (int) $s['noise'] + (int) $s['report'], 'old analysis is gone' );
  $r = ir_connect( 'reader' );
  assert_eq( 'NEW1', q1( $r, "SELECT data FROM rawData WHERE experimentID = 10 AND filename LIKE '%.1.280.auc'" ) );
}

function test_ir_a_failure_midway_through_the_new_writes_keeps_the_previous_run()
{
  ir_seed();
  $before = ir_state( 10 );
  ir_arm( 'rawData', 2 );          // the second new raw row fails
  $db = ir_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'REPLACED', ir_replace( $db, 'alice', 10 )['outcome'] );
  $failed = false;
  try
  {
    ir_write_new( $db, 'alice', 10, 2 );
  }
  catch ( mysqli_sql_exception $e )
  {
    $failed = true;
    assert_true( strpos( $e->getMessage(), 'ir injected failure' ) !== false, 'the injected failure: ' . $e->getMessage() );
  }
  assert_true( $failed, 'the write failed' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ir_state( 10 ), 'the previous run is intact' );
}

function test_ir_a_failure_inside_the_replace_is_undone_to_its_savepoint()
{
  ir_seed();
  $before = ir_state( 10 );
  ir_arm( 'cell', 2 );             // the last statement of the replace fails on the second cell
  $db = ir_connect( 'fixture' );
  $db->query( 'START TRANSACTION' );
  $row = ir_replace( $db, 'alice', 10 );
  assert_eq( 'WRITE_FAILED', $row['outcome'] );
  assert_true( strpos( (string) q1( $db, 'SELECT @US3_LAST_ERROR' ), 'ir injected failure' ) !== false, 'the reason is left in the session' );
  // The deletes before the failure are already undone while the caller's transaction is still open
  assert_eq( 2, (int) q1( $db, 'SELECT COUNT(*) FROM rawData WHERE experimentID = 10' ), 'raw rows back inside the transaction' );
  assert_eq( 2, (int) q1( $db, 'SELECT COUNT(*) FROM cell WHERE experimentID = 10' ), 'cells back inside the transaction' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ir_state( 10 ), 'previous run intact' );
}

function test_ir_a_failure_inside_the_replace_does_not_end_the_caller_transaction()
{
  ir_seed();
  ir_arm( 'noise', 1 );
  $db = ir_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'WRITE_FAILED', ir_replace( $db, 'alice', 10 )['outcome'] );
  // The caller can still do other work in the transaction, such as replacing the run once the fault is gone
  $f = ir_connect( 'fixture' );
  $f->query( 'DELETE FROM ir_fail' );
  assert_eq( 'REPLACED', ir_replace( $db, 'alice', 10 )['outcome'], 'a retry in the same transaction succeeds' );
  $db->query( 'COMMIT' );
  assert_eq( ir_empty_state(), ir_state( 10 ) );
}

function test_ir_permission_follows_delete_rawdata()
{
  ir_seed();
  $before = ir_state( 10 );
  $db     = ir_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'NOT_PERMITTED', ir_replace( $db, 'carol', 10 )['outcome'], 'another analyst' );
  $p   = ir_people()['alice'];
  $bad = multi( $db, 'CALL replace_run_data_in_import( ' . sql_literal( $db, $p[0] ) . ", 'wrong', 1, 10, NULL )" )[0][0];
  assert_eq( 'NOT_PERMITTED', $bad['outcome'], 'bad password' );
  assert_eq( 'NOT_FOUND', ir_replace( $db, 'alice', 999 )['outcome'], 'no such run' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', ir_replace( $db, 'alice', 10, null, 2 )['outcome'], 'unknown contract' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ir_state( 10 ), 'nothing removed by a refusal' );

  $db->query( 'START TRANSACTION' );
  assert_eq( 'REPLACED', ir_replace( $db, 'admin', 12 )['outcome'], 'an administrator may replace any run' );
  $db->query( 'ROLLBACK' );
}

function test_ir_a_stale_revision_is_refused_and_a_current_one_is_accepted()
{
  ir_seed();
  $before = ir_state( 10 );
  $r      = ir_connect( 'reader' );
  $rev    = (int) q1( $r, 'SELECT rowVersion FROM experiment WHERE experimentID = 10' );
  $db     = ir_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'STALE_REVISION', ir_replace( $db, 'alice', 10, $rev - 1 )['outcome'], 'an older revision' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ir_state( 10 ), 'a stale request removes nothing' );

  $db->query( 'START TRANSACTION' );
  $row = ir_replace( $db, 'alice', 10, $rev );
  assert_eq( 'REPLACED', $row['outcome'], 'the current revision' );
  assert_true( (int) $row['revision'] >= $rev, 'a revision is returned' );
  $db->query( 'ROLLBACK' );
}

function ir_run_revision( $db, $who, $exp )
{
  return ir_call( $db, 'get_run_revision', $who, array( $exp ) )[0][0];
}

function test_ir_get_run_revision_follows_the_experiment_permission()
{
  ir_seed();
  $db  = ir_connect();
  $r   = ir_connect( 'reader' );
  $rev = (int) q1( $r, 'SELECT rowVersion FROM experiment WHERE experimentID = 10' );
  $row = ir_run_revision( $db, 'alice', 10 );
  assert_eq( 'OK', $row['outcome'], 'the owner' );
  assert_eq( $rev, (int) $row['revision'], 'the stored revision' );
  assert_eq( 'OK', ir_run_revision( $db, 'admin', 12 )['outcome'], 'an administrator reads any run' );
  assert_eq( 'NOT_PERMITTED', ir_run_revision( $db, 'carol', 10 )['outcome'], 'another analyst' );
  assert_eq( 'NOT_FOUND', ir_run_revision( $db, 'alice', 999 )['outcome'], 'no such run' );
  $p   = ir_people()['alice'];
  $bad = multi( $db, 'CALL get_run_revision( ' . sql_literal( $db, $p[0] ) . ", 'wrong', 10 )" )[0][0];
  assert_eq( 'NOT_PERMITTED', $bad['outcome'], 'bad password' );
  assert_true( $bad['revision'] === null, 'no revision for a refusal' );
}

function test_ir_the_revision_read_round_trips_through_replace()
{
  ir_seed();
  $db  = ir_connect();
  $f   = ir_connect( 'fixture' );
  $rev = (int) ir_run_revision( $db, 'alice', 10 )['revision'];
  $f->query( "UPDATE experiment SET comment = 'changed' WHERE experimentID = 10" );
  $new = (int) ir_run_revision( $db, 'alice', 10 )['revision'];
  assert_true( $new > $rev, 'a change moves the revision' );

  $db->query( 'START TRANSACTION' );
  assert_eq( 'STALE_REVISION', ir_replace( $db, 'alice', 10, $rev )['outcome'], 'the revision read before the change is stale' );
  $db->query( 'ROLLBACK' );
  $db->query( 'START TRANSACTION' );
  assert_eq( 'REPLACED', ir_replace( $db, 'alice', 10, $new )['outcome'], 'the revision read now is accepted' );
  $db->query( 'ROLLBACK' );
}

function test_ir_a_second_importer_waits_for_the_first_and_loses_nothing()
{
  ir_seed();
  $a = ir_connect();
  $a->query( 'START TRANSACTION' );
  assert_eq( 'REPLACED', ir_replace( $a, 'alice', 10 )['outcome'] );

  $b = ir_connect();
  $b->query( 'SET SESSION innodb_lock_wait_timeout = 1' );
  $b->query( 'START TRANSACTION' );
  $row = ir_replace( $b, 'alice', 10 );
  assert_eq( 'WRITE_FAILED', $row['outcome'], 'the second importer cannot take the run while the first holds it' );
  $b->query( 'ROLLBACK' );

  $a->query( 'ROLLBACK' );
  assert_eq( 2, ir_state( 10 )['raw'], 'the first importer rolled back and the run is whole' );
}
