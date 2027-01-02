<?php
// Keys, indexes and tables that coordinated locking needs.

function test_link_tables_refuse_duplicate_keys()
{
  $app = connect( 'app' );
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $rows = array( 'protocolPerson' => 'protocolID, personID', 'protocolAprofile' => 'protocolID, aprofileID',
                 'experimentPerson' => 'experimentID, personID',
                 'experimentSolutionChannel' => 'experimentID, solutionID, channelID',
                 'projectPerson' => 'projectID, personID', 'imagePerson' => 'imageID, personID',
                 'imageProject' => 'imageID, projectID' );
  foreach ( $rows as $table => $cols )
  {
    $values = implode( ', ', array_fill( 0, count( explode( ',', $cols ) ), 1 ) );
    $app->query( "INSERT INTO $table ( $cols ) VALUES ( $values )" );
    $refused = false;
    try
    {
      $app->query( "INSERT INTO $table ( $cols ) VALUES ( $values )" );
    }
    catch ( mysqli_sql_exception $e )
    {
      $refused = ( $e->getCode() === 1062 );
    }
    assert_true( $refused, "$table refuses a duplicate key" );
    $app->query( "DELETE FROM $table" );
  }
}

function test_locking_predicates_use_an_index()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $wanted = array( 'autoflowAnalysis' => 'autoflowID', 'autoflowAnalysisHistory' => 'autoflowID',
                   'noise' => 'modelID', 'pcsa_modelrecs' => 'modelID', 'radialCalibration' => 'rotorCalID',
                   'autoflowReportItem' => 'reportID', 'autoflowModelsLink' => 'autoflowID',
                   'autoflowReport' => 'aprofileID', 'autoflowReportRunState' => 'autoflowID' );
  foreach ( $wanted as $table => $col )
    assert_eq( 1, q1( $root, "SELECT COUNT(*) > 0 FROM information_schema.STATISTICS
                               WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$table'
                                 AND COLUMN_NAME = '$col' AND SEQ_IN_INDEX = 1" ), "$table.$col indexed" );
  foreach ( array( 'extinctionProfile', 'spectrum' ) as $table )
    assert_eq( 2, q1( $root, "SELECT MAX(SEQ_IN_INDEX) FROM information_schema.STATISTICS
                               WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = '$table'
                                 AND INDEX_NAME = 'ndx_component_type_ID'" ), "$table (componentType, componentID)" );
}

function test_solution_guid_is_required_and_unique()
{
  $app  = connect( 'app' );
  $guid = uuid();
  $app->query( "INSERT INTO solution ( solutionGUID, description ) VALUES ( '$guid', 'sf-a' )" );
  foreach ( array( "'$guid'", 'NULL' ) as $v )
  {
    $refused = false;
    try
    {
      $app->query( "INSERT INTO solution ( solutionGUID, description ) VALUES ( $v, 'sf-b' )" );
    }
    catch ( mysqli_sql_exception $e )
    {
      $refused = true;
    }
    assert_true( $refused, "solutionGUID $v refused" );
  }
}

function test_create_buffer_component_takes_a_fresh_id_after_a_delete()
{
  $db  = connect();
  $app = connect( 'app' );
  $max = (int) q1( $app, 'SELECT MAX(bufferComponentID) FROM bufferComponent' );
  // Before the fix the new ID was COUNT(*) + 1, which collides once any component has been deleted
  $app->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $app->query( 'DELETE FROM bufferComponent WHERE bufferComponentID = 1' );

  $r = call_proc( $db, 'create_buffer_component', 'analyst',
                  array( uuid(), 'sf-component', 'mM', '0-1', 0, '1 2', '3 4' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'created' );
  $id = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
  assert_true( $id > $max, "new ID $id above every existing one ($max)" );
  assert_eq( 'sf-component', q1( $app, "SELECT description FROM bufferComponent WHERE bufferComponentID = $id" ), 'LAST_INSERT_ID is the new row' );
}

function profile_xml( $channels )
{
  $x = "<?xml version=\"1.0\"?>\n<!DOCTYPE US_AnaProfile>\n<AnalysisProfileData version=\"1.0\">\n <analysis_profile>\n";
  foreach ( $channels as $ids )
    $x .= "  <channel_parms channel=\"1A\" report_id=\"$ids\" report_guid=\"\"/>\n";
  return $x . " </analysis_profile>\n</AnalysisProfileData>\n";
}

function new_report_row( $app )
{
  $app->query( "INSERT INTO autoflowReport ( reportGUID, channelName ) VALUES ( UUID(), '1A' )" );
  return $app->insert_id;
}

function test_new_aprofile_links_the_reports_its_xml_names()
{
  $db  = connect();
  $app = connect( 'app' );
  $r1 = new_report_row( $app );
  $r2 = new_report_row( $app );
  $r3 = new_report_row( $app );

  $r = call_proc( $db, 'new_aprofile', 'analyst', array( uuid(), 'sf-profile-1', profile_xml( array( "$r1,$r2", "$r3" ) ), '{}', '{}' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'profile saved' );
  assert_eq( 0, (int) $r[0][0]['reportLinkStatus'], 'all linked' );
  $p1 = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
  assert_eq( 3, q1( $app, "SELECT COUNT(*) FROM autoflowReport WHERE aprofileID = $p1" ), 'three reports linked' );

  // A second profile naming an already linked report leaves it and says so
  $r4 = new_report_row( $app );
  $r = call_proc( $db, 'new_aprofile', 'analyst', array( uuid(), 'sf-profile-2', profile_xml( array( "$r2,$r4" ) ), '{}', '{}' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'second profile saved' );
  assert_eq( 562, (int) $r[0][0]['reportLinkStatus'], 'linked elsewhere reported' );
  assert_eq( (string) $r2, $r[0][0]['reportsLinkedElsewhere'], 'names the report' );
  assert_eq( $p1, (int) q1( $app, "SELECT aprofileID FROM autoflowReport WHERE reportID = $r2" ), 'existing link kept' );
  $p2 = (int) q1( $db, 'SELECT @LAST_INSERT_ID' );
  assert_eq( $p2, (int) q1( $app, "SELECT aprofileID FROM autoflowReport WHERE reportID = $r4" ), 'new report linked' );
}

function test_triple_dropped_is_kept_per_run()
{
  $db  = connect();
  $app = connect( 'app' );
  $rep = new_report_row( $app );
  list( $runA ) = new_run();
  list( $runB ) = new_run();
  list( $runC ) = new_run();

  call_proc( $db, 'update_autoflow_report_at_import_for_run', 'analyst', array( $runA, $rep, '1A:260' ) );
  call_proc( $db, 'update_autoflow_report_at_import_for_run', 'analyst', array( $runB, $rep, '2B:280' ) );

  $read = function ( $run ) use ( $db, $rep ) {
    $sets = call_proc( $db, 'get_report_info_by_id_for_run', 'analyst', array( $run, $rep ) );
    assert_eq( config_code( 'OK' ), (int) $sets[0][0]['status'], "read for run $run" );
    return $sets[1][0];
  };
  assert_eq( '1A:260', $read( $runA )['tripleDropped'], 'run A keeps its own value' );
  assert_eq( 0, (int) $read( $runA )['tripleDroppedLegacy'], 'run A value is per run' );
  assert_eq( '2B:280', $read( $runB )['tripleDropped'], 'run B keeps its own value' );

  // A run with no value of its own reads the shared column, marked legacy; the shared column still updates
  assert_eq( '2B:280', $read( $runC )['tripleDropped'], 'shared value' );
  assert_eq( 1, (int) $read( $runC )['tripleDroppedLegacy'], 'marked legacy' );
  assert_eq( '2B:280', q1( $app, "SELECT tripleDropped FROM autoflowReport WHERE reportID = $rep" ), 'shared column updated' );
}

// Lab, instrument and permit so analyst can be the operator of a new experiment.
function experiment_setup()
{
  static $ids = null;
  if ( $ids === null )
  {
    $app = connect( 'app' );
    $app->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'sf-lab' )" );
    $lab = $app->insert_id;
    $app->query( "INSERT INTO instrument ( labID, name, radialCalID, opsys1, opsys2, opsys3 ) VALUES ( $lab, 'sf-instrument', 0, 'UV/visible', '(not installed)', '(not installed)' )" );
    $inst = $app->insert_id;
    $app->query( "INSERT INTO permits ( personID, instrumentID ) VALUES ( 2, $inst )" );
    $ids = array( $lab, $inst );
  }
  return $ids;
}

function new_experiment_call( $db, $who, $runID, $owner )
{
  list( $lab, $inst ) = experiment_setup();
  $r = call_proc( $db, 'new_experiment', $who, array( uuid(), null, $runID, $lab, $inst, 2, null, null, 'velocity',
                                                      'RA', '', 20.0, 'sf', '', '', $owner ) );
  return array( (int) $r[0][0]['status'], (int) q1( $db, 'SELECT @LAST_INSERT_ID' ) );
}

function reservations( $person, $runID )
{
  return (int) q1( connect( 'app' ), "SELECT COUNT(*) FROM experimentRunReservation WHERE personID = $person AND runID = '$runID'" );
}

function test_run_ids_are_reserved_per_investigator()
{
  $db = connect();
  list( $status, $e1 ) = new_experiment_call( $db, 'analyst', 'sf-run-1', 2 );
  assert_eq( config_code( 'OK' ), $status, 'first experiment' );
  assert_eq( 1, reservations( 2, 'sf-run-1' ), 'reserved' );

  list( $status ) = new_experiment_call( $db, 'analyst', 'sf-run-1', 2 );
  assert_eq( 403, $status, 'second experiment with the run ID refused' );
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM experiment WHERE runID = 'sf-run-1'" ), 'no second experiment' );

  // An administrator creating for the investigator is refused too, though the administrator has no such run
  list( $status ) = new_experiment_call( $db, 'admin', 'sf-run-1', 2 );
  assert_eq( 403, $status, 'refused for the investigator, whoever creates it' );

  // The same spelling for another person must not make either lookup ambiguous.
  list( $status, $other ) = new_experiment_call( $db, 'admin', 'SF-RUN-1', 3 );
  assert_eq( 0, $status, 'another investigator may use that run ID' );
  foreach ( array( 2 => $e1, 3 => $other ) as $person => $expected )
  {
    $r = call_proc( $db, 'get_experiment_info_by_runID', 'admin', array( 'sf-run-1', $person ) );
    assert_eq( $expected, (int) $r[1][0]['experimentID'], 'lookup scoped to the investigator' );
  }

  // Rename frees the old run ID and reserves the new one
  list( $lab, $inst ) = experiment_setup();
  $guid = q1( $db, "SELECT experimentGUID FROM experiment WHERE experimentID = $e1" );
  $r = call_proc( $db, 'update_experiment', 'analyst', array( $e1, $guid, null, 'sf-run-2', $lab, $inst, 2, null, null,
                                                              'velocity', 'RA', '', 20.0, 'sf', '', '' ) );
  assert_eq( config_code( 'OK' ), (int) $r[0][0]['status'], 'renamed' );
  assert_eq( 0, reservations( 2, 'sf-run-1' ), 'old run ID released' );
  assert_eq( 1, reservations( 2, 'sf-run-2' ), 'new run ID reserved' );

  // Delete releases it
  $r = call_proc( $db, 'delete_experiment', 'analyst', array( $e1 ) );
  assert_eq( 0, reservations( 2, 'sf-run-2' ), 'released on delete' );
  list( $status ) = new_experiment_call( $db, 'analyst', 'sf-run-2', 2 );
  assert_eq( config_code( 'OK' ), $status, 'run ID usable again after delete' );
}

function test_existing_duplicate_run_ids_share_one_reservation()
{
  $db  = connect();
  $app = connect( 'app' );
  list( $status, $e1 ) = new_experiment_call( $db, 'analyst', 'sf-dup', 2 );
  // An existing duplicate from before reservations: copy the experiment row with a new GUID
  $app->query( "INSERT INTO experiment ( projectID, runID, labID, instrumentID, operatorID, experimentGUID, type, runType, runTemp, label, comment, centrifugeProtocol, dateBegin )
                SELECT projectID, runID, labID, instrumentID, operatorID, UUID(), type, runType, runTemp, label, comment, centrifugeProtocol, dateBegin
                FROM experiment WHERE experimentID = $e1" );
  $e2 = $app->insert_id;
  $app->query( "INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( $e2, 2 )" );

  foreach ( array( 'admin', 'analyst' ) as $who )
  {
    $r = call_proc( $db, 'get_experiment_info_by_runID', $who, array( 'SF-DUP', 2 ) );
    assert_eq( 403, (int) $r[0][0]['status'], "reject ambiguous run for $who" );
    assert_eq( 1, count( $r ), 'no arbitrary experiment returned' );
  }
  call_proc( $db, 'delete_experiment', 'analyst', array( $e1 ) );
  assert_eq( 1, reservations( 2, 'sf-dup' ), 'kept while another experiment uses it' );
  call_proc( $db, 'delete_experiment', 'analyst', array( $e2 ) );
  assert_eq( 0, reservations( 2, 'sf-dup' ), 'released with the last one' );
  $r = call_proc( $db, 'get_experiment_info_by_runID', 'analyst', array( 'sf-dup', 2 ) );
  assert_eq( 301, (int) $r[0][0]['status'], 'no match still returns NOROWS' );
}

function test_a_failed_experiment_save_leaves_no_reservation()
{
  $db = connect();
  list( $lab, $inst ) = experiment_setup();
  // A project that does not exist fails the experiment insert on its foreign key
  $r = null;
  try
  {
    $r = call_proc( $db, 'new_experiment', 'analyst', array( uuid(), 999999, 'sf-fail', $lab, $inst, 2, null, null, 'velocity',
                                                             'RA', '', 20.0, 'sf', '', '', 2 ) );
  }
  catch ( mysqli_sql_exception $e )
  {
  }
  assert_eq( 0, reservations( 2, 'sf-fail' ), 'no reservation left by the failed create' );
  list( $status ) = new_experiment_call( $db, 'analyst', 'sf-fail', 2 );
  assert_eq( config_code( 'OK' ), $status, 'the run ID can still be used' );

  // A failed rename leaves the new run ID free
  list( , $e1 ) = new_experiment_call( $db, 'analyst', 'sf-rename-from', 2 );
  $guid = q1( $db, "SELECT experimentGUID FROM experiment WHERE experimentID = $e1" );
  try
  {
    call_proc( $db, 'update_experiment', 'analyst', array( $e1, $guid, 999999, 'sf-rename-to', $lab, $inst, 2, null, null,
                                                           'velocity', 'RA', '', 20.0, 'sf', '', '' ) );
  }
  catch ( mysqli_sql_exception $e )
  {
  }
  assert_eq( 0, reservations( 2, 'sf-rename-to' ), 'no reservation left by the failed rename' );
  assert_eq( 1, reservations( 2, 'sf-rename-from' ), 'the old run ID still reserved' );
}

function test_the_duplicate_run_id_check_is_the_investigators()
{
  $db = connect();
  // The operator's own run ID does not stop the same run ID for another investigator
  list( $status ) = new_experiment_call( $db, 'analyst', 'sf-shared-name', 2 );
  assert_eq( config_code( 'OK' ), $status, 'operator, own run' );
  list( $status ) = new_experiment_call( $db, 'analyst', 'sf-shared-name', 3 );
  assert_eq( config_code( 'OK' ), $status, 'operator, the same run ID for another investigator' );
}

function test_report_and_reservation_foreign_keys()
{
  $db = connect( 'app' );
  list( $run ) = new_run();
  $report = new_report_row( $db );
  foreach ( array(
    "UPDATE autoflowReport SET aprofileID = -1 WHERE reportID = $report",
    "INSERT INTO autoflowReportRunState (autoflowID, reportID) VALUES (-1, $report)",
    "INSERT INTO autoflowReportRunState (autoflowID, reportID) VALUES ($run, -1)",
    "INSERT INTO experimentRunReservation (personID, runID) VALUES (-1, 'missing')"
  ) as $sql )
  {
    try
    {
      $db->query( $sql );
      throw new TestFailure( "accepted missing parent: $sql" );
    }
    catch ( mysqli_sql_exception $e )
    {
      assert_eq( 1452, $e->getCode(), $sql );
    }
  }
}

function test_reviewed_enum_defaults_and_overrides()
{
  $db = connect( 'app' );
  $db->query( "SET SESSION sql_mode = 'STRICT_TRANS_TABLES'" );
  $db->query( "INSERT INTO autoflow (protName) VALUES ('default-radius')" );
  assert_eq( 'YES', q1( $db, "SELECT corrRadii FROM autoflow WHERE ID = {$db->insert_id}" ), 'implicit radius correction' );
  $db->query( "INSERT INTO autoflow (protName, corrRadii) VALUES ('explicit-radius', 'NO')" );
  assert_eq( 'NO', q1( $db, "SELECT corrRadii FROM autoflow WHERE ID = {$db->insert_id}" ), 'explicit radius correction' );
  $db->query( "INSERT INTO spectrum (componentID, lambda, molarCoefficient) VALUES (1, 280, 1)" );
  assert_eq( 'Buffer', q1( $db, "SELECT componentType FROM spectrum WHERE spectrumID = {$db->insert_id}" ), 'implicit spectrum type' );
  $db->query( "INSERT INTO spectrum (componentID, lambda, molarCoefficient, componentType) VALUES (1, 280, 1, 'Analyte')" );
  assert_eq( 'Analyte', q1( $db, "SELECT componentType FROM spectrum WHERE spectrumID = {$db->insert_id}" ), 'explicit spectrum type' );
}

function test_run_identity_is_stable_across_case_and_legacy_duplicates()
{
  $db = connect();
  $app = connect( 'app' );
  list( $lab, $inst ) = experiment_setup();
  list( $status, $id ) = new_experiment_call( $db, 'analyst', 'Identity-A', 2 );
  assert_eq( 0, $status, 'create' );
  $guid = q1( $db, "SELECT experimentGUID FROM experiment WHERE experimentID = $id" );
  $save = function ( $input, $name ) use ( $db, $id, $lab, $inst ) {
    $r = call_proc( $db, 'update_experiment', 'analyst', array( $id, $input, null, $name, $lab, $inst, 2,
                  null, null, 'velocity', 'RA', '', 20.0, 'sf', '', '' ) );
    return (int) $r[0][0]['status'];
  };
  assert_eq( 403, new_experiment_call( $db, 'analyst', 'identity-a', 2 )[0], 'case variant is taken' );
  assert_eq( 204, $save( uuid(), 'identity-b' ), 'reject a different GUID' );
  assert_eq( 204, $save( null, 'identity-b' ), 'reject missing GUID' );
  assert_eq( 0, reservations( 2, 'identity-b' ), 'failed update did not reserve a new name' );
  assert_eq( 'Identity-A', q1( $db, "SELECT runID FROM experiment WHERE experimentID = $id" ), 'original name' );
  assert_eq( 0, $save( strtoupper( $guid ), 'identity-a' ), 'case-only rename' );
  assert_eq( $guid, q1( $db, "SELECT experimentGUID FROM experiment WHERE experimentID = $id" ), 'original GUID' );
  assert_eq( 'identity-a', q1( $db, "SELECT runID FROM experimentRunReservation WHERE personID = 2 AND runID = 'Identity-A'" ), 'reservation spelling' );
  $app->query( "UPDATE experiment SET experimentGUID = NULL WHERE experimentID = $id" );
  assert_eq( 0, $save( $guid, 'identity-a' ), 'fill a missing legacy GUID once' );
  assert_eq( 204, $save( uuid(), 'identity-a' ), 'assigned GUID is protected' );
  foreach ( array( 'analyst', 'admin' ) as $who )
  {
    $r = call_proc( $db, 'get_experiment_info_by_runID', $who, array( 'IDENTITY-A', 2 ) );
    assert_eq( $id, (int) $r[1][0]['experimentID'], "unambiguous lookup for $who" );
  }
}

function test_reservations_follow_account_deletion_and_rollback()
{
  $db = connect( 'app' );
  list( $status, $id ) = new_experiment_call( connect(), 'analyst', 'sf-remove-account', 3 );
  assert_eq( 0, $status, 'create experiment for second investigator' );
  $db->begin_transaction();
  try
  {
    $db->query( 'DELETE FROM people WHERE personID = 3' );
    assert_eq( 0, (int) q1( $db, 'SELECT COUNT(*) FROM experimentRunReservation WHERE personID = 3' ), 'reservations removed' );
    assert_eq( 1, (int) q1( $db, "SELECT COUNT(*) FROM experiment WHERE experimentID = $id" ), 'experiment retained' );
  }
  finally
  {
    $db->rollback();
  }
  assert_eq( 1, reservations( 3, 'sf-remove-account' ), 'rollback restores reservation' );
}
