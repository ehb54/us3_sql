<?php
require_once __DIR__ . '/save_lib.php';
// Atomic project delete. Run: php tests/run.php pd_
// Uses the project save fixtures (ps_ helpers); the legacy delete_project is the oracle for authority.

function pd_args( $db, $who, $key, $revision, $id, $version = 1, $pw = null )
{
  $p = ps_people()[ $who ];
  return array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, array( $p[0], $pw ?? $p[1], $version, $key, $revision, $id ) );
}

function pd_sql( $db, $who, $key, $revision, $id )
{
  return 'CALL delete_project_atomic(' . implode( ', ', pd_args( $db, $who, $key, $revision, $id ) ) . ')';
}

// An atomic project delete; returns its one result row
function pd_delete( $db, $who, $key, $revision, $id, $version = 1, $pw = null )
{
  $sets = multi( $db, 'CALL delete_project_atomic(' . implode( ', ', pd_args( $db, $who, $key, $revision, $id, $version, $pw ) ) . ')' );
  assert_eq( 1, count( $sets ), 'one result set' );
  assert_eq( 1, count( $sets[0] ), 'one row' );
  return $sets[0][0];
}

function pd_class( $status )
{
  if ( $status === 0 )
    return 'DELETED';
  if ( $status === 556 )
    return 'IN_USE';
  if ( $status === 515 )
    return 'NOT_FOUND';
  return 'NOT_PERMITTED';
}

// The state with the rows of one project removed
function pd_expected_after( $before, $id )
{
  $after = $before;
  foreach ( array( 'project', 'projectPerson', 'imageProject' ) as $t )
    $after[ $t ] = array_values( array_filter( $after[ $t ], function ( $r ) use ( $id ) { return (int) $r['projectID'] !== $id; } ) );
  return $after;
}

function test_pd_capabilities_list_the_project_delete()
{
  ps_seed();
  $db   = ps_connect();
  $rows = ps_call( $db, 'delete_atomic_capabilities', 'alice' )[0];
  $ops  = array();
  foreach ( $rows as $r )
    $ops[ $r['operation'] ] = array( $r['outcome'], (int) $r['contract_version'] );
  assert_eq( array( 'OK', 1 ), $ops['delete_project_atomic'], 'delete_project_atomic is listed at version 1' );
}

function test_pd_a_delete_removes_the_project_and_its_links_and_nothing_else()
{
  ps_seed();
  $db     = ps_connect();
  $f      = ps_connect( 'fixture' );
  $f->query( 'INSERT IGNORE INTO image ( imageID, imageGUID ) VALUES ( 1, UUID() )' );
  $f->query( 'INSERT INTO imageProject ( imageID, projectID ) VALUES ( 1, 1 ), ( 1, 3 )' );
  $before = ps_state();
  $rev    = ps_rev( 1 );
  $row    = pd_delete( $db, 'alice', $key = uuid(), $rev, 1 );
  assert_eq( 'DELETED', $row['outcome'], 'outcome' );
  assert_eq( 1, (int) $row['target_id'], 'target' );
  assert_eq( $rev, (int) $row['revision'], 'the revision deleted' );
  $after = ps_state();
  $rec   = array_pop( $after['operationRecord'] );
  assert_eq( pd_expected_after( $before, 1 ), $after, 'the project and its links are gone and every other row is unchanged' );
  assert_eq( 'project.delete', $rec['kind'], 'operation kind' );
  assert_eq( 2, (int) $rec['actingPersonID'], 'operation actor' );
  assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), 'no transaction left open' );
}

function test_pd_a_stale_revision_is_refused_and_the_current_one_deletes()
{
  ps_seed();
  $db  = ps_connect();
  $old = ps_rev( 1 );
  $f   = ps_connect( 'fixture' );
  $f->query( "UPDATE project SET notes = 'changed elsewhere' WHERE projectID = 1" );
  assert_true( ps_rev( 1 ) > $old, 'the edit advanced the revision' );
  $before = ps_state();
  $row    = pd_delete( $db, 'alice', uuid(), $old, 1 );
  assert_eq( 'STALE_REVISION', $row['outcome'], 'stale' );
  assert_eq( null, $row['target_id'], 'no target on refusal' );
  assert_eq( $before, ps_state(), 'a refused delete changed nothing and left no operation record' );
  assert_eq( 'DELETED', pd_delete( $db, 'alice', uuid(), ps_rev( 1 ), 1 )['outcome'], 'the current revision deletes' );
}

function test_pd_a_missing_project_is_not_found_for_an_administrator_and_refused_for_others()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  assert_eq( 'NOT_FOUND', pd_delete( $db, 'admin', uuid(), 1, 999 )['outcome'], 'administrator' );
  assert_eq( 'NOT_PERMITTED', pd_delete( $db, 'alice', uuid(), 1, 999 )['outcome'], 'investigator' );
  assert_eq( 'NOT_PERMITTED', pd_delete( $db, 'zero', uuid(), 1, 999 )['outcome'], 'level 0 person' );
  assert_eq( $before, ps_state(), 'nothing changed' );
}

function test_pd_a_project_with_experiments_is_refused_with_the_legacy_code()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  $row    = pd_delete( $db, 'alice', uuid(), ps_rev( 2 ), 2 );
  assert_eq( 'IN_USE', $row['outcome'], 'in use' );
  assert_eq( 556, (int) q1( $db, 'SELECT @US3_LAST_ERRNO' ), 'the session error code is PROJECT_IN_USE' );
  assert_eq( $before, ps_state(), 'nothing changed, no operation record' );
  assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), 'no transaction left open' );
  $f = ps_connect( 'fixture' );
  $f->query( 'UPDATE experiment SET projectID = NULL WHERE experimentID = 1' );
  assert_eq( 'DELETED', pd_delete( $db, 'alice', uuid(), ps_rev( 2 ), 2 )['outcome'], 'deleted once the experiment is unlinked' );
}

function test_pd_a_repeated_request_returns_the_original_result_and_changes_nothing()
{
  ps_seed();
  $db    = ps_connect();
  $key   = uuid();
  $rev   = ps_rev( 1 );
  $first = pd_delete( $db, 'alice', $key, $rev, 1 );
  assert_eq( 'DELETED', $first['outcome'], 'first' );
  $state = ps_state();
  $again = pd_delete( $db, 'alice', $key, $rev, 1 );
  assert_eq( 'REPLAYED', $again['outcome'], 'replay' );
  assert_eq( array( $first['target_id'], $first['revision'] ), array( $again['target_id'], $again['revision'] ), 'same identity and revision' );
  assert_eq( $state, ps_state(), 'the replay changed nothing' );
  assert_eq( 1, ps_count( "SELECT COUNT(*) FROM operationRecord WHERE kind = 'project.delete'" ), 'one record' );
  $row = pd_delete( $db, 'alice', $key, $rev, 1, 1, 'wrong' );
  assert_eq( 'NOT_PERMITTED', $row['outcome'], 'a wrong password is not given the earlier result' );
}

function test_pd_the_same_key_for_other_contents_or_another_person_conflicts()
{
  ps_seed();
  $db  = ps_connect();
  $key = uuid();
  $rev = ps_rev( 1 );
  assert_eq( 'DELETED', pd_delete( $db, 'alice', $key, $rev, 1 )['outcome'], 'first' );
  $state = ps_state();
  assert_eq( 'KEY_CONFLICT', pd_delete( $db, 'alice', $key, $rev + 1, 1 )['outcome'], 'another revision' );
  assert_eq( 'KEY_CONFLICT', pd_delete( $db, 'alice', $key, $rev, 3 )['outcome'], 'another project' );
  assert_eq( 'KEY_CONFLICT', pd_delete( $db, 'admin', $key, $rev, 1 )['outcome'], 'another person' );
  assert_eq( $state, ps_state(), 'conflicts changed nothing' );
}

function test_pd_permissions_equal_the_legacy_delete_project()
{
  $who     = array( 'alice', 'carol', 'dave', 'admin', 'zero', 'alice-bad-password' );
  $cases   = 0;
  $classes = array();
  foreach ( array( 1, 2, 3, 999 ) as $id )
    foreach ( $who as $person )
    {
      $actor = $person === 'alice-bad-password' ? 'alice' : $person;
      $pw    = $person === 'alice-bad-password' ? 'wrong' : null;
      $p     = ps_people()[ $actor ];

      ps_seed();
      $legacy = ps_connect( 'legacy' );
      $sets   = multi( $legacy, 'CALL delete_project(' . sql_literal( $legacy, $p[0] ) . ', ' . sql_literal( $legacy, $pw ?? $p[1] ) . ", $id)" );
      $expect = pd_class( (int) $sets[0][0]['status'] );
      $legacy->close();

      ps_seed();
      $db  = ps_connect();
      $rev = $id === 999 ? 1 : ps_rev( $id );
      $row = pd_delete( $db, $actor, uuid(), $rev, $id, 1, $pw );
      // Only an administrator is told that a record does not exist; the legacy check tells every caller
      if ( $id === 999 && $actor !== 'admin' )
        $expect = 'NOT_PERMITTED';
      assert_eq( $expect, $row['outcome'], "project $id as $person" );
      $classes[ $expect ] = true;
      $cases++;
      $db->close();
    }
  assert_eq( 24, $cases, 'the whole matrix ran' );
  foreach ( array( 'DELETED', 'IN_USE', 'NOT_FOUND', 'NOT_PERMITTED' ) as $c )
    assert_true( isset( $classes[ $c ] ), "the matrix holds a $c case" );
}

function test_pd_an_unauthorized_caller_is_refused_without_locking()
{
  ps_seed();
  $before = ps_state();
  $db     = ps_connect();
  $db->query( 'SET innodb_lock_wait_timeout = 2' );
  $b = ps_connect( 'fixture' );
  $b->query( 'START TRANSACTION' );
  $b->query( 'SELECT * FROM project WHERE projectID = 1 FOR UPDATE' );
  foreach ( array( 1, 999 ) as $target )
    assert_eq( 'NOT_PERMITTED', pd_delete( $db, 'carol', uuid(), 1, $target )['outcome'], "project $target as another person" );
  $b->query( 'COMMIT' );
  assert_eq( $before, ps_state(), 'nothing changed' );
}

function test_pd_invalid_requests_are_refused_without_a_write()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  $rev    = ps_rev( 1 );
  ps_clear_obs();
  assert_eq( 'INVALID_PAYLOAD', pd_delete( $db, 'alice', 'not-a-guid', $rev, 1 )['outcome'], 'bad key' );
  assert_eq( 'INVALID_PAYLOAD', pd_delete( $db, 'alice', null, $rev, 1 )['outcome'], 'no key' );
  assert_eq( 'INVALID_PAYLOAD', pd_delete( $db, 'alice', uuid(), null, 1 )['outcome'], 'no revision' );
  assert_eq( 'INVALID_PAYLOAD', pd_delete( $db, 'alice', uuid(), $rev, 0 )['outcome'], 'zero ID' );
  assert_eq( 'INVALID_PAYLOAD', pd_delete( $db, 'alice', uuid(), $rev, null )['outcome'], 'no ID' );
  assert_eq( 'INCOMPATIBLE_CONTRACT', pd_delete( $db, 'alice', uuid(), $rev, 1, 2 )['outcome'], 'contract version 2' );
  assert_eq( $before, ps_state(), 'nothing changed' );
  assert_eq( 0, count( ps_obs( "tbl <> 'operationRecord'" ) ), 'no write to any record table' );
}

function test_pd_the_execute_only_account_deletes_and_cannot_call_the_shared_body()
{
  ps_seed();
  $db = ps_connect();
  assert_eq( 'DELETED', pd_delete( $db, 'alice', uuid(), ps_rev( 1 ), 1 )['outcome'], 'delete under the allowlist' );
  assert_eq( 1370, tl_error_code( function () use ( $db ) { ps_call( $db, 'delete_atomic_core', 'alice', array( 'project', 1, uuid(), 1, 3 ) ); } ), 'the shared body is not callable' );
  assert_eq( 1142, tl_error_code( function () use ( $db ) { $db->query( 'DELETE FROM project' ); } ), 'direct write refused' );
}

// Atomicity: a failure at every write leaves the previous state

function test_pd_a_failure_at_every_write_leaves_the_complete_previous_state()
{
  $points = array( array( 'operationRecord', 1 ), array( 'projectPerson', 1 ), array( 'projectPerson', 2 ), array( 'project', 1 ), array( 'operationRecord', 2 ) );
  foreach ( $points as $pt )
  {
    list( $tbl, $n ) = $pt;
    ps_seed();
    $db     = ps_connect();
    $rev    = ps_rev( 1 );
    $before = ps_state();
    ps_arm( $tbl, $n );
    $row = pd_delete( $db, 'alice', uuid(), $rev, 1 );
    assert_eq( 'WRITE_FAILED', $row['outcome'], "failing write $n on $tbl" );
    assert_eq( null, $row['target_id'], "$tbl#$n no identity" );
    assert_eq( $before, ps_state(), "$tbl#$n: the complete previous state, no operation record" );
    assert_true( count( ps_obs( "tbl = '$tbl'" ) ) >= $n, "$tbl#$n: the observation log shows the writes that happened" );
    assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$tbl#$n: no transaction left open" );
    ps_disarm();
    assert_eq( 'DELETED', pd_delete( $db, 'alice', uuid(), $rev, 1 )['outcome'], "$tbl#$n: a clean retry deletes" );
  }
}

function test_pd_every_write_is_attributed_to_the_verified_person()
{
  ps_seed();
  $db = ps_connect();
  ps_clear_obs();
  assert_eq( 'DELETED', pd_delete( $db, 'admin', uuid(), ps_rev( 1 ), 1 )['outcome'], 'admin deletes alice\'s project' );
  $rows = ps_obs();
  assert_eq( array( 'operationRecord', 'projectPerson', 'projectPerson', 'project', 'operationRecord' ), array_map( function ( $r ) { return $r['tbl']; }, $rows ), 'the write set' );
  foreach ( $rows as $r )
    assert_eq( 4, (int) $r['actor'], "{$r['tbl']} {$r['op']} attributed to the admin" );
}

// Races

// The observation tables are MyISAM and stay locked for a whole CALL, so an experiment write that fires its trigger
// would wait for the delete while the delete waits for that write's row lock.
function pd_without_experiment_trigger( callable $fn )
{
  $root = ps_connect( 'root' );
  $root->query( 'DROP TRIGGER IF EXISTS ps_au_experiment' );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( "CREATE TRIGGER ps_au_experiment AFTER UPDATE ON experiment FOR EACH ROW CALL ps_hook( 'experiment', 'U' )" );
  }
}

// The delete holds its locks (asleep in its first link delete) while another session links an experiment:
// the link waits for the delete and then fails its foreign key, so no experiment is silently unlinked.
function test_pd_an_experiment_attached_while_the_delete_runs_is_refused_not_silently_unlinked()
{
  pd_without_experiment_trigger( function () {
    pd_race_attach_while_deleting();
  } );
}

function pd_race_attach_while_deleting()
{
  ps_seed();
  $a = ps_connect();
  $b = ps_connect( 'fixture' );
  ps_arm( 'projectPerson', 1, 'sleep', 3 );
  tl_async( $a, pd_sql( $a, 'alice', uuid(), ps_rev( 1 ), 1 ) );
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && $asleep < 1 )
  {
    usleep( 100000 );
    $root   = ps_connect( 'root' );
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep'" );
    $root->close();
  }
  assert_true( $asleep >= 1, 'the delete is asleep inside its first link delete' );
  $err = tl_error_code( function () use ( $b ) { $b->query( 'SET innodb_lock_wait_timeout = 20' ); $b->query( 'UPDATE experiment SET projectID = 1 WHERE experimentID = 2' ); } );
  $row = tl_reap( $a )[0];
  ps_disarm();
  assert_eq( 'DELETED', $row['outcome'], 'the delete completes' );
  assert_eq( 1452, $err, 'the late link fails its foreign key' );
  assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM experiment WHERE projectID = 1' ), 'no experiment points at the deleted project' );
  assert_eq( 1, ps_count( 'SELECT COUNT(*) FROM experiment WHERE experimentID = 2 AND projectID IS NULL' ), 'the experiment is unchanged' );
}

// Either the experiment is linked and the delete is refused, or the delete wins and the link is refused.
function test_pd_a_delete_and_a_concurrent_experiment_link_never_unlink_silently()
{
  pd_without_experiment_trigger( function () { ps_without_claim_trigger( function () {
    for ( $round = 0; $round < 8; $round++ )
    {
      ps_seed();
      $a = ps_connect();
      $f = ps_connect( 'fixture' );
      tl_async( $a, pd_sql( $a, 'alice', uuid(), ps_rev( 1 ), 1 ) );
      $linked = true;
      try
      {
        $f->query( 'UPDATE experiment SET projectID = 1 WHERE experimentID = 2' );
      }
      catch ( mysqli_sql_exception $e )
      {
        $linked = false;
      }
      $r         = tl_reap( $a )[0];
      $linkedNow = ps_count( 'SELECT COUNT(*) FROM experiment WHERE experimentID = 2 AND projectID = 1' );
      $exists    = ps_count( 'SELECT COUNT(*) FROM project WHERE projectID = 1' );
      if ( $linked )
        assert_eq( array( 'IN_USE', 1, 1 ), array( $r['outcome'], $linkedNow, $exists ), "round $round: linked first, delete refused" );
      else
        assert_eq( array( 'DELETED', 0, 0 ), array( $r['outcome'], $linkedNow, $exists ), "round $round: delete first, link refused" );
    }
  } ); } );
}

function test_pd_concurrent_identical_requests_delete_once()
{
  ps_without_claim_trigger( function () {
    for ( $round = 0; $round < 3; $round++ )
    {
      ps_seed();
      $a   = ps_connect();
      $b   = ps_connect();
      $sql = pd_sql( $a, 'alice', uuid(), ps_rev( 1 ), 1 );
      tl_async( $a, $sql );
      tl_async( $b, $sql );
      $ra = tl_reap( $a )[0];
      $rb = tl_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'DELETED', 'REPLAYED' ), $o, "round $round outcomes" );
      assert_eq( 1, ps_count( "SELECT COUNT(*) FROM operationRecord WHERE kind = 'project.delete'" ), "round $round one record" );
    }
  } );
}

function test_pd_a_delete_racing_a_project_edit_from_one_revision_has_one_winner()
{
  $ids = ps_ids();
  ps_without_claim_trigger( function () use ( $ids ) {
    for ( $round = 0; $round < 6; $round++ )
    {
      ps_seed();
      $a   = ps_connect();
      $b   = ps_connect();
      $rev = ps_rev( 1 );
      tl_async( $a, ps_save_sql( $a, 'alice', uuid(), $rev, ps_edit_body( $ids['P1'], array( 'notes' => "r$round" ) ) ) );
      tl_async( $b, pd_sql( $b, 'alice', uuid(), $rev, 1 ) );
      $ra = tl_reap( $a )[0];
      $rb = tl_reap( $b )[0];
      assert_true( in_array( $ra['outcome'], array( 'SAVED', 'NOT_FOUND' ) ), "round $round: save outcome {$ra['outcome']}" );
      assert_true( in_array( $rb['outcome'], array( 'DELETED', 'STALE_REVISION' ) ), "round $round: delete outcome {$rb['outcome']}" );
      assert_true( ( $ra['outcome'] === 'SAVED' ) === ( $rb['outcome'] === 'STALE_REVISION' ), "round $round: exactly one wins" );
    }
  } );
}

// Joined transaction

function test_pd_inside_a_callers_transaction_the_delete_joins_it()
{
  ps_seed();
  $db = ps_connect();
  $db->query( 'START TRANSACTION' );
  $key    = uuid();
  $before = ps_state();
  assert_eq( 'DELETED', pd_delete( $db, 'alice', $key, ps_rev( 1 ), 1 )['outcome'], 'deleted inside the transaction' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  assert_eq( $before, ps_state(), 'nothing is visible before the caller commits' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ps_state(), 'a rollback by the caller restores everything, including the key' );
  assert_eq( 'DELETED', pd_delete( $db, 'alice', $key, ps_rev( 1 ), 1 )['outcome'], 'the key is free again' );
}

function test_pd_a_failure_inside_a_callers_transaction_undoes_only_that_delete()
{
  ps_seed();
  $db = ps_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 'DELETED', pd_delete( $db, 'carol', uuid(), ps_rev( 3 ), 3 )['outcome'], 'first delete' );
  ps_arm( 'projectPerson', 1 );
  assert_eq( 'WRITE_FAILED', pd_delete( $db, 'alice', uuid(), ps_rev( 1 ), 1 )['outcome'], 'second delete fails' );
  ps_disarm();
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  $db->query( 'COMMIT' );
  assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM project WHERE projectID = 3' ), 'the first delete is kept' );
  assert_eq( 2, ps_count( 'SELECT COUNT(*) FROM projectPerson WHERE projectID = 1' ), 'the failed delete left its project whole' );
}
