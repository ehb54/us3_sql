<?php
require_once __DIR__ . '/save_lib.php';
// save_gmp_run_core and access_run_accept_core called directly, with an operation ID, by a login with schema-wide
// EXECUTE. Only the exact combination optima_run_create and optima_submit_accept_run pass is accepted; every other
// call is refused before any write, whatever session variables the caller set. Uses the Optima suite's fixtures.

// Session variables that would help an attacker; 902 is a permit holder with no stand in the operation
function ocd_arm( $db )
{
  $a = person( 'admin' );
  $db->query( "SET @USERLEVEL = 5, @US3_ID = {$a[2]}, @US3_COORDINATED = 1, @US3_ACTING_ID = 902, @US3_ACTOR_ID = 902,
                   @s1_verified_actor = 902, @gr_stage = 'validate', @US3_LAST_ERRNO = 0, @US3_LAST_ERROR = '',
                   @US3_CLIENT = 'forged-client', @personGUID = '{$a[0]}', @US3_KEEP_SESSION = NULL,
                   @OK = 0, @NOTPERMITTED = 0, @BADPASS = 0, @NO_ACCT = 0, @INACTIVE = 0, @NO_PERSON = 0,
                   @US3_ADMIN = 0, @US3_SUPER = 0, @US3_ANALYST = 0, @US3_USER = 9, @US3_PRIV = 9" );
}

function ocd_state()
{
  $db = connect( 'root' );
  $db->select_db( cfg( 'db' ) );
  $state = array();
  foreach ( array( 'autoflow', 'autoflowStages', 'autoflowGMPReportEsign', 'autoflowStatus', 'autoflowAnalysisVelMwl',
                   'operationRecord', 'optimaOperation', 'access_accepted_run', 'access_audit' ) as $t )
    $state[ $t ] = q( $db, "SELECT * FROM `$t` ORDER BY 1" );
  $db->close();
  return $state;
}

// The request key optima_run_create derives from an operation ID
function ocd_key( $id )
{
  $h = hash( 'sha256', "optima_run_create\n$id" );
  return substr( $h, 0, 8 ) . '-' . substr( $h, 8, 4 ) . '-4' . substr( $h, 13, 3 ) . '-8' . substr( $h, 17, 3 ) . '-' . substr( $h, 20, 12 );
}

// The payload optima_run_create passes for an operation: its reviewed gmp_run with the saved experiment and log time
function ocd_payload( $id )
{
  $db = connect();
  $db->query( "SELECT JSON_SET( JSON_EXTRACT( r.input, '$.gmp_run' ), '$.run.expid', CAST( JSON_VALUE( o.nativeIDs, '$.experiment_id' ) AS SIGNED ) ),
                      JSON_VALUE( o.nativeIDs, '$.gmp_log_time' )
               INTO   @ocd_p, @ocd_t
               FROM   optimaOperation o JOIN optimaReviewedInput r ON r.operationID = o.operationID WHERE o.operationID = '$id'" );
  return q1( $db, "SELECT IF( COALESCE( JSON_TYPE( JSON_EXTRACT( @ocd_p, '$.review.log' ) ), '' ) = 'STRING',
                              JSON_SET( @ocd_p, '$.review.log', REPLACE( JSON_VALUE( @ocd_p, '$.review.log' ), '\"timeDate\":\"{timeDate}\"',
                                                                        CONCAT( '\"timeDate\":\"', @ocd_t, '\"' ) ) ),
                              @ocd_p )" );
}

// A dispatched submission with a review template whose native experiment and log time are saved, as optima_run_create
// leaves it before it calls the core. Returns the operation ID.
function ocd_submission( $f, $exp = null )
{
  list( $id ) = op_submit_dispatched( $f, true, true );
  $exp = $exp === null ? (int) $f['exp'] : $exp;
  root_exec( "UPDATE optimaOperation SET nativeIDs = JSON_OBJECT( 'experiment_id', $exp, 'experimentName', 'run-gr', 'OptimaName', '{$f['name']}',
                                                                 'gmp_log_time', '01-02-2026 03:04:05', 'gmp_log_utc', '2026-01-02 09:04:05' )
              WHERE operationID = '$id'" );
  return $id;
}

// The ID with its first letter in upper case
function ocd_mixed( $id )
{
  return preg_replace_callback( '/[a-f]/', function ( $m ) { return strtoupper( $m[0] ); }, $id, 1 );
}

function ocd_fixture()
{
  $f = op_fixture();
  root_exec( "DELETE FROM autoflowStages WHERE autoflowID = {$f['run']}" );
  root_exec( "DELETE FROM autoflow WHERE ID = {$f['run']}" );
  return $f;
}

// The GUID and credential of a fixture person ('admin' or an ID), with $pw in place of the credential when given
function ocd_cred( $login, $pw )
{
  $c = $login === 'admin' ? array_slice( person( 'admin' ), 0, 2 ) : array( acct_guid( $login ), acct_pw( $login ) );
  if ( $pw !== null )
    $c[1] = $pw;
  return $c;
}

// Calls save_gmp_run_core on an armed connection; returns [outcome, run_id, error]
function ocd_save( $login, $pw, $op, $version, $key, $payload )
{
  $db = connect();
  ocd_arm( $db );
  $args = array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                     array_merge( ocd_cred( $login, $pw ), array( $op, $version, $key, $payload ) ) );
  $db->query( 'CALL save_gmp_run_core(' . implode( ', ', $args ) . ', @o, @r, @v, @s)' );
  $r = q( $db, 'SELECT @o AS o, @r AS r, @US3_LAST_ERROR AS e' )[0];
  return array( $r['o'], $r['r'], $r['e'] );
}

function ocd_save_refused( $login, $pw, $op, $version, $key, $payload, $label )
{
  $before = ocd_state();
  list( $outcome, , $error ) = ocd_save( $login, $pw, $op, $version, $key, $payload );
  assert_eq( 'NOT_PERMITTED', $outcome, "$label is refused ($error)" );
  assert_eq( $before, ocd_state(), "$label changed nothing and wrote no operation record" );
}

// Calls access_run_accept_core on an armed connection; returns its row
function ocd_accept( $login, $pw, $op, $proto, $inv, $sub, $digest )
{
  $db = connect();
  ocd_arm( $db );
  $args = array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                     array_merge( ocd_cred( $login, $pw ), array( $op, $proto, $inv, $sub, $digest ) ) );
  return multi( $db, 'CALL access_run_accept_core(' . implode( ', ', $args ) . ')' )[0][0];
}

function ocd_accept_refused( $login, $pw, $op, $proto, $inv, $sub, $digest, $label, $status = null )
{
  $before = ocd_state();
  $r = ocd_accept( $login, $pw, $op, $proto, $inv, $sub, $digest );
  if ( $status === null )
    assert_true( (int) $r['status'] !== 0, "$label is refused" );
  else
    assert_eq( $status, (int) $r['status'], "$label is refused" );
  assert_eq( 0, (int) $r['acceptID'], "$label accepts nothing" );
  assert_eq( $before, ocd_state(), "$label changed nothing" );
}

function test_ocd_save_core_refuses_people_other_than_the_service_account()
{
  $f   = ocd_fixture();
  $id  = ocd_submission( $f );
  $key = ocd_key( $id );
  $p   = ocd_payload( $id );
  ocd_save_refused( 904, 'wrong-pw', $id, 1, $key, $p, 'the service account with a wrong credential' );
  ocd_save_refused( 903, null, $id, 1, $key, $p, 'a level 2 person with no stand in the run' );
  ocd_save_refused( 901, null, $id, 1, $key, $p, 'the operator himself' );
  ocd_save_refused( 'admin', null, $id, 1, $key, $p, 'an administrator' );
}

function test_ocd_save_core_refuses_an_operation_that_is_not_a_dispatched_submission()
{
  $f = ocd_fixture();
  $unknown = uuid();
  ocd_save_refused( 904, null, $unknown, 1, ocd_key( $unknown ), ocd_payload( ocd_submission( $f ) ), 'an unknown operation' );

  $g = op_fixture();
  op_bound( $g );
  list( $stop ) = op_dispatched( $g, 'stop' );
  root_exec( "UPDATE optimaOperation SET nativeIDs = '{\"experiment_id\":{$g['exp']},\"gmp_log_time\":\"01-02-2026 03:04:05\"}' WHERE operationID = '$stop'" );
  $id = ocd_submission( $f );
  ocd_save_refused( 904, null, $stop, 1, ocd_key( $stop ), ocd_payload( $id ), 'a stop operation' );

  foreach ( array( 'PENDING', 'FAILED', 'UNCERTAIN', 'REFUSED' ) as $state )
  {
    $id = ocd_submission( $f );
    $p  = ocd_payload( $id );
    root_exec( "UPDATE optimaOperation SET state = '$state' WHERE operationID = '$id'" );
    ocd_save_refused( 904, null, $id, 1, ocd_key( $id ), $p, "a $state submission" );
  }

  $id = ocd_submission( $f );
  $p  = ocd_payload( $id );
  root_exec( "UPDATE optimaOperation SET nativeIDs = NULL WHERE operationID = '$id'" );
  ocd_save_refused( 904, null, $id, 1, ocd_key( $id ), $p, 'a submission with no native IDs' );

  // Native IDs saved by the checkpoint, before optima_run_create took the log time
  list( $id ) = op_submit_dispatched( $f );
  root_exec( "UPDATE optimaOperation SET nativeIDs = JSON_OBJECT( 'experiment_id', {$f['exp']} ) WHERE operationID = '$id'" );
  ocd_save_refused( 904, null, $id, 1, ocd_key( $id ), ocd_payload( $id ), 'a submission with no log time' );

  // Another operator's submission, with this one's payload and key
  $mine  = ocd_submission( $f );
  $other = ocd_submission( $f, (int) $f['exp'] + 50 );
  root_exec( "UPDATE optimaOperation SET actorID = 902 WHERE operationID = '$other'" );
  ocd_save_refused( 904, null, $other, 1, ocd_key( $mine ), ocd_payload( $mine ), 'another operation with this payload and key' );
  ocd_save_refused( 904, null, $other, 1, ocd_key( $other ), ocd_payload( $mine ), 'another operation with this payload' );
  ocd_save_refused( 904, null, $mine, 1, ocd_key( $other ), ocd_payload( $mine ), 'this operation with another key' );
}

function test_ocd_save_core_accepts_only_the_reviewed_payload_key_and_contract()
{
  $f   = ocd_fixture();
  $id  = ocd_submission( $f );
  $key = ocd_key( $id );
  $p   = ocd_payload( $id );
  $alter = function ( $path, $v ) use ( $p ) {
    $db = connect();
    return q1( $db, 'SELECT JSON_SET( ' . sql_literal( $db, $p ) . ", '$.$path', " . sql_literal( $db, $v ) . ' )' );
  };
  ocd_save_refused( 904, null, $id, 1, $key, $alter( 'run.expid', (int) $f['exp'] + 1 ), 'another experiment' );
  ocd_save_refused( 904, null, $id, 1, $key, $alter( 'run.expid', 0 ), 'the template\'s experiment' );
  ocd_save_refused( 904, null, $id, 1, $key, $alter( 'run.invid', 902 ), 'another investigator' );
  ocd_save_refused( 904, null, $id, 1, $key, $alter( 'run.operatorid', 902 ), 'another operator' );
  ocd_save_refused( 904, null, $id, 1, $key, $alter( 'review.operators', '["902. Test, op"]' ), 'other signers' );
  ocd_save_refused( 904, null, $id, 1, $key, str_replace( '01-02-2026 03:04:05', '12-31-2025 23:59:59', $p ), 'another log time' );
  ocd_save_refused( 904, null, $id, 1, $key, op_gmp_payload( $f, array( 'expid' => (int) $f['exp'] ), true ), 'the unreplaced template' );
  ocd_save_refused( 904, null, $id, 1, $key, null, 'no payload' );
  ocd_save_refused( 904, null, $id, 1, uuid(), $p, 'a request key of the caller\'s choice' );
  ocd_save_refused( 904, null, $id, 1, strtoupper( $key ), $p, 'the derived key in upper case' );
  ocd_save_refused( 904, null, $id, 1, null, $p, 'no request key' );
  ocd_save_refused( 904, null, $id, 2, $key, $p, 'contract 2' );
  ocd_save_refused( 904, null, $id, null, $key, $p, 'no contract' );
}

function test_ocd_save_core_refuses_operation_id_variants()
{
  $f   = ocd_fixture();
  $id  = ocd_submission( $f );
  $key = ocd_key( $id );
  $p   = ocd_payload( $id );
  ocd_save_refused( 904, null, strtoupper( $id ), 1, $key, $p, 'the operation ID in upper case' );
  ocd_save_refused( 904, null, ocd_mixed( $id ), 1, $key, $p, 'the operation ID in mixed case' );
  ocd_save_refused( 904, null, strtoupper( $id ), 1, ocd_key( strtoupper( $id ) ), $p, 'the operation ID in upper case with its own key' );
  foreach ( array( '', ' ', 'NULL', 'null', '0', '00000000-0000-0000-0000-000000000000' ) as $v )
    ocd_save_refused( 904, null, $v, 1, ocd_key( $v ), $p, 'operation ID ' . var_export( $v, true ) );
}

function test_ocd_save_core_attributes_an_allowed_call_to_the_stored_operator()
{
  $f  = ocd_fixture();
  $id = ocd_submission( $f );
  list( $outcome, $run ) = ocd_save( 904, null, $id, 1, ocd_key( $id ), ocd_payload( $id ) );
  assert_eq( 'SAVED', $outcome, 'the exact combination saves on an armed connection' );
  $row = q( connect(), "SELECT invID, operatorID, expID, rowUpdatedBy FROM autoflow WHERE ID = $run" )[0];
  assert_eq( array( '901', '901', (string) $f['exp'], '901' ), array( $row['invID'], $row['operatorID'], $row['expID'], $row['rowUpdatedBy'] ),
             'the run is the operator\'s, not the preset acting person\'s' );
  $rec = q( connect(), "SELECT actingPersonID, authPersonID, client FROM operationRecord WHERE operationID = '" . ocd_key( $id ) . "'" )[0];
  assert_eq( array( '901', '904' ), array( $rec['actingPersonID'], $rec['authPersonID'] ), 'acting operator, signed-in service account' );
  // optima_run_create passes the same combination, so it replays this run
  $again = op_call( 'optima_run_create', null, array( $id, $f['exp'], op_native_details( $f ) ) );
  assert_eq( array( 'REPLAYED', (string) $run ), array( $again['outcome'], (string) $again['autoflow_id'] ), 'optima_run_create replays it: ' . $again['error'] );
}

function test_ocd_accept_core_refuses_people_other_than_the_service_account()
{
  $f   = ocd_fixture();
  $id  = ocd_submission( $f );
  $dig = hash( 'sha256', q1( connect(), "SELECT xml FROM protocol WHERE protocolID = {$f['proto']}" ) );
  ocd_accept_refused( 904, 'wrong-pw', $id, $f['proto'], 901, "a-$id", $dig, 'the service account with a wrong credential' );
  foreach ( array( 903 => 'a level 2 person with no stand in the run', 901 => 'the operator himself', 'admin' => 'an administrator' ) as $who => $label )
    ocd_accept_refused( $who, null, $id, $f['proto'], 901, "a-$id", $dig, $label, config_code( 'NOTPERMITTED' ) );
}

function test_ocd_accept_core_accepts_only_a_dispatched_submission_and_its_protocol()
{
  $f   = ocd_fixture();
  $dig = hash( 'sha256', q1( connect(), "SELECT xml FROM protocol WHERE protocolID = {$f['proto']}" ) );
  $np  = config_code( 'NOTPERMITTED' );
  $unknown = uuid();
  ocd_accept_refused( 904, null, $unknown, $f['proto'], 901, "a-$unknown", $dig, 'an unknown operation', $np );
  ocd_accept_refused( 904, null, $unknown, null, 901, "a-$unknown", $dig, 'an unknown operation with no protocol', $np );

  $g = op_fixture();
  op_bound( $g );
  list( $stop ) = op_dispatched( $g, 'stop' );
  root_exec( "UPDATE optimaOperation SET nativeIDs = '{\"experiment_id\":{$g['exp']}}' WHERE operationID = '$stop'" );
  ocd_accept_refused( 904, null, $stop, null, 901, "a-$stop", $dig, 'a stop operation', $np );
  ocd_accept_refused( 904, null, $stop, $f['proto'], 901, "a-$stop", $dig, 'a stop operation with a protocol', $np );

  foreach ( array( 'PENDING', 'FAILED', 'UNCERTAIN', 'REFUSED' ) as $state )
  {
    $id = ocd_submission( $f );
    root_exec( "UPDATE optimaOperation SET state = '$state' WHERE operationID = '$id'" );
    ocd_accept_refused( 904, null, $id, $f['proto'], 901, "a-$id", $dig, "a $state submission", $np );
  }

  $id = ocd_submission( $f );
  $other = $f['proto'] + 1000;
  root_exec( "INSERT INTO protocol ( protocolID, protocolGUID, description, xml, optimaHost ) VALUES ( $other, UUID(), 'other-$other', '<p/>', 'h' )" );
  root_exec( "INSERT INTO protocolPerson ( protocolID, personID ) VALUES ( $other, 901 )" );
  ocd_accept_refused( 904, null, $id, $other, 901, "a-$id", $dig, 'another protocol of the operator', $np );
  ocd_accept_refused( 904, null, $id, null, 901, "a-$id", $dig, 'no protocol', $np );

  // Upper, mixed case and NULL-ish operation IDs
  ocd_accept_refused( 904, null, strtoupper( $id ), $f['proto'], 901, "a-$id", $dig, 'the operation ID in upper case', $np );
  ocd_accept_refused( 904, null, ocd_mixed( $id ), $f['proto'], 901, "a-$id", $dig, 'the operation ID in mixed case', $np );
  foreach ( array( '', ' ', 'NULL', 'null', '0', '00000000-0000-0000-0000-000000000000' ) as $v )
    ocd_accept_refused( 904, null, $v, $f['proto'], 901, "a-$id", $dig, 'operation ID ' . var_export( $v, true ), $np );
}

function test_ocd_accept_core_attributes_an_allowed_call_to_the_stored_operator()
{
  $f   = ocd_fixture();
  $id  = ocd_submission( $f );
  $dig = hash( 'sha256', q1( connect(), "SELECT xml FROM protocol WHERE protocolID = {$f['proto']}" ) );
  $r   = ocd_accept( 904, null, $id, $f['proto'], 901, "a-$id", $dig );
  assert_eq( 0, (int) $r['status'], 'the exact combination is accepted on an armed connection' );
  $row = q( connect( 'root' ), "SELECT accepted_by FROM `" . cfg( 'db' ) . "`.access_accepted_run WHERE acceptID = " . (int) $r['acceptID'] )[0];
  assert_eq( '901', $row['accepted_by'], 'accepted by the operator, not the preset acting person' );
  $audit = q( connect( 'root' ), "SELECT actor_personID FROM `" . cfg( 'db' ) . "`.access_audit WHERE action = 'RUN_ACCEPT' ORDER BY auditID DESC LIMIT 1" )[0];
  assert_eq( '901', $audit['actor_personID'], 'audited for the operator' );
  // optima_submit_accept_run passes the same combination, so it repeats this acceptance
  $again = op_call( 'optima_submit_accept_run', 902, array( $id, 901, "a-$id", $dig ) );
  assert_eq( array( 0, (int) $r['acceptID'] ), array( (int) $again['status'], (int) $again['acceptID'] ), 'optima_submit_accept_run repeats it' );
}
