<?php
// Experiment import and analysis records. Each test names the 4.2 behavior it differs from.
// Builds on the account fixture (101..108: level 0,1,2,3,4,5,9,0) and import_fixture() of access_test.php:
// experiments 9401 and 9402 (operator 103) and 9403 (operator 105), each with record person 104.

function s2_root()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  return $root;
}

// Experiment data: raw data, edit profile, model (+ owners), noise, model record, report, timestate
function s2_data( $root, $x, $owner )
{
  $n  = $x - 9400;
  $id = array( 'x' => $x, 'raw' => 9800 + $n, 'edit' => 9810 + $n, 'model' => 9820 + $n, 'noise' => 9830 + $n,
               'mrecs' => 9840 + $n, 'report' => 9850 + $n, 'time' => 9860 + $n,
               'editGUID' => uuid(), 'modelGUID' => uuid(), 'noiseGUID' => uuid(), 'mrecsGUID' => uuid() );
  $root->query( "SET SESSION sql_mode = ''" );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( "INSERT INTO rawData ( rawDataID, rawDataGUID, experimentID, solutionID, channelID ) VALUES ( {$id['raw']}, UUID(), $x, 1, 1 )" );
  $root->query( "INSERT INTO editedData ( editedDataID, rawDataID, editGUID, label, filename ) VALUES ( {$id['edit']}, {$id['raw']}, '{$id['editGUID']}', 'l', 'f' )" );
  $root->query( "INSERT INTO model ( modelID, editedDataID, modelGUID, description ) VALUES ( {$id['model']}, {$id['edit']}, '{$id['modelGUID']}', 'm' )" );
  $root->query( "INSERT INTO modelPerson ( modelID, personID ) VALUES ( {$id['model']}, $owner )" );
  $root->query( "INSERT INTO noise ( noiseID, noiseGUID, editedDataID, modelID, modelGUID, description ) VALUES ( {$id['noise']}, '{$id['noiseGUID']}', {$id['edit']}, {$id['model']}, '{$id['modelGUID']}', 'n' )" );
  $root->query( "INSERT INTO pcsa_modelrecs ( mrecsID, editedDataID, modelID, mrecsGUID ) VALUES ( {$id['mrecs']}, {$id['edit']}, {$id['model']}, '{$id['mrecsGUID']}' )" );
  $root->query( "INSERT INTO report ( reportID, reportGUID, experimentID, runID, title ) VALUES ( {$id['report']}, UUID(), $x, 'run$x', 't' )" );
  $root->query( "INSERT INTO timestate ( timestateID, experimentID, filename ) VALUES ( {$id['time']}, $x, 'ts' )" );
  $root->query( "INSERT INTO speedstep ( experimentID ) VALUES ( $x )" );
  $root->query( "INSERT INTO cell ( experimentID ) VALUES ( $x )" );
  $root->query( "INSERT INTO experimentSolutionChannel ( experimentID, solutionID, channelID ) VALUES ( $x, 1, 1 )" );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  return $id;
}

function s2_fixture()
{
  access_reset();
  access_entitle();
  $p    = import_fixture();
  $root = s2_root();
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'modelPerson', 'model', 'noise', 'pcsa_modelrecs', 'report', 'timestate', 'speedstep', 'cell',
                   'experimentSolutionChannel', 'opticalSystemSetting', 'experimentProtocol', 'HPCAnalysisRequest', 'experimentRunReservation' ) as $t )
    $root->query( "DELETE FROM $t" );
  $root->query( 'DELETE FROM editedData WHERE editedDataID > 1' );
  $root->query( 'DELETE FROM rawData' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $root->query( 'UPDATE people SET userlevel = 2 WHERE personID = 102' );
  $root->query( 'INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( 9401, 102 ), ( 9402, 102 ), ( 9402, 103 )' );
  $data = array();
  $data[9402] = s2_data( $root, 9402, 103 );
  $data[9403] = s2_data( $root, 9403, 104 );
  $root->close();
  return array( $p, $data );
}

// Binds 9401 to a delegated run (Alice 104 delegates to Bob 103) and gives it data
function s2_bind( $p, $owner = 102 )
{
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'delegated' );
  $a = (int) accept_call( 103, $p, 104, 's2-' . uuid(), hash( 'sha256', '<x/>' ) )['acceptID'];
  assert_eq( 0, (int) import_call( 103, $a, 9401 )['status'], 'imported' );
  $root = s2_root();
  $data = s2_data( $root, 9401, $owner );
  $root->close();
  return array( $a, $data );
}

function s2call( $proc, $who, $args = array() )
{
  $db  = connect( 'app' );
  $all = array_merge( array( acct_guid( $who ), acct_pw( $who ) ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

function s2status( $proc, $who, $args = array() )
{
  return (int) s2call( $proc, $who, $args )[0][0]['status'];
}

function s2count( $sql )
{
  return (int) q1( connect( 'app' ), $sql );
}

function s2_exists( $x )
{
  return array(
    'experiment' => s2count( "SELECT COUNT(*) FROM experiment WHERE experimentID = $x" ),
    'rawData'    => s2count( "SELECT COUNT(*) FROM rawData WHERE experimentID = $x" ),
    'editedData' => s2count( "SELECT COUNT(*) FROM editedData e JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = $x" ),
    'model'      => s2count( "SELECT COUNT(*) FROM model m JOIN editedData e ON e.editedDataID = m.editedDataID JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = $x" ),
    'noise'      => s2count( "SELECT COUNT(*) FROM noise n JOIN editedData e ON e.editedDataID = n.editedDataID JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = $x" ),
    'report'     => s2count( "SELECT COUNT(*) FROM report WHERE experimentID = $x" ),
    'timestate'  => s2count( "SELECT COUNT(*) FROM timestate WHERE experimentID = $x" ),
  );
}

function s2_deleters( $d )
{
  $x = $d['x'];
  return array(
    'delete_rawData'                => array( $x ),
    'delete_experiment'             => array( $x ),
    'clear_data_for_experiment'     => array( $x ),
    'clear_data_for_experiment_old' => array( $x ),
    'delete_cell_experiments'       => array( $x ),
    'delete_speedsteps'             => array( $x ),
    'delete_experiment_solutions'   => array( $x ),
    'delete_timestate'              => array( $d['time'] ),
    'delete_editedData'             => array( $d['edit'] ),
    'delete_model'                  => array( $d['model'] ),
    'delete_noise'                  => array( $d['noise'] ),
    'delete_mrecs'                  => array( $d['mrecs'] ),
  );
}

function s2_other_rows( $x )
{
  return array( 'cell' => s2count( "SELECT COUNT(*) FROM cell WHERE experimentID = $x" ),
                'speedstep' => s2count( "SELECT COUNT(*) FROM speedstep WHERE experimentID = $x" ),
                'esc' => s2count( "SELECT COUNT(*) FROM experimentSolutionChannel WHERE experimentID = $x" ),
                'mrecs' => s2count( "SELECT COUNT(*) FROM pcsa_modelrecs c JOIN editedData e ON e.editedDataID = c.editedDataID JOIN rawData r ON r.rawDataID = e.rawDataID WHERE r.experimentID = $x" ) );
}

function test_deleters_refuse_a_bound_run_for_its_owner_and_ordinary_runs_behave_as_before()
{
  list( $p, $data ) = s2_fixture();
  list( $a, $bound ) = s2_bind( $p );
  $np = config_code( 'NOTPERMITTED' );
  $before = array( s2_exists( 9401 ), s2_other_rows( 9401 ) );

  // Bound run: refused for the owner (also a record person), the administrators and the delegate
  foreach ( array( 102 => 'an ordinary record person', 104 => 'the investigator', 105 => 'a superuser', 107 => 'a nonstandard administrator', 103 => 'the delegate' ) as $who => $label )
    foreach ( s2_deleters( $bound ) as $proc => $args )
      assert_eq( $np, s2status( $proc, $who, $args ), "$proc is refused for $label on a bound run" );
  assert_eq( $before, array( s2_exists( 9401 ), s2_other_rows( 9401 ) ), 'nothing of the bound run was removed' );
  assert_eq( array(), array_diff( access_audit_actions(), array( 'DELEGATION_CREATE', 'RUN_ACCEPT', 'RUN_IMPORT' ) ), 'a refused delete leaves no audit row' );

  // Ordinary run (still as in 4.2): the record person deletes, and the cascade clears the derived data
  $d = $data[9402];
  foreach ( array( 'delete_mrecs', 'delete_noise', 'delete_model', 'delete_editedData', 'delete_timestate', 'delete_cell_experiments',
                   'delete_speedsteps', 'delete_experiment_solutions' ) as $proc )
    assert_eq( 0, s2status( $proc, 103, s2_deleters( $d )[ $proc ] ), "$proc works on an ordinary run" );
  list( $p2, $data2 ) = s2_fixture();
  $d = $data2[9402];
  // delete_rawData does not clear model records, which refer to the edit profile (as in 4.2)
  assert_eq( 0, s2status( 'delete_mrecs', 103, array( $d['mrecs'] ) ) );
  assert_eq( 0, s2status( 'delete_rawData', 103, array( 9402 ) ), 'delete_rawData works for a record person' );
  assert_eq( array( 'experiment' => 1, 'rawData' => 0, 'editedData' => 0, 'model' => 0, 'noise' => 0, 'report' => 0, 'timestate' => 1 ), s2_exists( 9402 ), 'and clears the derived data (the 4.2 re-save)' );
  assert_true( s2status( 'clear_data_for_experiment', 103, array( 9403 ) ) !== 0, 'a person with no link to the run is refused' );
  assert_eq( 0, s2status( 'delete_mrecs', 104, array( $data2[9403]['mrecs'] ) ) );
  assert_eq( 0, s2status( 'delete_experiment', 104, array( 9403 ) ), 'delete_experiment works for the record person' );
  assert_eq( 0, s2_exists( 9403 )['experiment'], 'and removes the experiment' );
}

function test_the_ordinary_deleters_still_refuse_a_stranger_and_a_level_below_2()
{
  list( $p, $data ) = s2_fixture();
  $np = config_code( 'NOTPERMITTED' );
  assert_true( s2status( 'delete_rawData', 103, array( 9403 ) ) !== 0, 'a level 2 person with no link to the run' );
  foreach ( array( 101, 108 ) as $who )
    assert_true( s2status( 'delete_rawData', $who, array( 9402 ) ) !== 0, "level 0 ($who) is refused" );
  assert_eq( 1, s2_exists( 9403 )['rawData'], 'nothing removed' );
}

function test_the_bound_run_guard_follows_a_group_level_only_while_entitled()
{
  list( $p, $data ) = s2_fixture();
  $g = (int) acall( 'access_group_create', 105, array( 'Managers', '', 3 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 101, array( $g, 102 ) ), 'a level 2 person joins a level 3 group' );
  $root = s2_root();
  $root->query( 'UPDATE people SET userlevel = 1 WHERE personID = 102' );
  $root->query( 'DELETE FROM experimentPerson WHERE personID = 102' );
  $root->close();
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT verify_experiment_permission( '" . acct_guid( 102 ) . "', '" . acct_pw( 102 ) . "', 9403 )" ), 'the group makes the person an administrator of records' );
  assert_eq( 0, s2status( 'delete_timestate', 102, array( $data[9403]['time'] ) ), 'so they delete a timestate they have no link to' );
  access_entitle( -3, -1 );
  assert_true( s2status( 'delete_rawData', 102, array( 9403 ) ) !== 0, 'with the entitlement expired the stored level 1 applies' );
  assert_eq( 1, s2_exists( 9403 )['rawData'], 'nothing removed' );
}

function test_deleting_raw_data_audits_the_counts_and_the_impact_matches()
{
  list( $p, $data ) = s2_fixture();
  $np = config_code( 'NOTPERMITTED' );
  $r  = s2call( 'experiment_delete_impact', 103, array( 9402 ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'a record person reads the impact' );
  assert_eq( 0, (int) $r[0][0]['bound_run'], 'an ordinary run is not bound' );
  $impact = array_column( $r[1], 'item_count', 'item' );
  assert_eq( 1, (int) $impact['rawData'], 'one raw data' );
  assert_eq( 1, (int) $impact['editedData'] );
  assert_eq( 1, (int) $impact['model'] );
  assert_eq( 1, (int) $impact['modelPerson'] );
  assert_eq( 1, (int) $impact['noise'] );
  assert_eq( 1, (int) $impact['pcsa_modelrecs'] );
  assert_eq( 1, (int) $impact['report'] );
  assert_eq( $np, s2status( 'experiment_delete_impact', 103, array( 9403 ) ), 'a person with no link to the run gets no preview' );
  assert_eq( $np, s2status( 'experiment_delete_impact', 102, array( 9403 ) ), 'also for a level 2 stranger' );
  assert_eq( 0, s2status( 'experiment_delete_impact', 105, array( 9403 ) ), 'a superuser reads it' );
  assert_eq( 0, count( access_audit_actions() ), 'the preview audits nothing' );

  assert_eq( 0, s2status( 'delete_mrecs', 103, array( $data[9402]['mrecs'] ) ), 'model records are removed separately, as in 4.2' );
  $impact = array_column( s2call( 'experiment_delete_impact', 103, array( 9402 ) )[1], 'item_count', 'item' );
  assert_eq( 0, (int) $impact['pcsa_modelrecs'] );
  assert_eq( 0, s2status( 'delete_rawData', 103, array( 9402 ) ), 'the delete works as in 4.2' );
  $audit = q( connect( 'app' ), "SELECT actor_personID, target_type, target_id, old_values, new_values FROM access_audit WHERE action = 'EXPERIMENT_DATA_DELETE'" );
  assert_eq( 1, count( $audit ), 'one audit row' );
  assert_eq( 103, (int) $audit[0]['actor_personID'], 'names the actor' );
  assert_eq( '9402', $audit[0]['target_id'] );
  $old = json_decode( $audit[0]['old_values'], true );
  foreach ( $impact as $item => $n )
    assert_eq( (int) $n, (int) $old[ $item ], "the audit counts $item as the preview did" );
  assert_eq( 'delete_rawData', json_decode( $audit[0]['new_values'], true )['procedure'] );

  assert_eq( 0, s2status( 'delete_mrecs', 104, array( $data[9403]['mrecs'] ) ) );
  assert_eq( 0, s2status( 'delete_experiment', 104, array( 9403 ) ), 'delete_experiment too' );
  assert_eq( 0, s2status( 'clear_data_for_experiment', 105, array( 9402 ) ), 'and clear_data_for_experiment' );
  assert_eq( array( 'EXPERIMENT_DATA_DELETE' => 3 ), array_count_values( access_audit_actions() ), 'each leaves one row' );
}

function test_the_atomic_raw_and_edit_deletes_keep_the_authority_and_the_audit_of_the_legacy_deletes()
{
  list( $p, $data ) = s2_fixture();
  $np = config_code( 'NOTPERMITTED' );
  assert_eq( $np, s2status( 'delete_rawData_record', 102, array( $data[9403]['raw'], null ) ), 'a person with no link to the run' );
  assert_eq( $np, s2status( 'delete_editedData_checked', 102, array( $data[9403]['edit'], null ) ), 'also for an edit' );
  assert_eq( 1, s2_exists( 9403 )['rawData'], 'nothing removed' );
  assert_eq( array(), access_audit_actions(), 'and nothing audited' );

  assert_eq( 0, s2status( 'delete_rawData_record', 103, array( $data[9402]['raw'], null ) ), 'the record person deletes a raw record' );
  $audit = q( connect( 'app' ), "SELECT actor_personID, target_id, new_values FROM access_audit WHERE action = 'EXPERIMENT_DATA_DELETE'" );
  assert_eq( 1, count( $audit ), 'one audit row' );
  assert_eq( 103, (int) $audit[0]['actor_personID'], 'names the actor' );
  assert_eq( '9402', $audit[0]['target_id'] );
  assert_eq( 'delete_rawData_record', json_decode( $audit[0]['new_values'], true )['procedure'] );

  list( $a, $b ) = s2_bind( $p );
  assert_eq( $np, s2status( 'delete_rawData_record', 104, array( $b['raw'], null ) ), 'a raw record of a bound run is not deleted, even by an administrator' );
  assert_eq( $np, s2status( 'delete_editedData_checked', 104, array( $b['edit'], null ) ), 'nor an edit' );
  assert_eq( 1, s2_exists( 9401 )['rawData'], 'nothing removed' );
  assert_eq( 1, s2count( "SELECT COUNT(*) FROM access_audit WHERE action = 'EXPERIMENT_DATA_DELETE'" ), 'and the refusals are not audited' );
}

function test_the_impact_preview_of_a_bound_run_says_so()
{
  list( $p, $data ) = s2_fixture();
  list( $a, $bound ) = s2_bind( $p );
  $r = s2call( 'experiment_delete_impact', 104, array( 9401 ) );
  assert_eq( 1, (int) $r[0][0]['bound_run'], 'a bound run is flagged' );
  assert_true( s2status( 'experiment_delete_impact', 102, array( 9401 ) ) !== 0, 'the owner who is not the delegate has no write permission on it' );
}

function test_analysis_writers_need_the_write_permission_on_a_bound_run()
{
  list( $p, $data ) = s2_fixture();
  list( $a, $b ) = s2_bind( $p );
  $np = config_code( 'NOTPERMITTED' );
  $ng = uuid();

  // Bound and open: the delegate and an administrator write, another record person does not (4.2 let them)
  assert_eq( $np, s2status( 'new_model', 102, array( uuid(), 'd', '<m/>', 0.1, 0.2, $b['editGUID'], 102 ) ), 'a record person cannot add a model' );
  assert_eq( 0, s2count( "SELECT COUNT(*) FROM model WHERE editedDataID = {$b['edit']} AND modelID <> {$b['model']}" ), 'and none was stored' );
  assert_eq( 0, s2status( 'new_model', 103, array( uuid(), 'd', '<m/>', 0.1, 0.2, $b['editGUID'], 103 ) ), 'the delegate adds a model' );
  assert_eq( 0, s2status( 'new_model', 104, array( uuid(), 'd', '<m/>', 0.1, 0.2, $b['editGUID'], 104 ) ), 'an administrator adds a model' );
  assert_eq( $np, s2status( 'update_model', 102, array( $b['model'], 'x', '<m/>', 0.1, 0.2, $b['editGUID'] ) ), 'a record person cannot update the model' );
  assert_eq( 0, s2status( 'update_model', 104, array( $b['model'], 'x', '<m/>', 0.1, 0.2, $b['editGUID'] ) ), 'an administrator can' );
  assert_eq( $np, s2status( 'new_noise', 102, array( $ng, $b['edit'], $b['model'], $b['modelGUID'], 'ti_noise', 'n', '<n/>' ) ), 'noise' );
  assert_eq( 0, s2status( 'new_noise', 104, array( uuid(), $b['edit'], $b['model'], $b['modelGUID'], 'ti_noise', 'n', '<n/>' ) ), 'an administrator adds noise' );
  assert_eq( $np, s2status( 'update_noise', 102, array( $b['noise'], $b['noiseGUID'], $b['edit'], $b['model'], $b['modelGUID'], 'ti_noise', 'n2', '<n/>' ) ), 'update noise' );
  assert_eq( $np, s2status( 'new_mrecs', 102, array( uuid(), $b['edit'], $b['model'], $b['modelGUID'], 'r', '<r/>' ) ), 'model records' );
  assert_eq( 0, s2status( 'new_mrecs', 104, array( uuid(), $b['edit'], $b['model'], $b['modelGUID'], 'r', '<r/>' ) ), 'an administrator adds model records' );
  assert_eq( $np, s2status( 'update_mrecs', 102, array( $b['mrecs'], $b['mrecsGUID'], $b['edit'], $b['model'], 'r2', '<r/>' ) ), 'update model records' );
  assert_eq( 0, s2status( 'update_mrecs', 104, array( $b['mrecs'], $b['mrecsGUID'], $b['edit'], $b['model'], 'r2', '<r/>' ) ), 'an administrator updates them' );

  // Revoked: the delegate is refused, the administrator is not
  $deleg = (int) q1( connect( 'app' ), 'SELECT delegationID FROM run_delegation' );
  assert_eq( 0, astatus( 'access_delegation_revoke', 104, array( $deleg ) ), 'revoked' );
  assert_eq( $np, s2status( 'new_model', 103, array( uuid(), 'd', '<m/>', 0.1, 0.2, $b['editGUID'], 103 ) ), 'the delegate is refused once the binding is closed' );
  assert_eq( 0, s2status( 'new_model', 104, array( uuid(), 'd', '<m/>', 0.1, 0.2, $b['editGUID'], 104 ) ), 'the administrator still writes' );

  // Unbound experiment: as before for the record person
  $u = $data[9402];
  assert_eq( 0, s2status( 'new_model', 103, array( uuid(), 'd', '<m/>', 0.1, 0.2, $u['editGUID'], 103 ) ), 'an ordinary run is as before for its owner' );
  assert_eq( 0, s2status( 'update_model', 103, array( $u['model'], 'x', '<m/>', 0.1, 0.2, $u['editGUID'] ) ) );
  assert_eq( 0, s2status( 'new_noise', 103, array( uuid(), $u['edit'], $u['model'], $u['modelGUID'], 'ti_noise', 'n', '<n/>' ) ) );
  assert_eq( 0, s2status( 'new_mrecs', 103, array( uuid(), $u['edit'], $u['model'], $u['modelGUID'], 'r', '<r/>' ) ) );
  assert_eq( 0, s2status( 'update_mrecs', 103, array( $u['mrecs'], $u['mrecsGUID'], $u['edit'], $u['model'], 'r2', '<r/>' ) ) );
  assert_eq( 0, s2status( 'new_model', 103, array( uuid(), 'd', '<m/>', 0.1, 0.2, uuid(), 103 ) ), 'a model with no edit profile still goes to the placeholder' );
}

function test_noise_update_checks_existing_noise_and_refuses_instead_of_substituting_the_sentinel()
{
  list( $p, $data ) = s2_fixture();
  $np  = config_code( 'NOTPERMITTED' );
  $own = $data[9402];       // 103 is a record person and owns the model
  $foreign = $data[9403];   // only 104
  $rows = function () { return s2count( 'SELECT COUNT(*) FROM noise' ); };
  $n0 = $rows();

  // New noise against an edit profile the caller has no right to: refused (4.2 stored it against edit profile 1)
  assert_eq( $np, s2status( 'new_noise', 103, array( uuid(), $foreign['edit'], $own['model'], $own['modelGUID'], 'ti_noise', 'n', '<n/>' ) ), 'new noise, foreign edit profile' );
  assert_eq( $n0, $rows(), 'nothing stored' );
  assert_eq( 0, s2count( 'SELECT COUNT(*) FROM noise WHERE editedDataID = 1' ), 'not against the placeholder' );
  // Own edit profile: as before
  $g = uuid();
  assert_eq( 0, s2status( 'new_noise', 103, array( $g, $own['edit'], $own['model'], $own['modelGUID'], 'ti_noise', 'n', '<n/>' ) ), 'own edit profile' );
  assert_eq( $own['edit'], s2count( "SELECT editedDataID FROM noise WHERE noiseGUID = '$g'" ), 'stored against it' );
  // The placeholder itself and an unknown edit profile keep working for a verified user, as in 4.2
  assert_eq( 0, s2status( 'new_noise', 103, array( uuid(), 1, $own['model'], $own['modelGUID'], 'ti_noise', 'n', '<n/>' ) ), 'the placeholder' );
  assert_eq( 0, s2status( 'new_noise', 103, array( uuid(), 987654, $own['model'], $own['modelGUID'], 'ti_noise', 'n', '<n/>' ) ), 'an unknown edit profile' );

  // Update: the existing noise must be the caller's, the new edit profile too
  $before = q( connect( 'app' ), "SELECT description, editedDataID FROM noise WHERE noiseID = {$foreign['noise']}" );
  assert_eq( $np, s2status( 'update_noise', 103, array( $foreign['noise'], $foreign['noiseGUID'], 1, $own['model'], $own['modelGUID'], 'ti_noise', 'hijacked', '<n/>' ) ), 'update of someone else\'s noise' );
  assert_eq( $before, q( connect( 'app' ), "SELECT description, editedDataID FROM noise WHERE noiseID = {$foreign['noise']}" ), 'the noise is unchanged' );
  assert_eq( $np, s2status( 'update_noise', 103, array( $own['noise'], $own['noiseGUID'], $foreign['edit'], $own['model'], $own['modelGUID'], 'ti_noise', 'n2', '<n/>' ) ), 'update linking a foreign edit profile' );
  assert_eq( $own['edit'], s2count( "SELECT editedDataID FROM noise WHERE noiseID = {$own['noise']}" ), 'not replaced by the placeholder' );
  assert_eq( 0, s2status( 'update_noise', 103, array( $own['noise'], $own['noiseGUID'], $own['edit'], $own['model'], $own['modelGUID'], 'ti_noise', 'n3', '<n/>' ) ), 'own noise, own links: as before' );
  assert_eq( 0, s2status( 'update_noise', 104, array( $foreign['noise'], $foreign['noiseGUID'], $foreign['edit'], $foreign['model'], $foreign['modelGUID'], 'ti_noise', 'n4', '<n/>' ) ), 'its owner' );
  assert_true( s2status( 'update_noise', 101, array( $own['noise'], $own['noiseGUID'], $own['edit'], $own['model'], $own['modelGUID'], 'ti_noise', 'n5', '<n/>' ) ) !== 0, 'a level 0 person' );
}

function test_edited_data_sentinel_needs_a_verified_user_and_experiment_1_is_checked_like_any_other()
{
  list( $p, $data ) = s2_fixture();
  $app = connect( 'app' );
  $edit = function ( $guid, $pw ) use ( $app ) { return (int) q1( $app, "SELECT verify_editData_permission( '$guid', '$pw', 1 )" ); };
  $exp  = function ( $guid, $pw ) use ( $app ) { return (int) q1( $app, "SELECT verify_experiment_permission( '$guid', '$pw', 1 )" ); };
  assert_true( $edit( acct_guid( 103 ), 'wrong' ) !== 0, 'a wrong password does not pass (4.2 returned OK)' );
  assert_true( $edit( '', '' ) !== 0, 'nor does an anonymous caller' );
  assert_true( $edit( '99999999-0000-4000-8000-000000000000', 'x' ) !== 0, 'nor an unknown person' );
  assert_true( $edit( acct_guid( 102 ), acct_pw( 102 ) ) === 0, 'level 2 passes (102 was raised to 2 in the fixture)' );
  $root = s2_root();
  $root->query( 'UPDATE people SET userlevel = 1 WHERE personID = 102' );
  $root->close();
  assert_true( $edit( acct_guid( 102 ), acct_pw( 102 ) ) !== 0, 'level 1 does not' );
  assert_true( $edit( acct_guid( 101 ), acct_pw( 101 ) ) !== 0, 'level 0 does not' );
  foreach ( array( 103, 104, 105, 106, 107 ) as $who )
    assert_eq( 0, $edit( acct_guid( $who ), acct_pw( $who ) ), "verified level $who passes" );
  // The other writers keep using the placeholder for a verified user
  assert_eq( 0, s2status( 'new_model', 103, array( uuid(), 'd', '<m/>', 0.1, 0.2, uuid(), 103 ) ), 'a model with no edit profile' );
  assert_true( s2status( 'new_model', 101, array( uuid(), 'd', '<m/>', 0.1, 0.2, uuid(), 101 ) ) !== 0, 'but not for level 0' );
  // Experiment 1 has no exception: it is checked like any other, and this database has no such experiment
  assert_eq( config_code( 'NO_EXPERIMENT' ), $exp( acct_guid( 103 ), acct_pw( 103 ) ), 'experiment 1 is not a placeholder any more' );
  assert_true( $exp( acct_guid( 103 ), 'wrong' ) !== 0, 'and not for a wrong password' );
}

function test_profile_reads_need_a_verified_user()
{
  list( $p, $data ) = s2_fixture();
  $root = s2_root();
  $root->query( "DELETE FROM analysisprofile" );
  $root->query( "INSERT INTO analysisprofile ( aprofileID, aprofileGUID, name, xml ) VALUES ( 9701, UUID(), 'prof', '<a/>' )" );
  $guid = q1( $root, 'SELECT aprofileGUID FROM analysisprofile WHERE aprofileID = 9701' );
  $root->close();
  $app = connect( 'app' );
  $reads = function ( $who ) use ( $guid ) {
    return array( 'info'  => s2call( 'get_aprofile_info', $who, array( $guid ) ),
                  'byID'  => s2call( 'get_aprofile_info_byID', $who, array( 9701 ) ),
                  'desc'  => s2call( 'get_aprofile_desc', $who ) );
  };
  foreach ( array( 103, 104, 105 ) as $who )
  {
    $r = $reads( $who );
    foreach ( $r as $k => $sets )
      assert_eq( 0, (int) $sets[0][0]['status'], "$k reads for verified level of $who" );
    assert_eq( 'prof', $r['info'][1][0]['name'] );
    assert_eq( 1, (int) q1( $app, "SELECT count_aprofiles( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "' )" ), 'count_aprofiles' );
  }
  foreach ( array( 101, 108 ) as $who )
  {
    foreach ( $reads( $who ) as $k => $sets )
    {
      assert_true( (int) $sets[0][0]['status'] !== 0, "$k is refused for level 0" );
      assert_eq( 1, count( $sets ), "$k returns no data for level 0" );
    }
    assert_eq( 0, (int) q1( $app, "SELECT count_aprofiles( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "' )" ), 'count_aprofiles counts nothing' );
  }
  $anon = multi( $app, "CALL get_aprofile_info( '', '', '$guid' )" );
  assert_true( (int) $anon[0][0]['status'] !== 0 && count( $anon ) === 1, 'an anonymous call gets nothing (4.2 returned the profile)' );
  $anon = multi( $app, "CALL get_aprofile_info_byID( 'nobody', 'x', 9701 )" );
  assert_true( count( $anon ) === 1, 'by ID too' );
  $anon = multi( $app, "CALL get_aprofile_desc( 'nobody', 'x' )" );
  assert_true( count( $anon ) === 1 && (int) $anon[0][0]['status'] !== 0, 'and the listing' );
  // A missing profile for a verified user still reports no rows
  assert_true( (int) s2call( 'get_aprofile_info', 103, array( uuid() ) )[0][0]['status'] !== 0, 'unknown GUID: no rows, as before' );
}

function test_a_bound_run_is_discarded_only_without_derived_rows()
{
  list( $p, $data ) = s2_fixture();
  list( $a, $b ) = s2_bind( $p, 104 );
  $np = config_code( 'NOTPERMITTED' );
  $root = s2_root();
  // Derived rows exist: refused for everyone
  foreach ( array( 103, 104 ) as $who )
    assert_eq( $np, s2status( 'access_run_discard', $who, array( $a ) ), "refused while derived rows exist ($who)" );
  assert_eq( 1, s2_exists( 9401 )['experiment'], 'nothing removed' );
  // Remove the derived rows, keep only the imported data
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'noise', 'pcsa_modelrecs', 'modelPerson', 'model', 'report' ) as $t )
    $root->query( "DELETE FROM $t WHERE " . ( $t === 'report' ? 'experimentID = 9401' : ( $t === 'modelPerson' ? 'modelID = ' . $b['model'] : ( $t === 'model' ? 'modelID = ' . $b['model'] : 'editedDataID = ' . $b['edit'] ) ) ) );
  $root->query( "DELETE FROM editedData WHERE editedDataID = {$b['edit']}" );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  assert_true( s2status( 'access_run_discard', 102, array( $a ) ) !== 0, 'a person with no part in the run is refused' );
  assert_true( s2status( 'access_run_discard', 105, array( $a ) ) !== 0, 'so is a superuser who is neither delegate nor investigator' );
  assert_true( s2status( 'access_run_discard', 103, array( 987654 ) ) !== 0, 'an unknown acceptance' );
  assert_eq( 1, s2_exists( 9401 )['experiment'], 'still there' );
  assert_eq( 0, s2status( 'access_run_discard', 104, array( $a ) ), 'the investigator discards it' );
  assert_eq( array( 'experiment' => 0, 'rawData' => 0, 'editedData' => 0, 'model' => 0, 'noise' => 0, 'report' => 0, 'timestate' => 0 ), s2_exists( 9401 ), 'the experiment and its rows are gone' );
  assert_eq( 0, s2count( 'SELECT COUNT(*) FROM access_run_import' ), 'the import record is released' );
  assert_eq( 0, s2count( 'SELECT COUNT(*) FROM experimentPerson WHERE experimentID = 9401' ) );
  $row = q( connect( 'app' ), "SELECT actor_personID, old_values FROM access_audit WHERE action = 'RUN_DISCARD'" );
  assert_eq( 1, count( $row ), 'audited once' );
  assert_eq( 104, (int) $row[0]['actor_personID'] );
  assert_eq( 9401, (int) json_decode( $row[0]['old_values'], true )['experimentID'], 'with the import record' );
  // The acceptance can import again for another experiment
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( 'DELETE FROM rawData WHERE experimentID = 9402' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  assert_eq( 0, (int) import_call( 103, $a, 9402 )['status'], 'a new import for the acceptance is possible' );
  // An ordinary experiment is not discardable
  assert_true( s2status( 'access_run_discard', 103, array( $a + 100 ) ) !== 0, 'no import: refused' );
  $root->close();
}

function test_record_scope_matrix_for_levels_0_to_5_and_groups()
{
  list( $p, $data ) = s2_fixture();
  $np = config_code( 'NOTPERMITTED' );
  $root = s2_root();
  $root->query( 'UPDATE people SET userlevel = 1 WHERE personID = 102' );
  $root->query( 'DELETE FROM experimentPerson WHERE personID = 102' );
  $root->close();
  // 9402: record persons 103 and 104. Write scope per person
  $expect = array( 101 => false, 102 => false, 103 => true, 104 => true, 105 => true, 106 => true, 107 => true, 108 => false );
  foreach ( $expect as $who => $ok )
    assert_eq( $ok ? 0 : 1, s2status( 'experiment_delete_impact', $who, array( 9402 ) ) === 0 ? 0 : 1, "level of $who on a record it is linked to or administers" );
  // 9403: only 104 is linked. A level 2 person with a delegation, a share and an instrument permit has no record access
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'delegation' );
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'share' );
  assert_eq( $np, s2status( 'experiment_delete_impact', 103, array( 9403 ) ), 'neither a share, a delegation nor a permit is record access' );
  foreach ( array( 104, 105, 106, 107 ) as $who )
    assert_eq( 0, s2status( 'experiment_delete_impact', $who, array( 9403 ) ), "level of $who" );
  foreach ( array( 101, 102, 108 ) as $who )
    assert_true( s2status( 'experiment_delete_impact', $who, array( 9403 ) ) !== 0, "level of $who is refused" );
}

function test_the_delete_preview_is_offered_through_a_capability_to_a_verified_person()
{
  list( $p, $data ) = s2_fixture();
  $r = s2call( 'delete_impact_capabilities', 103, array() );
  assert_eq( array( 'OK', 'delete_impact', 1 ), array( $r[0][0]['outcome'], $r[0][0]['operation'], (int) $r[0][0]['contract_version'] ), 'the pair' );
  $db  = connect( 'app' );
  $bad = multi( $db, "CALL delete_impact_capabilities( '" . acct_guid( 103 ) . "', 'wrong' )" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'bad credential' );
  assert_eq( null, q1( $db, 'SELECT @US3_COORDINATED' ), 'the coordination flag is restored' );
}
