<?php
require_once __DIR__ . '/save_lib.php';

// Optima acquisition plugin: operations, worker leases, run bindings, observations, command outcomes and publication.
//
// People: 901 owns and operates the runs and holds the instrument permit, 902 holds the permit but has no stand in
// the runs, 903 holds no permit, 904 is the connector's service login (a registered service account).
// 'admin' (4) is an administrator.

function op_people()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  foreach ( array( 901, 902, 903, 904 ) as $id )
    if ( ! q1( $root, "SELECT COUNT(*) FROM people WHERE personID = $id" ) )
      make_person( $root, $id, 2 );
  $root->query( 'INSERT IGNORE INTO optimaServiceAccount ( personID, addedAt ) VALUES ( 904, UTC_TIMESTAMP() )' );
  $root->close();
}

// A fresh instrument (with permits for 901 and 902), a protocol 901 owns and a LIVE_UPDATE GMP run on the instrument
function op_fixture( $expID = 7001 )
{
  op_people();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $tag = substr( uuid(), 0, 8 );
  $root->query( "INSERT INTO lab ( labGUID, name ) VALUES ( UUID(), 'optima-lab-$tag' )" );
  $lab = $root->insert_id;
  $root->query( "INSERT INTO instrument ( labID, name ) VALUES ( $lab, 'Optima-$tag' )" );
  $instr = $root->insert_id;
  $root->query( "INSERT INTO permits ( personID, instrumentID ) VALUES ( 901, $instr ), ( 902, $instr )" );
  $root->query( "INSERT INTO protocol ( protocolGUID, description, xml, optimaHost ) VALUES ( UUID(), 'optima-$tag', '<p/>', 'h' )" );
  $proto = $root->insert_id;
  $root->query( "INSERT INTO protocolPerson ( protocolID, personID ) VALUES ( $proto, 901 )" );
  $f = array( 'instr' => $instr, 'name' => "Optima-$tag", 'proto' => $proto, 'exp' => $expID,
              'rev' => (int) q1( $root, "SELECT rowVersion FROM protocol WHERE protocolID = $proto" ) );
  $root->close();
  $f['run'] = op_new_run( $f );
  return $f;
}

function op_new_run( $f, $expID = null )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $exp = $expID === null ? $f['exp'] : $expID;
  $root->query( "INSERT INTO autoflow ( protName, runName, expID, optimaName, status, gmpRun, invID, operatorID, created )
                 VALUES ( 'optima-test', 'optima-test', $exp, '{$f['name']}', 'LIVE_UPDATE', 'YES', 901, 901, NOW() )" );
  $run = $root->insert_id;
  $root->query( "INSERT INTO autoflowStages ( autoflowID ) VALUES ( $run )" );
  $root->close();
  return $run;
}

// Calls a procedure signed in as $login with the acting person $acting; returns the first row
function op_call( $proc, $acting, $args = array(), $login = 904, $db = null )
{
  $db = $db ?: connect();
  $db->query( $acting === null ? 'SET @US3_ACTING_ID = NULL' : "SET @US3_ACTING_ID = $acting" );
  $all = array_merge( array( acct_guid( $login ), acct_pw( $login ) ), $args );
  $sets = multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
  return $sets[0][0];
}

function op_sql( $db, $proc, $acting, $args, $login = 904 )
{
  $db->query( "SET @US3_ACTING_ID = $acting" );
  $all = array_merge( array( acct_guid( $login ), acct_pw( $login ) ), $args );
  return "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')';
}

function op_payload( $f, $kind, $over = array() )
{
  $input = '{"protocol":"optima-test","cells":2}';
  $p = array( 'kind' => $kind, 'instrument_id' => $f['instr'], 'autoflow_id' => null, 'expected_run_id' => null,
              'expected_stage' => null, 'reason' => null, 'confirm_method' => null, 'reviewed' => null );
  if ( $kind === 'submit' )
    $p['reviewed'] = array( 'protocol_id' => $f['proto'], 'protocol_revision' => $f['rev'], 'input' => $input,
                            'input_sha256' => hash( 'sha256', $input ) );
  else
  {
    $p['autoflow_id'] = $f['run'];
    $p['expected_run_id'] = 1;
    if ( $kind !== 'handoff' )
    {
      $p['expected_stage'] = 2;
      $p['reason'] = "operator $kind";
      $p['confirm_method'] = 'password';
    }
  }
  return json_encode( array_merge( $p, $over ) );
}

function op_record( $f, $kind, $over = array(), $acting = 901, $id = null )
{
  $id = $id ?: uuid();
  $r = op_call( 'optima_operation_record', $acting, array( $id, op_payload( $f, $kind, $over ) ) );
  $r['id'] = $id;
  return $r;
}

function op_claim( $worker, $id, $secs = 300, $acting = null )
{
  return op_call( 'optima_operation_claim', $acting, array( $worker, $id, $secs ) );
}

function op_state( $id )
{
  return q( connect(), "SELECT * FROM optimaOperation WHERE operationID = '$id'" )[0];
}

function op_expire( $id )
{
  connect()->query( "UPDATE optimaOperation SET leaseExpiresAt = UTC_TIMESTAMP() - INTERVAL 1 HOUR WHERE operationID = '$id'" );
}

// Submits, binds native experiment exp and selects native run 1 for the fixture's run. Returns the submit operation ID.
function op_bound( $f )
{
  $s = op_record( $f, 'submit' );
  assert_eq( 'SAVED', $s['outcome'], 'submit recorded' );
  $w = uuid();
  $c = op_claim( $w, $s['id'] );
  assert_eq( 'SAVED', op_call( 'optima_operation_dispatch', null, array( $w, $s['id'], (int) $c['generation'], null, null ) )['outcome'], 'submit dispatched' );
  assert_eq( 'SAVED', op_call( 'optima_run_bind', 901, array( $s['id'], $f['run'], $f['exp'], null, 0 ) )['outcome'], 'experiment bound' );
  assert_eq( 'SAVED', op_call( 'optima_operation_finish', null, array( $w, $s['id'], (int) $c['generation'], 'DONE', '{"experiment_id":' . $f['exp'] . '}' ) )['outcome'], 'submit done' );
  assert_eq( 'SAVED', op_call( 'optima_run_bind', 901, array( $s['id'], $f['run'], $f['exp'], 1, 1 ) )['outcome'], 'run selected' );
  return $s['id'];
}

// A publish payload whose JSON manifest lists two files derived from $text. '__files' holds their content for
// op_stage and is not sent.
function op_manifest( $text = 'files: a.auc b.auc', $files = null )
{
  $files = $files ?: array( 'run-1.RI.1.A.280.auc' => "A:$text", 'run-1.RI.2.A.280.auc' => "B:$text" );
  $list = array();
  foreach ( $files as $name => $content )
    $list[] = array( 'name' => $name, 'bytes' => strlen( $content ), 'sha256' => hash( 'sha256', $content ) );
  $manifest = json_encode( array( 'note' => $text, 'files' => $list ), JSON_UNESCAPED_SLASHES );
  return array( 'manifest' => $manifest, 'manifest_sha256' => hash( 'sha256', $manifest ), 'converter_version' => 'us_xpn_data 4.3.0',
                'data_path' => '/srv/optima/run-1', 'corr_radii' => 'YES', 'exp_aborted' => 'NO',
                'optics_failed' => null, 'status_id' => null, '__files' => $files );
}

// Stages the payload's files in chunks of at most $size bytes; returns the outcomes
function op_stage( $worker, $id, $gen, $m, $acting = 901, $login = 904, $size = 4194304 )
{
  $out = array();
  foreach ( $m['__files'] as $name => $content )
    foreach ( str_split( $content, $size ) as $seq => $chunk )
      $out[] = op_call( 'optima_artifact_chunk_put', null, array( $acting, $worker, $id, $gen, $name, $seq, $chunk ), $login )['outcome'];
  return $out;
}

function op_json( $m )
{
  unset( $m['__files'] );
  return json_encode( $m );
}

// The acting person is an argument: the connection's @US3_ACTING_ID is cleared and ignored
function op_publish( $worker, $id, $gen, $manifest, $acting = 901, $login = 904, $stage = true )
{
  if ( $stage )
    op_stage( $worker, $id, $gen, $manifest, $acting, $login );
  return op_call( 'optima_artifact_publish', null, array( $acting, $worker, $id, $gen, op_json( $manifest ) ), $login );
}

function op_block( $worker, $id, $gen, $evidence = '{"tmstamp_ok":false}', $acting = 901, $login = 904 )
{
  return op_call( 'optima_handoff_block', null, array( $acting, $worker, $id, $gen, $evidence ), $login );
}

// A handoff for a bound run, claimed by a new worker. Returns [operation ID, worker, generation].
function op_handoff( $f )
{
  $h = op_record( $f, 'handoff' );
  $w = uuid();
  return array( $h['id'], $w, (int) op_claim( $w, $h['id'] )['generation'] );
}

function op_desktop( $proc, $args )
{
  $db = connect();
  $db->query( 'SET @US3_ACTING_ID = NULL' );
  $all = array_merge( array( acct_guid( 901 ), acct_pw( 901 ) ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' )[0][0];
}

function op_sql_error( $sql )
{
  try
  {
    connect()->query( $sql );
  }
  catch ( mysqli_sql_exception $e )
  {
    return $e->getMessage();
  }
  return null;
}

function test_optima_same_operation_id_replays_and_changed_input_conflicts()
{
  $f = op_fixture();
  $id = uuid();
  $first = op_record( $f, 'submit', array(), 901, $id );
  assert_eq( 'SAVED', $first['outcome'], 'first record' );
  assert_eq( 'PENDING', $first['state'], 'recorded pending' );
  assert_true( $first['input_id'] > 0, 'reviewed input stored' );

  $again = op_record( $f, 'submit', array(), 901, $id );
  assert_eq( 'REPLAYED', $again['outcome'], 'same ID and payload' );
  assert_eq( $first['input_id'], $again['input_id'], 'the first input' );

  // The repost returns the operation as it stands now
  $w = uuid();
  assert_eq( 'SAVED', op_claim( $w, $id )['outcome'], 'claimed' );
  $c = op_claim( $w, $id );
  assert_eq( 'SAVED', op_call( 'optima_operation_dispatch', null, array( $w, $id, (int) $c['generation'], null, null ) )['outcome'], 'dispatched' );
  $later = op_record( $f, 'submit', array(), 901, $id );
  assert_eq( 'REPLAYED', $later['outcome'], 'repost after dispatch' );
  assert_eq( 'DISPATCHED', $later['state'], 'recorded status' );

  // Same ID, different payload, operator or kind: a conflict that changes nothing
  $changed = op_record( $f, 'submit', array( 'reason' => 'edited' ), 901, $id );
  assert_eq( 'KEY_CONFLICT', $changed['outcome'], 'changed payload' );
  assert_eq( null, $changed['operation_id'], 'a conflict does not disclose the operation' );
  assert_eq( 'KEY_CONFLICT', op_record( $f, 'submit', array(), 902, $id )['outcome'], 'another operator' );
  assert_eq( 'KEY_CONFLICT', op_record( $f, 'stop', array(), 901, $id )['outcome'], 'another kind' );
  $db = connect();
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM optimaOperation WHERE operationID = '$id'" ), 'one operation' );
  assert_eq( 1, q1( $db, "SELECT COUNT(*) FROM optimaReviewedInput WHERE operationID = '$id'" ), 'one reviewed input' );
  assert_eq( 'optima.submit', q1( $db, "SELECT kind FROM operationRecord WHERE operationID = '$id'" ), 'operation record kind' );
  assert_eq( 'DISPATCHED', op_state( $id )['state'], 'conflicts left the state' );
}

function test_optima_concurrent_identical_records_commit_once()
{
  for ( $round = 0; $round < 3; $round++ )
  {
    $f   = op_fixture();
    $id  = uuid();
    $a   = connect();
    $b   = connect();
    $pay = op_payload( $f, 'submit' );
    $a->query( op_sql( $a, 'optima_operation_record', 901, array( $id, $pay ) ), MYSQLI_ASYNC );
    usleep( 50000 );
    $b->query( op_sql( $b, 'optima_operation_record', 901, array( $id, $pay ) ), MYSQLI_ASYNC );
    $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
    sort( $o );
    assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
    assert_eq( 1, q1( connect(), "SELECT COUNT(*) FROM optimaReviewedInput WHERE operationID = '$id'" ), "round $round one input" );
  }
}

function test_optima_reviewed_input_is_checked_and_immutable()
{
  $f = op_fixture();
  $p = json_decode( op_payload( $f, 'submit' ), true );
  $p['reviewed']['input_sha256'] = hash( 'sha256', 'something else' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_operation_record', 901, array( uuid(), json_encode( $p ) ) )['outcome'], 'digest mismatch' );

  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE protocol SET xml = '<p v=\"2\"/>' WHERE protocolID = {$f['proto']}" );
  $r = op_record( $f, 'submit' );
  assert_eq( 'STALE_REVISION', $r['outcome'], 'protocol changed since review' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM operationRecord WHERE operationID = '{$r['id']}'" ), 'a refusal records nothing' );

  $f['rev'] = (int) q1( $root, "SELECT rowVersion FROM protocol WHERE protocolID = {$f['proto']}" );
  $r = op_record( $f, 'submit' );
  assert_eq( 'SAVED', $r['outcome'], 'current revision' );
  $row = q( connect(), "SELECT * FROM optimaReviewedInput WHERE inputID = {$r['input_id']}" )[0];
  assert_eq( $f['rev'], $row['protocolRevision'], 'revision stored' );
  assert_eq( hash( 'sha256', $row['input'] ), $row['inputSHA256'], 'digest of the stored bytes' );
  assert_true( strpos( (string) op_sql_error( "UPDATE optimaReviewedInput SET inputSHA256 = REPEAT( '0', 64 ) WHERE inputID = {$r['input_id']}" ), 'immutable' ) !== false, 'no update' );
  assert_true( strpos( (string) op_sql_error( "DELETE FROM optimaReviewedInput WHERE inputID = {$r['input_id']}" ), 'immutable' ) !== false, 'no delete' );
}

function test_optima_lease_expiry_and_recovery_after_worker_death()
{
  $f = op_fixture();
  op_bound( $f );
  $stop = op_record( $f, 'stop' );
  assert_eq( 'SAVED', $stop['outcome'], 'stop recorded' );
  $id = $stop['id'];

  // Worker 1 claims and dies before dispatch: its lease expires and worker 2 takes over
  $w1 = uuid();
  $c1 = op_claim( $w1, $id );
  assert_eq( 'SAVED', $c1['outcome'], 'worker 1 claims' );
  assert_eq( 'IN_USE', op_claim( uuid(), $id )['outcome'], 'a live lease is not taken' );
  op_expire( $id );
  $w2 = uuid();
  $c2 = op_claim( $w2, $id );
  assert_eq( 'SAVED', $c2['outcome'], 'worker 2 takes over the expired lease' );
  assert_eq( (int) $c1['generation'] + 1, (int) $c2['generation'], 'new generation' );
  assert_eq( null, op_claim( uuid(), $id )['generation'], 'the generation is shown only to its holder' );

  // Worker 1 comes back: fenced out
  assert_eq( 'LEASE_NOT_HELD', op_call( 'optima_operation_lease', null, array( 'renew', $w1, $id, (int) $c1['generation'], 300 ) )['outcome'], 'old renew' );
  assert_eq( 'LEASE_NOT_HELD', op_call( 'optima_operation_dispatch', null, array( $w1, $id, (int) $c1['generation'], 1, 2 ) )['outcome'], 'old dispatch' );
  assert_eq( 'LEASE_NOT_HELD', op_call( 'optima_operation_dispatch', null, array( $w1, $id, (int) $c2['generation'], 1, 2 ) )['outcome'], 'old worker with the new generation' );

  // Worker 2 marks dispatch, then dies before any outcome
  $d = op_call( 'optima_operation_dispatch', null, array( $w2, $id, (int) $c2['generation'], 1, 2 ) );
  assert_eq( 'SAVED', $d['outcome'], 'dispatch marked' );
  assert_eq( 'REPLAYED', op_call( 'optima_operation_dispatch', null, array( $w2, $id, (int) $c2['generation'], 1, 2 ) )['outcome'], 'repeat mark' );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_operation_lease', null, array( 'release', $w2, $id, (int) $c2['generation'], null ) )['outcome'], 'a dispatched operation is not released' );
  op_expire( $id );
  assert_eq( 'STATUS_CHANGED', op_claim( uuid(), $id )['outcome'], 'a dispatched operation is never claimed again' );

  $rec = op_call( 'optima_operation_recover', null );
  assert_eq( 'SAVED', $rec['outcome'], 'recover' );
  assert_true( $rec['uncertain'] >= 1, 'made uncertain' );
  $s = op_state( $id );
  assert_eq( 'UNCERTAIN', $s['state'], 'uncertain, not replayed' );
  assert_eq( null, $s['leaseOwner'], 'lease cleared' );
  $c = q( connect(), "SELECT * FROM optimaCommandOutcome WHERE operationID = '$id'" )[0];
  assert_eq( 1, $c['uncertain'], 'command outcome uncertain' );
  assert_true( $c['requestedAt'] !== null && $c['transport'] === null && $c['observed'] === null, 'requested only' );
  // The instrument's slot stays held while delivery is uncertain and nothing is observed
  $busy = op_record( $f, 'skip' );
  assert_eq( 'IN_USE', $busy['outcome'], 'a new command waits for the uncertain one' );
  assert_true( strpos( $busy['error'], $id ) !== false, 'names the command in flight' );

  // A later observation by any worker still classifies the recovered command
  $w3 = uuid();
  $o = op_call( 'optima_command_outcome', null, array( $w3, $id, null, 'UNCERTAIN', 'worker stopped after dispatch', 'APPLIED', '{"run_status":0}' ) );
  assert_eq( 'SAVED', $o['outcome'], 'observation after recovery' );
  assert_eq( 'DONE', $o['state'], 'effect observed' );
  $c = q( connect(), "SELECT * FROM optimaCommandOutcome WHERE operationID = '$id'" )[0];
  assert_true( $c['transport'] === 'UNCERTAIN' && $c['transportNote'] === 'worker stopped after dispatch' && $c['observed'] === 'APPLIED', 'facts kept apart' );
  assert_eq( 'KEY_CONFLICT', op_call( 'optima_command_outcome', null, array( $w3, $id, null, null, null, 'NOT_APPLIED', null ) )['outcome'], 'classified once' );
  assert_eq( 'SAVED', op_record( $f, 'skip', array( 'reason' => 'after the stop' ) )['outcome'], 'slot free once classified' );

  // A command its worker gave up on holds the slot until a person settles it
  $f2 = op_fixture();
  op_bound( $f2 );
  $g2 = op_record( $f2, 'stop' );
  $id = $g2['id'];
  $w4 = uuid();
  $gen = (int) op_claim( $w4, $id )['generation'];
  op_call( 'optima_operation_dispatch', null, array( $w4, $id, $gen, 1, 2 ) );
  assert_eq( 'SAVED', op_call( 'optima_operation_finish', null, array( $w4, $id, $gen, 'UNCERTAIN', '{"gave_up":"no observation"}' ) )['outcome'], 'given up' );
  assert_eq( 'IN_USE', op_record( $f2, 'skip' )['outcome'], 'slot held' );

  // Reconciliation by the run's operator only
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_operation_reconcile', 902, array( $id, 'DONE', '{"seen":"run stopped"}' ) )['outcome'], 'not the run' );
  $r = op_call( 'optima_operation_reconcile', 901, array( $id, 'DONE', '{"seen":"run stopped"}' ) );
  assert_eq( 'SAVED', $r['outcome'], 'reconciled' );
  assert_eq( 'DONE', $r['state'], 'done' );
  $ev = json_decode( op_state( $id )['evidence'], true );
  assert_eq( 901, $ev['reconciled_by'], 'who reconciled' );
  assert_eq( 'RECONCILED', op_state( $id )['outcome'], 'outcome' );
  assert_true( isset( $ev['before']['gave_up'] ), 'earlier evidence kept: ' . op_state( $id )['evidence'] );
  assert_eq( 'SAVED', op_record( $f2, 'skip' )['outcome'], 'slot free once settled' );

  // A PENDING operation whose worker died is freed by the sweep
  $h = op_record( $f, 'handoff' );
  op_claim( uuid(), $h['id'] );
  op_expire( $h['id'] );
  $rec = op_call( 'optima_operation_recover', null );
  assert_true( $rec['released'] >= 1, 'released' );
  assert_eq( null, op_state( $h['id'] )['leaseOwner'], 'free for another worker' );
  assert_eq( 'PENDING', op_state( $h['id'] )['state'], 'still pending' );
}

function test_optima_a_lease_expires_on_the_database_clock()
{
  $f = op_fixture();
  $h = op_record( $f, 'handoff' );
  $w1 = uuid();
  $c1 = op_claim( $w1, $h['id'], 2 );
  assert_eq( 'SAVED', $c1['outcome'], 'two-second lease' );
  assert_eq( 'IN_USE', op_claim( uuid(), $h['id'] )['outcome'], 'held' );
  sleep( 3 );
  assert_eq( 'LEASE_NOT_HELD', op_call( 'optima_operation_lease', null, array( 'renew', $w1, $h['id'], (int) $c1['generation'], 60 ) )['outcome'], 'expired lease not renewed' );
  assert_eq( 'SAVED', op_claim( uuid(), $h['id'] )['outcome'], 'taken after expiry' );
}

function test_optima_concurrent_claims_have_one_winner()
{
  $f = op_fixture();
  $h = op_record( $f, 'handoff' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'START TRANSACTION' );
  $root->query( "SELECT * FROM optimaOperation WHERE operationID = '{$h['id']}' FOR UPDATE" );
  $a = connect();
  $b = connect();
  $a->query( op_sql( $a, 'optima_operation_claim', 'NULL', array( uuid(), $h['id'], 300 ) ), MYSQLI_ASYNC );
  $b->query( op_sql( $b, 'optima_operation_claim', 'NULL', array( uuid(), $h['id'], 300 ) ), MYSQLI_ASYNC );
  usleep( 200000 );
  $root->query( 'COMMIT' );
  $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
  sort( $o );
  assert_eq( array( 'IN_USE', 'SAVED' ), $o, 'one claim wins' );
  assert_eq( 1, op_state( $h['id'] )['leaseGeneration'], 'one generation' );

  // A second command for the instrument is refused when requested, and nothing is stored to send later
  op_bound( $f );
  $s1 = op_record( $f, 'stop' );
  assert_eq( 'SAVED', $s1['outcome'], 'first command' );
  $s2 = op_record( $f, 'skip' );
  assert_eq( 'IN_USE', $s2['outcome'], 'second command refused' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaOperation WHERE operationID = '{$s2['id']}'" ), 'not stored' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM operationRecord WHERE operationID = '{$s2['id']}'" ), 'its ID is free' );

  // Concurrent requests: one is recorded
  $a = connect();
  $b = connect();
  $w = uuid();
  $s1g = (int) op_claim( $w, $s1['id'] )['generation'];
  op_call( 'optima_operation_finish', null, array( $w, $s1['id'], $s1g, 'FAILED', null ) );
  $a->query( op_sql( $a, 'optima_operation_record', 901, array( uuid(), op_payload( $f, 'stop' ) ) ), MYSQLI_ASYNC );
  $b->query( op_sql( $b, 'optima_operation_record', 901, array( uuid(), op_payload( $f, 'skip' ) ) ), MYSQLI_ASYNC );
  $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
  sort( $o );
  assert_eq( array( 'IN_USE', 'SAVED' ), $o, 'one concurrent command recorded' );
}

function test_optima_command_outcomes_keep_transport_and_observation_apart()
{
  $f = op_fixture();
  op_bound( $f );
  $k = op_record( $f, 'skip' );
  $w = uuid();
  $g = (int) op_claim( $w, $k['id'] )['generation'];
  assert_eq( 'SAVED', op_call( 'optima_operation_dispatch', null, array( $w, $k['id'], $g, 1, 2 ) )['outcome'], 'dispatched' );
  assert_eq( 'SAVED', op_call( 'optima_command_outcome', null, array( $w, $k['id'], $g, 'DELIVERED', 'written', null, null ) )['outcome'], 'transport' );
  assert_eq( 'DISPATCHED', op_state( $k['id'] )['state'], 'delivery alone ends nothing' );
  assert_eq( 'REPLAYED', op_call( 'optima_command_outcome', null, array( $w, $k['id'], $g, 'DELIVERED', null, null, null ) )['outcome'], 'same transport' );
  assert_eq( 'KEY_CONFLICT', op_call( 'optima_command_outcome', null, array( $w, $k['id'], $g, 'NOT_DELIVERED', null, null, null ) )['outcome'], 'other transport' );
  $o = op_call( 'optima_command_outcome', null, array( $w, $k['id'], $g, null, null, 'INDETERMINATE', '{"stage_before":2,"stage_after":3}' ) );
  assert_eq( 'SAVED', $o['outcome'], 'observation' );
  assert_eq( 'UNCERTAIN', $o['state'], 'a stage change may have been natural' );
  $c = q( connect(), "SELECT * FROM optimaCommandOutcome WHERE operationID = '{$k['id']}'" )[0];
  assert_true( $c['transportAt'] !== null && $c['observedAt'] !== null && $c['uncertain'] == 1, 'three facts kept' );

  // A stale stage at dispatch refuses and ends the command, with nothing sent
  $s = op_record( $f, 'stop' );
  $w = uuid();
  $g = (int) op_claim( $w, $s['id'] )['generation'];
  $d = op_call( 'optima_operation_dispatch', null, array( $w, $s['id'], $g, 1, 3 ) );
  assert_eq( 'STATUS_CHANGED', $d['outcome'], 'stage moved on' );
  assert_eq( 'REFUSED', $d['state'], 'refused for good' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaCommandOutcome WHERE operationID = '{$s['id']}'" ), 'never requested' );
  assert_eq( 'STATUS_CHANGED', op_claim( uuid(), $s['id'] )['outcome'], 'not queued for later' );

  // An applied stop
  $s = op_record( $f, 'stop' );
  $w = uuid();
  $g = (int) op_claim( $w, $s['id'] )['generation'];
  op_call( 'optima_operation_dispatch', null, array( $w, $s['id'], $g, 1, 2 ) );
  $o = op_call( 'optima_command_outcome', null, array( $w, $s['id'], $g, 'DELIVERED', null, 'APPLIED', '{"run_status":0}' ) );
  assert_eq( 'DONE', $o['state'], 'applied' );
}

function test_optima_publish_makes_one_artifact_and_one_advance()
{
  $f = op_fixture();
  op_bound( $f );
  $h = op_record( $f, 'handoff' );
  $w = uuid();
  $g = (int) op_claim( $w, $h['id'] )['generation'];

  // The worker holds the shared liveUpdate claim while it stages the files
  $db = connect();
  $db->query( 'SET @US3_ACTING_ID = 901' );
  $cl = multi( $db, "CALL claim_take( '" . acct_guid( 904 ) . "', '" . acct_pw( 904 ) . "', 'liveUpdate', {$f['run']}, '$w', 'plugin', 'host', 'optima' )" )[0][0];
  assert_eq( 0, (int) $cl['status'], 'liveUpdate claimed' );
  assert_eq( 0, (int) op_desktop( 'autoflow_liveupdate_status', array( $f['run'] ) )['status'], 'the desktop backs off' );

  $m = op_manifest();
  assert_eq( 'INVALID_PAYLOAD', op_publish( $w, $h['id'], $g, array_merge( $m, array( 'status_id' => 999999 ) ) )['outcome'], "another run's status record" );
  $p = op_publish( $w, $h['id'], $g, $m );
  assert_eq( 'SAVED', $p['outcome'], 'published: ' . $p['error'] );
  assert_eq( 'DONE', $p['state'], 'handoff done' );
  $run = q( connect(), "SELECT status, dataPath, rowVersion FROM autoflow WHERE ID = {$f['run']}" )[0];
  assert_eq( 'EDITING', $run['status'], 'advanced' );
  assert_eq( '/srv/optima/run-1', $run['dataPath'], 'consumer path' );
  assert_eq( 'unknown', q1( connect(), "SELECT liveUpdate FROM autoflowStages WHERE autoflowID = {$f['run']}" ), 'claim released as the desktop does' );
  $art = q( connect(), "SELECT * FROM optimaArtifact WHERE artifactID = {$p['artifact_id']}" )[0];
  assert_eq( "optima:{$f['instr']}:{$f['exp']}:1", $art['importIdentity'], 'import identity' );
  assert_eq( 'us_xpn_data 4.3.0', $art['converterVersion'], 'converter' );
  assert_eq( $f['rev'], $art['protocolRevision'], 'protocol revision' );

  // A repost, and a second handoff for the same acquisition: no second artifact or advance
  assert_eq( 'REPLAYED', op_publish( $w, $h['id'], $g, $m )['outcome'], 'repost' );
  $h2 = op_record( $f, 'handoff' );
  $w2 = uuid();
  $p2 = op_publish( $w2, $h2['id'], (int) op_claim( $w2, $h2['id'] )['generation'], $m );
  assert_eq( 'REPLAYED', $p2['outcome'], 'same acquisition again' );
  assert_eq( 'DONE', $p2['state'], 'second handoff ends' );
  assert_eq( 1, q1( connect(), "SELECT COUNT(*) FROM optimaArtifact WHERE autoflowID = {$f['run']}" ), 'one artifact' );
  assert_eq( $run['rowVersion'], q1( connect(), "SELECT rowVersion FROM autoflow WHERE ID = {$f['run']}" ), 'one advance' );

  $h3 = op_record( $f, 'handoff' );
  $w3 = uuid();
  assert_eq( 'KEY_CONFLICT', op_publish( $w3, $h3['id'], (int) op_claim( $w3, $h3['id'] )['generation'], op_manifest( 'other files' ) )['outcome'], 'different manifest' );
  assert_eq( 'KEY_CONFLICT', op_publish( $w, $h['id'], $g, op_manifest( 'other files' ) )['outcome'], 'same operation, different manifest' );

  // As after a desktop completion, the stage is free again for a viewer's claim
  assert_eq( 1, (int) op_desktop( 'autoflow_liveupdate_status', array( $f['run'] ) )['status'], 'stage free after publication' );
  assert_true( strpos( (string) op_sql_error( "UPDATE optimaArtifact SET dataPath = 'x' WHERE artifactID = {$p['artifact_id']}" ), 'immutable' ) !== false, 'artifact immutable' );
}

function test_optima_stale_publish_is_refused_after_the_desktop_advanced()
{
  $f = op_fixture();
  op_bound( $f );
  $h = op_record( $f, 'handoff' );
  $w = uuid();
  $g = (int) op_claim( $w, $h['id'] )['generation'];

  // The desktop is completing the live update: the plugin waits
  assert_eq( 1, (int) op_desktop( 'autoflow_liveupdate_status', array( $f['run'] ) )['status'], 'desktop claims' );
  assert_eq( 'IN_USE', op_publish( $w, $h['id'], $g, op_manifest() )['outcome'], 'plugin waits for the desktop' );

  // The desktop advances and releases the stage, as it does today
  assert_eq( 0, (int) op_desktop( 'update_autoflow_at_live_update', array( 1, '/home/desktop/run-1', $f['name'] ) )['status'], 'desktop advances' );
  op_desktop( 'autoflow_liveupdate_status_revert', array( $f['run'] ) );
  assert_eq( 'unknown', q1( connect(), "SELECT liveUpdate FROM autoflowStages WHERE autoflowID = {$f['run']}" ), 'stage released' );

  $p = op_publish( $w, $h['id'], $g, op_manifest() );
  assert_eq( 'STATUS_CHANGED', $p['outcome'], 'stale plugin action refused' );
  assert_eq( 'REFUSED', $p['state'], 'recorded on the operation' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifact WHERE autoflowID = {$f['run']}" ), 'nothing published' );
  assert_eq( '/home/desktop/run-1', q1( connect(), "SELECT dataPath FROM autoflow WHERE ID = {$f['run']}" ), "the desktop's handoff stands" );
}

function test_optima_permission_refusals()
{
  $f = op_fixture();
  op_bound( $f );

  $db = connect();
  $bad = multi( $db, "CALL optima_operation_record( '" . acct_guid( 904 ) . "', 'wrong', '" . uuid() . "', '" . $db->real_escape_string( op_payload( $f, 'stop' ) ) . "' )" )[0][0];
  assert_eq( 'NOT_PERMITTED', $bad['outcome'], 'bad credentials' );
  assert_eq( 'NOT_PERMITTED', op_record( $f, 'stop', array(), 903 )['outcome'], 'no instrument permit' );
  assert_eq( 'NOT_PERMITTED', op_record( $f, 'stop', array(), 902 )['outcome'], 'permit but no stand in the run' );
  assert_eq( 'NOT_PERMITTED', op_record( $f, 'submit', array(), 902 )['outcome'], 'permit but not the protocol' );
  assert_eq( 'INVALID_PAYLOAD', op_record( $f, 'stop', array( 'reason' => '  ' ) )['outcome'], 'a stop needs a reason' );
  $adm = op_record( $f, 'stop', array(), 4 );
  assert_eq( 'SAVED', $adm['outcome'], 'an administrator' );
  $w = uuid();
  op_call( 'optima_operation_finish', null, array( $w, $adm['id'], (int) op_claim( $w, $adm['id'] )['generation'], 'FAILED', null ) );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_run_bind', null, array( q1( connect(), "SELECT operationID FROM optimaRunBinding WHERE autoflowID = {$f['run']}" ), $f['run'], $f['exp'], 1, 1 ), 902 )['outcome'], 'bind needs a stand in the run' );

  // A permit revoked after the request: the queued operation is refused at claim
  $s = op_record( $f, 'skip' );
  assert_eq( 'SAVED', $s['outcome'], 'requested' );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "DELETE FROM permits WHERE personID = 901 AND instrumentID = {$f['instr']}" );
  $c = op_claim( uuid(), $s['id'] );
  assert_eq( 'NOT_PERMITTED', $c['outcome'], 'revoked' );
  assert_eq( 'REFUSED', op_state( $s['id'] )['state'], 'refused for good' );
  $root->query( "INSERT INTO permits ( personID, instrumentID ) VALUES ( 901, {$f['instr']} )" );

  // Refused while dispatching too
  $s = op_record( $f, 'skip' );
  $w = uuid();
  $g = (int) op_claim( $w, $s['id'] )['generation'];
  $root->query( "UPDATE people SET account_enabled = 0 WHERE personID = 901" );
  $d = op_call( 'optima_operation_dispatch', null, array( $w, $s['id'], $g, 1, 2 ) );
  $root->query( "UPDATE people SET account_enabled = 1 WHERE personID = 901" );
  assert_eq( 'NOT_PERMITTED', $d['outcome'], 'disabled operator' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaCommandOutcome WHERE operationID = '{$s['id']}'" ), 'nothing requested' );
}

function test_optima_bindings_follow_one_selected_run()
{
  $f = op_fixture();
  $sub = op_bound( $f );
  assert_eq( 1, q1( connect(), "SELECT runID FROM autoflow WHERE ID = {$f['run']}" ), 'autoflow.runID set on selection' );

  // A second run of the same experiment is recorded, not followed
  $r2 = op_call( 'optima_run_bind', 901, array( $sub, $f['run'], $f['exp'], 2, 0 ) );
  assert_eq( 'SAVED', $r2['outcome'], 'second run bound' );
  assert_eq( null, $r2['selected'], 'not selected' );
  assert_eq( 'REPLAYED', op_call( 'optima_run_bind', 901, array( $sub, $f['run'], $f['exp'], 2, 0 ) )['outcome'], 'same binding' );
  assert_eq( 'KEY_CONFLICT', op_call( 'optima_run_bind', 901, array( $sub, $f['run'], $f['exp'], 2, 1 ) )['outcome'], 'another run is followed' );
  assert_eq( 'REPLAYED', op_call( 'optima_run_bind', 901, array( $sub, $f['run'], $f['exp'], 1, 1 ) )['outcome'], 'the selection again' );
  assert_eq( 2, q1( connect(), "SELECT COUNT(*) FROM optimaRunBinding WHERE autoflowID = {$f['run']}" ), 'two runs, one experiment' );

  // An unrelated workflow cannot take the run, and the experiment must be the run's own
  $other = op_new_run( $f );
  assert_eq( 'KEY_CONFLICT', op_call( 'optima_run_bind', 901, array( $sub, $other, $f['exp'], 1, 1 ) )['outcome'], 'run bound elsewhere' );
  assert_eq( 'KEY_CONFLICT', op_call( 'optima_run_bind', 901, array( $sub, $other, $f['exp'] + 1, 3, 1 ) )['outcome'], "not the run's experiment" );

  // A desktop that already recorded another native run
  $third = op_new_run( $f );
  connect()->query( "UPDATE autoflow SET runID = 9 WHERE ID = $third" );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_run_bind', 901, array( $sub, $third, $f['exp'], 5, 1 ) )['outcome'], 'runID differs' );
}

function test_optima_observations_record_success_and_degradation_per_connection()
{
  $f = op_fixture();
  $o = op_call( 'optima_observation_record', null, array( $f['instr'], null, 'db', 1, null, '{"runs":1}' ) );
  assert_eq( 'SAVED', $o['outcome'], 'db ok' );
  $ok = $o['last_success_at'];
  assert_true( $ok !== null && $o['degraded_reason'] === null, 'healthy' );

  $t = op_call( 'optima_observation_record', null, array( $f['instr'], null, 'tls', 0, 'peer certificate not trusted', null ) );
  assert_eq( 'peer certificate not trusted', $t['degraded_reason'], 'tls degraded' );
  assert_eq( null, $t['last_success_at'], 'never succeeded' );
  $d = op_call( 'optima_observation_record', null, array( $f['instr'], null, 'db', 0, 'connection refused', null ) );
  assert_eq( $ok, $d['last_success_at'], 'last success kept' );
  $since = $d['degraded_since'];
  $d = op_call( 'optima_observation_record', null, array( $f['instr'], null, 'db', 0, 'timeout', null ) );
  assert_eq( $since, $d['degraded_since'], 'degraded since the first failure' );
  assert_eq( '{"runs":1}', q1( connect(), "SELECT snapshot FROM optimaObservation WHERE instrumentID = {$f['instr']} AND channel = 'db' AND nativeRunID = 0" ), 'last good snapshot kept' );
  $d = op_call( 'optima_observation_record', null, array( $f['instr'], 1, 'tls', 1, null, '{"stage":2}' ) );
  assert_eq( null, $d['degraded_reason'], 'per run row' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_observation_record', null, array( $f['instr'], null, 'db', 0, '', null ) )['outcome'], 'a failure needs a reason' );
}

function test_optima_writers_refuse_to_run_inside_a_transaction()
{
  $f = op_fixture();
  $db = connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'TRANSACTION_ACTIVE', op_call( 'optima_operation_record', 901, array( uuid(), op_payload( $f, 'submit' ) ), 904, $db )['outcome'], 'record' );
  assert_eq( 'TRANSACTION_ACTIVE', op_call( 'optima_operation_recover', null, array(), 904, $db )['outcome'], 'recover' );
  assert_eq( 'TRANSACTION_ACTIVE', op_call( 'optima_handoff_block', null, array( 901, uuid(), uuid(), 1, '{}' ), 904, $db )['outcome'], 'block' );
  assert_eq( 'TRANSACTION_ACTIVE', op_call( 'optima_command_audit', null, array( uuid() ), 904, $db )['outcome'], 'audit' );
  $db->query( 'ROLLBACK' );
}

// A dispatched stop for the fixture's run, held by worker $w. Returns [operation ID, generation].
function op_dispatched( $f, $kind = 'stop', $w = null )
{
  $r = op_record( $f, $kind );
  assert_eq( "SAVED", $r["outcome"], "$kind recorded " . $r["error"] );
  $w = $w ?: uuid();
  $g = (int) op_claim( $w, $r['id'] )['generation'];
  assert_eq( 'SAVED', op_call( 'optima_operation_dispatch', null, array( $w, $r['id'], $g, 1, 2 ) )['outcome'], "$kind dispatched" );
  return array( $r['id'], $g );
}

function test_optima_read_procedures_return_the_operation_and_the_command_in_flight()
{
  $f = op_fixture();
  op_bound( $f );
  $w = uuid();
  list( $id, $g ) = op_dispatched( $f, 'skip', $w );
  op_call( 'optima_command_outcome', null, array( $w, $id, $g, 'DELIVERED', 'flushed', null, null ) );

  $r = op_call( 'optima_operation_get', 902, array( $id ) );
  assert_eq( 'OK', $r['outcome'], 'a permit holder reads it' );
  assert_eq( 'skip', $r['kind'], 'kind' );
  assert_eq( 'DISPATCHED', $r['state'], 'state' );
  assert_eq( 'DELIVERED', $r['transport'], 'transport' );
  assert_eq( 'password', $r['confirm_method'], 'confirmation method' );
  assert_eq( 1, $r['in_flight'], 'in flight' );
  assert_true( $r['requested_at'] !== null && $r['dispatched_at'] !== null, 'times' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_operation_get', 903, array( $id ) )['outcome'], 'no permit, no stand' );
  assert_eq( 'NOT_FOUND', op_call( 'optima_operation_get', 901, array( uuid() ) )['outcome'], 'unknown ID' );

  $cur = op_call( 'optima_command_current', 901, array( $f['instr'], null ) );
  assert_eq( $id, $cur['operation_id'], 'the instrument\'s command in flight' );
  assert_eq( $id, op_call( 'optima_command_current', 901, array( null, $f['run'] ) )['operation_id'], 'the run\'s command in flight' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_command_current', 903, array( $f['instr'], null ) )['outcome'], 'not visible' );

  op_call( 'optima_command_outcome', null, array( $w, $id, $g, null, null, 'NOT_APPLIED', '{"stage":2}' ) );
  $cur = op_call( 'optima_command_current', 901, array( $f['instr'], null ) );
  assert_eq( 'OK', $cur['outcome'], 'nothing in flight' );
  assert_eq( null, $cur['operation_id'], 'slot free' );
  $last = op_call( 'optima_command_current', 901, array( null, $f['run'] ) );
  assert_eq( $id, $last['operation_id'], 'the run\'s newest command' );
  assert_eq( 0, $last['in_flight'], 'classified' );
  assert_eq( 'FAILED', $last['state'], 'no effect' );
}

function test_optima_command_audit_is_written_once_for_the_stored_operator_by_the_service_account()
{
  $f = op_fixture();
  op_bound( $f );
  $w = uuid();
  list( $id, $g ) = op_dispatched( $f, 'stop', $w );

  // Wrong caller: the operator, a permit holder, or the service person signed in as someone else
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_command_audit', null, array( $id ), 901 )['outcome'], 'the operator is not the service account' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_command_audit', 904, array( $id ), 902 )['outcome'], 'declaring the service as acting person does not count' );

  // Wrong state: dispatched, delivery not reported yet
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_command_audit', null, array( $id ) )['outcome'], 'not yet due' );
  $h = op_record( $f, 'handoff' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_command_audit', null, array( $h['id'] ) )['outcome'], 'not a command' );
  assert_eq( 'NOT_FOUND', op_call( 'optima_command_audit', null, array( uuid() ) )['outcome'], 'no operation' );

  op_call( 'optima_command_outcome', null, array( $w, $id, $g, 'DELIVERED', null, null, null ) );
  $a = op_call( 'optima_command_audit', null, array( $id ) );
  assert_eq( 'SAVED', $a['outcome'], 'written: ' . $a['error'] );
  $sid = (int) $a['audit_status_id'];
  assert_true( $sid > 0, 'status row' );

  // Repeat: the same row, written once
  $before = q1( connect(), "SELECT stopOptimats FROM autoflowStatus WHERE ID = $sid" );
  $again = op_call( 'optima_command_audit', null, array( $id ) );
  assert_eq( 'REPLAYED', $again['outcome'], 'repeat' );
  assert_eq( $sid, (int) $again['audit_status_id'], 'same status ID' );
  assert_eq( $sid, (int) op_state( $id )['auditStatusID'], 'linked on the operation' );
  assert_eq( $before, q1( connect(), "SELECT stopOptimats FROM autoflowStatus WHERE ID = $sid" ), 'not rewritten' );

  // Attribution read back: the stored operator, not the service account, in the desktop's keys and order
  $row = q( connect(), "SELECT autoflowID, stopOptima, rowUpdatedBy FROM autoflowStatus WHERE ID = $sid" )[0];
  assert_eq( $f['run'], $row['autoflowID'], 'the run\'s status row' );
  $j = json_decode( $row['stopOptima'], true );
  assert_eq( array( 'Person', 'Remote Operation', 'Comment', 'Operation ID', 'Delivery', 'Identity Confirmation' ), array_keys( $j ), 'keys and order' );
  assert_eq( array( 'ID' => '901', 'fname' => 'F901', 'lname' => 'L901', 'email' => 'u901@example.org', 'level' => '2' ), $j['Person'][0], 'the operator' );
  assert_eq( 'STOP', $j['Remote Operation'], 'operation' );
  assert_eq( 'operator stop', $j['Comment'], 'reason' );
  assert_eq( $id, $j['Operation ID'], 'operation ID' );
  assert_eq( 'delivered', $j['Delivery'], 'delivery' );
  assert_eq( 'password', $j['Identity Confirmation'], 'confirmation method' );
  assert_eq( 901, $row['rowUpdatedBy'], 'row attributed to the operator' );

  // An uncertain delivery after recovery is due as well; a certainly undelivered one is not
  $f2 = op_fixture();
  op_bound( $f2 );
  list( $id2, $g2 ) = op_dispatched( $f2, 'skip' );
  op_expire( $id2 );
  op_call( 'optima_operation_recover', null );
  $a2 = op_call( 'optima_command_audit', null, array( $id2 ) );
  assert_eq( 'SAVED', $a2['outcome'], 'uncertain delivery audited' );
  $j2 = json_decode( q1( connect(), "SELECT skipOptima FROM autoflowStatus WHERE ID = {$a2['audit_status_id']}" ), true );
  assert_eq( 'uncertain', $j2['Delivery'], 'delivery uncertain' );
  assert_eq( 'SKIP', $j2['Remote Operation'], 'skip' );

  $f3 = op_fixture();
  op_bound( $f3 );
  $w3 = uuid();
  list( $id3, $g3 ) = op_dispatched( $f3, 'stop', $w3 );
  op_call( 'optima_command_outcome', null, array( $w3, $id3, $g3, 'NOT_DELIVERED', 'no connection', 'NOT_APPLIED', null ) );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_command_audit', null, array( $id3 ) )['outcome'], 'not delivered: no audit' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM autoflowStatus WHERE autoflowID = {$f3['run']}" ), 'nothing written' );
}

function test_optima_publish_writes_each_flag_only_when_it_applies()
{
  // Nothing applies: stored values stay, including ones the desktop wrote before
  $f = op_fixture();
  op_bound( $f );
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "UPDATE autoflow SET corrRadii = 'NO', expAborted = 'YES', opticsFailedType = 'IP', statusID = 77 WHERE ID = {$f['run']}" );
  list( $id, $w, $g ) = op_handoff( $f );
  assert_eq( 'SAVED', op_publish( $w, $id, $g, op_manifest() )['outcome'], 'published' );
  $r = q( connect(), "SELECT corrRadii, expAborted, opticsFailedType, statusID FROM autoflow WHERE ID = {$f['run']}" )[0];
  assert_eq( array( 'corrRadii' => 'NO', 'expAborted' => 'YES', 'opticsFailedType' => 'IP', 'statusID' => '77' ), $r, 'stored values kept' );

  // Each applies: no chromatic table, a remote stop, failed optics
  $f = op_fixture();
  op_bound( $f );
  $w0 = uuid();
  list( $sid, $sg ) = op_dispatched( $f, 'stop', $w0 );
  op_call( 'optima_command_outcome', null, array( $w0, $sid, $sg, 'DELIVERED', null, 'APPLIED', null ) );
  $status = (int) op_call( 'optima_command_audit', null, array( $sid ) )['audit_status_id'];
  list( $id, $w, $g ) = op_handoff( $f );
  $m = array_merge( op_manifest( 'stopped' ), array( 'corr_radii' => 'NO', 'exp_aborted' => 'NO', 'optics_failed' => 'RI', 'status_id' => $status ) );
  assert_eq( 'SAVED', op_publish( $w, $id, $g, $m )['outcome'], 'published' );
  $r = q( connect(), "SELECT corrRadii, expAborted, opticsFailedType, statusID FROM autoflow WHERE ID = {$f['run']}" )[0];
  assert_eq( array( 'corrRadii' => 'NO', 'expAborted' => 'YES', 'opticsFailedType' => 'RI', 'statusID' => (string) $status ), $r, 'remote stop flags' );

  // A console abort sets expAborted only
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  assert_eq( 'INVALID_PAYLOAD', op_publish( $w, $id, $g, array_merge( op_manifest( 'aborted' ), array( 'exp_aborted' => 'yes' ) ) )['outcome'], 'the desktop values only' );
  assert_eq( 'SAVED', op_publish( $w, $id, $g, array_merge( op_manifest( 'aborted' ), array( 'exp_aborted' => 'YES' ) ) )['outcome'], 'published' );
  $r = q( connect(), "SELECT corrRadii, expAborted, opticsFailedType, statusID FROM autoflow WHERE ID = {$f['run']}" )[0];
  assert_eq( array( 'corrRadii' => 'YES', 'expAborted' => 'YES', 'opticsFailedType' => null, 'statusID' => null ), $r, 'abort flag only' );
}

function test_optima_handoff_procedures_take_the_acting_person_as_an_argument()
{
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  assert_eq( 'NOT_PERMITTED', op_publish( $w, $id, $g, op_manifest(), 902 )['outcome'], 'not the stored operator' );
  assert_eq( 'NOT_PERMITTED', op_publish( $w, $id, $g, op_manifest(), 901, 902 )['outcome'], 'a person acting for another' );
  assert_eq( 'NOT_PERMITTED', op_block( $w, $id, $g, '{"no_data":true}', 902 )['outcome'], 'block: not the stored operator' );
  assert_eq( 'NOT_PERMITTED', op_block( $w, $id, $g, '{"no_data":true}', 901, 903 )['outcome'], 'block: not the service account' );
  // A connection variable naming someone else changes nothing
  $db = connect();
  $db->query( 'SET @US3_ACTING_ID = 902' );
  op_stage( $w, $id, $g, op_manifest() );
  $all = array( acct_guid( 904 ), acct_pw( 904 ), 901, $w, $id, $g, op_json( op_manifest() ) );
  $p = multi( $db, 'CALL optima_artifact_publish(' . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' )[0][0];
  assert_eq( 'SAVED', $p['outcome'], 'published for the operator: ' . $p['error'] );
  assert_eq( 902, (int) q1( $db, 'SELECT @US3_ACTING_ID' ), 'connection variable restored' );
  assert_eq( 901, (int) q1( connect(), "SELECT rowUpdatedBy FROM autoflow WHERE ID = {$f['run']}" ), 'advance attributed to the operator' );
  assert_eq( 901, (int) q1( connect(), "SELECT publishedBy FROM optimaArtifact WHERE artifactID = {$p['artifact_id']}" ), 'published by the operator' );

  // The operator signed in as themself
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  assert_eq( 'SAVED', op_publish( $w, $id, $g, op_manifest(), 901, 901 )['outcome'], 'the operator publishes' );
}

function test_optima_blocked_handoff_fails_the_operation_and_removes_the_run_at_once()
{
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  assert_eq( 'INVALID_PAYLOAD', op_block( $w, $id, $g, 'not json' )['outcome'], 'evidence is JSON' );
  assert_eq( 'LEASE_NOT_HELD', op_block( uuid(), $id, $g )['outcome'], 'another worker' );

  // The desktop holds liveUpdate: nothing changes
  assert_eq( 1, (int) op_desktop( 'autoflow_liveupdate_status', array( $f['run'] ) )['status'], 'desktop claims' );
  assert_eq( 'IN_USE', op_block( $w, $id, $g )['outcome'], 'waits for the desktop' );
  op_desktop( 'autoflow_liveupdate_status_revert', array( $f['run'] ) );

  $b = op_block( $w, $id, $g, '{"tmstamp_ok":false,"files_kept":"blocked/"}' );
  assert_eq( 'SAVED', $b['outcome'], 'blocked: ' . $b['error'] );
  assert_eq( 'FAILED', $b['state'], 'operation failed' );
  $st = op_state( $id );
  assert_eq( 'BLOCKED', $st['outcome'], 'outcome' );
  $ev = json_decode( $st['evidence'], true );
  assert_eq( false, $ev['blocked']['tmstamp_ok'], 'evidence kept' );
  assert_eq( (int) $f['run'], (int) $ev['run_deleted'], 'run named' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM autoflow WHERE ID = {$f['run']}" ), 'run removed' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM autoflowStages WHERE autoflowID = {$f['run']}" ), 'stages removed' );
  assert_eq( 'REPLAYED', op_block( $w, $id, $g )['outcome'], 'repeat' );

  // A run the desktop already advanced stays, and the refusal is recorded
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  op_desktop( 'update_autoflow_at_live_update', array( 1, '/home/desktop/run-1', $f['name'] ) );
  $b = op_block( $w, $id, $g );
  assert_eq( 'STATUS_CHANGED', $b['outcome'], 'run moved on' );
  assert_eq( 'REFUSED', $b['state'], 'recorded' );
  assert_eq( 1, q1( connect(), "SELECT COUNT(*) FROM autoflow WHERE ID = {$f['run']}" ), 'run kept' );

  // A published acquisition is not removed
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  op_publish( $w, $id, $g, op_manifest() );
  root_exec( "UPDATE autoflow SET status = 'LIVE_UPDATE' WHERE ID = {$f['run']}" );
  list( $id2, $w2, $g2 ) = op_handoff( $f );
  assert_eq( 'KEY_CONFLICT', op_block( $w2, $id2, $g2 )['outcome'], 'published already' );
  assert_eq( 1, q1( connect(), "SELECT COUNT(*) FROM autoflow WHERE ID = {$f['run']}" ), 'run kept' );
}

function test_optima_artifact_reads_by_import_identity_and_run()
{
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  $p = op_publish( $w, $id, $g, op_manifest() );
  $ident = "optima:{$f['instr']}:{$f['exp']}:1";

  $a = op_call( 'optima_artifact_get', 902, array( $ident, null ) );
  assert_eq( 'OK', $a['outcome'], 'a permit holder reads it' );
  assert_eq( (int) $p['artifact_id'], (int) $a['artifact_id'], 'the artifact' );
  assert_eq( op_manifest()['manifest'], $a['manifest'], 'manifest' );
  assert_eq( '/srv/optima/run-1', $a['data_path'], 'data path' );
  assert_eq( $id, $a['operation_id'], 'operation' );
  assert_eq( 901, (int) $a['published_by'], 'publisher' );
  assert_eq( $ident, op_call( 'optima_artifact_get', 901, array( null, $f['run'] ) )['import_identity'], 'by run' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_artifact_get', 903, array( $ident, null ) )['outcome'], 'no permit, no stand' );
  assert_eq( null, op_call( 'optima_artifact_get', 903, array( $ident, null ) )['manifest'], 'nothing shown' );
  assert_eq( 'NOT_FOUND', op_call( 'optima_artifact_get', 901, array( 'optima:0:0:0', null ) )['outcome'], 'unknown identity' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_artifact_get', 901, array( $ident, $f['run'] ) )['outcome'], 'one key' );
}

function root_exec( $sql )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( $sql );
  $root->close();
}

// Reads a run's published files back as the desktop does, signed in as $who with $credential (password or token)
function op_import( $run, $who = 901, $credential = null )
{
  $db = connect();
  $cred = $credential === null ? acct_pw( $who ) : $credential;
  $list = multi( $db, 'CALL optima_artifact_files(' . sql_literal( $db, acct_guid( $who ) ) . ', ' . sql_literal( $db, $cred ) . ", $run)" )[0];
  if ( $list[0]['outcome'] !== 'OK' )
    return array( $list[0]['outcome'], array() );
  $files = array();
  foreach ( $list as $f )
  {
    $content = '';
    for ( $i = 0; $i < (int) $f['chunks']; $i++ )
    {
      $c = multi( $db, 'CALL optima_artifact_file_read(' . sql_literal( $db, acct_guid( $who ) ) . ', ' . sql_literal( $db, $cred ) .
                       ", $run, " . sql_literal( $db, $f['file_name'] ) . ", $i)" )[0][0];
      assert_eq( 'OK', $c['outcome'], "chunk $i of {$f['file_name']}" );
      $content .= $c['chunk'];
    }
    assert_eq( (int) $f['bytes'], strlen( $content ), "size of {$f['file_name']}" );
    assert_eq( $f['sha256'], hash( 'sha256', $content ), "sha256 of {$f['file_name']}" );
    $files[ $f['file_name'] ] = $content;
  }
  return array( 'OK', $files );
}

function test_optima_published_files_are_stored_in_the_database_with_the_artifact()
{
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  $big = random_bytes( 5 * 1048576 + 17 );
  $m = op_manifest( 'big', array( 'run-1.RI.1.A.280.auc' => $big, 'run-1.RI.1.B.280.auc' => 'small' ) );

  // Staging: limits, and nothing published until every file is complete
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, 'x.auc', 0, str_repeat( 'x', 4194305 ) ) )['outcome'], 'chunk over 4 MiB' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, '../x.auc', 0, 'x' ) )['outcome'], 'path in the name' );
  assert_eq( 'LEASE_NOT_HELD', op_call( 'optima_artifact_chunk_put', null, array( 901, uuid(), $id, $g, 'x.auc', 0, 'x' ) )['outcome'], 'another worker' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, 'x.auc', 0, 'x' ), 903 )['outcome'], 'not the service account' );
  $chunks = str_split( $big, 4194304 );
  op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, 'run-1.RI.1.A.280.auc', 0, $chunks[0] ) );
  op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, 'run-1.RI.1.B.280.auc', 0, 'small' ) );
  $p = op_publish( $w, $id, $g, $m, 901, 904, false );
  assert_eq( 'INVALID_PAYLOAD', $p['outcome'], 'a file incomplete' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifact WHERE autoflowID = {$f['run']}" ), 'nothing published' );
  assert_eq( 'LIVE_UPDATE', q1( connect(), "SELECT status FROM autoflow WHERE ID = {$f['run']}" ), 'not advanced' );
  op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, 'stray.auc', 0, 'stray' ) );
  op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, 'run-1.RI.1.A.280.auc', 1, $chunks[1] ) );
  assert_eq( 'INVALID_PAYLOAD', op_publish( $w, $id, $g, $m, 901, 904, false )['outcome'], 'a stray file' );
  root_exec( "DELETE FROM optimaArtifactUpload WHERE fileName = 'stray.auc'" );

  $bad = op_manifest( 'none' );
  $bad['manifest'] = '{"note":"no files"}';
  $bad['manifest_sha256'] = hash( 'sha256', $bad['manifest'] );
  assert_eq( 'INVALID_PAYLOAD', op_publish( $w, $id, $g, $bad, 901, 904, false )['outcome'], 'a manifest without files' );
  $bad['manifest'] = '{"files":[{"bytes":1,"sha256":"' . str_repeat( 'a', 64 ) . '"}]}';
  $bad['manifest_sha256'] = hash( 'sha256', $bad['manifest'] );
  assert_eq( 'INVALID_PAYLOAD', op_publish( $w, $id, $g, $bad, 901, 904, false )['outcome'], 'a file without a name' );

  // A chunk resent after a retry replaces the earlier one
  assert_eq( 'SAVED', op_call( 'optima_artifact_chunk_put', null, array( 901, $w, $id, $g, 'run-1.RI.1.A.280.auc', 1, $chunks[1] ) )['outcome'], 'resent' );
  $p = op_publish( $w, $id, $g, $m, 901, 904, false );
  assert_eq( 'SAVED', $p['outcome'], 'published: ' . $p['error'] );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactUpload WHERE operationID = '$id'" ), 'staging emptied' );
  assert_eq( 3, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactChunk WHERE artifactID = {$p['artifact_id']}" ), 'chunks' );

  // A retry with the same manifest is the same artifact, with no second set of files
  assert_eq( 'REPLAYED', op_publish( $w, $id, $g, $m )['outcome'], 'retry' );
  assert_eq( 2, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactFile WHERE artifactID = {$p['artifact_id']}" ), 'one set of files' );
  assert_true( strpos( (string) op_sql_error( "UPDATE optimaArtifactChunk SET seq = 9 WHERE artifactID = {$p['artifact_id']}" ), 'immutable' ) !== false, 'content immutable' );

  // The desktop reads them back in order, byte for byte
  list( $o, $files ) = op_import( $f['run'] );
  assert_eq( 'OK', $o, 'imported' );
  assert_eq( array( 'run-1.RI.1.A.280.auc', 'run-1.RI.1.B.280.auc' ), array_keys( $files ), 'manifest order' );
  assert_true( $files['run-1.RI.1.A.280.auc'] === $big, 'large file intact' );
}

function test_optima_published_files_are_read_only_by_people_who_may_import_the_run()
{
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  op_publish( $w, $id, $g, op_manifest() );

  assert_eq( 'OK', op_import( $f['run'], 901 )[0], 'owner and operator' );
  assert_eq( 'OK', op_import( $f['run'], 4, 'admin-pw' )[0], 'administrator' );
  assert_eq( 'NOT_PERMITTED', op_import( $f['run'], 902 )[0], 'permit holder without a stand in the run' );
  assert_eq( 'NOT_PERMITTED', op_import( $f['run'], 901, 'wrong' )[0], 'bad password' );
  assert_eq( 'NOT_FOUND', op_import( 999999, 901 )[0], 'no such run' );
  $db = connect();
  $c = multi( $db, 'CALL optima_artifact_file_read(' . sql_literal( $db, acct_guid( 903 ) ) . ', ' . sql_literal( $db, acct_pw( 903 ) ) . ", {$f['run']}, 'run-1.RI.1.A.280.auc', 0)" )[0][0];
  assert_eq( 'NOT_PERMITTED', $c['outcome'], 'chunk refused' );
  assert_eq( null, $c['chunk'], 'no content' );
  $c = multi( $db, 'CALL optima_artifact_file_read(' . sql_literal( $db, acct_guid( 901 ) ) . ', ' . sql_literal( $db, acct_pw( 901 ) ) . ", {$f['run']}, 'none.auc', 0)" )[0][0];
  assert_eq( 'NOT_FOUND', $c['outcome'], 'unknown file' );

  // A session token signs in as the password does
  $token = bin2hex( random_bytes( 32 ) );
  root_exec( "INSERT INTO authSession ( tokenHash, personID, method, created, expires, hardExpires, idleSeconds )
              VALUES ( SHA2( '$token', 256 ), 901, 'desktop', UTC_TIMESTAMP(), UTC_TIMESTAMP() + INTERVAL 1 HOUR,
                       UTC_TIMESTAMP() + INTERVAL 2 HOUR, 3600 )" );
  assert_eq( 'OK', op_import( $f['run'], 901, $token )[0], 'session token' );

  // Only at the import stage
  root_exec( "UPDATE autoflow SET status = 'EDIT_DATA' WHERE ID = {$f['run']}" );
  assert_eq( 'STATUS_CHANGED', op_import( $f['run'], 901 )[0], 'past the import stage' );
  $f2 = op_fixture();
  op_bound( $f2 );
  assert_eq( 'STATUS_CHANGED', op_import( $f2['run'], 901 )[0], 'still acquiring' );
  root_exec( "UPDATE autoflow SET status = 'EDITING' WHERE ID = {$f2['run']}" );
  assert_eq( 'NOT_FOUND', op_import( $f2['run'], 901 )[0], 'nothing published' );
}

function test_optima_published_files_go_with_the_run()
{
  // Deleted through the desktop's procedure: the files go, the artifact record stays
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  $art = (int) op_publish( $w, $id, $g, op_manifest() )['artifact_id'];
  assert_eq( 0, (int) op_desktop( 'delete_autoflow_record_by_id', array( $f['run'] ) )['status'], 'desktop deletes the run' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactFile WHERE artifactID = $art" ), 'files removed' );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactChunk WHERE artifactID = $art" ), 'content removed' );
  assert_eq( 1, q1( connect(), "SELECT COUNT(*) FROM optimaArtifact WHERE artifactID = $art" ), 'publication record kept' );

  // Moved to history: kept until the history row goes too
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  $art = (int) op_publish( $w, $id, $g, op_manifest() )['artifact_id'];
  root_exec( "INSERT INTO autoflowHistory ( ID, protName, runName, expID, optimaName, status, invID, operatorID, created )
              SELECT ID, protName, runName, expID, optimaName, status, invID, operatorID, created FROM autoflow WHERE ID = {$f['run']}" );
  root_exec( "DELETE FROM autoflow WHERE ID = {$f['run']}" );
  assert_eq( 2, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactFile WHERE artifactID = $art" ), 'kept with the history row' );
  root_exec( "DELETE FROM autoflowHistory WHERE ID = {$f['run']}" );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactChunk WHERE artifactID = $art" ), 'removed with it' );

  // Uploads of an operation that ended are discarded by the sweep
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  op_stage( $w, $id, $g, op_manifest() );
  op_call( 'optima_operation_finish', null, array( $w, $id, $g, 'FAILED', null ) );
  op_call( 'optima_operation_recover', null );
  assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactUpload WHERE operationID = '$id'" ), 'staging discarded' );
}

function test_optima_handoff_worker_reads_the_queue_and_the_context_as_the_service_account()
{
  $f = op_fixture();
  op_bound( $f );
  $h = op_record( $f, 'handoff' );
  $db = connect();
  $pending = function ( $who ) use ( $db ) {
    return multi( $db, 'CALL optima_handoff_pending(' . sql_literal( $db, acct_guid( $who ) ) . ', ' . sql_literal( $db, acct_pw( $who ) ) . ')' )[0];
  };
  $ids = array_column( $pending( 904 ), 'operation_id' );
  assert_true( in_array( $h['id'], $ids, true ), 'ready to claim' );
  assert_eq( 'NOT_PERMITTED', $pending( 901 )[0]['outcome'], 'the operator is not the service account' );
  $w = uuid();
  op_claim( $w, $h['id'] );
  assert_true( !in_array( $h['id'], array_column( $pending( 904 ), 'operation_id' ), true ), 'held: not listed' );

  root_exec( "UPDATE instrument SET chromaticAB = '0 0 0' WHERE instrumentID = {$f['instr']}" );
  $c = op_call( 'optima_handoff_context', null, array( $h['id'] ) );
  assert_eq( 'OK', $c['outcome'], 'context: ' . $c['error'] );
  assert_eq( '0 0 0', $c['chromatic_aberration'], 'the instrument\'s chromatic aberration text' );
  assert_eq( 901, (int) $c['actor_id'], 'operator' );
  assert_eq( (int) $f['run'], (int) $c['autoflow_id'], 'run' );
  assert_eq( $f['name'], $c['instrument_name'], 'instrument name' );
  assert_eq( (int) $f['exp'], (int) $c['native_experiment_id'], 'native experiment' );
  assert_eq( 1, (int) $c['native_run_id'], 'native run' );
  assert_eq( 1, (int) $c['expected_run_id'], 'expected run' );
  assert_eq( (string) $f['rev'], (string) $c['protocol_revision'], 'reviewed revision' );
  assert_eq( '<p/>', $c['protocol_xml'], 'protocol XML' );
  assert_eq( hash( 'sha256', '{"protocol":"optima-test","cells":2}' ), $c['input_sha256'], 'reviewed input' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_handoff_context', 901, array( $h['id'] ), 901 )['outcome'], 'operator refused' );
  $miss = op_call( 'optima_handoff_context', null, array( uuid() ) );
  assert_eq( array( 'NOT_FOUND', null ), array( $miss['outcome'], $miss['chromatic_aberration'] ), 'unknown, with the column' );
}

function test_optima_the_service_account_reads_the_optima_password_from_the_instrument_record()
{
  $f = op_fixture();
  op_bound( $f );
  root_exec( "UPDATE instrument SET optimaHost = 'optima.example', optimaPort = 5433, optimaDBname = 'AUC_DATA_DB',
    optimaDBusername = 'aucuser', optimaDBpassw = ENCODE( 'pw-from-record', 'secretOptimaDB' ), optimaPortMsg = 8001
    WHERE instrumentID = {$f['instr']}" );
  $h = op_record( $f, 'handoff' );
  op_claim( uuid(), $h['id'] );
  $c = op_call( 'optima_handoff_context', null, array( $h['id'] ) );
  assert_eq( 'pw-from-record', $c['optima_password'], 'the handoff context carries the decoded password' );
  $miss = op_call( 'optima_handoff_context', null, array( uuid() ) );
  assert_true( array_key_exists( 'optima_password', $miss ) && $miss['optima_password'] === null, 'a refused context has the column, null' );

  $r = op_call( 'optima_instrument_record', null, array( (int) $f['instr'] ) );
  assert_eq( 'OK', $r['outcome'], 'record: ' . $r['error'] );
  assert_eq( array( $f['name'], 'optima.example', '5433', 'AUC_DATA_DB', 'aucuser', 'pw-from-record', '8001' ),
    array( $r['name'], $r['optima_host'], (string) $r['optima_port'], $r['optima_database'], $r['optima_user'], $r['optima_password'], (string) $r['optima_port_msg'] ),
    'the instrument record with the decoded password' );
  $op = op_call( 'optima_instrument_record', null, array( (int) $f['instr'] ), 901 );
  assert_eq( array( 'NOT_PERMITTED', null ), array( $op['outcome'], $op['optima_password'] ), 'only the service account' );
  assert_eq( 'NOT_FOUND', op_call( 'optima_instrument_record', null, array( 999999 ) )['outcome'], 'unknown instrument' );
}

function test_optima_an_exhausted_handoff_keeps_its_last_attempts_problems()
{
  $f = op_fixture();
  op_bound( $f );
  root_exec( "REPLACE INTO optimaSetting ( name, value ) VALUES ( 'handoff_max_attempts', '2' )" );
  try
  {
    $h = op_record( $f, 'handoff' );
    $w = uuid();
    $note = function ( $g, $problem ) use ( $w, $h )
    {
      $ev = json_encode( array( 'status' => 'partial', 'message' => 'The converted set is incomplete.', 'problems' => array( $problem ) ) );
      return op_call( 'optima_handoff_note', null, array( $w, $h['id'], $g, $ev ) )['outcome'];
    };
    $g = (int) op_claim( $w, $h['id'] )['generation'];
    assert_eq( 'SAVED', $note( $g, 'missing file a' ), 'first attempt noted' );
    assert_eq( 'LEASE_NOT_HELD', $note( $g + 1, 'x' ), 'another generation is refused' );
    assert_eq( 'NOT_PERMITTED', op_call( 'optima_handoff_note', null, array( $w, $h['id'], $g, '{}' ), 901 )['outcome'], 'only the service account' );
    op_call( 'optima_operation_lease', null, array( 'release', $w, $h['id'], $g, null ) );
    $g = (int) op_claim( $w, $h['id'] )['generation'];
    assert_eq( 'SAVED', $note( $g, 'unexpected file b' ), 'last attempt noted' );
    op_call( 'optima_operation_lease', null, array( 'release', $w, $h['id'], $g, null ) );
    $st = op_state( $h['id'] );
    assert_eq( 'ATTEMPTS_EXHAUSTED', $st['outcome'], 'outcome' );
    $ev = json_decode( $st['evidence'], true );
    assert_eq( array( 'unexpected file b' ), $ev['before']['last_attempt']['problems'] ?? null, 'the last attempt\'s problems are kept' );
    assert_eq( 'STATUS_CHANGED', $note( $g, 'late' ), 'a finished handoff is not noted' );
  }
  finally
  {
    root_exec( "DELETE FROM optimaSetting WHERE name = 'handoff_max_attempts'" );
  }
}

function test_optima_a_handoff_stops_after_its_attempts()
{
  $f = op_fixture();
  op_bound( $f );
  root_exec( "REPLACE INTO optimaSetting ( name, value ) VALUES ( 'handoff_max_attempts', '2' )" );
  try
  {
    $h = op_record( $f, 'handoff' );
    $w = uuid();
    $g = (int) op_claim( $w, $h['id'] )['generation'];
    assert_eq( 'SAVED', op_call( 'optima_operation_lease', null, array( 'release', $w, $h['id'], $g, null ) )['outcome'], 'first partial attempt' );
    assert_eq( 'PENDING', op_state( $h['id'] )['state'], 'retried' );
    $g = (int) op_claim( $w, $h['id'] )['generation'];
    op_stage( $w, $h['id'], $g, op_manifest() );
    $r = op_call( 'optima_operation_lease', null, array( 'release', $w, $h['id'], $g, null ) );
    assert_eq( 'FAILED', $r['state'], 'the last attempt ends it' );
    $st = op_state( $h['id'] );
    assert_eq( 'ATTEMPTS_EXHAUSTED', $st['outcome'], 'outcome' );
    assert_true( 2 === json_decode( $st['evidence'], true )['attempts'], 'reason names the attempts as a number: ' . $st['evidence'] );
    assert_eq( 0, q1( connect(), "SELECT COUNT(*) FROM optimaArtifactUpload WHERE operationID = '{$h['id']}'" ), 'staging discarded' );

    // A worker that died on its last attempt: the next claim ends it
    $h = op_record( $f, 'handoff' );
    op_claim( uuid(), $h['id'] );
    op_expire( $h['id'] );
    op_claim( uuid(), $h['id'] );
    op_expire( $h['id'] );
    $c = op_claim( uuid(), $h['id'] );
    assert_eq( 'STATUS_CHANGED', $c['outcome'], 'not claimed a third time' );
    assert_eq( 'FAILED', op_state( $h['id'] )['state'], 'finished' );
  }
  finally
  {
    root_exec( "DELETE FROM optimaSetting WHERE name = 'handoff_max_attempts'" );
  }
}

function test_optima_a_worker_refusal_before_dispatch_is_recorded_as_refused()
{
  $f = op_fixture();
  op_bound( $f );
  $s = op_record( $f, 'stop' );
  $w = uuid();
  $g = (int) op_claim( $w, $s['id'] )['generation'];
  $r = op_call( 'optima_operation_finish', null, array( $w, $s['id'], $g, 'REFUSED', '{"refused":"stage moved on"}' ) );
  assert_eq( 'SAVED', $r['outcome'], 'refused' );
  $st = op_state( $s['id'] );
  assert_eq( 'REFUSED', $st['state'], 'state' );
  assert_eq( 'REFUSED', $st['outcome'], 'outcome' );
  assert_eq( null, $st['dispatchedAt'], 'never dispatched' );
  assert_eq( 'REPLAYED', op_call( 'optima_operation_finish', null, array( $w, $s['id'], $g, 'REFUSED', null ) )['outcome'], 'repeat' );
  assert_eq( 'SAVED', op_record( $f, 'skip' )['outcome'], 'the slot is free' );

  // Not once dispatched
  list( $id, $g2 ) = op_dispatched( op_bound_fixture(), 'stop', $w2 = uuid() );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_operation_finish', null, array( $w2, $id, $g2, 'REFUSED', null ) )['outcome'], 'dispatched' );
}

function op_bound_fixture()
{
  $f = op_fixture();
  op_bound( $f );
  return $f;
}

function test_optima_tables_are_read_only_for_the_web_account()
{
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  op_publish( $w, $id, $g, op_manifest() );
  $web = runtime_db();
  $tables = array_column( q( connect(), "SELECT TABLE_NAME AS t FROM information_schema.TABLES WHERE TABLE_SCHEMA = '" . cfg( 'db' ) . "' AND TABLE_NAME LIKE 'optima%'" ), 't' );
  assert_true( count( $tables ) === 11, 'every optima table checked: ' . implode( ',', $tables ) );
  foreach ( $tables as $t )
  {
    $content = in_array( $t, array( 'optimaArtifactChunk', 'optimaArtifactUpload' ), true );
    $err = op_try( $web, "SELECT COUNT(*) FROM `$t`" );
    assert_true( $content ? $err !== null : $err === null, "$t select: " . (string) $err );
    assert_true( op_try( $web, "DELETE FROM `$t`" ) !== null, "$t delete refused" );
    assert_true( op_try( $web, "UPDATE `$t` SET " . op_first_column( $t ) . ' = ' . op_first_column( $t ) ) !== null, "$t update refused" );
    assert_true( op_try( $web, "INSERT INTO `$t` () VALUES ()" ) !== null, "$t insert refused" );
  }
  // The procedures still work for the web account
  $r = multi( $web, 'CALL optima_artifact_files(' . sql_literal( $web, acct_guid( 901 ) ) . ', ' . sql_literal( $web, acct_pw( 901 ) ) . ", {$f['run']})" )[0][0];
  assert_eq( 'OK', $r['outcome'], 'reads through the procedure' );
}

// The error a statement raises, or null
function op_try( $db, $sql )
{
  try
  {
    $db->query( $sql );
    return null;
  }
  catch ( mysqli_sql_exception $e )
  {
    return $e->getMessage();
  }
}

function op_first_column( $t )
{
  return q1( connect(), "SELECT COLUMN_NAME FROM information_schema.COLUMNS WHERE TABLE_SCHEMA = '" . cfg( 'db' ) . "' AND TABLE_NAME = '$t' ORDER BY ORDINAL_POSITION LIMIT 1" );
}

function test_optima_a_blocked_handoff_is_acknowledged_once()
{
  $f = op_fixture();
  op_bound( $f );
  list( $id, $w, $g ) = op_handoff( $f );
  $ev = '{"reason":"timestamps invalid, raw data kept","deviation":"DEV-0042"}';
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_operation_acknowledge', 901, array( $id, $ev ) )['outcome'], 'still pending' );
  op_block( $w, $id, $g );

  // The run is gone, so the run's people have no stand left: an administrator acknowledges
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_operation_acknowledge', 902, array( $id, $ev ) )['outcome'], 'no stand' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_operation_acknowledge', 4, array( $id, '{"deviation":"DEV-0042"}' ) )['outcome'], 'a reason is required' );
  $r = op_call( 'optima_operation_acknowledge', 4, array( $id, $ev ) );
  assert_eq( 'SAVED', $r['outcome'], 'acknowledged: ' . $r['error'] );
  assert_eq( 'FAILED', $r['state'], 'stays failed' );
  $e = json_decode( op_state( $id )['evidence'], true );
  assert_eq( 4, (int) $e['acknowledged']['by'], 'who' );
  assert_eq( 'DEV-0042', $e['acknowledged']['deviation'], 'deviation reference' );
  assert_eq( 'timestamps invalid, raw data kept', $e['acknowledged']['reason'], 'reason' );
  assert_true( isset( $e['blocked'] ) && isset( $e['acknowledged']['at'] ), 'blocked evidence kept, time recorded' );
  assert_eq( 'REPLAYED', op_call( 'optima_operation_acknowledge', 4, array( $id, '{"reason":"again"}' ) )['outcome'], 'repeat' );
  assert_eq( 'timestamps invalid, raw data kept', json_decode( op_state( $id )['evidence'], true )['acknowledged']['reason'], 'first kept' );

  // An attempt-limited handoff, acknowledged by the run's operator; other failures are not acknowledged here
  root_exec( "REPLACE INTO optimaSetting ( name, value ) VALUES ( 'handoff_max_attempts', '1' )" );
  try
  {
    $h = op_record( $f = op_bound_fixture(), 'handoff' );
    $w = uuid();
    op_call( 'optima_operation_lease', null, array( 'release', $w, $h['id'], (int) op_claim( $w, $h['id'] )['generation'], null ) );
    assert_eq( 'SAVED', op_call( 'optima_operation_acknowledge', 901, array( $h['id'], $ev ) )['outcome'], 'attempts used up' );
  }
  finally
  {
    root_exec( "DELETE FROM optimaSetting WHERE name = 'handoff_max_attempts'" );
  }
  $s = op_record( $f, 'stop' );
  $w = uuid();
  op_call( 'optima_operation_finish', null, array( $w, $s['id'], (int) op_claim( $w, $s['id'] )['generation'], 'FAILED', null ) );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_operation_acknowledge', 901, array( $s['id'], $ev ) )['outcome'], 'not a handoff' );
}

// A submission whose reviewed input carries the save_gmp_run request (the plugin's job shape), dispatched by a new
// worker. Returns [operation ID, worker, generation].
function op_submit_dispatched( $f, $template = true, $review = false, $zone = null )
{
  return op_alongside( $f, function () use ( $f, $template, $review, $zone ) { return op_submit_dispatched_now( $f, $template, $review, $zone ); } );
}

// Test setup only: runs $fn with the instrument's unsettled submissions parked, so several can be held at once
function op_alongside( $f, $fn )
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $held = q( $root, "SELECT operationID, state FROM optimaOperation WHERE instrumentID = {$f['instr']} AND kind = 'submit'
                     AND state IN ( 'PENDING', 'DISPATCHED', 'UNCERTAIN' )" );
  foreach ( $held as $h )
    $root->query( "UPDATE optimaOperation SET state = 'REFUSED' WHERE operationID = '{$h['operationID']}'" );
  try
  {
    return $fn();
  }
  finally
  {
    foreach ( $held as $h )
      $root->query( "UPDATE optimaOperation SET state = '{$h['state']}' WHERE operationID = '{$h['operationID']}'" );
  }
}

function op_submit_dispatched_now( $f, $template, $review, $zone )
{
  $payload = json_decode( op_gmp_payload( $f, array(), $review ), true );
  $input = json_encode( array( 'contract' => 1, 'marker' => 'lims:m1', 'protocol_xml' => '<p/>',
                               'instrument' => array( 'id' => (int) $f['instr'], 'name' => $f['name'] ), 'run' => array( 'name' => 'run-gr' ),
                               'gmp_run' => $payload, 'gmp_run_log_timezone' => $zone ),
                        JSON_UNESCAPED_SLASHES );
  $over = $template ? array( 'reviewed' => array( 'protocol_id' => $f['proto'], 'protocol_revision' => $f['rev'], 'input' => $input,
                                                 'input_sha256' => hash( 'sha256', $input ) ) ) : array();
  $s = op_record( $f, 'submit', $over );
  assert_eq( 'SAVED', $s['outcome'], 'submit recorded ' . $s['error'] );
  $w = uuid();
  $g = (int) op_claim( $w, $s['id'] )['generation'];
  assert_eq( 'SAVED', op_call( 'optima_operation_dispatch', null, array( $w, $s['id'], $g, null, null ) )['outcome'], 'submit dispatched' );
  return array( $s['id'], $w, $g );
}

// The save_gmp_run payload template for the fixture (run.expid is filled in at creation)
function op_gmp_payload( $f, $over = array(), $review = false )
{
  $extra = array( 'run' => gr_run_fields( 'instrument', array_merge( array( 'expid' => 0, 'invid' => 901,
                  'operatorid' => 901, 'optimaname' => $f['name'] ), $over ) ) );
  if ( $review )
    $extra['review'] = array_merge( gr_review(), array( 'operators' => '["901. Test, op"]', 'reviewers' => '[]', 'approvers' => '[]', 'smes' => '[]', 'log' => '{"Created by":[{"Person":"901. Test, op","timeDate":"{timeDate}","Comment":"c"}]}' ) );
  return json_encode( gr_shape( 'instrument', 'VELOCITY', $review, $extra ), JSON_UNESCAPED_SLASHES );
}

// The connector's protocol details for the fixture's template
function op_native_details( $f, $over = array() )
{
  return json_encode( array_merge( array( 'experimentName' => 'run-gr', 'OptimaName' => $f['name'], 'protocolName' => 'Prot A',
                                          'CellChNumber' => '2 cells', 'TripleNumber' => '1 / A / 260', 'duration' => '3600',
                                          'expType' => 'VELOCITY', 'invID_passed' => '901', 'operatorID' => '901', 'label' => 'Lbl',
                                          'aprofileguid' => '11111111-2222-4333-8444-555555555555', 'experimentId' => (string) $f['exp'] ),
                                   $over ), JSON_UNESCAPED_SLASHES );
}

// All rows of a procedure's first result, called by $login (the service login by default)
function op_call_rows( $proc, $args, $login = 904 )
{
  $db = connect();
  $all = array_merge( array( acct_guid( $login ), acct_pw( $login ) ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' )[0];
}

function test_optima_connector_queue_reviewed_input_take_back_and_checkpoint()
{
  $f = op_fixture();
  $s = op_record( $f, 'submit' );
  $g = op_call( 'optima_reviewed_input_get', null, array( $s['id'] ) );
  assert_eq( 'OK', $g['outcome'], 'service reads it' );
  assert_eq( array( 'outcome', 'error', 'input_id', 'protocol_id', 'protocol_guid', 'protocol_revision', 'input_sha256', 'input' ),
             array_slice( array_keys( $g ), 0, 8 ), 'the connector\'s columns' );
  assert_eq( '{"protocol":"optima-test","cells":2}', $g['input'], 'reviewed input' );
  assert_eq( hash( 'sha256', $g['input'] ), $g['input_sha256'], 'its sha256' );
  assert_eq( 'OK', op_call( 'optima_reviewed_input_get', null, array( $s['id'] ), 901 )['outcome'], 'the operator reads it' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_reviewed_input_get', null, array( $s['id'] ), 903 )['outcome'], 'not for a person who may not see it' );

  $queue = function ( $instr ) {
    return array_column( op_call_rows( 'optima_operation_queue', array( $instr ) ), 'state', 'operation_id' );
  };
  assert_eq( 'PENDING', $queue( $f['instr'] )[ $s['id'] ] ?? null, 'pending listed' );
  assert_true( !isset( $queue( $f['instr'] + 100000 )[ $s['id'] ] ), 'per instrument' );
  $empty = op_call_rows( 'optima_operation_queue', array( $f['instr'] + 100000 ) );
  assert_eq( 1, count( $empty ), 'an empty queue is one row' );
  assert_eq( 'OK', $empty[0]['outcome'], 'an empty queue answers OK' );
  assert_eq( null, $empty[0]['operation_id'], 'with no operation' );
  assert_eq( 'NOT_PERMITTED', op_call_rows( 'optima_operation_queue', array( null ), 901 )[0]['outcome'], 'service only' );

  // Dispatched, then its worker dies: recovered as UNCERTAIN, listed, and taken back by another worker
  $w = uuid();
  $gen = (int) op_claim( $w, $s['id'] )['generation'];
  op_call( 'optima_operation_dispatch', null, array( $w, $s['id'], $gen, null, null ) );
  assert_true( !isset( $queue( null )[ $s['id'] ] ), 'held: not listed' );
  assert_eq( 'IN_USE', op_claim( uuid(), $s['id'] )['outcome'], 'live lease' );
  op_expire( $s['id'] );
  assert_eq( 'DISPATCHED', $queue( null )[ $s['id'] ] ?? null, 'expired lease listed' );
  op_call( 'optima_operation_recover', null );
  assert_eq( 'UNCERTAIN', $queue( null )[ $s['id'] ] ?? null, 'uncertain listed' );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_operation_claim', null, array( uuid(), $s['id'], 60 ), 901 )['outcome'], 'taken back by the service only' );
  $w2 = uuid();
  $r = op_claim( $w2, $s['id'] );
  assert_eq( 'SAVED', $r['outcome'], 'taken back: ' . $r['error'] );
  assert_eq( 'DISPATCHED', $r['state'], 'dispatched again' );
  assert_eq( $gen + 1, (int) $r['generation'], 'new generation' );
  $gen2 = (int) $r['generation'];

  // Native IDs: saved once
  $n = '{"experiment_id":' . $f['exp'] . ',"marker":"lims:abc","cell_ids":[3,4]}';
  assert_eq( 'LEASE_NOT_HELD', op_call( 'optima_submission_checkpoint', null, array( $w, $s['id'], $gen, $n ) )['outcome'], 'old lease' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_submission_checkpoint', null, array( $w2, $s['id'], $gen2, '{"marker":"x"}' ) )['outcome'], 'experiment ID required' );
  assert_eq( 'SAVED', op_call( 'optima_submission_checkpoint', null, array( $w2, $s['id'], $gen2, $n ) )['outcome'], 'saved' );
  assert_eq( 'REPLAYED', op_call( 'optima_submission_checkpoint', null, array( $w2, $s['id'], $gen2, $n ) )['outcome'], 'same IDs' );
  assert_eq( 'KEY_CONFLICT', op_call( 'optima_submission_checkpoint', null, array( $w2, $s['id'], $gen2, '{"experiment_id":1,"marker":"lims:abc"}' ) )['outcome'], 'other experiment' );
  assert_eq( (int) $f['exp'], (int) json_decode( op_call( 'optima_reviewed_input_get', null, array( $s['id'] ) )['native_ids'], true )['experiment_id'], 'read back' );

  // A dispatched command is never taken again, and is not queued
  $f = op_fixture();
  op_bound( $f );
  list( $cid, $cg ) = op_dispatched( $f, 'stop' );
  op_expire( $cid );
  assert_true( !isset( $queue( null )[ $cid ] ), 'dispatched command not queued' );
  assert_eq( 'STATUS_CHANGED', op_claim( uuid(), $cid )['outcome'], 'command not resent' );
  op_call( 'optima_operation_recover', null );
  assert_eq( 'STATUS_CHANGED', op_claim( uuid(), $cid )['outcome'], 'nor after recovery' );
}

function test_optima_run_create_makes_the_lims_run_for_the_stored_operator()
{
  $f = op_fixture();
  root_exec( "DELETE FROM autoflowStages WHERE autoflowID = {$f['run']}" );
  root_exec( "DELETE FROM autoflow WHERE ID = {$f['run']}" );
  list( $id, $w, $g ) = op_submit_dispatched( $f );
  $details = op_native_details( $f, array( 'marker' => 'lims:m1' ) );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_run_create', null, array( $id, $f['exp'], '{"marker":"lims:m1"}' ) )['outcome'], 'details need the experiment and instrument names' );
  foreach ( array( 'OptimaName' => 'Other', 'experimentName' => 'other run', 'marker' => 'lims:zz', 'duration' => '60',
                   'CellChNumber' => '4 cells', 'instrument_id' => $f['instr'] + 1 ) as $k => $v )
  {
    $m = op_call( 'optima_run_create', null, array( $id, $f['exp'], op_native_details( $f, array( 'marker' => 'lims:m1', $k => $v ) ) ) );
    assert_eq( 'NATIVE_MISMATCH', $m['outcome'], "a different $k" );
  }
  assert_eq( null, op_state( $id )['nativeIDs'], 'nothing saved on a mismatch' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_run_create', null, array( $id, $f['exp'], $details ), 901 )['outcome'], 'the operator is not the service account' );

  $r = op_call( 'optima_run_create', null, array( $id, $f['exp'], $details ) );
  assert_eq( array( 'outcome', 'error', 'autoflow_id' ), array_slice( array_keys( $r ), 0, 3 ), 'the connector\'s columns' );
  assert_eq( 'SAVED', $r['outcome'], 'created: ' . $r['error'] );
  $run = (int) $r['autoflow_id'];
  $row = q( connect(), "SELECT invID, operatorID, expID, status, rowUpdatedBy FROM autoflow WHERE ID = $run" )[0];
  assert_eq( array( '901', '901', (string) $f['exp'], 'LIVE_UPDATE' ), array( $row['invID'], $row['operatorID'], $row['expID'], $row['status'] ), 'the run, from the template' );
  assert_eq( 901, (int) $row['rowUpdatedBy'], 'attributed to the operator' );
  $rec = q( connect(), "SELECT actingPersonID, authPersonID FROM operationRecord WHERE kind = 'gmprun.create' AND JSON_VALUE( receipt, '$.autoflow_id' ) = $run" )[0];
  assert_eq( array( '901', '904' ), array( $rec['actingPersonID'], $rec['authPersonID'] ), 'acting operator, signed-in service' );
  $native = json_decode( op_state( $id )['nativeIDs'], true );
  assert_eq( array( 'lims:m1', (int) $f['exp'] ), array( $native['marker'], (int) $native['experiment_id'] ), 'native IDs saved' );
  assert_true( preg_match( '/^\d\d-\d\d-\d{4} \d\d:\d\d:\d\d$/', $native['gmp_log_time'] ?? '' ) === 1, 'log time saved' );

  $again = op_call( 'optima_run_create', null, array( $id, $f['exp'], $details ) );
  assert_eq( 'REPLAYED', $again['outcome'], 'repeat: ' . $again['error'] );
  assert_eq( $run, (int) $again['autoflow_id'], 'same run' );
  assert_eq( 'KEY_CONFLICT', op_call( 'optima_run_create', null, array( $id, $f['exp'] + 1, $details ) )['outcome'], 'another experiment' );
  assert_eq( 1, q1( connect(), "SELECT COUNT(*) FROM autoflow WHERE expID = {$f['exp']} AND optimaName = '{$f['name']}'" ), 'one run' );

  // Without a template, or by someone else through the core, nothing is created
  list( $id2, $w2, $g2 ) = op_submit_dispatched( $f, false );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_run_create', null, array( $id2, $f['exp'] + 7, op_native_details( $f ) ) )['outcome'], 'no template' );
  $db = connect();
  $db->query( "CALL save_gmp_run_core( '" . acct_guid( 902 ) . "', '" . acct_pw( 902 ) . "', '$id', 1, '" . uuid() . "', " .
              sql_literal( $db, op_gmp_payload( $f, array( 'expid' => $f['exp'] ) ) ) . ", @o, @r, @v, @s )" );
  assert_eq( 'NOT_PERMITTED', q1( $db, 'SELECT @o' ), 'the core refuses another person' );

  // The protocol acceptance, for the operator
  $xml = q1( connect(), "SELECT xml FROM protocol WHERE protocolID = {$f['proto']}" );
  $a = op_call( 'optima_submit_accept_run', null, array( $id, 901, "accept-$id", hash( 'sha256', $xml ) ) );
  assert_eq( 0, (int) $a['status'], 'accepted' );
  assert_eq( 901, (int) q1( connect(), "SELECT accepted_by FROM access_accepted_run WHERE acceptID = {$a['acceptID']}" ), 'by the operator' );
  assert_true( (int) op_call( 'optima_submit_accept_run', null, array( $id, 901, "accept2-$id", hash( 'sha256', $xml ) ), 901 )['status'] !== 0, 'service only' );

  // Binding by the service account checks the stored operator, whatever acting person the connection names
  assert_eq( 'SAVED', op_call( 'optima_run_bind', 902, array( $id, $run, $f['exp'], null, 0 ) )['outcome'], 'bound for the operator' );
  assert_eq( 901, (int) q1( connect(), "SELECT boundBy FROM optimaRunBinding WHERE autoflowID = $run" ), 'bound by the operator' );
  $b = op_call_rows( 'optima_run_bindings', array( $f['instr'] ) );
  assert_eq( array( 'outcome', 'error', 'binding_id', 'autoflow_id', 'operation_id', 'instrument_id', 'native_experiment_id', 'native_run_id',
                    'selected', 'actor_id', 'autoflow_status', 'run_name', 'protocol_name', 'duration_s', 'run_started', 'gmp',
                    'cellchannels', 'triples' ), array_slice( array_keys( $b[0] ), 0, 18 ), 'the connector\'s columns' );
  $mine = array_values( array_filter( $b, function ( $x ) use ( $run ) { return (int) $x['autoflow_id'] === $run; } ) );
  assert_eq( 1, (int) $mine[0]['waiting'], 'waiting for a native run' );
  assert_eq( 901, (int) $mine[0]['actor_id'], 'operator' );
  assert_eq( 'NOT_PERMITTED', op_call_rows( 'optima_run_bindings', array( null ), 901 )[0]['outcome'], 'service only' );
  $none = op_call_rows( 'optima_run_bindings', array( $f['instr'] + 100000 ) );
  assert_eq( 1, count( $none ), 'no bindings is one row' );
  assert_eq( 'OK', $none[0]['outcome'], 'no bindings answers OK' );
  assert_eq( null, $none[0]['binding_id'], 'with no binding' );
  root_exec( "DELETE FROM permits WHERE personID = 901 AND instrumentID = {$f['instr']}" );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_run_bind', null, array( $id, $run, $f['exp'], 1, 1 ) )['outcome'], 'the operator lost the permit' );
  root_exec( "INSERT INTO permits ( personID, instrumentID ) VALUES ( 901, {$f['instr']} )" );
  assert_eq( 'SAVED', op_call( 'optima_run_bind', null, array( $id, $run, $f['exp'], 1, 1 ) )['outcome'], 'selected' );
  $mine = array_values( array_filter( op_call_rows( 'optima_run_bindings', array( $f['instr'] ) ), function ( $x ) use ( $run ) { return (int) $x['autoflow_id'] === $run; } ) );
  assert_eq( 0, (int) $mine[0]['waiting'], 'no longer waiting' );

  // The submission's own bindings, for the plugin
  foreach ( array( 904, 901 ) as $who )
  {
    $sb = op_call_rows( 'optima_submission_bindings', array( $id ), $who );
    assert_eq( array( 'OK', $run, (int) $f['exp'], 1, 1 ), array( $sb[0]['outcome'], (int) $sb[0]['autoflow_id'], (int) $sb[0]['native_experiment_id'],
               (int) $sb[0]['native_run_id'], (int) $sb[0]['selected'] ), "bindings read by $who" );
  }
  $none = op_call_rows( 'optima_submission_bindings', array( $id2 ) );
  assert_eq( array( 'OK', null ), array( $none[0]['outcome'], $none[0]['binding_id'] ), 'no binding yet' );
  assert_eq( 'NOT_FOUND', op_call_rows( 'optima_submission_bindings', array( uuid() ) )[0]['outcome'], 'no such submission' );
  assert_eq( 'INVALID_PAYLOAD', op_call_rows( 'optima_submission_bindings', array( 'x' ) )[0]['outcome'], 'not a GUID' );
}

// The GMP log time is taken at creation in the request's zone, replaces the template's value and is reused on replay
function test_optima_run_create_takes_the_log_time_once()
{
  $f = op_fixture();
  root_exec( "DELETE FROM autoflowStages WHERE autoflowID = {$f['run']}" );
  root_exec( "DELETE FROM autoflow WHERE ID = {$f['run']}" );
  list( $id ) = op_submit_dispatched( $f, true, true, 'America/Chicago' );
  $before = gmdate( 'U' );
  $r = op_call( 'optima_run_create', null, array( $id, $f['exp'], op_native_details( $f ) ) );
  assert_eq( 'SAVED', $r['outcome'], 'created: ' . $r['error'] );
  $native = json_decode( op_state( $id )['nativeIDs'], true );
  $t = DateTime::createFromFormat( 'm-d-Y H:i:s', $native['gmp_log_time'], new DateTimeZone( 'America/Chicago' ) );
  assert_true( $t !== false && abs( $t->getTimestamp() - $before ) < 120, 'log time is now, in the request\'s zone: ' . $native['gmp_log_time'] );
  $log = q1( connect(), "SELECT createUpdateLogJson FROM autoflowGMPReportEsign WHERE autoflowID = {$r['autoflow_id']}" );
  assert_true( strpos( (string) $log, '"timeDate":"' . $native['gmp_log_time'] . '"' ) !== false, 'stored in the review log: ' . $log );
  assert_true( strpos( (string) $log, '{timeDate}' ) === false, 'placeholder replaced' );
  sleep( 1 );
  $again = op_call( 'optima_run_create', null, array( $id, $f['exp'], op_native_details( $f ) ) );
  assert_eq( array( 'REPLAYED', $r['autoflow_id'] ), array( $again['outcome'], $again['autoflow_id'] ), 'replay with the saved time: ' . $again['error'] );
}

// One of several recorded native runs is selected by a person who may submit for the run, once
function test_optima_run_bind_select_picks_one_recorded_run()
{
  $f = op_fixture();
  root_exec( "DELETE FROM autoflowStages WHERE autoflowID = {$f['run']}" );
  root_exec( "DELETE FROM autoflow WHERE ID = {$f['run']}" );
  list( $id ) = op_submit_dispatched( $f );
  $run = (int) op_call( 'optima_run_create', null, array( $id, $f['exp'], op_native_details( $f ) ) )['autoflow_id'];
  foreach ( array( 501, 502 ) as $n )
    assert_eq( 'SAVED', op_call( 'optima_run_bind', null, array( $id, $run, $f['exp'], $n, 0 ) )['outcome'], "native run $n recorded" );
  $ev = '{"seen":[501,502]}';
  $sel = function ( $n, $login, $reason = 'the first start', $acting = null ) use ( $id, $ev ) {
    return op_call( 'optima_run_bind_select', $acting, array( $id, $n, $reason, $ev ), $login )['outcome'];
  };
  assert_eq( 'INVALID_PAYLOAD', $sel( 501, 901, ' ' ), 'a reason is required' );
  assert_eq( 'INVALID_PAYLOAD', op_call( 'optima_run_bind_select', null, array( $id, 501, 'r', '[1]' ), 901 )['outcome'], 'evidence is an object' );
  assert_eq( 'NOT_FOUND', $sel( 999, 901 ), 'not recorded for the submission' );
  assert_eq( 'NOT_FOUND', op_call( 'optima_run_bind_select', null, array( uuid(), 501, 'r', null ), 901 )['outcome'], 'no such submission' );
  assert_eq( 'NOT_PERMITTED', $sel( 501, 903 ), 'no permit' );
  assert_eq( 'NOT_PERMITTED', $sel( 501, 902 ), 'another person below level 3' );
  assert_eq( 'NOT_PERMITTED', $sel( 501, 902, 'r', 901 ), 'an acting person on the connection is not used' );
  $level = q1( connect(), 'SELECT userlevel FROM people WHERE personID = 901' );
  root_exec( 'UPDATE people SET userlevel = 0 WHERE personID = 901' );
  assert_eq( 'NOT_PERMITTED', $sel( 501, 901 ), 'level 0 refused' );
  root_exec( "UPDATE people SET userlevel = $level WHERE personID = 901" );
  assert_eq( null, q1( connect(), "SELECT runID FROM autoflow WHERE ID = $run" ), 'nothing selected yet' );

  assert_eq( 'SAVED', $sel( 501, 901 ), 'the operator selects' );
  assert_eq( 'REPLAYED', $sel( 501, 901 ), 'again' );
  assert_eq( 'KEY_CONFLICT', $sel( 502, 901 ), 'another run is not put in its place' );
  assert_eq( 501, (int) q1( connect(), "SELECT runID FROM autoflow WHERE ID = $run" ), 'the workflow follows it' );
  $rows = array_column( op_call_rows( 'optima_submission_bindings', array( $id ) ), null, 'native_run_id' );
  assert_eq( array( 1, 901, 'the first start', array( 'seen' => array( 501, 502 ) ) ),
             array( (int) $rows[501]['selected'], (int) $rows[501]['selected_by'], $rows[501]['reason'], json_decode( $rows[501]['evidence'], true ) ), 'recorded' );
  assert_eq( 0, (int) $rows[502]['selected'], 'the other stays recorded' );
}

// Nothing of the operation is stored
function op_nothing_stored( $id, $label )
{
  $db = connect();
  foreach ( array( 'operationRecord', 'optimaOperation', 'optimaReviewedInput' ) as $t )
    assert_eq( 0, q1( $db, "SELECT COUNT(*) FROM $t WHERE operationID = '$id'" ), "$label: nothing in $t" );
}

function test_optima_a_submit_is_refused_while_another_submit_to_the_instrument_is_unsettled()
{
  $f = op_fixture();
  $other = op_fixture();
  $first = op_record( $f, 'submit' );
  assert_eq( 'SAVED', $first['outcome'], 'first submit' );
  $id = $first['id'];

  $u = op_record( $f, 'submit' );
  assert_eq( 'UNSETTLED', $u['outcome'], 'refused while the first is PENDING' );
  assert_true( strpos( $u['error'], $id ) !== false, 'names the unsettled submission' );
  assert_eq( null, $u['operation_id'], 'no operation shown' );
  op_nothing_stored( $u['id'], 'pending' );

  $again = op_record( $f, 'submit', array(), 901, $id );
  assert_eq( 'REPLAYED', $again['outcome'], 'the first operation replays' );
  assert_eq( $first['input_id'], $again['input_id'], 'its recorded input' );
  assert_eq( 'SAVED', op_record( $other, 'submit' )['outcome'], 'another instrument is not blocked' );

  // DISPATCHED
  $w = uuid();
  $g = (int) op_claim( $w, $id )['generation'];
  assert_eq( 'SAVED', op_call( 'optima_operation_dispatch', null, array( $w, $id, $g, null, null ) )['outcome'], 'dispatched' );
  $u = op_record( $f, 'submit' );
  assert_eq( 'UNSETTLED', $u['outcome'], 'refused while the first is DISPATCHED' );
  op_nothing_stored( $u['id'], 'dispatched' );
  assert_eq( 'REPLAYED', op_record( $f, 'submit', array(), 901, $id )['outcome'], 'replay after dispatch' );

  // UNCERTAIN
  op_expire( $id );
  op_call( 'optima_operation_recover', null );
  assert_eq( 'UNCERTAIN', op_state( $id )['state'], 'uncertain' );
  $u = op_record( $f, 'submit' );
  assert_eq( 'UNSETTLED', $u['outcome'], 'refused while the first is UNCERTAIN' );
  op_nothing_stored( $u['id'], 'uncertain' );

  // Settled DONE, then FAILED
  assert_eq( 'SAVED', op_call( 'optima_operation_reconcile', 901, array( $id, 'DONE', '{"seen":"experiment"}' ) )['outcome'], 'reconciled' );
  $second = op_record( $f, 'submit' );
  assert_eq( 'SAVED', $second['outcome'], 'allowed once the first is DONE' );
  $w = uuid();
  $g = (int) op_claim( $w, $second['id'] )['generation'];
  assert_eq( 'SAVED', op_call( 'optima_operation_finish', null, array( $w, $second['id'], $g, 'FAILED', null ) )['outcome'], 'second failed' );
  assert_eq( 'SAVED', op_record( $f, 'submit' )['outcome'], 'allowed once the second FAILED' );
  assert_eq( 'REPLAYED', op_record( $f, 'submit', array(), 901, $id )['outcome'], 'the first still replays' );
}

function test_optima_a_pending_submission_nobody_holds_is_withdrawn_by_its_requester_or_an_administrator()
{
  $f = op_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  if ( ! q1( $root, 'SELECT COUNT(*) FROM people WHERE personID = 905' ) )
    make_person( $root, 905, 3 );
  $why = '{"reason":"the connector never took it"}';

  // Never claimed: it holds the instrument until withdrawn
  $a = op_record( $f, 'submit' );
  $id = $a['id'];
  assert_eq( 'UNSETTLED', op_record( $f, 'submit' )['outcome'], 'held by the pending submission' );
  assert_eq( 'NOT_PERMITTED', op_call( 'optima_operation_reconcile', 902, array( $id, 'WITHDRAWN', $why ) )['outcome'], 'not the requester' );
  assert_eq( 'PENDING', op_state( $id )['state'], 'untouched' );

  // A worker holding a live lease may be sending it
  $w = uuid();
  $g = (int) op_claim( $w, $id )['generation'];
  assert_eq( 'IN_USE', op_call( 'optima_operation_reconcile', 901, array( $id, 'WITHDRAWN', $why ) )['outcome'], 'live lease' );
  assert_eq( 'PENDING', op_state( $id )['state'], 'still pending' );

  op_expire( $id );
  $r = op_call( 'optima_operation_reconcile', 901, array( $id, 'WITHDRAWN', $why ) );
  assert_eq( 'SAVED', $r['outcome'], 'withdrawn: ' . $r['error'] );
  $s = op_state( $id );
  assert_eq( 'REFUSED', $s['state'], 'never sent' );
  assert_eq( 'WITHDRAWN', $s['outcome'], 'outcome' );
  assert_eq( null, $s['leaseOwner'], 'lease cleared' );
  assert_true( $s['completedAt'] !== null, 'completed' );
  $ev = json_decode( $s['evidence'], true );
  assert_eq( 901, $ev['withdrawn_by'], 'who withdrew it' );
  assert_eq( 'the connector never took it', $ev['evidence']['reason'], 'the reason' );

  // The worker that held it cannot send it, and no worker takes it again
  assert_eq( 'LEASE_NOT_HELD', op_call( 'optima_operation_dispatch', null, array( $w, $id, $g, null, null ) )['outcome'], 'old worker' );
  assert_eq( 'STATUS_CHANGED', op_claim( uuid(), $id )['outcome'], 'not claimed again' );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_operation_reconcile', 901, array( $id, 'WITHDRAWN', $why ) )['outcome'], 'withdrawn once' );
  assert_eq( 'REFUSED', op_state( $id )['state'], 'still refused' );

  // The instrument takes submissions again; an administrator withdraws another person's
  $b = op_record( $f, 'submit' );
  assert_eq( 'SAVED', $b['outcome'], 'submit after the withdrawal' );
  assert_eq( 'SAVED', op_call( 'optima_operation_reconcile', 905, array( $b['id'], 'WITHDRAWN', $why ) )['outcome'], 'administrator' );
  assert_eq( 905, json_decode( op_state( $b['id'] )['evidence'], true )['withdrawn_by'], 'administrator recorded' );

  // Only a pending submission
  $c = op_record( $f, 'submit' );
  $w = uuid();
  $g = (int) op_claim( $w, $c['id'] )['generation'];
  op_call( 'optima_operation_dispatch', null, array( $w, $c['id'], $g, null, null ) );
  op_expire( $c['id'] );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_operation_reconcile', 901, array( $c['id'], 'WITHDRAWN', $why ) )['outcome'], 'dispatched' );
  $h = op_record( $f, 'handoff' );
  assert_eq( 'STATUS_CHANGED', op_call( 'optima_operation_reconcile', 901, array( $h['id'], 'WITHDRAWN', $why ) )['outcome'], 'a handoff' );

  // A claim in progress holds the row: the withdrawal waits for it and then sees its lease
  $f2 = op_fixture();
  $d = op_record( $f2, 'submit' );
  $root->query( 'START TRANSACTION' );
  $root->query( "SELECT state FROM optimaOperation WHERE operationID = '{$d['id']}' FOR UPDATE" );
  $root->query( "UPDATE optimaOperation SET leaseOwner = '" . uuid() . "', leaseGeneration = leaseGeneration + 1,
                 leaseExpiresAt = UTC_TIMESTAMP() + INTERVAL 300 SECOND WHERE operationID = '{$d['id']}'" );
  $x = connect();
  $x->query( op_sql( $x, 'optima_operation_reconcile', 901, array( $d['id'], 'WITHDRAWN', $why ) ), MYSQLI_ASYNC );
  $read = array( $x );
  $err = $rej = array();
  assert_eq( 0, mysqli_poll( $read, $err, $rej, 0, 500000 ), 'the withdrawal waits on the operation row' );
  $root->query( 'COMMIT' );
  assert_eq( 'IN_USE', tl_reap( $x )[0]['outcome'], 'and then sees the claim' );
  assert_eq( 'PENDING', op_state( $d['id'] )['state'], 'the claimed submission stays pending' );
  $root->close();
}

function test_optima_concurrent_submits_to_one_instrument_record_one()
{
  // The second request waits on the instrument lock and refuses once the holder commits its submission
  $f = op_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'START TRANSACTION' );
  $root->query( "SELECT instrumentID FROM instrument WHERE instrumentID = {$f['instr']} FOR UPDATE" );
  $held = uuid();
  $root->query( "INSERT INTO optimaOperation ( operationID, kind, instrumentID, actorID, state, createdAt, updatedAt )
                 VALUES ( '$held', 'submit', {$f['instr']}, 901, 'PENDING', UTC_TIMESTAMP(), UTC_TIMESTAMP() )" );
  $b = connect();
  $bid = uuid();
  $b->query( op_sql( $b, 'optima_operation_record', 901, array( $bid, op_payload( $f, 'submit' ) ) ), MYSQLI_ASYNC );
  $read = array( $b );
  $err = $rej = array();
  assert_eq( 0, mysqli_poll( $read, $err, $rej, 0, 500000 ), 'the second request waits on the instrument' );
  $root->query( 'COMMIT' );
  $r = tl_reap( $b )[0];
  assert_eq( 'UNSETTLED', $r['outcome'], 'and then refuses' );
  op_nothing_stored( $bid, 'blocked request' );

  // Two requests at once: one is recorded
  for ( $round = 0; $round < 3; $round++ )
  {
    $f = op_fixture();
    $a = connect();
    $b = connect();
    $a->query( op_sql( $a, 'optima_operation_record', 901, array( uuid(), op_payload( $f, 'submit' ) ) ), MYSQLI_ASYNC );
    $b->query( op_sql( $b, 'optima_operation_record', 901, array( uuid(), op_payload( $f, 'submit' ) ) ), MYSQLI_ASYNC );
    $o = array( tl_reap( $a )[0]['outcome'], tl_reap( $b )[0]['outcome'] );
    sort( $o );
    assert_eq( array( 'SAVED', 'UNSETTLED' ), $o, "round $round one submit recorded" );
    assert_eq( 1, q1( connect(), "SELECT COUNT(*) FROM optimaOperation WHERE kind = 'submit' AND instrumentID = {$f['instr']}" ), "round $round one operation" );
  }
}
