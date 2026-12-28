<?php
require_once __DIR__ . '/save_lib.php';
// Atomic save of a model and a noise file, and the atomic delete of both. Run: php tests/run.php mw_
// Uses its own database (tests/fixtures/model_hooks.sql); assertions on stored state read through a SELECT-only login.
// The legacy new_model, update_model, new_noise, update_noise, delete_model and delete_noise are the oracle.

function mw_name()
{
  return cfg( 'db' ) . '_mw';
}

function mw_logins()
{
  return array( 'app'     => array( 'us3t_mw_app',     'mw-app-pw' ),
                'reader'  => array( 'us3t_mw_reader',  'mw-reader-pw' ),
                'fixture' => array( 'us3t_mw_fixture', 'mw-fixture-pw' ),
                'legacy'  => array( 'us3t_mw_legacy',  'mw-legacy-pw' ) );
}

function mw_allowlist()
{
  return array( 'model_save_capabilities', 'save_model', 'save_noise', 'get_model_revision', 'get_noise_revision',
                'delete_atomic_capabilities', 'delete_model_atomic', 'delete_noise_atomic' );
}

function mw_connect( $who = 'app', $name = null )
{
  return tl_connect( 'mw', $who, $name );
}

function mw_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
  );
}

function mw_insert_people( $root )
{
  tl_insert_people( 'mw', $root );
}

function mw_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = mw_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/model_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  mw_insert_people( $root );
  foreach ( mw_logins() as $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . mw_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . mw_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . mw_logins()['legacy'][0] . "'@'%'" );
  foreach ( mw_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . mw_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . mw_name() . '`' );
    foreach ( mw_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function mw_ids()
{
  return array( 'M1' => '00000000-0000-4000-8000-0000000f0001', 'M2' => '00000000-0000-4000-8000-0000000f0002',
                'M3' => '00000000-0000-4000-8000-0000000f0003',
                'N1' => '00000000-0000-4000-8000-0000000b0001', 'N2' => '00000000-0000-4000-8000-0000000b0002',
                'N3' => '00000000-0000-4000-8000-0000000b0003',
                'E2' => '00000000-0000-4000-8000-0000000a0002', 'E3' => '00000000-0000-4000-8000-0000000a0003' );
}

// Resets data to the seed. Edit 2 belongs to alice's experiment and edit 3 to carol's. Model 1 (alice, edit 2) has noise 1 (ti) and 2 (ri);
// model 2 (carol, edit 3) has noise 3; model 3 (alice, unassigned edit) has none. The autoflow models link names no model by ID.
function mw_seed()
{
  mw_boot();
  $f   = mw_connect( 'fixture' );
  $ids = mw_ids();
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'modelPerson', 'model', 'noise', 'operationRecord', 'rawData', 'experiment', 'experimentPerson', 'autoflowModelsLink',
                   'mw_obs', 'mw_fail', 'authPasswordFailure' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );
  $f->query( 'DELETE FROM editedData WHERE editedDataID > 1' );
  $f->query( 'DELETE FROM access_run_import' );

  $f->query( "INSERT INTO experiment ( experimentID, runID, instrumentID, dateBegin ) VALUES ( 5, 'run-a', 1, '2026-01-01' ), ( 6, 'run-c', 1, '2026-01-02' )" );
  $f->query( 'INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( 5, 2 ), ( 6, 3 )' );
  $f->query( "INSERT INTO rawData ( rawDataID, rawDataGUID, experimentID, solutionID, channelID ) VALUES
              ( 1, UUID(), 5, 1, 1 ), ( 2, UUID(), 6, 1, 1 )" );
  $f->query( "INSERT INTO editedData ( editedDataID, rawDataID, editGUID, label ) VALUES
              ( 2, 1, '{$ids['E2']}', 'e2' ), ( 3, 2, '{$ids['E3']}', 'e3' )" );
  foreach ( array( 1 => array( 2, 2 ), 2 => array( 3, 3 ), 3 => array( 2, 1 ) ) as $id => $m )
  {
    $f->query( "INSERT INTO model ( modelID, editedDataID, modelGUID, description, xml, variance, meniscus )
                VALUES ( $id, {$m[1]}, '{$ids['M' . $id]}', 'Model $id', '<m$id/>', 0.5, 6.25 )" );
    $f->query( "INSERT INTO modelPerson ( modelID, personID ) VALUES ( $id, {$m[0]} )" );
  }
  foreach ( array( 1 => array( 1, 'ti_noise' ), 2 => array( 1, 'ri_noise' ), 3 => array( 2, 'ti_noise' ) ) as $id => $n )
    $f->query( "INSERT INTO noise ( noiseID, noiseGUID, editedDataID, modelID, modelGUID, noiseType, description, xml )
                VALUES ( $id, '{$ids['N' . $id]}', 1, {$n[0]}, '{$ids['M' . $n[0]]}', '{$n[1]}', 'Noise $id', '<n$id/>' )" );
  $f->query( "INSERT INTO autoflowModelsLink ( autoflowAnalysisID, modelsDesc, autoflowID ) VALUES ( 1, JSON_ARRAY( 'Model 1' ), 1 )" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->query( 'TRUNCATE TABLE mw_obs' );
  $f->close();
}

function mw_call( $db, $proc, $who, $args = array() )
{
  return tl_call( 'mw', $db, $proc, $who, $args );
}

function mw_sql( $db, $proc, $who, $key, $revision, $payload, $version = 1 )
{
  $p = mw_people()[ $who ];
  return "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                  array( $p[0], $p[1], $version, $key, $revision, is_array( $payload ) ? tl_json( $payload ) : $payload ) ) ) . ')';
}

function mw_one( $db, $sql, $what )
{
  $sets = multi( $db, $sql );
  assert_eq( 1, count( $sets ), "$what returns one result set" );
  assert_eq( 1, count( $sets[0] ), "$what returns one row" );
  return $sets[0][0];
}

function mw_save_model( $db, $who, $key, $revision, $payload, $version = 1 )
{
  return mw_one( $db, mw_sql( $db, 'save_model', $who, $key, $revision, $payload, $version ), 'save_model' );
}

function mw_save_noise( $db, $who, $key, $revision, $payload, $version = 1 )
{
  return mw_one( $db, mw_sql( $db, 'save_noise', $who, $key, $revision, $payload, $version ), 'save_noise' );
}

function mw_delete_sql( $db, $kind, $who, $key, $revision, $id, $version = 1 )
{
  $p = mw_people()[ $who ];
  return "CALL delete_{$kind}_atomic(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                                 array( $p[0], $p[1], $version, $key, $revision, $id ) ) ) . ')';
}

function mw_delete( $db, $kind, $who, $key, $revision, $id, $version = 1 )
{
  return mw_one( $db, mw_delete_sql( $db, $kind, $who, $key, $revision, $id, $version ), "delete_{$kind}_atomic" );
}

function mw_model_body( $intent, $guid, $over = array() )
{
  $body = array( 'intent' => $intent, 'model_guid' => $guid );
  if ( $intent === 'create' )
    $body['owner_id'] = 2;
  $body = array_merge( $body, array( 'edit_guid' => mw_ids()['E2'], 'description' => 'Fit "A" é', 'xml' => "<ModelData a='1'>é\n</ModelData>",
                                      'variance' => 0.0123456789, 'meniscus' => 6.5 ) );
  foreach ( $over as $k => $v )
    if ( $v === null && array_key_exists( $k, $body ) )
      unset( $body[ $k ] );
    else
      $body[ $k ] = $v;
  return $body;
}

function mw_noise_body( $intent, $guid, $over = array() )
{
  $ids  = mw_ids();
  $body = array( 'intent' => $intent, 'noise_guid' => $guid, 'model_id' => 1, 'model_guid' => $ids['M1'], 'edit_id' => 2,
                 'noise_type' => 'ti_noise', 'description' => 'Noise "x" é', 'xml' => '<NoiseData>é</NoiseData>' );
  foreach ( $over as $k => $v )
    if ( $v === null && array_key_exists( $k, $body ) )
      unset( $body[ $k ] );
    else
      $body[ $k ] = $v;
  return $body;
}

// The durable state the independent reader sees: every table the operations touch or must preserve.
function mw_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: mw_connect( 'reader' );
  $state  = array();
  $reader->query( 'COMMIT' );
  foreach ( array(
    'model'           => 'SELECT * FROM model ORDER BY modelID',
    'modelPerson'     => 'SELECT * FROM modelPerson ORDER BY modelID',
    'noise'           => 'SELECT * FROM noise ORDER BY noiseID',
    'autoflowModelsLink' => 'SELECT * FROM autoflowModelsLink',
    'operationRecord' => 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID',
  ) as $t => $sql )
    $state[ $t ] = q( $reader, $sql );
  if ( $own )
    $reader->close();
  return $state;
}

function mw_row( $sql )
{
  $reader = mw_connect( 'reader' );
  $reader->query( 'COMMIT' );
  $rows = q( $reader, $sql );
  $reader->close();
  return $rows ? $rows[0] : null;
}

function mw_count( $sql )
{
  return tl_count( 'mw', $sql );
}

function mw_rev( $id )
{
  return mw_count( "SELECT rowVersion FROM model WHERE modelID = $id" );
}

function mw_obs( $where = '1' )
{
  return tl_obs( 'mw', $where );
}

function mw_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  tl_arm( 'mw', $tbl, $n, $action, $sleep );
}

function mw_disarm()
{
  tl_disarm( 'mw' );
}

function mw_without_claim_trigger( callable $fn )
{
  mw_boot();
  tl_without_claim_trigger( 'mw', $fn );
}

function mw_model_cols( $where )
{
  return mw_row( "SELECT editedDataID, description, xml, variance, meniscus, globalType, MCIteration FROM model WHERE $where" );
}

function mw_noise_cols( $where )
{
  return mw_row( "SELECT editedDataID, modelID, modelGUID, noiseType, description, xml FROM noise WHERE $where" );
}

// Capabilities and revisions

function test_mw_capabilities_list_the_saves_and_refuse_a_bad_credential()
{
  mw_seed();
  $db   = mw_connect();
  $rows = mw_call( $db, 'model_save_capabilities', 'alice' )[0];
  $ops  = array();
  foreach ( $rows as $r )
    $ops[ $r['operation'] ] = array( $r['outcome'], (int) $r['contract_version'] );
  assert_eq( array( 'save_model' => array( 'OK', 1 ), 'save_noise' => array( 'OK', 1 ) ), $ops, 'operations and versions' );
  $p   = mw_people()['alice'];
  $bad = multi( $db, 'CALL model_save_capabilities(' . sql_literal( $db, $p[0] ) . ", 'wrong')" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'bad credential' );
  assert_eq( null, $bad[0][0]['operation'], 'no operation listed' );
}

function test_mw_revision_reads_follow_the_access_of_the_info_procedures()
{
  mw_seed();
  $db = mw_connect();
  foreach ( array( 'alice' => array( 1 => 'OK', 2 => 'NOT_PERMITTED', 999 => 'NOT_FOUND' ),
                   'carol' => array( 1 => 'NOT_PERMITTED', 2 => 'OK', 999 => 'NOT_FOUND' ),
                   'admin' => array( 1 => 'OK', 2 => 'OK', 999 => 'NOT_FOUND' ) ) as $who => $expect )
    foreach ( $expect as $id => $outcome )
    {
      $row = mw_call( $db, 'get_model_revision', $who, array( $id ) )[0][0];
      assert_eq( $outcome, $row['outcome'], "model $id as $who" );
      if ( $outcome === 'OK' )
        assert_eq( mw_rev( $id ), (int) $row['revision'], "model $id revision" );
      $nid  = array( 1 => 1, 2 => 3, 999 => 999 )[ $id ];
      $nrow = mw_call( $db, 'get_noise_revision', $who, array( $nid ) )[0][0];
      assert_eq( $outcome, $nrow['outcome'], "noise $nid as $who" );
      if ( $outcome === 'OK' )
        assert_eq( mw_rev( $id ), (int) $nrow['revision'], "noise $nid revision is its model's" );
    }
  $bad = multi( $db, 'CALL get_model_revision(' . sql_literal( $db, mw_people()['alice'][0] ) . ", 'wrong', 1)" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'bad credential' );
}

// The legacy procedures as the oracle

function test_mw_the_stored_columns_equal_the_legacy_procedures()
{
  mw_seed();
  $legacy = mw_connect( 'legacy' );
  $db     = mw_connect();
  $ids    = mw_ids();
  $g      = uuid();
  $b      = mw_model_body( 'create', $g );
  $lg     = uuid();
  $sets   = mw_call( $legacy, 'new_model', 'alice', array( $lg, $b['description'], $b['xml'], $b['variance'], $b['meniscus'], $b['edit_guid'], 2 ) );
  assert_eq( 0, (int) $sets[0][0]['status'], 'new_model' );
  $row = mw_save_model( $db, 'alice', uuid(), null, $b );
  assert_eq( 'SAVED', $row['outcome'], 'save create' );
  assert_eq( mw_model_cols( "modelGUID = '$lg'" ), mw_model_cols( "modelGUID = '$g'" ), 'created model columns equal the legacy path' );
  assert_eq( mw_row( "SELECT personID FROM modelPerson WHERE modelID = " . (int) $row['model_id'] ), array( 'personID' => 2 ), 'owner link' );

  // An unknown edit GUID gives the unassigned edit on create and keeps the stored edit on update, as the legacy procedures do
  foreach ( array( 'new' => 'no-such-edit', 'empty' => '' ) as $name => $eg )
  {
    $g1 = uuid();
    $g2 = uuid();
    mw_call( $legacy, 'new_model', 'alice', array( $g1, 'd', '<x/>', 1, 2, $eg, 2 ) );
    mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', $g2, array( 'description' => 'd', 'xml' => '<x/>', 'variance' => 1, 'meniscus' => 2, 'edit_guid' => $eg ) ) );
    assert_eq( 1, (int) mw_model_cols( "modelGUID = '$g2'" )['editedDataID'], "$name edit GUID creates under the unassigned edit" );
    assert_eq( mw_model_cols( "modelGUID = '$g1'" ), mw_model_cols( "modelGUID = '$g2'" ), "$name edit GUID equals the legacy path" );
  }

  $lid = (int) mw_row( "SELECT modelID FROM model WHERE modelGUID = '$lg'" )['modelID'];
  $e   = array( 'description' => 'Edited', 'xml' => '<edited/>', 'variance' => 2.5, 'meniscus' => 6.75, 'edit_guid' => $ids['E3'] );
  $sets = mw_call( $legacy, 'update_model', 'alice', array( $lid, $e['description'], $e['xml'], $e['variance'], $e['meniscus'], $e['edit_guid'] ) );
  assert_eq( 0, (int) $sets[0][0]['status'], 'update_model' );
  $r2 = mw_save_model( $db, 'alice', uuid(), $row['revision'], mw_model_body( 'edit', $g, $e ) );
  assert_eq( 'SAVED', $r2['outcome'], 'save edit' );
  assert_eq( mw_model_cols( "modelID = $lid" ), mw_model_cols( "modelGUID = '$g'" ), 'edited model columns equal the legacy path' );
  assert_eq( array( 'personID' => 2 ), mw_row( 'SELECT personID FROM modelPerson WHERE modelID = ' . (int) $row['model_id'] ), 'the owner stays' );
  // Unknown edit GUID on update keeps the stored edit
  mw_call( $legacy, 'update_model', 'alice', array( $lid, 'again', '<a/>', 1, 1, 'unknown' ) );
  mw_save_model( $db, 'alice', uuid(), $r2['revision'], mw_model_body( 'edit', $g, array( 'description' => 'again', 'xml' => '<a/>', 'variance' => 1, 'meniscus' => 1, 'edit_guid' => 'unknown' ) ) );
  assert_eq( mw_model_cols( "modelID = $lid" ), mw_model_cols( "modelGUID = '$g'" ), 'unknown edit GUID on update equals the legacy path' );
  assert_eq( 3, (int) mw_model_cols( "modelGUID = '$g'" )['editedDataID'], 'the stored edit was kept' );

  // Noise: the edit is the caller's own or the unassigned one; another person's edit is refused, as new_noise refuses it
  foreach ( array( 'own edit' => 2, 'other person edit' => 3, 'no such edit' => 77, 'unassigned' => 1 ) as $name => $edit )
  {
    $n1 = uuid();
    $n2 = uuid();
    $nb = mw_noise_body( 'create', $n2, array( 'edit_id' => $edit ) );
    $sets = mw_call( $legacy, 'new_noise', 'alice', array( $n1, $edit, 1, $ids['M1'], 'ri_noise', $nb['description'], $nb['xml'] ) );
    $nb['noise_type'] = 'ri_noise';
    if ( $edit === 3 )
    {
      assert_eq( 201, (int) $sets[0][0]['status'], "new_noise $name is refused" );
      $before = mw_state();
      assert_eq( 'NOT_PERMITTED', mw_save_noise( $db, 'alice', uuid(), null, $nb )['outcome'], "save noise $name is refused" );
      assert_eq( $before, mw_state(), "save noise $name changes nothing" );
      continue;
    }
    assert_eq( 0, (int) $sets[0][0]['status'], "new_noise $name" );
    assert_eq( 'SAVED', mw_save_noise( $db, 'alice', uuid(), null, $nb )['outcome'], "save noise $name" );
    assert_eq( mw_noise_cols( "noiseGUID = '$n1'" ), mw_noise_cols( "noiseGUID = '$n2'" ), "noise columns equal the legacy path: $name" );
  }
  // By GUID alone and by ID alone, the two ways the legacy procedure resolves the model
  foreach ( array( 'by guid' => array( 0, $ids['M1'] ), 'by id' => array( 1, '' ) ) as $name => $m )
  {
    $n1 = uuid();
    $n2 = uuid();
    mw_call( $legacy, 'new_noise', 'alice', array( $n1, 2, $m[0], $m[1], 'ti_noise', 'd', '<n/>' ) );
    assert_eq( 'SAVED', mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', $n2, array( 'model_id' => $m[0], 'model_guid' => $m[1], 'description' => 'd', 'xml' => '<n/>' ) ) )['outcome'], "save $name" );
    assert_eq( mw_noise_cols( "noiseGUID = '$n1'" ), mw_noise_cols( "noiseGUID = '$n2'" ), "model resolved $name equals the legacy path" );
  }
  // Update
  $n1  = uuid();
  mw_call( $legacy, 'new_noise', 'alice', array( $n1, 1, 1, $ids['M1'], 'ti_noise', 'd', '<n/>' ) );
  $nid = (int) mw_row( "SELECT noiseID FROM noise WHERE noiseGUID = '$n1'" )['noiseID'];
  $sets = mw_call( $legacy, 'update_noise', 'alice', array( $nid, $n1, 2, 1, $ids['M1'], 'ri_noise', 'upd', '<u/>' ) );
  assert_eq( 0, (int) $sets[0][0]['status'], 'update_noise' );
  $n2 = uuid();
  mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', $n2, array( 'edit_id' => 1, 'description' => 'd', 'xml' => '<n/>' ) ) );
  $r  = mw_save_noise( $db, 'alice', uuid(), mw_rev( 1 ), mw_noise_body( 'edit', $n2, array( 'edit_id' => 2, 'noise_type' => 'ri_noise', 'description' => 'upd', 'xml' => '<u/>' ) ) );
  assert_eq( 'SAVED', $r['outcome'], 'save noise edit' );
  assert_eq( mw_noise_cols( "noiseID = $nid" ), mw_noise_cols( "noiseGUID = '$n2'" ), 'updated noise columns equal the legacy path' );
}

// Binds experiments to an accepted run, with no delegate: only an administrator may write to them
function mw_bind( $experiments )
{
  $f = mw_connect( 'fixture' );
  $f->query( 'DELETE FROM access_run_import' );
  foreach ( $experiments as $e )
    $f->query( "INSERT INTO access_run_import ( acceptID, experimentID, operatorID, investigatorID, imported_at_utc ) VALUES ( $e, $e, 99, 99, NOW() )" );
  $f->close();
}

// The legacy refusal rules of the model and noise writers: another person's edit profile, and an edit profile, model or noise file
// of an experiment bound to an accepted run. The atomic saves refuse exactly where the legacy procedures do, and change nothing.
function test_mw_the_edit_ownership_and_experiment_binding_rules_equal_the_legacy_procedures()
{
  $ids   = mw_ids();
  $n4    = '00000000-0000-4000-8000-0000000b0004';
  $setup = "INSERT INTO noise ( noiseID, noiseGUID, editedDataID, modelID, modelGUID, noiseType, description, xml ) VALUES ( 4, '$n4', 2, 3, '{$ids['M3']}', 'ti_noise', 'N4', '<n4/>' )";
  $nsave = function ( $m, $e ) use ( $ids ) {
    return array( 'save_noise', null, mw_noise_body( 'create', uuid(), array( 'model_id' => $m, 'model_guid' => $m === 99 ? uuid() : $ids[ 'M' . $m ], 'edit_id' => $e, 'description' => 'd', 'xml' => '<n/>' ) ) );
  };
  $nleg = function ( $m, $e ) use ( $ids ) {
    return array( 'new_noise', array( uuid(), $e, $m, $ids[ 'M' . $m ], 'ti_noise', 'd', '<n/>' ) );
  };
  $nupd = function ( $nid, $ng, $m, $e ) use ( $ids ) {
    return array( 'update_noise', array( $nid, $ng, $e, $m, $ids[ 'M' . $m ], 'ti_noise', 'd', '<u/>' ) );
  };
  $nupa = function ( $ng, $m, $e ) use ( $ids ) {
    return array( 'save_noise', $m, mw_noise_body( 'edit', $ng, array( 'model_id' => $m, 'model_guid' => $ids[ 'M' . $m ], 'edit_id' => $e, 'description' => 'd', 'xml' => '<u/>' ) ) );
  };
  $mnew = function ( $eg ) {
    return array( array( 'new_model', array( uuid(), 'd', '<x/>', 1, 2, $eg, 2 ) ),
                  array( 'save_model', null, mw_model_body( 'create', uuid(), array( 'description' => 'd', 'xml' => '<x/>', 'variance' => 1, 'meniscus' => 2, 'edit_guid' => $eg ) ) ) );
  };
  $mupd = function ( $m, $eg ) use ( $ids ) {
    return array( array( 'update_model', array( $m, 'd', '<x/>', 1, 2, $eg ) ),
                  array( 'save_model', $m, mw_model_body( 'edit', $ids[ 'M' . $m ], array( 'description' => 'd', 'xml' => '<x/>', 'variance' => 1, 'meniscus' => 2, 'edit_guid' => $eg ) ) ) );
  };

  // label => array( bound experiments, setup SQL, legacy call, atomic call ); an atomic call is kind, revision (model ID, or null), payload
  $cases = array();
  $cases['new model, own edit'] = array_merge( array( array(), '' ), $mnew( $ids['E2'] ) );
  $cases['new model, own edit, its experiment bound'] = array_merge( array( array( 5 ), '' ), $mnew( $ids['E2'] ) );
  $cases['new model, another person edit, bound'] = array_merge( array( array( 6 ), '' ), $mnew( $ids['E3'] ) );
  $cases['new model, unassigned edit, bound'] = array_merge( array( array( 5, 6 ), '' ), $mnew( '' ) );
  $cases['update model, edit not bound'] = array_merge( array( array(), '' ), $mupd( 1, $ids['E2'] ) );
  $cases['update model, the model bound'] = array_merge( array( array( 5 ), '' ), $mupd( 1, '' ) );
  $cases['update model, the new edit bound'] = array_merge( array( array( 5 ), '' ), $mupd( 3, $ids['E2'] ) );
  $cases['update model, the new edit not bound'] = array_merge( array( array( 6 ), '' ), $mupd( 3, $ids['E2'] ) );
  $cases['update model, another person edit'] = array_merge( array( array(), '' ), $mupd( 1, $ids['E3'] ) );
  $cases['update model, the model of another person bound'] = array_merge( array( array( 6 ), '' ), $mupd( 2, '' ) );
  foreach ( array( 'new noise, own edit' => array( array(), 3, 2 ),
                   'new noise, own edit, bound' => array( array( 5 ), 3, 2 ),
                   'new noise, unassigned edit, model bound' => array( array( 5 ), 1, 1 ),
                   'new noise, unassigned edit, model not bound' => array( array(), 1, 1 ),
                   'new noise, another person edit' => array( array(), 3, 3 ),
                   'new noise, another person edit, bound' => array( array( 6 ), 2, 3 ),
                   'new noise, no such edit' => array( array( 5 ), 3, 77 ),
                   'new noise, unassigned edit' => array( array( 5, 6 ), 3, 1 ) ) as $label => $c )
    $cases[ $label ] = array( $c[0], '', $nleg( $c[1], $c[2] ), $nsave( $c[1], $c[2] ) );
  foreach ( array( 'update noise, nothing bound' => array( array(), 4, 3, 1 ),
                   'update noise, the noise file bound by its own edit' => array( array( 5 ), 4, 3, 1 ),
                   'update noise, the new edit bound' => array( array( 5 ), 4, 3, 2 ),
                   'update noise, the model bound' => array( array( 5 ), 1, 1, 1 ),
                   'update noise, another person edit' => array( array(), 1, 1, 3 ),
                   'update noise, own edit' => array( array(), 1, 1, 2 ),
                   'update noise of another person, bound' => array( array( 6 ), 3, 2, 1 ) ) as $label => $c )
  {
    $ng = array( 1 => $ids['N1'], 3 => $ids['N3'], 4 => $n4 )[ $c[1] ];
    $cases[ $label ] = array( $c[0], $setup, $nupd( $c[1], $ng, $c[2], $c[3] ), $nupa( $ng, $c[2], $c[3] ) );
  }

  $seen = array();
  $n    = 0;
  foreach ( $cases as $label => $case )
  {
    foreach ( array( 'alice', 'carol', 'admin', 'zero' ) as $actor )
    {
      $p = mw_people()[ $actor ];
      $prep = function () use ( $case ) {
        mw_seed();
        $f = mw_connect( 'fixture' );
        if ( $case[1] !== '' )
          $f->query( $case[1] );
        $f->close();
        mw_bind( $case[0] );
      };
      $prep();
      $legacy = mw_connect( 'legacy' );
      $sets   = multi( $legacy, 'CALL ' . $case[2][0] . '(' . implode( ', ', array_map( function ( $v ) use ( $legacy ) { return sql_literal( $legacy, $v ); },
                                                                                        array_merge( array( $p[0], $p[1] ), $case[2][1] ) ) ) . ')' );
      $legacy->close();
      $status = (int) $sets[0][0]['status'];
      $expect = $status === 0 ? 'SAVED' : 'NOT_PERMITTED';

      $prep();
      $db     = mw_connect();
      $before = mw_state();
      $call   = $case[3];
      $rev    = $call[1] === null ? null : mw_rev( $call[1] );
      $row    = $call[0] === 'save_model' ? mw_save_model( $db, $actor, uuid(), $rev, $call[2] ) : mw_save_noise( $db, $actor, uuid(), $rev, $call[2] );
      $db->close();
      assert_eq( $expect, $row['outcome'], "$label: $actor, legacy status $status" );
      if ( $expect !== 'SAVED' )
        assert_eq( $before, mw_state(), "$label: $actor is refused and nothing changes" );
      $seen[ $expect . ( $status === 201 ? '201' : '' ) ] = true;
      $n++;
    }
  }
  mw_bind( array() );
  assert_true( $n >= 100, 'the matrix is large enough' );
  assert_true( isset( $seen['SAVED'] ) && isset( $seen['NOT_PERMITTED'] ) && isset( $seen['NOT_PERMITTED201'] ), 'the matrix holds saved, refused and the edit-ownership refusal' );
}

function mw_plain( $state )
{
  unset( $state['operationRecord'] );
  foreach ( $state as $t => $rows )
    $state[ $t ] = array_map( function ( $r ) {
      foreach ( array( 'rowVersion', 'rowUpdatedAt', 'rowUpdatedBy', 'rowUpdatedVia', 'lastUpdated', 'timeEntered' ) as $c )
        unset( $r[ $c ] );
      return $r;
    }, $rows );
  return $state;
}

function test_mw_the_delete_removes_what_the_legacy_delete_removes()
{
  foreach ( array( 'model', 'noise' ) as $kind )
  {
    mw_seed();
    $legacy = mw_connect( 'legacy' );
    mw_call( $legacy, "delete_$kind", 'alice', array( 1 ) );
    $expect = mw_plain( mw_state() );
    mw_seed();
    $db = mw_connect();
    assert_eq( 'DELETED', mw_delete( $db, $kind, 'alice', uuid(), mw_rev( 1 ), 1 )['outcome'], "$kind delete" );
    assert_eq( $expect, mw_plain( mw_state() ), "$kind: the same rows are removed as by delete_$kind" );
  }
}

// Behavior

function test_mw_create_and_edit_store_the_record_and_advance_the_revision()
{
  mw_seed();
  $db = mw_connect();
  $g  = uuid();
  $c  = mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', $g ) );
  assert_eq( 'SAVED', $c['outcome'], 'create' );
  assert_eq( $g, $c['model_guid'], 'guid returned' );
  assert_eq( mw_rev( (int) $c['model_id'] ), (int) $c['revision'], 'create revision is the stored revision' );
  assert_eq( 1, mw_count( "SELECT COUNT(*) FROM modelPerson WHERE modelID = {$c['model_id']} AND personID = 2" ), 'owner link' );
  $stored = mw_row( "SELECT description, xml, variance, meniscus FROM model WHERE modelGUID = '$g'" );
  assert_eq( 'Fit "A" é', $stored['description'], 'description round trip' );
  assert_eq( "<ModelData a='1'>é\n</ModelData>", $stored['xml'], 'xml round trip' );
  assert_eq( 0.0123456789, (float) $stored['variance'], 'variance round trip' );

  $before = mw_rev( (int) $c['model_id'] );
  $e = mw_save_model( $db, 'alice', uuid(), $c['revision'], mw_model_body( 'edit', $g, array( 'description' => 'Same', 'xml' => 'same' ) ) );
  assert_eq( 'SAVED', $e['outcome'], 'edit' );
  assert_true( (int) $e['revision'] > $before, 'edit advances the revision' );
  $e2 = mw_save_model( $db, 'alice', uuid(), $e['revision'], mw_model_body( 'edit', $g, array( 'description' => 'Same', 'xml' => 'same' ) ) );
  assert_true( (int) $e2['revision'] > (int) $e['revision'], 'an edit repeating the stored values still advances the revision' );

  $n = mw_save_noise( $db, 'alice', uuid(), $e2['revision'], mw_noise_body( 'create', uuid(), array( 'model_id' => (int) $c['model_id'], 'model_guid' => $g ) ) );
  assert_eq( 'INVALID_PAYLOAD', $n['outcome'], 'a create carries no expected revision' );
  $n = mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', uuid(), array( 'model_id' => (int) $c['model_id'], 'model_guid' => $g ) ) );
  assert_eq( 'SAVED', $n['outcome'], 'noise create' );
  assert_eq( mw_rev( (int) $c['model_id'] ), (int) $n['revision'], 'the noise save returns the model revision' );
  assert_true( (int) $n['revision'] > (int) $e2['revision'], 'a noise save advances the model revision' );
  $r = mw_save_model( $db, 'alice', uuid(), $e2['revision'], mw_model_body( 'edit', $g ) );
  assert_eq( 'STALE_REVISION', $r['outcome'], 'an edit from before the noise save is stale' );
  $lastUpdated = mw_row( "SELECT lastUpdated FROM model WHERE modelID = {$c['model_id']}" )['lastUpdated'];
  mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', uuid(), array( 'model_id' => (int) $c['model_id'], 'model_guid' => $g ) ) );
  assert_eq( $lastUpdated, mw_row( "SELECT lastUpdated FROM model WHERE modelID = {$c['model_id']}" )['lastUpdated'], 'a noise save keeps the model lastUpdated' );
}

function test_mw_a_duplicate_guid_and_an_unknown_owner_are_refused_and_change_nothing()
{
  mw_seed();
  $db     = mw_connect();
  $ids    = mw_ids();
  $before = mw_state();
  assert_eq( 'DUPLICATE_GUID', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', $ids['M2'] ) )['outcome'], 'model guid exists' );
  assert_eq( 'DUPLICATE_GUID', mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', $ids['N1'] ) )['outcome'], 'noise guid exists' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid(), array( 'owner_id' => 999 ) ) )['outcome'], 'unknown owner' );
  assert_eq( $before, mw_state(), 'nothing changed' );
}

function test_mw_missing_is_distinct_from_refused()
{
  mw_seed();
  $db     = mw_connect();
  $before = mw_state();
  assert_eq( 'NOT_FOUND', mw_save_model( $db, 'admin', uuid(), 1, mw_model_body( 'edit', uuid() ) )['outcome'], 'admin edits a missing model' );
  assert_eq( 'NOT_PERMITTED', mw_save_model( $db, 'alice', uuid(), 1, mw_model_body( 'edit', uuid() ) )['outcome'], 'analyst edits a missing model' );
  assert_eq( 'NOT_FOUND', mw_save_noise( $db, 'admin', uuid(), null, mw_noise_body( 'create', uuid(), array( 'model_id' => 999, 'model_guid' => uuid() ) ) )['outcome'], 'admin creates noise for a missing model' );
  assert_eq( 'NOT_PERMITTED', mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', uuid(), array( 'model_id' => 999, 'model_guid' => uuid() ) ) )['outcome'], 'analyst creates noise for a missing model' );
  assert_eq( 'NOT_FOUND', mw_save_noise( $db, 'alice', uuid(), mw_rev( 1 ), mw_noise_body( 'edit', uuid() ) )['outcome'], 'edit of a missing noise file' );
  assert_eq( $before, mw_state(), 'nothing changed' );
}

function test_mw_a_noise_edit_cannot_move_the_noise_file_to_another_model()
{
  mw_seed();
  $db     = mw_connect();
  $ids    = mw_ids();
  $before = mw_state();
  $row    = mw_save_noise( $db, 'admin', uuid(), mw_rev( 2 ), mw_noise_body( 'edit', $ids['N1'], array( 'model_id' => 2, 'model_guid' => $ids['M2'] ) ) );
  assert_eq( 'INVALID_PAYLOAD', $row['outcome'], 'moving to another model' );
  assert_eq( $before, mw_state(), 'nothing changed' );
}

// Replay

function test_mw_a_retry_with_the_same_key_commits_once()
{
  mw_seed();
  $db = mw_connect();
  foreach ( array( 'model', 'noise' ) as $kind )
  {
    $key = uuid();
    $g   = uuid();
    $send = function () use ( $db, $kind, $key, $g ) {
      return $kind === 'model' ? mw_save_model( $db, 'alice', $key, null, mw_model_body( 'create', $g ) )
                               : mw_save_noise( $db, 'alice', $key, null, mw_noise_body( 'create', $g ) );
    };
    $first = $send();
    assert_eq( 'SAVED', $first['outcome'], "$kind first" );
    $state = mw_state();
    $again = $send();
    assert_eq( 'REPLAYED', $again['outcome'], "$kind replay" );
    assert_eq( array( $first["{$kind}_id"], $first["{$kind}_guid"], $first['revision'] ), array( $again["{$kind}_id"], $again["{$kind}_guid"], $again['revision'] ), "$kind same result" );
    assert_eq( $state, mw_state(), "$kind: the replay changed nothing" );
    assert_eq( 1, mw_count( "SELECT COUNT(*) FROM operationRecord WHERE kind = '$kind.save'" ), "$kind one record" );
  }
}

function test_mw_the_same_key_for_other_contents_or_another_person_conflicts()
{
  mw_seed();
  $db  = mw_connect();
  $key = uuid();
  $g   = uuid();
  assert_eq( 'SAVED', mw_save_model( $db, 'alice', $key, null, mw_model_body( 'create', $g ) )['outcome'], 'first' );
  $state = mw_state();
  assert_eq( 'KEY_CONFLICT', mw_save_model( $db, 'alice', $key, null, mw_model_body( 'create', $g, array( 'description' => 'other' ) ) )['outcome'], 'other contents' );
  assert_eq( 'KEY_CONFLICT', mw_save_model( $db, 'alice', $key, null, mw_model_body( 'create', $g, array( 'xml' => 'other' ) ) )['outcome'], 'other xml' );
  assert_eq( 'KEY_CONFLICT', mw_save_model( $db, 'admin', $key, null, mw_model_body( 'create', $g ) )['outcome'], 'another person' );
  assert_eq( 'KEY_CONFLICT', mw_save_noise( $db, 'alice', $key, null, mw_noise_body( 'create', $g ) )['outcome'], 'the other kind' );
  assert_eq( $state, mw_state(), 'nothing changed' );

  $dk = uuid();
  assert_eq( 'DELETED', mw_delete( $db, 'model', 'alice', $dk, mw_rev( 3 ), 3 )['outcome'], 'delete' );
  $state = mw_state();
  assert_eq( 'KEY_CONFLICT', mw_delete( $db, 'model', 'alice', $dk, mw_rev( 1 ), 1 )['outcome'], 'delete key for another record' );
  assert_eq( 'KEY_CONFLICT', mw_delete( $db, 'noise', 'alice', $dk, 1, 3 )['outcome'], 'delete key for another kind' );
  assert_eq( $state, mw_state(), 'nothing changed' );
}

function test_mw_a_replay_needs_present_authority()
{
  mw_seed();
  $db  = mw_connect();
  $key = uuid();
  $g   = uuid();
  assert_eq( 'SAVED', mw_save_model( $db, 'alice', $key, null, mw_model_body( 'create', $g ) )['outcome'], 'first' );
  $f = mw_connect( 'fixture' );
  $f->query( "UPDATE modelPerson SET personID = 3 WHERE modelID = (SELECT modelID FROM model WHERE modelGUID = '$g')" );
  $f->close();
  assert_eq( 'NOT_PERMITTED', mw_save_model( $db, 'alice', $key, null, mw_model_body( 'create', $g ) )['outcome'], 'the owner is another person now' );
  $f = mw_connect( 'fixture' );
  $f->query( "DELETE FROM model WHERE modelGUID = '$g'" );
  $f->close();
  assert_eq( 'NOT_FOUND', mw_save_model( $db, 'alice', $key, null, mw_model_body( 'create', $g ) )['outcome'], 'the model is gone' );
}

// Stale revisions and refusals

function test_mw_a_stale_revision_is_refused_and_the_current_one_saves_and_deletes()
{
  mw_seed();
  $db  = mw_connect();
  $ids = mw_ids();
  $old = mw_rev( 1 );
  $f   = mw_connect( 'fixture' );
  $f->query( "UPDATE model SET description = 'changed elsewhere' WHERE modelID = 1" );
  $f->close();
  assert_true( mw_rev( 1 ) > $old, 'the edit advanced the revision' );
  $before = mw_state();
  $r = mw_save_model( $db, 'alice', uuid(), $old, mw_model_body( 'edit', $ids['M1'] ) );
  assert_eq( 'STALE_REVISION', $r['outcome'], 'save stale' );
  assert_eq( null, $r['model_id'], 'no identity on refusal' );
  assert_eq( 'STALE_REVISION', mw_save_noise( $db, 'alice', uuid(), $old, mw_noise_body( 'edit', $ids['N1'] ) )['outcome'], 'noise save stale' );
  assert_eq( 'STALE_REVISION', mw_delete( $db, 'model', 'alice', uuid(), $old, 1 )['outcome'], 'model delete stale' );
  assert_eq( 'STALE_REVISION', mw_delete( $db, 'noise', 'alice', uuid(), $old, 1 )['outcome'], 'noise delete stale' );
  assert_eq( $before, mw_state(), 'refused requests changed nothing and left no operation record' );
  assert_eq( 'SAVED', mw_save_model( $db, 'alice', uuid(), mw_rev( 1 ), mw_model_body( 'edit', $ids['M1'] ) )['outcome'], 'the current revision saves' );
  assert_eq( 'SAVED', mw_save_noise( $db, 'alice', uuid(), mw_rev( 1 ), mw_noise_body( 'edit', $ids['N1'] ) )['outcome'], 'the current revision saves noise' );
  assert_eq( 'DELETED', mw_delete( $db, 'noise', 'alice', uuid(), mw_rev( 1 ), 1 )['outcome'], 'the current revision deletes noise' );
  assert_eq( 'DELETED', mw_delete( $db, 'model', 'alice', uuid(), mw_rev( 1 ), 1 )['outcome'], 'the current revision deletes the model' );
}

function test_mw_a_model_delete_after_a_noise_change_is_stale()
{
  mw_seed();
  $db  = mw_connect();
  $rev = mw_rev( 1 );
  assert_eq( 'DELETED', mw_delete( $db, 'noise', 'alice', uuid(), $rev, 2 )['outcome'], 'delete one noise file' );
  assert_true( mw_rev( 1 ) > $rev, 'the model revision follows its noise files' );
  assert_eq( 'STALE_REVISION', mw_delete( $db, 'model', 'alice', uuid(), $rev, 1 )['outcome'], 'the model delete from before is stale' );
  assert_eq( 1, mw_count( 'SELECT COUNT(*) FROM noise WHERE modelID = 1' ), 'the other noise file is still there' );
}

function test_mw_a_missing_record_is_not_found_and_leaves_no_record()
{
  mw_seed();
  $db     = mw_connect();
  $before = mw_state();
  foreach ( array( 'model', 'noise' ) as $kind )
    assert_eq( 'NOT_FOUND', mw_delete( $db, $kind, 'admin', uuid(), 1, 999 )['outcome'], "$kind missing" );
  assert_eq( $before, mw_state(), 'nothing changed' );
}

function test_mw_an_unauthorized_caller_is_refused_for_existing_and_missing_ids_without_locking()
{
  mw_seed();
  $before = mw_state();
  $db     = mw_connect();
  $db->query( 'SET innodb_lock_wait_timeout = 2' );
  $b = mw_connect( 'fixture' );
  $b->query( 'START TRANSACTION' );
  $b->query( 'SELECT * FROM model WHERE modelID = 2 FOR UPDATE' );
  $b->query( 'SELECT * FROM noise WHERE noiseID = 3 FOR UPDATE' );
  $ids = mw_ids();
  foreach ( array( 2, 999 ) as $m )
    assert_eq( 'NOT_PERMITTED', mw_delete( $db, 'model', 'alice', uuid(), 1, $m )['outcome'], "delete model $m as another person" );
  foreach ( array( 3, 999 ) as $n )
    assert_eq( 'NOT_PERMITTED', mw_delete( $db, 'noise', 'alice', uuid(), 1, $n )['outcome'], "delete noise $n as another person" );
  assert_eq( 'NOT_PERMITTED', mw_save_model( $db, 'alice', uuid(), 1, mw_model_body( 'edit', $ids['M2'] ) )['outcome'], 'edit another person\'s model' );
  assert_eq( 'NOT_PERMITTED', mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', uuid(), array( 'model_id' => 2, 'model_guid' => $ids['M2'] ) ) )['outcome'], 'noise for another person\'s model' );
  assert_eq( 'NOT_PERMITTED', mw_save_noise( $db, 'alice', uuid(), 1, mw_noise_body( 'edit', $ids['N3'], array( 'model_id' => 2, 'model_guid' => $ids['M2'] ) ) )['outcome'], 'edit another person\'s noise file' );
  $b->query( 'COMMIT' );
  assert_eq( $before, mw_state(), 'nothing changed' );
}

function mw_legacy_class( $status )
{
  return $status === 0 ? 'OK' : 'NOT_PERMITTED';
}

function test_mw_permissions_equal_the_legacy_procedures()
{
  $ids   = mw_ids();
  $who   = array( 'alice', 'carol', 'admin', 'zero', 'alice-bad-password' );
  $cases = 0;
  $seen  = array();
  $check = function ( $label, $expect, $got ) use ( &$cases, &$seen ) {
    assert_eq( $expect, $got, $label );
    $seen[ $expect ] = true;
    $cases++;
  };
  foreach ( $who as $person )
  {
    $actor = $person === 'alice-bad-password' ? 'alice' : $person;
    $pw    = $person === 'alice-bad-password' ? 'wrong' : null;
    $p     = mw_people()[ $actor ];
    $cred  = $pw ?? $p[1];
    $lcall = function ( $proc, $args ) use ( $p, $cred ) {
      $legacy = mw_connect( 'legacy' );
      $sets   = multi( $legacy, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $legacy ) { return sql_literal( $legacy, $v ); }, array_merge( array( $p[0], $cred ), $args ) ) ) . ')' );
      $legacy->close();
      return (int) $sets[0][0]['status'];
    };
    $acall = function ( $kind, $key, $rev, $payload ) use ( $p, $cred ) {
      $db = mw_connect();
      $sql = 'CALL ' . $kind . '(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, array( $p[0], $cred, 1, $key, $rev, $payload ) ) ) . ')';
      $r = multi( $db, $sql )[0][0]['outcome'];
      $db->close();
      return $r;
    };
    $dcall = function ( $kind, $id ) use ( $p, $cred ) {
      $db = mw_connect();
      $sql = "CALL delete_{$kind}_atomic(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, array( $p[0], $cred, 1, uuid(), 1000000, $id ) ) ) . ')';
      $r = multi( $db, $sql )[0][0]['outcome'];
      $db->close();
      return $r;
    };

    // Create a model: any valid user, as new_model allows
    mw_seed();
    $legacyOk = $lcall( 'new_model', array( uuid(), 'd', '<x/>', 1, 2, '', 2 ) ) === 0;
    mw_seed();
    $check( "$person creates a model", $legacyOk ? 'SAVED' : 'NOT_PERMITTED', $acall( 'save_model', uuid(), null, tl_json( mw_model_body( 'create', uuid() ) ) ) );

    foreach ( array( 1, 2, 3, 999 ) as $m )
    {
      $mg = $m === 999 ? uuid() : $ids[ 'M' . $m ];
      // Update a model
      mw_seed();
      $legacy = $lcall( 'update_model', array( $m, 'd', '<x/>', 1, 2, '' ) );
      $expect = $legacy === 0 ? 'SAVED' : 'NOT_PERMITTED';
      if ( $m === 999 && $actor === 'admin' && $pw === null )
        $expect = 'NOT_FOUND';
      mw_seed();
      $rev = $m === 999 ? 1 : mw_rev( $m );
      $check( "$person edits model $m", $expect, $acall( 'save_model', uuid(), $rev, tl_json( mw_model_body( 'edit', $mg, array( 'edit_guid' => '' ) ) ) ) );

      // Create a noise file
      mw_seed();
      $legacy = $lcall( 'new_noise', array( uuid(), 1, $m, $mg, 'ti_noise', 'd', '<n/>' ) );
      $expect = $legacy === 0 ? 'SAVED' : 'NOT_PERMITTED';
      if ( $m === 999 && $actor === 'admin' && $pw === null )
        $expect = 'NOT_FOUND';
      mw_seed();
      $check( "$person creates noise in model $m", $expect, $acall( 'save_noise', uuid(), null, tl_json( mw_noise_body( 'create', uuid(), array( 'model_id' => $m, 'model_guid' => $mg, 'edit_id' => 1 ) ) ) ) );

      // Delete a model
      mw_seed();
      $legacy = $lcall( 'delete_model', array( $m ) );
      $legacyGone = mw_count( "SELECT COUNT(*) FROM model WHERE modelID = $m" ) === 0 && $m !== 999;
      $expect = $legacyGone ? 'DELETED' : 'NOT_PERMITTED';
      if ( $m === 999 && $actor === 'admin' && $pw === null )
        $expect = 'NOT_FOUND';
      mw_seed();
      $dres = $m === 999 ? 1 : mw_rev( $m );
      $check( "$person deletes model $m", $expect, $acall( 'delete_model_atomic', uuid(), $dres, $m ) );
    }
    foreach ( array( 1, 3, 999 ) as $n )
    {
      mw_seed();
      $lcall( 'delete_noise', array( $n ) );
      $legacyGone = $n !== 999 && mw_count( "SELECT COUNT(*) FROM noise WHERE noiseID = $n" ) === 0;
      $expect = $legacyGone ? 'DELETED' : 'NOT_PERMITTED';
      if ( $n === 999 && $actor === 'admin' && $pw === null )
        $expect = 'NOT_FOUND';
      mw_seed();
      $check( "$person deletes noise $n", $expect, $acall( 'delete_noise_atomic', uuid(), $n === 999 ? 1 : mw_rev( $n === 1 ? 1 : 2 ), $n ) );
    }
  }
  assert_true( $cases >= 80, 'the matrix is large enough' );
  foreach ( array( 'SAVED', 'DELETED', 'NOT_FOUND', 'NOT_PERMITTED' ) as $c )
    assert_true( isset( $seen[ $c ] ), "the matrix holds a $c case" );
}

// Invalid requests

function test_mw_invalid_requests_are_refused_without_a_write()
{
  mw_seed();
  $db     = mw_connect();
  $before = mw_state();
  $ids    = mw_ids();
  $rev    = mw_rev( 1 );
  $m      = function ( $over, $intent = 'edit', $r = null ) use ( $db, $ids, $rev ) {
    return mw_save_model( $db, 'alice', uuid(), $intent === 'edit' ? ( $r ?? $rev ) : null, mw_model_body( $intent, $intent === 'edit' ? $ids['M1'] : uuid(), $over ) )['outcome'];
  };
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', 'not-a-guid', null, mw_model_body( 'create', uuid() ) )['outcome'], 'bad key' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', null, null, mw_model_body( 'create', uuid() ) )['outcome'], 'no key' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, null )['outcome'], 'no payload' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, 'not json' )['outcome'], 'not json' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, '[1]' )['outcome'], 'not an object' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid() ), 2 )['outcome'], 'contract 2' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid() ), 0 )['outcome'], 'contract 0' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), $rev, mw_model_body( 'create', uuid() ) )['outcome'], 'a create with a revision' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'edit', $ids['M1'] ) )['outcome'], 'an edit without a revision' );
  foreach ( array( 'intent' => 'delete', 'model_guid' => 'abc', 'description' => str_repeat( 'x', 161 ), 'xml' => 5, 'variance' => '1', 'meniscus' => null,
                   'edit_guid' => str_repeat( 'e', 37 ) ) as $k => $v )
    assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid(), array( $k => $v ) ) )['outcome'], "model create with bad $k" );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid(), array( 'extra' => 1 ) ) )['outcome'], 'an extra member' );
  assert_eq( 'INVALID_PAYLOAD', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid(), array( 'owner_id' => '2' ) ) )['outcome'], 'owner_id as text' );
  assert_eq( 'INVALID_PAYLOAD', $m( array( 'owner_id' => 2 ) ), 'an edit with owner_id' );
  assert_eq( 'INVALID_PAYLOAD', $m( array( 'variance' => null ) ), 'an edit without variance' );
  $nz = function ( $over ) use ( $db ) {
    return mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', uuid(), $over ) )['outcome'];
  };
  foreach ( array( 'noise_guid' => 'abc', 'model_id' => -1, 'model_guid' => 7, 'edit_id' => 'x', 'noise_type' => 'xx_noise',
                   'description' => str_repeat( 'x', 161 ), 'xml' => null, 'extra' => 1 ) as $k => $v )
    assert_eq( 'INVALID_PAYLOAD', $nz( array( $k => $v ) ), "noise create with bad $k" );
  assert_eq( 'INVALID_PAYLOAD', $nz( array( 'noise_type' => 'RI_NOISE' ) ), 'noise type is case sensitive' );
  assert_eq( $before, mw_state(), 'nothing changed' );
  assert_eq( 0, count( mw_obs( "tbl <> 'operationRecord'" ) ), 'no write to any record table' );

  foreach ( array( 'model', 'noise' ) as $kind )
  {
    assert_eq( 'INVALID_PAYLOAD', mw_delete( $db, $kind, 'alice', 'not-a-guid', $rev, 1 )['outcome'], "$kind delete bad key" );
    assert_eq( 'INVALID_PAYLOAD', mw_delete( $db, $kind, 'alice', uuid(), null, 1 )['outcome'], "$kind delete no revision" );
    assert_eq( 'INVALID_PAYLOAD', mw_delete( $db, $kind, 'alice', uuid(), $rev, 0 )['outcome'], "$kind delete zero ID" );
    assert_eq( 'INCOMPATIBLE_CONTRACT', mw_delete( $db, $kind, 'alice', uuid(), $rev, 1, 2 )['outcome'], "$kind delete contract 2" );
  }
  assert_eq( $before, mw_state(), 'nothing changed' );
}

function test_mw_values_the_columns_accept_are_accepted()
{
  mw_seed();
  $db = mw_connect();
  foreach ( array( array( 0, 0 ), array( -1.5e-7, 1e10 ), array( 3, 4 ), array( 0.1, 0.2 ) ) as $i => $v )
  {
    $g = uuid();
    assert_eq( 'SAVED', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', $g, array( 'variance' => $v[0], 'meniscus' => $v[1], 'description' => str_repeat( 'é', 160 ), 'xml' => '' ) ) )['outcome'], "case $i" );
    $row = mw_row( "SELECT variance, meniscus, description, xml FROM model WHERE modelGUID = '$g'" );
    assert_eq( array( (float) $v[0], (float) $v[1] ), array( (float) $row['variance'], (float) $row['meniscus'] ), "case $i numbers round trip" );
    assert_eq( 160, mb_strlen( $row['description'] ), "case $i description" );
  }
  $big = str_repeat( '<p a="1">x</p>', 200000 );
  $g   = uuid();
  assert_eq( 'SAVED', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', $g, array( 'xml' => $big ) ) )['outcome'], 'a 3 MB model' );
  $got = mw_row( "SELECT MD5( xml ) AS m, LENGTH( xml ) AS n FROM model WHERE modelGUID = '$g'" );
  assert_eq( array( md5( $big ), strlen( $big ) ), array( $got['m'], (int) $got['n'] ), 'the large xml is stored intact' );
}

// Atomicity

function mw_failure_points()
{
  return array(
    'create model' => array( array( 'operationRecord', 1 ), array( 'model', 1 ), array( 'modelPerson', 1 ), array( 'model', 2 ), array( 'operationRecord', 2 ) ),
    'edit model'   => array( array( 'operationRecord', 1 ), array( 'model', 1 ), array( 'model', 2 ), array( 'operationRecord', 2 ) ),
    'create noise' => array( array( 'operationRecord', 1 ), array( 'noise', 1 ), array( 'model', 1 ), array( 'operationRecord', 2 ) ),
    'edit noise'   => array( array( 'operationRecord', 1 ), array( 'noise', 1 ), array( 'model', 1 ), array( 'operationRecord', 2 ) ),
    'delete model' => array( array( 'operationRecord', 1 ), array( 'noise', 1 ), array( 'noise', 2 ), array( 'modelPerson', 1 ), array( 'model', 1 ), array( 'operationRecord', 2 ) ),
    'delete noise' => array( array( 'operationRecord', 1 ), array( 'noise', 1 ), array( 'model', 1 ), array( 'operationRecord', 2 ) ),
  );
}

function mw_run_case( $db, $case, $rev )
{
  $ids = mw_ids();
  switch ( $case )
  {
    case 'create model': return mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid() ) );
    case 'edit model':   return mw_save_model( $db, 'alice', uuid(), $rev, mw_model_body( 'edit', $ids['M1'] ) );
    case 'create noise': return mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', uuid() ) );
    case 'edit noise':   return mw_save_noise( $db, 'alice', uuid(), $rev, mw_noise_body( 'edit', $ids['N1'], array( 'description' => 'edited' ) ) );
    case 'delete model': return mw_delete( $db, 'model', 'alice', uuid(), $rev, 1 );
    default:             return mw_delete( $db, 'noise', 'alice', uuid(), $rev, 1 );
  }
}

function test_mw_a_failure_at_every_write_leaves_the_complete_previous_state()
{
  foreach ( mw_failure_points() as $case => $points )
    foreach ( $points as $pt )
    {
      list( $tbl, $n ) = $pt;
      mw_seed();
      $db     = mw_connect();
      $rev    = mw_rev( 1 );
      $before = mw_state();
      mw_arm( $tbl, $n );
      $row = mw_run_case( $db, $case, $rev );
      assert_eq( 'WRITE_FAILED', $row['outcome'], "$case failing write $n on $tbl" );
      assert_eq( null, $row[ array_keys( $row )[1] ], "$case $tbl#$n no identity" );
      assert_eq( $before, mw_state(), "$case $tbl#$n: the complete previous state, no revision, no operation record" );
      assert_true( count( mw_obs( "tbl = '$tbl'" ) ) >= $n, "$case $tbl#$n: the observation log shows the writes that happened" );
      assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$case $tbl#$n: no transaction left open" );
      mw_disarm();
      $ok = mw_run_case( $db, $case, $rev );
      assert_true( in_array( $ok['outcome'], array( 'SAVED', 'DELETED' ), true ), "$case $tbl#$n: a clean retry succeeds" );
    }
}

function test_mw_an_observer_sees_only_complete_states_during_the_save()
{
  mw_seed();
  $db     = mw_connect();
  $obs    = mw_connect( 'reader' );
  $before = mw_state();
  mw_arm( 'modelPerson', 1, 'sleep', 3 );
  tl_async( $db, mw_sql( $db, 'save_model', 'alice', uuid(), null, mw_model_body( 'create', uuid() ) ) );
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && $asleep < 1 )
  {
    usleep( 100000 );
    $root   = mw_connect( 'root' );
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep'" );
    $root->close();
  }
  assert_true( $asleep >= 1, 'the save is asleep inside its owner link write' );
  assert_eq( $before, mw_state( $obs ), 'during the open transaction the observer sees the previous state only' );
  assert_eq( 'SAVED', tl_reap( $db )[0]['outcome'], 'save finishes' );
  mw_disarm();
  assert_eq( 4, mw_count( 'SELECT COUNT(*) FROM modelPerson' ), 'the committed state is complete: every model has an owner' );
  assert_eq( 0, mw_count( 'SELECT COUNT(*) FROM model WHERE modelID NOT IN ( SELECT modelID FROM modelPerson )' ), 'no ownerless model' );
}

function test_mw_every_write_is_attributed_to_the_verified_person()
{
  mw_seed();
  $db  = mw_connect();
  $ids = mw_ids();
  assert_eq( 'SAVED', mw_save_model( $db, 'admin', uuid(), mw_rev( 1 ), mw_model_body( 'edit', $ids['M1'] ) )['outcome'], 'admin edits alice\'s model' );
  assert_eq( 'DELETED', mw_delete( $db, 'model', 'admin', uuid(), mw_rev( 3 ), 3 )['outcome'], 'admin deletes alice\'s model' );
  $rows = mw_obs();
  assert_true( count( $rows ) >= 5, 'writes were observed' );
  foreach ( $rows as $r )
    assert_eq( 4, (int) $r['actor'], "{$r['tbl']} {$r['op']} attributed to the admin" );
}

// The use rule: a model named by a GMP run's analysis link is refused

function mw_link( $key, $modelID, $linkID = 2 )
{
  $f = mw_connect( 'fixture' );
  $f->query( "INSERT INTO autoflowModelsLink ( autoflowAnalysisID, modelsDesc, autoflowID )
              VALUES ( $linkID, JSON_OBJECT( '$key', JSON_ARRAY( JSON_OBJECT( 'modelID', '$modelID' ) ) ), 1 )" );
  $f->close();
}

function test_mw_a_model_named_by_a_gmp_analysis_link_is_refused_and_nothing_changes()
{
  foreach ( array( '2DSA_IT', '2DSA_MC', 'PCSA' ) as $key )
  {
    mw_seed();
    mw_link( $key, 1 );
    $db     = mw_connect();
    $before = mw_state();
    $r      = mw_delete( $db, 'model', 'alice', uuid(), mw_rev( 1 ), 1 );
    assert_eq( 'IN_USE', $r['outcome'], "$key: refused" );
    assert_eq( $before, mw_state(), "$key: nothing changed" );
  }
}

function test_mw_the_gmp_use_rule_is_by_model_id_under_the_three_analysis_keys_only()
{
  mw_seed();
  mw_link( '2DSA_IT', 3 );
  mw_link( 'FITMEN', 2, 3 );
  $db = mw_connect();
  assert_eq( 'DELETED', mw_delete( $db, 'model', 'alice', uuid(), mw_rev( 1 ), 1 )['outcome'], 'a model no link names is deleted' );
  assert_eq( 'DELETED', mw_delete( $db, 'model', 'carol', uuid(), mw_rev( 2 ), 2 )['outcome'], 'a model named under another key is deleted' );
  assert_eq( 'IN_USE', mw_delete( $db, 'model', 'admin', uuid(), mw_rev( 3 ), 3 )['outcome'], 'the administrator is refused too' );
  assert_eq( 3, mw_count( 'SELECT COUNT(*) FROM autoflowModelsLink' ), 'the link records are not touched' );
}

function test_mw_a_noise_file_of_a_gmp_model_is_still_deleted()
{
  mw_seed();
  mw_link( '2DSA_IT', 1 );
  $db = mw_connect();
  assert_eq( 'DELETED', mw_delete( $db, 'noise', 'alice', uuid(), mw_rev( 1 ), 1 )['outcome'], 'noise delete' );
}

// Grants

function test_mw_the_execute_only_account_saves_and_cannot_write_directly()
{
  mw_seed();
  $db  = mw_connect();
  $ids = mw_ids();
  assert_eq( 'SAVED', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', uuid() ) )['outcome'], 'save under the allowlist' );
  assert_eq( 'DELETED', mw_delete( $db, 'noise', 'alice', uuid(), mw_rev( 1 ), 1 )['outcome'], 'delete under the allowlist' );
  $before = mw_state();
  foreach ( array( 'DELETE FROM model', 'DELETE FROM noise', 'DELETE FROM modelPerson', 'UPDATE model SET description = 1', 'DELETE FROM operationRecord' ) as $stmt )
    assert_eq( 1142, tl_error_code( function () use ( $db, $stmt ) { $db->query( $stmt ); } ), "direct write refused: $stmt" );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { mw_call( $db, 'model_save_core', 'alice', array( 'model', 1, uuid(), null, '{}' ) ); } ), 'the shared body is not callable' );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { mw_call( $db, 'new_model', 'alice', array( uuid(), 'd', '<x/>', 1, 1, '', 2 ) ); } ), 'the legacy create is not on the allowlist' );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { mw_call( $db, 'delete_model', 'alice', array( 1 ) ); } ), 'the legacy delete is not on the allowlist' );
  assert_eq( $before, mw_state(), 'refused calls changed nothing' );
}

// A caller's open transaction

function test_mw_inside_a_callers_transaction_the_operations_join_it()
{
  mw_seed();
  $db  = mw_connect();
  $ids = mw_ids();
  $db->query( 'START TRANSACTION' );
  $g = uuid();
  assert_eq( 'SAVED', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', $g ) )['outcome'], 'save in the transaction' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the transaction is still open' );
  assert_eq( 'DELETED', mw_delete( $db, 'noise', 'alice', uuid(), mw_rev( 1 ), 2 )['outcome'], 'delete in the transaction' );
  assert_eq( 0, mw_count( "SELECT COUNT(*) FROM model WHERE modelGUID = '$g'" ), 'not visible to others before the commit' );
  $db->query( 'ROLLBACK' );
  assert_eq( 0, mw_count( "SELECT COUNT(*) FROM model WHERE modelGUID = '$g'" ), 'the caller\'s rollback undoes the save' );
  assert_eq( 3, mw_count( 'SELECT COUNT(*) FROM noise' ), 'and the delete' );

  // A refused request inside the transaction undoes only its own writes
  $db->query( 'START TRANSACTION' );
  $g1 = uuid();
  assert_eq( 'SAVED', mw_save_model( $db, 'alice', uuid(), null, mw_model_body( 'create', $g1 ) )['outcome'], 'first save' );
  assert_eq( 'STALE_REVISION', mw_save_model( $db, 'alice', uuid(), 1, mw_model_body( 'edit', $ids['M1'] ) )['outcome'], 'refused save' );
  mw_arm( 'noise', 1 );
  assert_eq( 'WRITE_FAILED', mw_save_noise( $db, 'alice', uuid(), null, mw_noise_body( 'create', uuid() ) )['outcome'], 'failed save' );
  mw_disarm();
  $db->query( 'COMMIT' );
  assert_eq( 1, mw_count( "SELECT COUNT(*) FROM model WHERE modelGUID = '$g1'" ), 'the first save stands' );
  assert_eq( 3, mw_count( 'SELECT COUNT(*) FROM noise' ), 'the failed noise save left nothing' );
}

// Races

function test_mw_concurrent_identical_requests_commit_once()
{
  mw_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      mw_seed();
      $a   = mw_connect();
      $b   = mw_connect();
      $sql = mw_sql( $a, 'save_model', 'alice', uuid(), null, mw_model_body( 'create', uuid() ) );
      tl_async( $a, $sql );
      tl_async( $b, $sql );
      $ra = tl_reap( $a )[0];
      $rb = tl_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
      assert_eq( array( $ra['model_id'], $ra['model_guid'], $ra['revision'] ), array( $rb['model_id'], $rb['model_guid'], $rb['revision'] ), "round $round same identity and revision" );
      assert_eq( 4, mw_count( 'SELECT COUNT(*) FROM model' ), "round $round one new model" );
      assert_eq( 1, mw_count( 'SELECT COUNT(*) FROM operationRecord' ), "round $round one record" );
    }
  } );
}

function test_mw_racing_edits_from_one_revision_commit_one()
{
  mw_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      mw_seed();
      $ids = mw_ids();
      $rev = mw_rev( 1 );
      $a   = mw_connect();
      $b   = mw_connect();
      tl_async( $a, mw_sql( $a, 'save_model', 'alice', uuid(), $rev, mw_model_body( 'edit', $ids['M1'], array( 'description' => 'from A' ) ) ) );
      tl_async( $b, mw_sql( $b, 'save_model', 'alice', uuid(), $rev, mw_model_body( 'edit', $ids['M1'], array( 'description' => 'from B' ) ) ) );
      $ra = tl_reap( $a )[0];
      $rb = tl_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'SAVED', 'STALE_REVISION' ), $o, "round $round exactly one commits" );
      $win = $ra['outcome'] === 'SAVED' ? $ra : $rb;
      assert_eq( $ra['outcome'] === 'SAVED' ? 'from A' : 'from B', mw_row( 'SELECT description FROM model WHERE modelID = 1' )['description'], "round $round the winner's contents" );
      assert_eq( (int) $win['revision'], mw_rev( 1 ), "round $round winner revision is stored" );
    }
  } );
}

function test_mw_noise_saves_from_one_revision_commit_one_and_never_lose_the_model_revision()
{
  mw_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      mw_seed();
      $ids = mw_ids();
      $rev = mw_rev( 1 );
      $a   = mw_connect();
      $b   = mw_connect();
      tl_async( $a, mw_sql( $a, 'save_noise', 'alice', uuid(), $rev, mw_noise_body( 'edit', $ids['N1'], array( 'description' => 'from A' ) ) ) );
      tl_async( $b, mw_sql( $b, 'save_noise', 'alice', uuid(), $rev, mw_noise_body( 'edit', $ids['N1'], array( 'description' => 'from B' ) ) ) );
      $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
      sort( $o );
      assert_eq( array( 'SAVED', 'STALE_REVISION' ), $o, "round $round exactly one commits" );
    }
  } );
}

function test_mw_a_noise_save_and_a_model_delete_never_leave_a_noise_file_without_its_model()
{
  mw_without_claim_trigger( function () {
    $outcomes = array();
    for ( $round = 0; $round < 8; $round++ )
    {
      mw_seed();
      $ids = mw_ids();
      $rev = mw_rev( 1 );
      $a   = mw_connect();
      $b   = mw_connect();
      tl_async( $a, mw_sql( $a, 'save_noise', 'alice', uuid(), null, mw_noise_body( 'create', uuid() ) ) );
      tl_async( $b, mw_delete_sql( $b, 'model', 'alice', uuid(), $rev, 1 ) );
      $ra = tl_reap( $a )[0]['outcome'];
      $rb = tl_reap( $b )[0]['outcome'];
      $outcomes[ "$ra/$rb" ] = true;
      assert_true( in_array( "$ra/$rb", array( 'SAVED/STALE_REVISION', 'NOT_PERMITTED/DELETED', 'NOT_FOUND/DELETED' ), true ), "round $round: $ra/$rb is a serial result" );
      assert_eq( 0, mw_count( 'SELECT COUNT(*) FROM noise WHERE modelID NOT IN ( SELECT modelID FROM model )' ), "round $round: no noise file without its model" );
      assert_eq( 0, mw_count( 'SELECT COUNT(*) FROM model WHERE modelID NOT IN ( SELECT modelID FROM modelPerson )' ), "round $round: no model without an owner" );
    }
  } );
}

function test_mw_deletes_of_a_model_and_its_noise_file_do_not_deadlock()
{
  mw_without_claim_trigger( function () {
    for ( $round = 0; $round < 8; $round++ )
    {
      mw_seed();
      $rev = mw_rev( 1 );
      $a   = mw_connect();
      $b   = mw_connect();
      tl_async( $a, mw_delete_sql( $a, 'model', 'alice', uuid(), $rev, 1 ) );
      tl_async( $b, mw_delete_sql( $b, 'noise', 'alice', uuid(), $rev, 1 ) );
      $ra = tl_reap( $a )[0]['outcome'];
      $rb = tl_reap( $b )[0]['outcome'];
      assert_true( in_array( "$ra/$rb", array( 'DELETED/NOT_FOUND', 'DELETED/NOT_PERMITTED', 'DELETED/STALE_REVISION', 'STALE_REVISION/DELETED' ), true ), "round $round: $ra/$rb is a serial result" );
      assert_eq( 0, mw_count( 'SELECT COUNT(*) FROM noise WHERE modelID NOT IN ( SELECT modelID FROM model )' ), "round $round: no noise file without its model" );
    }
  } );
}

function test_mw_two_deletes_of_the_same_record_with_different_keys_delete_once()
{
  mw_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      mw_seed();
      $rev = mw_rev( 1 );
      $a   = mw_connect();
      $b   = mw_connect();
      tl_async( $a, mw_delete_sql( $a, 'model', 'alice', uuid(), $rev, 1 ) );
      tl_async( $b, mw_delete_sql( $b, 'model', 'alice', uuid(), $rev, 1 ) );
      $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
      sort( $o );
      assert_eq( 'DELETED', $o[0], "round $round one deletes" );
      assert_true( in_array( $o[1], array( 'NOT_FOUND', 'NOT_PERMITTED' ), true ), "round $round the other finds it gone" );
    }
  } );
}

// A copy of the SQL with the model lock removed must lose an update: the racing test above can fail.
function test_mw_negative_control_without_the_model_lock_both_racing_edits_commit()
{
  $src = cfg( 'sqldir' );
  $tmp = sys_get_temp_dir() . '/us3_mw_nolock_' . getmypid();
  mkdir( $tmp );
  foreach ( array_merge( glob( "$src/*.sql" ), glob( "$src/*.tsv" ) ) as $f )
    copy( $f, "$tmp/" . basename( $f ) );
  $sql    = file_get_contents( "$tmp/us3_model_save_procs.sql" );
  $needle = "FROM   model WHERE modelID = l_model_id FOR UPDATE;";
  assert_true( strpos( $sql, $needle ) !== false, 'the lock statement is where the control expects it' );
  file_put_contents( "$tmp/us3_model_save_procs.sql", str_replace( $needle, "FROM   model WHERE modelID = l_model_id;", $sql ) );

  $name = cfg( 'db' ) . '_mwnl';
  load_instance( $name, null, $tmp );
  $root = connect( 'root' );
  $root->select_db( $name );
  mw_insert_people( $root );
  $ids = mw_ids();
  $root->query( "INSERT INTO model ( modelID, modelGUID, description ) VALUES ( 1, '{$ids['M1']}', 'M1' )" );
  $root->query( 'INSERT INTO modelPerson ( modelID, personID ) VALUES ( 1, 2 )' );
  $both = 0;
  for ( $round = 0; $round < 10 && $both === 0; $round++ )
  {
    $rev = (int) q1( $root, 'SELECT rowVersion FROM model WHERE modelID = 1' );
    $a   = mw_connect( 'root', $name );
    $b   = mw_connect( 'root', $name );
    tl_async( $a, mw_sql( $a, 'save_model', 'alice', uuid(), $rev, mw_model_body( 'edit', $ids['M1'], array( 'description' => "A$round" ) ) ) );
    tl_async( $b, mw_sql( $b, 'save_model', 'alice', uuid(), $rev, mw_model_body( 'edit', $ids['M1'], array( 'description' => 'B' ) ) ) );
    $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
    if ( $o === array( 'SAVED', 'SAVED' ) )
      $both++;
  }
  $root->query( "DROP DATABASE `$name`" );
  foreach ( glob( "$tmp/*" ) as $f )
    unlink( $f );
  rmdir( $tmp );
  assert_true( $both > 0, 'without the lock both edits from one revision committed in some round (lost update)' );
}
