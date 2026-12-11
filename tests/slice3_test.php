<?php
// Slice 3, HPC and dispatch: one identity-based cancel rule, the view scope, submit binding, the
// dispatch recheck of the submitter, and delete_HPCRequest. Builds on the account fixture
// (accounts 101..108: level 0,1,2,3,4,5,9,0) and adds 109 (level 2, email a substring of 103's),
// 110 (level 2, investigator only) and 111 (level 2, third party).

function s3_fixture()
{
  access_reset();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  foreach ( array( 'dispatch_request', 'HPCAnalysisRequest', 'experimentPerson', 'permits' ) as $t )
    $root->query( "DELETE FROM $t" );
  $root->query( 'DELETE FROM people WHERE personID IN ( 109, 110, 111 )' );
  foreach ( array( 109 => '3@example.org', 110 => 'u110@example.org', 111 => 'u111@example.org' ) as $id => $email )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated, account_enabled,
                                        userlevel, userNamePAM, phone )
                   VALUES ( $id, '" . acct_guid( $id ) . "', 'F$id', 'L$id', '$email', MD5( '" . acct_pw( $id ) . "' ),
                            1, 1, 2, 'u$id', '555' )" );
  // 9001: submitted by 103 for investigator 110, waiting in the dispatcher (8001); 9002: 111's own
  foreach ( array( array( 9001, 103, 110, 8001 ), array( 9002, 111, 111, 8002 ) ) as $r )
  {
    list( $req, $sub, $inv, $disp ) = $r;
    $root->query( "INSERT INTO HPCAnalysisRequest ( HPCAnalysisRequestID, HPCAnalysisRequestGUID, investigatorGUID, submitterGUID )
                   VALUES ( $req, '" . acct_guid( $req ) . "', '" . acct_guid( $inv ) . "', '" . acct_guid( $sub ) . "' )" );
    $root->query( "INSERT INTO dispatch_request ( dispatchRequestID, logicalKey, HPCAnalysisRequestID, submitterID, investigatorID,
                                                  pool, state, deadlineAt, inputChecksum, createdAt, updatedAt )
                   VALUES ( $disp, 'k$disp', $req, $sub, $inv, 'p', 'WAITING', UTC_TIMESTAMP(), 'c', UTC_TIMESTAMP(), UTC_TIMESTAMP() )" );
  }
  $root->close();
}

function s3_root()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  return $root;
}

// The result row of job_cancel_decision for a person
function s3_cancel( $actor, $hpc, $disp, $audit = 0 )
{
  return acall( 'job_cancel_decision', $actor, array( $hpc, $disp, $audit ) )[0][0];
}

// What the worker read before the identity rule: the raw row, no state, no groups
function s3_legacy_worker_row( $id )
{
  return q( connect( 'app' ), "SELECT userlevel, clusterAuthorizations FROM people WHERE personID = $id" )[0];
}

function test_a_dispatch_recheck_blocks_a_disabled_or_demoted_submitter_and_uses_the_effective_level()
{
  s3_fixture();
  access_entitle();
  $app = connect( 'app' );
  $auth = function ( $id ) use ( $app ) { return multi( $app, "CALL dispatch_person_authority( $id )" )[0]; };

  // An active level 2 person: both the old lookup and the new procedure see level 2 and the cluster list
  $r = $auth( 103 );
  assert_eq( 2, (int) $r[0]['effective_level'], 'active analyst' );
  assert_eq( 1, (int) $r[0]['activated'], 'active' );
  assert_eq( 1, (int) $r[0]['account_enabled'], 'enabled' );
  assert_eq( s3_legacy_worker_row( 103 )['clusterAuthorizations'], $r[0]['clusterAuthorizations'], 'list as stored' );

  // Disabled: the old lookup still says level 2 with no state at all (the 4.2 dispatch ignored it); the procedure shows it
  s3_root()->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 103' );
  assert_eq( 2, (int) s3_legacy_worker_row( 103 )['userlevel'], 'old lookup: a disabled person is still level 2' );
  assert_eq( 0, (int) $auth( 103 )[0]['account_enabled'], 'new: disabled is visible' );
  s3_root()->query( 'UPDATE people SET account_enabled = 1, activated = 0 WHERE personID = 103' );
  assert_eq( 0, (int) $auth( 103 )[0]['activated'], 'new: not activated is visible' );
  s3_root()->query( 'UPDATE people SET activated = 1 WHERE personID = 103' );

  // Demoted to 1: the level follows
  s3_root()->query( 'UPDATE people SET userlevel = 1 WHERE personID = 103' );
  assert_eq( 1, (int) $auth( 103 )[0]['effective_level'], 'demoted' );
  s3_root()->query( 'UPDATE people SET userlevel = 2 WHERE personID = 103' );

  // Group-only level: the old lookup reads 1, the new level is 3 while the entitlement is valid, 1 after expiry
  $g = (int) acall( 'access_group_create', 105, array( 'Managers', '', 3 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g, 102 ) ), 'member added' );
  assert_eq( 1, (int) s3_legacy_worker_row( 102 )['userlevel'], 'old lookup: raw level 1' );
  assert_eq( 3, (int) $auth( 102 )[0]['effective_level'], 'new: group level' );
  assert_eq( 3, (int) q1( $app, 'SELECT us3_person_authority( 102 )' ), 'the function agrees' );
  access_entitle( -3, -1 );
  assert_eq( 1, (int) $auth( 102 )[0]['effective_level'], 'expired entitlement: stored level' );

  // Nobody: no row; the function is NULL
  assert_eq( 0, count( $auth( 99999 ) ), 'no such person' );
  assert_eq( null, q1( $app, 'SELECT us3_person_authority( 99999 )' ), 'function NULL' );
}

function test_cancel_is_decided_by_identity_in_every_path()
{
  s3_fixture();
  $audit0 = count( access_audit_actions() );
  $legacy_email_rule = function ( $session_email, $job_email ) { return strpos( $job_email, $session_email ) !== false; };

  // Old queue-page button: 109's email '3@example.org' is a substring of 103's, so it matched. Not any more.
  assert_true( $legacy_email_rule( '3@example.org', 'u110@example.org (u103@example.org)' ), 'old rule: the lookalike matched' );
  assert_eq( 201, (int) s3_cancel( 109, 9001, 8001 )['status'], 'lookalike refused' );
  assert_eq( 'not_participant', s3_cancel( 109, 9001, 8001 )['reason'], 'reason' );

  // Level 2: submitter and investigator by id, the same for the HPC id, the dispatch id and both
  foreach ( array( 103 => 'submitter', 110 => 'investigator' ) as $who => $part )
    foreach ( array( array( 9001, null ), array( null, 8001 ), array( 9001, 8001 ) ) as $ids )
    {
      $r = s3_cancel( $who, $ids[0], $ids[1] );
      assert_eq( 0, (int) $r['status'], "$part $who may cancel" );
      assert_eq( 'own', $r['scope'], 'own scope' );
      assert_eq( $part, $r['part'], 'part' );
    }
  assert_eq( 201, (int) s3_cancel( 111, 9001, 8001 )['status'], 'third party level 2 refused' );
  assert_eq( 201, (int) s3_cancel( 111, 9001, null )['status'], 'third party refused on the HPC id too' );

  // Level 3, 4 and 5 any job of this instance, never another instance's (level 5 is no longer flagged host)
  assert_eq( 'instance', s3_cancel( 104, 9001, 8001 )['scope'], 'level 3' );
  assert_eq( 'instance', s3_cancel( 105, 9002, null )['scope'], 'level 4' );
  assert_eq( 'instance', s3_cancel( 106, 9001, null )['scope'], 'level 5 cancels in its own instance only' );
  assert_eq( 'instance', s3_cancel( 106, 9002, 8002 )['scope'], 'level 5, any job of the instance' );
  // Levels 0, 1 and a nonstandard level never
  foreach ( array( 101, 102, 108, 107 ) as $who )
    assert_eq( 201, (int) s3_cancel( $who, 9001, 8001 )['status'], "level of $who refused" );
  // No sign-in, a job that does not exist, nothing named
  assert_eq( 201, (int) multi( connect( 'app' ), "CALL job_cancel_decision( 'nothing', 9001, 8001, 0 )" )[0][0]['status'], 'no sign-in' );
  assert_eq( 301, (int) s3_cancel( 104, 777, null )['status'], 'unknown HPC request' );
  assert_eq( 301, (int) s3_cancel( 104, null, 777 )['status'], 'unknown dispatch request' );
  assert_eq( 301, (int) s3_cancel( 104, 9002, 8001 )['status'], 'ids of different jobs' );
  assert_eq( 301, (int) s3_cancel( 104, null, null )['status'], 'nothing named' );

  // A finished job and one already being cancelled
  $root = s3_root();
  foreach ( array( 'CLOSED', 'FAILED', 'EXPIRED', 'CANCELLED' ) as $st )
  {
    $root->query( "UPDATE dispatch_request SET state = '$st' WHERE dispatchRequestID = 8001" );
    $r = s3_cancel( 104, 9001, 8001 );
    assert_eq( 201, (int) $r['status'], "$st refused even for level 3" );
    assert_eq( 'finished', $r['reason'], 'reason' );
  }
  $root->query( "UPDATE dispatch_request SET state = 'WAITING', cancelRequested = 1 WHERE dispatchRequestID = 8001" );
  assert_eq( 'already_cancelling', s3_cancel( 103, 9001, 8001 )['reason'], 'already cancelling' );
  $root->query( 'UPDATE dispatch_request SET cancelRequested = 0 WHERE dispatchRequestID = 8001' );
  // The gfac path names only the HPC request: no dispatch state to refuse on
  assert_eq( 0, (int) s3_cancel( 103, 9001, null )['status'], 'HPC-only decision ignores dispatch state' );

  // Disabled people decide nothing; a group-raised level cancels in the instance while entitled
  $root->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 103' );
  assert_eq( 201, (int) s3_cancel( 103, 9001, 8001 )['status'], 'a disabled submitter has no sign-in' );
  $root->query( 'UPDATE people SET account_enabled = 1 WHERE personID = 103' );
  access_entitle();
  $g = (int) acall( 'access_group_create', 105, array( 'Managers', '', 3 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g, 102 ) ), 'level 1 in a level 3 group' );
  $r = s3_cancel( 102, 9002, 8002 );
  assert_eq( 0, (int) $r['status'], 'group-conveyed level 3 cancels in the instance' );
  assert_eq( 'instance', $r['scope'], 'scope' );
  access_entitle( -3, -1 );
  assert_eq( 201, (int) s3_cancel( 102, 9002, 8002 )['status'], 'expired entitlement: stored level 1' );

  // The audit records a decision to act and not a question
  access_reset_audit_only();
  s3_cancel( 103, 9001, 8001, 0 );
  assert_eq( 0, count( array_filter( access_audit_actions(), function ( $a ) { return $a === 'JOB_CANCEL_DECISION'; } ) ), 'a question is not audited' );
  s3_cancel( 103, 9001, 8001, 1 );
  s3_cancel( 111, 9001, 8001, 1 );
  assert_eq( 1, count( array_filter( access_audit_actions(), function ( $a ) { return $a === 'JOB_CANCEL_DECISION'; } ) ), 'only a permitted decision is audited' );
}

function access_reset_audit_only()
{
  s3_root()->query( 'DELETE FROM access_audit' );
}

function test_view_scope_includes_the_investigator_and_the_instance_for_level_3_and_above()
{
  s3_fixture();
  $scope = function ( $who ) { return acall( 'job_view_scope', $who )[0][0]; };
  assert_eq( 'own', $scope( 103 )['scope'], 'level 2' );
  assert_eq( 103, (int) $scope( 103 )['personID'], 'the person to filter on' );
  assert_eq( 'instance', $scope( 104 )['scope'], 'level 3' );
  assert_eq( 'instance', $scope( 105 )['scope'], 'level 4: not host' );
  assert_eq( 'host', $scope( 106 )['scope'], 'level 5' );
  foreach ( array( 101, 102, 107, 108 ) as $who )
    assert_eq( 201, (int) $scope( $who )['status'], "level of $who sees none" );
  assert_eq( 201, (int) multi( connect( 'app' ), "CALL job_view_scope( 'nothing' )" )[0][0]['status'], 'no sign-in' );

  // The filter the page applies for 'own' (submitter or investigator by id) lists the investigator's job.
  // The 4.2 list was the submitter only.
  $app = connect( 'app' );
  $own = function ( $who, $both ) use ( $app ) {
    return array_column( q( $app, "SELECT dispatchRequestID FROM dispatch_request WHERE submitterID = $who"
                                  . ( $both ? " OR investigatorID = $who" : '' ) ), 'dispatchRequestID' ); };
  assert_eq( array(), $own( 110, false ), 'old list: the investigator saw nothing' );
  assert_eq( array( 8001 ), $own( 110, true ), 'new list: the investigator sees the job' );
  assert_eq( 1, (int) q1( $app, "SELECT COUNT(*) FROM dispatch_request WHERE ( submitterID = 111 OR investigatorID = 111 )" ), 'own job once' );
}

function test_submit_intake_ignores_a_posted_investigator_the_actor_may_not_use()
{
  s3_fixture();
  $root = s3_root();
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $root->query( "INSERT INTO experiment ( experimentID, runID, instrumentID, dateBegin ) VALUES ( 7001, 's3run', 1, CURDATE() )" );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $root->query( 'INSERT INTO experimentPerson ( experimentID, personID ) VALUES ( 7001, 110 )' );
  $auth = function ( $who, $inv, $exp = null ) { return acall( 'job_submit_authorize', $who, array( $inv, $exp ) )[0][0]; };

  $r = $auth( 103, 103 );
  assert_eq( 0, (int) $r['status'], 'a level 2 person submits for themselves' );
  assert_eq( 103, (int) $r['submitterID'], 'the actor, not a posted value, is the submitter' );
  assert_eq( 2, (int) $r['effective_level'], 'level' );
  assert_eq( 201, (int) $auth( 103, 110 )['status'], 'a posted foreign investigator is refused (4.2 wrote it unchecked)' );
  $root->query( 'INSERT INTO permits ( personID, collaboratorID ) VALUES ( 110, 103 )' );
  assert_eq( 0, (int) $auth( 103, 110 )['status'], 'a collaborator permit allows it' );
  assert_eq( 201, (int) $auth( 111, 110 )['status'], 'the permit is the permit holder only' );
  assert_eq( 0, (int) $auth( 104, 110 )['status'], 'level 3 for any investigator' );
  assert_eq( 0, (int) $auth( 105, 110 )['status'], 'level 4' );
  assert_eq( 0, (int) $auth( 106, 110 )['status'], 'level 5' );
  assert_eq( 0, (int) $auth( 103, 110, 7001 )['status'], 'the investigator owns the experiment' );
  $r = $auth( 103, 110, 7002 );
  assert_eq( 201, (int) $r['status'], 'an experiment the investigator has no row for' );
  assert_eq( 'experiment', $r['reason'], 'reason' );
  assert_eq( 301, (int) $auth( 104, 99999 )['status'], 'no such investigator' );
  foreach ( array( 101, 102, 107, 108 ) as $who )
    assert_eq( 201, (int) $auth( $who, $who )['status'], "level of $who may not submit" );
  s3_root()->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 103' );
  assert_eq( 201, (int) $auth( 103, 103 )['status'], 'a disabled person' );
  s3_root()->query( 'UPDATE people SET account_enabled = 1 WHERE personID = 103' );
  access_entitle();
  $g = (int) acall( 'access_group_create', 105, array( 'Operators', '', 2 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g, 102 ) ), 'level 1 in a level 2 group' );
  assert_eq( 0, (int) $auth( 102, 102 )['status'], 'a group-conveyed level submits while entitled' );
  access_entitle( -3, -1 );
  assert_eq( 201, (int) $auth( 102, 102 )['status'], 'and not after expiry' );
  $root->query( 'DELETE FROM experimentPerson WHERE experimentID = 7001' );
  $root->query( 'DELETE FROM experiment WHERE experimentID = 7001' );
}

function test_cluster_authorizations_change_only_through_the_account_procedure_and_are_not_rewritten_by_upgrade()
{
  s3_fixture();
  $root = s3_root();
  $root->query( "UPDATE people SET clusterAuthorizations = 'alpha:beta' WHERE personID = 103" );
  // Level 3 and a person on themselves are refused by account_update (cluster field)
  assert_true( acct_update( connect( 'app' ), 104, 103, array( 'cluster' => 'gamma' ) ) !== 0, 'level 3 may not set the list' );
  assert_true( acct_update( connect( 'app' ), 103, 103, array( 'cluster' => 'gamma' ) ) !== 0, 'nobody sets their own list' );
  assert_eq( 'alpha:beta', q1( connect( 'app' ), 'SELECT clusterAuthorizations FROM people WHERE personID = 103' ), 'unchanged' );
  assert_eq( 0, acct_update( connect( 'app' ), 105, 103, array( 'cluster' => 'gamma' ) ), 'level 4 sets it' );
  assert_eq( 'gamma', q1( connect( 'app' ), 'SELECT clusterAuthorizations FROM people WHERE personID = 103' ), 'changed' );
  // Reloading the routines (the upgrade) leaves the lists alone
  $root->query( "UPDATE people SET clusterAuthorizations = 'alpha:beta' WHERE personID = 103" );
  $before = q( $root, "SELECT personID, clusterAuthorizations FROM people ORDER BY personID" );
  mysql_cli( cfg( 'db' ), cfg( 'sqldir' ) . '/us3_exp_procs.sql' );
  assert_eq( $before, q( $root, "SELECT personID, clusterAuthorizations FROM people ORDER BY personID" ), 'lists after reload' );
  $r = multi( connect( 'app' ), 'CALL dispatch_person_authority( 103 )' )[0][0];
  assert_eq( 'alpha:beta', $r['clusterAuthorizations'], 'the worker reads the list as stored' );
}

function s3_delete( $who, $req )
{
  return (int) multi( connect( 'app' ), "CALL delete_HPCRequest( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', $req )" )[0][0]['status'];
}

function test_a_refused_caller_cannot_delete_an_hpc_request_and_an_active_one_is_kept()
{
  s3_fixture();
  $app = connect( 'app' );
  $exists = function ( $id ) use ( $app ) { return (int) q1( $app, "SELECT COUNT(*) FROM HPCAnalysisRequest WHERE HPCAnalysisRequestID = $id" ); };
  $finish = function ( $disp ) { s3_root()->query( "UPDATE dispatch_request SET state = 'CLOSED' WHERE dispatchRequestID = $disp" ); };

  // A refused caller gets a refusal and nothing is deleted
  assert_eq( 201, s3_delete( 111, 9001 ), 'a third party is refused' );
  assert_eq( 201, s3_delete( 102, 9001 ), 'level 1 is refused' );
  assert_eq( 1, $exists( 9001 ), 'nothing deleted' );
  // An allowed caller is still kept out while the dispatcher holds the request
  assert_eq( 201, s3_delete( 104, 9001 ), 'level 3: an active dispatch request keeps it' );
  assert_eq( 201, s3_delete( 110, 9001 ), 'the investigator: kept too' );
  assert_eq( 1, $exists( 9001 ), 'still there' );
  // Once finished, level 3 and the investigator delete as in 4.2, and the owner's status is OK
  $finish( 8001 );
  assert_eq( 0, s3_delete( 110, 9001 ), 'the investigator deletes a finished request' );
  assert_eq( 0, $exists( 9001 ), 'deleted' );
  $finish( 8002 );
  assert_eq( 0, s3_delete( 104, 9002 ), 'level 3 deletes a finished request' );
  assert_eq( 0, $exists( 9002 ), 'deleted' );
}

function test_a_group_conveyed_level_signs_into_queue_pages_only_while_entitled()
{
  s3_fixture();
  access_entitle();
  $g = (int) acall( 'access_group_create', 105, array( 'Operators', '', 2 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g, 102 ) ), 'member' );
  $lvl = function ( $who ) { return acall( 'account_effective_level', $who )[0][0]; };
  $r = $lvl( 102 );
  assert_eq( 0, (int) $r['status'], 'status' );
  assert_eq( 2, (int) $r['effective_level'], 'effective' );
  assert_eq( 1, (int) $r['stored_level'], 'stored' );
  assert_eq( 3, (int) $lvl( 104 )['effective_level'], 'direct level unchanged' );
  access_entitle( -3, -1 );
  assert_eq( 1, (int) $lvl( 102 )['effective_level'], 'expired: the stored level' );
  s3_root()->query( 'UPDATE people SET account_enabled = 0 WHERE personID = 104' );
  assert_eq( 201, (int) $lvl( 104 )['status'], 'a disabled person has no level' );
  assert_eq( 201, (int) multi( connect( 'app' ), "CALL account_effective_level( 'nothing' )" )[0][0]['status'], 'no sign-in' );
}
