<?php
// Seed permissions directly. Desktop reads and acceptance must work independently
// of the optional web administration routines.
function access_fixture_write( $sql )
{
  $db = connect( 'root' );
  $db->select_db( cfg( 'db' ) );
  $db->query( $sql );
  $db->close();
}

function access_fixture_group( $level )
{
  access_fixture_write( "INSERT INTO access_group ( groupID, name, userlevel, created_at_utc ) VALUES ( 91, 'Test', $level, us3_utc_now() )" );
  access_fixture_write( "INSERT INTO access_group_member ( groupID, personID, added_at_utc ) VALUES ( 91, 102, us3_utc_now() )" );
}

function access_fixture_share( $protocol )
{
  access_fixture_write( "INSERT INTO protocol_run_grant ( protocolID, recipientID, grantorID, granted_at_utc )
                         VALUES ( $protocol, 103, 104, us3_utc_now() )" );
}

function access_fixture_delegate( $protocol )
{
  access_fixture_write( "INSERT INTO run_delegation ( investigatorID, operatorID, protocolID, valid_from_utc, granted_at_utc )
                         VALUES ( 104, 103, $protocol, us3_utc_now(), us3_utc_now() )" );
}

function access_reset()
{
  acct_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  foreach ( array( 'access_run_import', 'protocol_run_grant', 'run_delegation', 'component_reuse_grant', 'access_accepted_run', 'access_group_member', 'access_group',
                   'access_policy_override', 'access_policy_revision', 'access_entitlement', 'access_audit' ) as $t )
    $root->query( "DELETE FROM $t" );
  $root->close();
}

function access_entitle( $from = -1, $until = 30 )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $from  = (int) $from;
  $until = (int) $until;
  $root->query( "REPLACE INTO access_entitlement VALUES ( 1, us3_utc_now() + INTERVAL $from DAY, us3_utc_now() + INTERVAL $until DAY, REPEAT( 'a', 64 ), NULL, us3_utc_now() )" );
  $root->close();
}

function acall( $proc, $actor, $args = array() )
{
  $db = connect( 'app' );
  $all = array_merge( array( $actor === null ? 'x' : token_for( $actor ) ), $args );
  $sql = "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ")";
  return multi( $db, $sql );
}

function astatus( $proc, $actor, $args = array() )
{
  return (int) acall( $proc, $actor, $args )[0][0]['status'];
}

function access_audit_actions()
{
  return array_column( q( connect( 'app' ), 'SELECT action FROM access_audit ORDER BY auditID' ), 'action' );
}

function access_protocol( $owner, $id = 9001 )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "DELETE FROM protocolPerson WHERE protocolID = $id" );
  $root->query( "DELETE FROM protocol WHERE protocolID = $id" );
  $root->query( "SET FOREIGN_KEY_CHECKS = 0" );
  $root->query( "INSERT INTO protocol ( protocolID, protocolGUID, description, xml, optimaHost ) VALUES ( $id, UUID(), 'proto-$id', '<x/>', 'h' )" );
  $root->query( "INSERT INTO protocolPerson ( protocolID, personID ) VALUES ( $id, $owner )" );
  $root->query( "SET FOREIGN_KEY_CHECKS = 1" );
  $root->close();
  return $id;
}

function access_valid()
{
  return (int) q1( connect( 'app' ), 'SELECT us3_access_valid()' );
}

function test_the_access_clock_is_utc_whatever_the_session_zone_and_timestamp_are()
{
  access_reset();
  $db = connect( 'app' );
  $db->query( "SET time_zone = '+05:00'" );
  $db->query( 'SET timestamp = ' . ( time() - 3 * 86400 ) );
  $diff = abs( strtotime( q1( $db, 'SELECT us3_utc_now()' ) . ' UTC' ) - time() );
  assert_true( $diff < 5, 'a moved session clock and zone do not change the access clock' );
  assert_eq( '+05:00', q1( $db, 'SELECT @@session.time_zone' ), 'the session zone is put back' );
  $db->query( 'SET timestamp = DEFAULT' );
}

function test_the_runtime_account_cannot_write_access_tables_directly()
{
  access_reset();
  $rt = runtime_db();
  foreach ( array( 'access_entitlement', 'access_group', 'access_group_member', 'access_policy_override', 'access_policy_revision',
                   'access_policy_baseline', 'protocol_run_grant', 'run_delegation', 'component_reuse_grant', 'access_accepted_run', 'access_run_import', 'access_audit' ) as $t )
  {
    assert_true( try_sql( $rt, "DELETE FROM $t" ) !== null, "no delete on $t" );
    assert_true( try_sql( $rt, "UPDATE $t SET revoked_at_utc = NULL" ) !== null || $t === 'x', "no update on $t" );
  }
}

function test_a_shared_protocol_can_be_read_by_the_recipient_but_not_changed_or_deleted()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 104 );
  $app = connect( 'app' );
  $read = function ( $who ) use ( $app, $p ) {
    return multi( $app, "CALL get_protocol_info( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', $p )" );
  };
  assert_true( (int) $read( 103 )[0][0]['status'] !== 0, 'before the grant the recipient cannot read it' );
  assert_eq( 0, (int) $read( 104 )[0][0]['status'], 'the owner can' );
  access_fixture_share( $p );
  $res = $read( 103 );
  assert_eq( 0, (int) $res[0][0]['status'], 'the recipient reads the saved settings' );
  assert_eq( 'proto-9001', $res[1][0]['description'], 'with the protocol content' );
  $del = multi( $app, "CALL delete_protocol( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', $p )" );
  assert_true( (int) $del[0][0]['status'] !== 0, 'the grant gives no right to delete' );
  assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM protocol WHERE protocolID = $p" ), 'the protocol is still there' );
  $list = multi( $app, "CALL get_shared_protocol_desc( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "' )" );
  assert_eq( 1, count( $list[1] ), 'it is listed as shared with the recipient' );
  assert_eq( 104, (int) $list[1][0]['ownerID'], 'with its owner' );
  $none = multi( $app, "CALL get_shared_protocol_desc( '" . acct_guid( 105 ) . "', '" . acct_pw( 105 ) . "' )" );
  assert_eq( 0, count( $none[1] ?? array() ), 'and not to anyone else' );
  access_entitle( -3, -1 );
  assert_true( (int) $read( 103 )[0][0]['status'] !== 0, 'at expiry the recipient can no longer read it' );
  assert_eq( 0, (int) $read( 104 )[0][0]['status'], 'the owner still can' );
}

function test_a_reuse_grant_lets_the_recipient_attach_a_private_buffer_to_their_solution()
{
  access_reset();
  access_entitle();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  foreach ( array( 'solutionBuffer', 'solutionPerson', 'solution', 'bufferPerson', 'buffer' ) as $t )
    $root->query( "DELETE FROM $t" . ( $t === 'buffer' ? ' WHERE bufferID = 9101' : '' ) );
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description ) VALUES ( 9101, UUID(), 'b' )" );
  $root->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 9101, 104, 1 )' );
  $root->query( "INSERT INTO solution ( solutionID, solutionGUID, description ) VALUES ( 9201, UUID(), 's' )" );
  $root->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 9201, 103 )' );
  $root->close();
  $app = connect( 'app' );
  $attach = function () use ( $app ) {
    return (int) multi( $app, "CALL new_solutionBuffer( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', 9201, 9101, '' )" )[0][0]['status'];
  };
  assert_true( $attach() !== 0, 'a private buffer of another person cannot be attached' );
  access_fixture_write( "INSERT INTO component_reuse_grant ( componentType, componentID, recipientID, grantorID, granted_at_utc )
                         VALUES ( 'buffer', 9101, 103, 104, us3_utc_now() )" );
  assert_eq( 0, $attach(), 'now it can' );
  assert_eq( 1, (int) q1( $app, 'SELECT COUNT(*) FROM solutionBuffer WHERE solutionID = 9201 AND bufferID = 9101' ), 'and is attached' );
  assert_eq( '104', q1( $app, 'SELECT personID FROM bufferPerson WHERE bufferID = 9101' ), 'the buffer keeps its owner' );
  access_entitle( -3, -1 );
  assert_true( $attach() !== 0, 'at expiry the grant stops authorizing a new attach' );
}

function accept_call( $who, $protocol, $investigator, $submission, $digest )
{
  $app = connect( 'app' );
  return multi( $app, "CALL access_run_accept( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', $protocol, $investigator, '$submission', '$digest' )" )[0][0];
}

function test_a_run_is_accepted_for_its_owner_a_share_recipient_or_a_delegate_and_kept_as_evidence()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 104 );
  $d = hash( 'sha256', '<x/>' );
  assert_eq( 0, (int) accept_call( 104, $p, 104, 'own-1', $d )['status'], 'the owner runs for themself' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-1', $d )['status'] !== 0, 'a stranger is refused' );
  assert_true( (int) accept_call( 103, $p, 104, 'bob-2', $d )['status'] !== 0, 'and cannot run for the owner' );
  access_fixture_share( $p );
  $r = accept_call( 103, $p, 103, 'bob-3', $d );
  assert_eq( 0, (int) $r['status'], 'Bob runs for himself under the share' );
  assert_eq( $r['acceptID'], accept_call( 103, $p, 103, 'bob-3', $d )['acceptID'], 'a repeat returns the first result' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-3', str_repeat( 'c', 64 ) )['status'] !== 0, 'the same submission with another digest is refused' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-4', str_repeat( 'c', 64 ) )['status'] !== 0, 'a changed protocol (digest) is refused' );
  assert_true( (int) accept_call( 103, $p, 104, 'bob-5', $d )['status'] !== 0, 'a share is not a delegation' );
  access_fixture_delegate( $p );
  assert_eq( 0, (int) accept_call( 103, $p, 104, 'bob-6', $d )['status'], 'Bob runs for Alice under the delegation' );
  $app = connect( 'app' );
  assert_eq( array( 'owner', 'share', 'delegation' ), array_column( q( $app, 'SELECT basis FROM access_accepted_run ORDER BY acceptID' ), 'basis' ), 'each basis is recorded' );
  // Evidence outlives the share and the protocol
  access_entitle( -3, -1 );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE protocol SET xml = '<changed/>' WHERE protocolID = $p" );
  $root->close();
  $res = multi( $app, "CALL get_accepted_run_input( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', " . (int) $r['acceptID'] . " )" );
  assert_eq( 0, (int) $res[0][0]['status'], 'the accepting person still reads the accepted inputs' );
  assert_eq( '<x/>', $res[1][0]['protocol_xml'], 'as they were accepted' );
  $other = multi( $app, "CALL get_accepted_run_input( '" . acct_guid( 102 ) . "', '" . acct_pw( 102 ) . "', " . (int) $r['acceptID'] . " )" );
  assert_true( (int) $other[0][0]['status'] !== 0, 'a person with no part in the run does not' );
}

function disclosure_fixture( $buffer_owner, $private, $analyte_owner = null )
{
  $p = access_protocol( 104 );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  foreach ( array( 'solutionBuffer', 'solutionAnalyte', 'solutionPerson', 'solution' ) as $t )
    $root->query( "DELETE FROM $t" );
  $root->query( 'DELETE FROM bufferPerson WHERE bufferID = 9101' );
  $root->query( 'DELETE FROM buffer WHERE bufferID = 9101' );
  $root->query( 'DELETE FROM analytePerson WHERE analyteID = 9301' );
  $root->query( 'DELETE FROM analyte WHERE analyteID = 9301' );
  $root->query( "UPDATE protocol SET solution1 = 'solA' WHERE protocolID = $p" );
  $root->query( "INSERT INTO solution ( solutionID, solutionGUID, description ) VALUES ( 9201, UUID(), 'solA' )" );
  $root->query( 'INSERT INTO solutionPerson ( solutionID, personID ) VALUES ( 9201, 104 )' );
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description ) VALUES ( 9101, UUID(), 'b' )" );
  $root->query( "INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 9101, $buffer_owner, $private )" );
  $root->query( 'INSERT INTO solutionBuffer ( solutionID, bufferID ) VALUES ( 9201, 9101 )' );
  if ( $analyte_owner !== null )
  {
    $root->query( "INSERT INTO analyte ( analyteID, analyteGUID, description ) VALUES ( 9301, UUID(), 'a' )" );
    $root->query( "INSERT INTO analytePerson ( analyteID, personID ) VALUES ( 9301, $analyte_owner )" );
    $root->query( 'INSERT INTO solutionAnalyte ( solutionID, analyteID, amount ) VALUES ( 9201, 9301, 1 )' );
  }
  $root->close();
  return $p;
}

function test_a_shared_run_is_accepted_only_when_every_third_party_component_may_be_disclosed()
{
  access_reset();
  access_entitle();
  $d = hash( 'sha256', '<x/>' );
  // Carol (105) owns a private buffer in Alice's (104) solution; Bob (103) is the recipient
  $p = disclosure_fixture( 105, 1 );
  access_fixture_share( $p );
  $r = accept_call( 103, $p, 103, 'dis-1', $d );
  assert_eq( 0 + config_code( 'NOTPERMITTED' ), (int) $r['status'], 'a private third-party buffer blocks the share run' );
  assert_eq( 0, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM access_accepted_run' ), 'and nothing is accepted' );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT us3_protocol_disclosure_ok( 103, 103, $p )" ), 'the check itself reports the block' );
  access_fixture_write( "INSERT INTO component_reuse_grant ( componentType, componentID, recipientID, grantorID, granted_at_utc )
                         VALUES ( 'buffer', 9101, 103, 105, us3_utc_now() )" );
  assert_eq( 0, (int) accept_call( 103, $p, 103, 'dis-2', $d )['status'], 'with the grant the run is accepted' );
  access_entitle( -3, -1 );
  assert_true( (int) accept_call( 103, $p, 103, 'dis-3', $d )['status'] !== 0, 'at expiry the grant stops authorizing' );
  access_entitle();
  $acts = access_audit_actions();
  assert_true( in_array( 'RUN_ACCEPT', $acts ), 'the accepted run is audited' );

  // A public buffer needs no grant
  access_reset();
  access_entitle();
  $p = disclosure_fixture( 105, 0 );
  access_fixture_share( $p );
  assert_eq( 0, (int) accept_call( 103, $p, 103, 'dis-4', $d )['status'], 'a public buffer is disclosed' );

  // A private third-party analyte blocks too, and a delegated run is checked the same way
  access_reset();
  access_entitle();
  $p = disclosure_fixture( 104, 1, 105 );
  access_fixture_delegate( $p );
  assert_true( (int) accept_call( 103, $p, 104, 'dis-5', $d )['status'] !== 0, 'a private third-party analyte blocks the delegated run' );
  access_fixture_write( "INSERT INTO component_reuse_grant ( componentType, componentID, recipientID, grantorID, granted_at_utc )
                         VALUES ( 'analyte', 9301, 103, 105, us3_utc_now() )" );
  assert_eq( 0, (int) accept_call( 103, $p, 104, 'dis-6', $d )['status'], 'now it is accepted' );

  // The owner running their own protocol is not a disclosure
  access_reset();
  access_entitle();
  $p = disclosure_fixture( 105, 1 );
  assert_eq( 0, (int) accept_call( 104, $p, 104, 'dis-7', $d )['status'], 'the owner runs their own protocol' );
}

function import_fixture()
{
  $p = access_protocol( 104 );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'rawData', 'experimentPerson', 'experiment', 'permits' ) as $t )
    $root->query( "DELETE FROM $t" . ( $t === 'permits' ? ' WHERE personID >= 101' : '' ) );
  foreach ( array( 9401 => 103, 9402 => 103, 9403 => 105 ) as $e => $op )
  {
    $root->query( "INSERT INTO experiment ( experimentID, runID, instrumentID, operatorID, dateBegin ) VALUES ( $e, 'run$e', 9501, $op, CURDATE() )" );
    $root->query( "INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( $e, 104 )" );
  }
  $root->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 103, 9501 )' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $root->close();
  return $p;
}

function import_call( $who, $accept, $experiment )
{
  return multi( connect( 'app' ), "CALL access_run_import( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', $accept, $experiment )" )[0][0];
}

function test_a_delegate_imports_once_for_a_delegated_run_and_only_while_the_delegation_lasts()
{
  access_reset();
  access_entitle();
  $p = import_fixture();
  $d = hash( 'sha256', '<x/>' );
  // An owner run and a share run are not delegated runs
  $own = (int) accept_call( 104, $p, 104, 'imp-own', $d )['acceptID'];
  assert_true( (int) import_call( 104, $own, 9401 )['status'] !== 0, 'an owner acceptance has no delegated import' );
  access_fixture_delegate( $p );
  $a = (int) accept_call( 103, $p, 104, 'imp-1', $d )['acceptID'];
  assert_true( $a > 0, 'Bob accepted the delegated run' );
  assert_true( (int) import_call( 102, $a, 9401 )['status'] !== 0, 'someone else cannot import against it' );
  assert_true( (int) import_call( 104, $a, 9401 )['status'] !== 0, 'nor can the investigator through this path' );
  assert_true( (int) import_call( 103, 987654, 9401 )['status'] !== 0, 'an unknown acceptance is refused' );
  assert_true( (int) import_call( 103, $a, 9403 )['status'] !== 0, 'an experiment of another operator is refused' );
  assert_true( (int) import_call( 103, $a, 987654 )['status'] !== 0, 'an unknown experiment is refused' );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT access_run_import_open( 103, 9401 )" ), 'nothing is open before the import' );
  $r = import_call( 103, $a, 9401 );
  assert_eq( 0, (int) $r['status'], 'Bob imports for the delegated run' );
  assert_eq( 1, (int) q1( connect( 'app' ), "SELECT access_run_import_open( 103, 9401 )" ), 'the bound experiment is open to him' );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT access_run_import_open( 103, 9402 )" ), 'another experiment is not' );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT access_run_import_open( 102, 9401 )" ), 'nor to someone else' );
  assert_eq( $r['importID'], import_call( 103, $a, 9401 )['importID'], 'a repeat returns the first result' );
  assert_true( (int) import_call( 103, $a, 9402 )['status'] !== 0, 'a second import against the same acceptance is refused' );
  assert_eq( 1, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM access_run_import' ), 'one import row' );
  // A second acceptance cannot reuse the experiment
  $a2 = (int) accept_call( 103, $p, 104, 'imp-2', $d )['acceptID'];
  assert_true( (int) import_call( 103, $a2, 9401 )['status'] !== 0, 'one experiment binds to one acceptance' );
  // Revocation ends the open binding for new writes and refuses a new import, but keeps the evidence
  $deleg = (int) q1( connect( 'app' ), 'SELECT delegationID FROM run_delegation' );
  access_fixture_write( "UPDATE run_delegation SET revoked_at_utc = us3_utc_now(), revoked_by = 104 WHERE delegationID = $deleg" );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT access_run_import_open( 103, 9401 )" ), 'the binding no longer authorizes writes' );
  assert_true( (int) import_call( 103, $a2, 9402 )['status'] !== 0, 'a new import after revocation is refused' );
  assert_eq( 0, (int) import_call( 103, $a, 9401 )['status'], 'a repeat still reports the recorded import' );
  assert_eq( 1, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM access_run_import' ), 'the evidence is kept' );
  assert_eq( 1, count( array_keys( access_audit_actions(), 'RUN_IMPORT' ) ), 'one import is audited' );
}

function test_a_delegated_import_needs_the_instrument_permit_an_empty_experiment_and_an_entitlement()
{
  access_reset();
  access_entitle();
  $p = import_fixture();
  $d = hash( 'sha256', '<x/>' );
  access_fixture_delegate( $p );
  $a = (int) accept_call( 103, $p, 104, 'imp-p1', $d )['acceptID'];
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'DELETE FROM permits WHERE personID = 103' );
  assert_true( (int) import_call( 103, $a, 9401 )['status'] !== 0, 'without the instrument permit it is refused' );
  $root->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 103, 9501 )' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( "INSERT INTO rawData ( rawDataGUID, experimentID, solutionID, channelID ) VALUES ( UUID(), 9401, 1, 1 )" );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  assert_true( (int) import_call( 103, $a, 9401 )['status'] !== 0, 'an experiment that already holds data is refused' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( 'DELETE FROM rawData WHERE experimentID = 9401' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  access_entitle( -3, -1 );
  assert_true( (int) import_call( 103, $a, 9401 )['status'] !== 0, 'without a valid entitlement a new import is refused' );
  access_entitle();
  assert_eq( 0, (int) import_call( 103, $a, 9401 )['status'], 'with everything in place it succeeds' );
  $root->close();
}

function raw_write( $who, $experiment, $guid )
{
  return (int) multi( connect( 'app' ), "CALL new_rawData( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', '$guid', 'l', 'f', 'c', $experiment, 1, 1 )" )[0][0]['status'];
}

function auc_write( $who, $rawDataID )
{
  return (int) multi( connect( 'app' ), "CALL upload_aucData( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', $rawDataID, 'abc', '" . md5( 'abc' ) . "' )" )[0][0]['status'];
}

function test_writes_to_a_bound_experiment_need_an_open_binding_and_other_experiments_behave_as_before()
{
  access_reset();
  access_entitle();
  $p = import_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'INSERT IGNORE INTO channel ( channelID ) VALUES ( 1 )' );
  $root->query( 'UPDATE people SET userlevel = 2 WHERE personID = 102' );
  // A plain owner (level 2) of the bound experiment and of an unbound one
  $root->query( 'INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( 9401, 102 ), ( 9402, 102 )' );
  $d = hash( 'sha256', '<x/>' );
  access_fixture_delegate( $p );
  $a = (int) accept_call( 103, $p, 104, 'wr-1', $d )['acceptID'];

  // Unbound experiment: as before. An owner and an administrator write; the delegate, who is no owner, does not
  assert_eq( 0, raw_write( 102, 9402, 'a0000000-0000-4000-8000-000000000001' ), 'an owner writes to an unbound experiment' );
  assert_eq( 0, raw_write( 107, 9402, 'a0000000-0000-4000-8000-000000000002' ), 'an administrator writes to an unbound experiment' );
  assert_true( raw_write( 103, 9402, 'a0000000-0000-4000-8000-000000000003' ) !== 0, 'a delegate cannot write raw data for an experiment that is not bound to his run' );
  assert_true( raw_write( 103, 9401, 'a0000000-0000-4000-8000-000000000004' ) !== 0, 'nor before the import binds it' );

  assert_eq( 0, (int) import_call( 103, $a, 9401 )['status'], 'Bob imports for the delegated run' );
  // Bound and open: the delegate writes, an owner who is not the delegate does not, an administrator is unchanged
  assert_eq( 0, raw_write( 103, 9401, 'a0000000-0000-4000-8000-000000000005' ), 'the delegate writes to the bound experiment' );
  $rid = (int) q1( connect( 'app' ), "SELECT rawDataID FROM rawData WHERE rawDataGUID = 'a0000000-0000-4000-8000-000000000005'" );
  assert_eq( 0, auc_write( 103, $rid ), 'and uploads its data' );
  assert_true( raw_write( 102, 9401, 'a0000000-0000-4000-8000-000000000006' ) !== 0, 'another owner is refused while it is bound to the delegate' );
  assert_true( auc_write( 102, $rid ) !== 0, 'also for the data upload' );
  assert_eq( 0, raw_write( 107, 9401, 'a0000000-0000-4000-8000-000000000007' ), 'an administrator is unchanged' );
  assert_eq( 0, auc_write( 107, $rid ), 'also for the data upload' );

  // Revoked: the delegate's new writes are refused, the administrator's are not
  $deleg = (int) q1( connect( 'app' ), 'SELECT delegationID FROM run_delegation' );
  access_fixture_write( "UPDATE run_delegation SET revoked_at_utc = us3_utc_now(), revoked_by = 104 WHERE delegationID = $deleg" );
  assert_true( raw_write( 103, 9401, 'a0000000-0000-4000-8000-000000000008' ) !== 0, 'the delegate\'s new raw data is refused' );
  assert_true( auc_write( 103, $rid ) !== 0, 'and a new upload' );
  assert_eq( 0, raw_write( 107, 9401, 'a0000000-0000-4000-8000-000000000009' ), 'the administrator still writes' );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT COUNT(*) FROM rawData WHERE rawDataGUID IN ( 'a0000000-0000-4000-8000-000000000008', 'a0000000-0000-4000-8000-000000000004', 'a0000000-0000-4000-8000-000000000003' )" ), 'no refused write left a row' );
  $root->close();
}

function test_a_shared_protocol_is_not_found_through_the_name_listing()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 104 );
  access_fixture_share( $p );
  $app = connect( 'app' );
  $own = multi( $app, "CALL get_protocol_desc( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', 103 )" );
  assert_true( ! isset( $own[1] ) || count( $own[1] ) === 0, 'the own-protocol listing the desktop matches names against does not include it' );
  $other = multi( $app, "CALL get_protocol_desc( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', 104 )" );
  assert_true( (int) $other[0][0]['status'] !== 0, 'and the owner\'s listing is closed to the recipient' );
}
