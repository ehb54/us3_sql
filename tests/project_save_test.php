<?php
// Atomic project save (save_project, save_project_in_import, project_save_capabilities).
// Run with: php tests/run.php test_ps_
//
// The tests use their own database, loaded from this checkout plus tests/fixtures/project_hooks.sql
// (observation and failure injection, test only), and four logins: the application account (EXECUTE on the
// project allowlist only), an independent reader (SELECT only), a fixture account and the shipped desktop
// principal. Every assertion on durable state reads through the reader. Account and database names are
// unique to this file.

function ps_name()
{
  return cfg( 'db' ) . '_ps';
}

function ps_logins()
{
  return array( 'app'     => array( 'us3t_ps_app',     'ps-app-pw' ),
                'reader'  => array( 'us3t_ps_reader',  'ps-reader-pw' ),
                'fixture' => array( 'us3t_ps_fixture', 'ps-fixture-pw' ),
                'legacy'  => array( 'us3t_ps_legacy',  'ps-legacy-pw' ) );
}

function ps_allowlist()
{
  return array( 'validate_user', 'get_user_info', 'project_save_capabilities', 'save_project',
                'save_project_in_import', 'delete_project', 'get_project_info', 'get_project_revision' );
}

function ps_connect( $who = 'app', $name = null )
{
  if ( $who === 'root' )
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), $name ?: ps_name(), cfg( 'port' ) );
  else
  {
    list( $u, $p ) = ps_logins()[ $who ];
    $db = new mysqli( cfg( 'host' ), $u, $p, $name ?: ps_name(), cfg( 'port' ) );
  }
  $db->set_charset( 'utf8mb4' );
  return $db;
}

// People: GUID, password, personID, level. Dave is a second analyst the seed links to project P1.
function ps_people()
{
  return array(
    'alice' => array( '00000000-0000-4000-8000-000000000002', 'analyst-pw', 2, 2 ),
    'carol' => array( '00000000-0000-4000-8000-000000000003', 'analyst2-pw', 3, 2 ),
    'admin' => array( '00000000-0000-4000-8000-000000000004', 'admin-pw', 4, 3 ),
    'zero'  => array( '00000000-0000-4000-8000-000000000005', 'zero-pw', 5, 0 ),
    'dave'  => array( '00000000-0000-4000-8000-000000000006', 'dave-pw', 6, 2 ),
  );
}

function ps_insert_people( $root )
{
  foreach ( ps_people() as $who => $p )
    $root->query( "INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                                        userlevel, gmpReviewerRole, userNamePAM )
                   VALUES ( {$p[2]}, '{$p[0]}', '$who', 'Test', '$who@example.org', MD5( '{$p[1]}' ), 1,
                            {$p[3]}, 'NONE', '$who' )" );
}

function ps_boot()
{
  static $booted = false;
  if ( $booted )
    return;
  $booted = true;
  $name   = ps_name();
  load_instance( $name );
  mysql_cli( $name, __DIR__ . '/fixtures/project_hooks.sql' );

  $root = connect( 'root' );
  $root->select_db( $name );
  ps_insert_people( $root );
  foreach ( ps_logins() as $who => $l )
    $root->query( "CREATE USER IF NOT EXISTS '{$l[0]}'@'%' IDENTIFIED BY '{$l[1]}'" );
  $root->query( "GRANT SELECT ON `$name`.* TO '" . ps_logins()['reader'][0] . "'@'%'" );
  $root->query( "GRANT ALL ON `$name`.* TO '" . ps_logins()['fixture'][0] . "'@'%'" );
  $root->query( "GRANT SELECT, INSERT, UPDATE, DELETE, EXECUTE ON `$name`.* TO '" . ps_logins()['legacy'][0] . "'@'%'" );
  foreach ( ps_allowlist() as $routine )
    $root->query( "GRANT EXECUTE ON PROCEDURE `$name`.`$routine` TO '" . ps_logins()['app'][0] . "'@'%'" );
  $root->close();

  register_shutdown_function( function () {
    $root = connect( 'root' );
    $root->query( 'DROP DATABASE IF EXISTS `' . ps_name() . '`' );
    foreach ( ps_logins() as $l )
      $root->query( "DROP USER IF EXISTS '{$l[0]}'@'%'" );
  } );
}

function ps_ids()
{
  return array( 'P1' => '00000000-0000-4000-8000-0000000d0001', 'P2' => '00000000-0000-4000-8000-0000000d0002',
                'P3' => '00000000-0000-4000-8000-0000000d0003' );
}

// Resets data to the seed. Alice owns P1 (Dave is also linked to it) and P2, which experiment 1 uses; Carol
// owns P3. Experiment 2 has no project. P1 has distinct text in every column.
function ps_seed()
{
  ps_boot();
  $f   = ps_connect( 'fixture' );
  $ids = ps_ids();
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'imageProject', 'projectPerson', 'project', 'experiment', 'operationRecord', 'permits', 'ps_obs', 'ps_fail' ) as $t )
    $f->query( "TRUNCATE TABLE `$t`" );

  $f->query( "INSERT INTO project ( projectID, projectGUID, goals, molecules, purity, expense, bufferComponents, saltInformation,
                                    AUC_questions, expDesign, notes, description, status )
              VALUES ( 1, '{$ids['P1']}', 'g1', 'm1', '95%', 'e1', 'b1', 's1', 'q1', 'd1', 'n1', 'Alice P1', 'designed' ),
                     ( 2, '{$ids['P2']}', 'g2', 'm2', '90%', 'e2', 'b2', 's2', 'q2', 'd2', 'n2', 'Alice P2', 'submitted' ),
                     ( 3, '{$ids['P3']}', 'g3', 'm3', '80%', 'e3', 'b3', 's3', 'q3', 'd3', 'n3', 'Carol P3', 'submitted' )" );
  $f->query( 'INSERT INTO projectPerson ( projectID, personID ) VALUES ( 1, 2 ), ( 1, 6 ), ( 2, 2 ), ( 3, 3 )' );
  $f->query( "INSERT INTO experiment ( experimentID, projectID, runID, instrumentID, dateBegin )
              VALUES ( 1, 2, 'run-in-p2', 1, '2026-01-01' ), ( 2, NULL, 'run-free', 1, '2026-01-02' )" );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $f->close();
}

function ps_json( $payload )
{
  return json_encode( $payload, JSON_UNESCAPED_SLASHES );
}

function ps_call( $db, $proc, $who, $args = array() )
{
  $p   = ps_people()[ $who ];
  $all = array_merge( array( $p[0], $p[1] ), $args );
  return multi( $db, "CALL $proc(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); }, $all ) ) . ')' );
}

function ps_save_sql( $db, $who, $key, $revision, $body, $entry = 'save_project' )
{
  $p = ps_people()[ $who ];
  return "CALL $entry(" . implode( ', ', array_map( function ( $v ) use ( $db ) { return sql_literal( $db, $v ); },
                                                   array( $p[0], $p[1], 1, $key, $revision, is_array( $body ) ? ps_json( $body ) : $body ) ) ) . ')';
}

// save_project (or the import entry) and return its one result row
function ps_save( $db, $who, $key, $revision, $payload, $version = 1, $entry = 'save_project' )
{
  $sets = ps_call( $db, $entry, $who, array( $version, $key, $revision, is_array( $payload ) ? ps_json( $payload ) : $payload ) );
  assert_eq( 1, count( $sets ), "$entry returns one result set" );
  assert_eq( 1, count( $sets[0] ), "$entry returns one row" );
  return $sets[0][0];
}

function ps_body( $intent, $guid, $owner, $fields )
{
  return array( 'intent' => $intent, 'project_guid' => $guid, 'owner_id' => $owner, 'fields' => (object) $fields );
}

function ps_fields( $over = array() )
{
  return array_merge( array( 'goals' => 'New goals', 'molecules' => 'New molecules', 'purity' => '99%', 'expense' => 'New expense',
                             'buffer_components' => 'New buffers', 'salt_information' => 'New salt', 'auc_questions' => 'New questions',
                             'exp_design' => 'New design', 'notes' => 'New notes', 'description' => 'Project new',
                             'status' => 'submitted' ), $over );
}

function ps_create_body( $guid = null, $over = array() )
{
  $body = ps_body( 'create', $guid ?: uuid(), 2, ps_fields() );
  foreach ( $over as $k => $v )
    $body[ $k ] = $v;
  return $body;
}

function ps_edit_body( $guid, $fields, $owner = 2 )
{
  return ps_body( 'edit', $guid, $owner, $fields );
}

// The durable state the independent reader sees: every table the save touches or must preserve.
function ps_state( $reader = null )
{
  $own    = $reader === null;
  $reader = $reader ?: ps_connect( 'reader' );
  $state  = array();
  $reader->query( 'COMMIT' );
  foreach ( array(
    'project'         => 'SELECT * FROM project ORDER BY projectID',
    'projectPerson'   => 'SELECT * FROM projectPerson ORDER BY projectID, personID',
    'imageProject'    => 'SELECT * FROM imageProject ORDER BY imageID, projectID',
    'experiment'      => 'SELECT * FROM experiment ORDER BY experimentID',
    'operationRecord' => 'SELECT operationID, kind, roots, actingPersonID, authPersonID, requestSHA256, receipt FROM operationRecord ORDER BY operationID',
  ) as $t => $sql )
    $state[ $t ] = q( $reader, $sql );
  if ( $own )
    $reader->close();
  return $state;
}

function ps_project( $guid )
{
  $reader = ps_connect( 'reader' );
  $row    = q( $reader, "SELECT * FROM project WHERE projectGUID = '$guid'" );
  $id     = $row ? (int) $row[0]['projectID'] : 0;
  $out    = array( 'project' => $row ? $row[0] : null,
                   'person'  => q( $reader, "SELECT personID FROM projectPerson WHERE projectID = $id ORDER BY personID" ) );
  $reader->close();
  return $out;
}

function ps_count( $sql )
{
  $reader = ps_connect( 'reader' );
  $n      = q1( $reader, $sql );
  $reader->close();
  return (int) $n;
}

function ps_rev( $id )
{
  return ps_count( "SELECT rowVersion FROM project WHERE projectID = $id" );
}

function ps_obs( $where = '1' )
{
  $reader = ps_connect( 'reader' );
  $rows   = q( $reader, "SELECT * FROM ps_obs WHERE $where ORDER BY seq" );
  $reader->close();
  return $rows;
}

function ps_clear_obs()
{
  $f = ps_connect( 'fixture' );
  $f->query( 'DELETE FROM ps_obs' );
  $f->close();
}

function ps_arm( $tbl, $n, $action = 'signal', $sleep = 0 )
{
  $f = ps_connect( 'fixture' );
  $f->query( "INSERT INTO ps_fail ( tbl, n, action, sleep_s ) VALUES ( '$tbl', $n, '$action', $sleep )" );
  $f->close();
}

function ps_disarm()
{
  $f = ps_connect( 'fixture' );
  $f->query( 'DELETE FROM ps_fail' );
  $f->close();
}

function ps_async( $db, $sql )
{
  $db->query( $sql, MYSQLI_ASYNC );
}

function ps_reap( $db )
{
  $r    = $db->reap_async_query();
  $rows = $r instanceof mysqli_result ? $r->fetch_all( MYSQLI_ASSOC ) : array();
  if ( $r instanceof mysqli_result )
    $r->free();
  while ( $db->more_results() && $db->next_result() )
  {
    $x = $db->store_result();
    if ( $x instanceof mysqli_result )
      $x->free();
  }
  return $rows;
}

function ps_error_code( callable $fn )
{
  try
  {
    $fn();
  }
  catch ( mysqli_sql_exception $e )
  {
    return $e->getCode();
  }
  return 0;
}

// The MyISAM observation tables take table locks for a whole statement, so a statement that waits on a
// row lock while it fires a trigger would hold them against the other session. The claim INSERT is such a
// statement, so the races run without the operationRecord insert trigger.
function ps_without_claim_trigger( callable $fn )
{
  $root = ps_connect( 'root' );
  $root->query( 'DROP TRIGGER IF EXISTS ps_ai_operationRecord' );
  try
  {
    $fn();
  }
  finally
  {
    $root->query( "CREATE TRIGGER ps_ai_operationRecord AFTER INSERT ON operationRecord FOR EACH ROW CALL ps_hook( 'operationRecord', 'I' )" );
  }
}

// ---------------------------------------------------------------------------------------------
// Characterization of the current write path: new_project2 and update_project2 as the desktop calls them
// ---------------------------------------------------------------------------------------------

function test_ps_t1_legacy_create_and_edit_are_the_oracle()
{
  ps_seed();
  $legacy = ps_connect( 'legacy' );
  $guid   = uuid();
  $f      = ps_fields();
  $sets   = ps_call( $legacy, 'new_project2', 'alice', array( $guid, $f['goals'], $f['molecules'], $f['purity'], $f['expense'],
                       $f['buffer_components'], $f['salt_information'], $f['auc_questions'], $f['exp_design'], $f['notes'],
                       $f['description'], $f['status'], 2 ) );
  assert_eq( 0, (int) $sets[0][0]['status'], 'new_project2' );
  $legacyCreated = ps_project( $guid );

  $db   = ps_connect();
  $mine = uuid();
  $row  = ps_save( $db, 'alice', uuid(), null, ps_body( 'create', $mine, 2, $f ) );
  assert_eq( 'SAVED', $row['outcome'], 'save outcome' );
  $created = ps_project( $mine );
  foreach ( array( 'goals', 'molecules', 'purity', 'expense', 'bufferComponents', 'saltInformation', 'AUC_questions', 'expDesign',
                   'notes', 'description', 'status' ) as $c )
    assert_eq( $legacyCreated['project'][ $c ], $created['project'][ $c ], "stored $c equals the legacy path" );
  assert_eq( $legacyCreated['person'], $created['person'], 'owner link equals the legacy path' );

  // The desktop edit rewrites every column from the form; the GUID and the owner stay
  $g2 = array( 'goals' => 'G2', 'molecules' => '', 'purity' => '%', 'expense' => 'E2', 'buffer_components' => 'B2',
               'salt_information' => 'S2', 'auc_questions' => 'Q2', 'exp_design' => 'D2', 'notes' => 'N2',
               'description' => 'Renamed', 'status' => 'submitted' );
  $id = (int) $legacyCreated['project']['projectID'];
  $sets = ps_call( $legacy, 'update_project2', 'alice', array( $id, $guid, $g2['goals'], $g2['molecules'], $g2['purity'], $g2['expense'],
                     $g2['buffer_components'], $g2['salt_information'], $g2['auc_questions'], $g2['exp_design'], $g2['notes'],
                     $g2['description'], $g2['status'] ) );
  assert_eq( 0, (int) $sets[0][0]['status'], 'update_project2' );
  $legacyEdited = ps_project( $guid );
  $e = ps_save( $db, 'alice', uuid(), $row['revision'], ps_edit_body( $mine, $g2 ) );
  assert_eq( 'SAVED', $e['outcome'], 'full edit' );
  $edited = ps_project( $mine );
  foreach ( array( 'goals', 'molecules', 'purity', 'expense', 'bufferComponents', 'saltInformation', 'AUC_questions', 'expDesign',
                   'notes', 'description', 'status' ) as $c )
    assert_eq( $legacyEdited['project'][ $c ], $edited['project'][ $c ], "edited $c equals the legacy path" );
  assert_eq( $legacyEdited['person'], $edited['person'], 'owner link kept as in the legacy path' );
  assert_eq( '', $edited['project']['molecules'], 'empty text is stored as empty text' );
}

// ---------------------------------------------------------------------------------------------
// Create, edit, replay
// ---------------------------------------------------------------------------------------------

function test_ps_create_stores_the_project_and_its_owner_link()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  $guid   = uuid();
  $row    = ps_save( $db, 'alice', uuid(), null, ps_create_body( $guid ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_eq( $guid, $row['project_guid'], 'identity' );

  $p = ps_project( $guid );
  assert_eq( (int) $row['project_id'], (int) $p['project']['projectID'], 'returned ID' );
  assert_eq( 'New goals', $p['project']['goals'], 'goals' );
  assert_eq( '99%', $p['project']['purity'], 'purity' );
  assert_eq( 'New design', $p['project']['expDesign'], 'expDesign' );
  assert_eq( 'Project new', $p['project']['description'], 'description' );
  assert_eq( array( array( 'personID' => 2 ) ), $p['person'], 'owner link' );
  assert_eq( (int) $p['project']['rowVersion'], (int) $row['revision'], 'returned revision is the root revision' );
  $rec = q( ps_connect( 'reader' ), 'SELECT * FROM operationRecord' );
  assert_eq( 1, count( $rec ), 'one operation record' );
  assert_eq( 'project.save', $rec[0]['kind'], 'record kind' );
  assert_eq( 2, (int) $rec[0]['actingPersonID'], 'record actor' );

  $after = ps_state();
  assert_eq( $before['experiment'], $after['experiment'], 'experiments unchanged' );
  assert_eq( $before['imageProject'], $after['imageProject'], 'image links unchanged' );
  assert_eq( $before['project'], array_slice( $after['project'], 0, 3 ), 'seed projects unchanged' );
  assert_eq( count( $before['projectPerson'] ) + 1, count( $after['projectPerson'] ), 'one new owner link only' );
}

function test_ps_edit_changes_only_what_is_sent()
{
  ps_seed();
  $db   = ps_connect();
  $ids  = ps_ids();
  $rev  = ps_rev( 1 );
  $cat  = ps_state();
  $old  = ps_project( $ids['P1'] )['project'];
  ps_clear_obs();
  $row = ps_save( $db, 'alice', uuid(), $rev, ps_edit_body( $ids['P1'], array( 'goals' => 'edited goals', 'status' => 'paid' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'edit outcome' );
  assert_eq( 1, (int) $row['project_id'], 'same identity' );

  $new = ps_project( $ids['P1'] );
  assert_eq( 'edited goals', $new['project']['goals'], 'goals changed' );
  assert_eq( 'paid', $new['project']['status'], 'status changed' );
  foreach ( array( 'projectGUID', 'molecules', 'purity', 'expense', 'bufferComponents', 'saltInformation', 'AUC_questions', 'expDesign',
                   'notes', 'description' ) as $c )
    assert_eq( $old[ $c ], $new['project'][ $c ], "$c untouched" );
  assert_eq( array( array( 'personID' => 2 ), array( 'personID' => 6 ) ), $new['person'], 'owner links untouched' );
  assert_true( (int) $row['revision'] > $rev, 'revision advanced' );
  assert_eq( (int) $row['revision'], ps_rev( 1 ), 'returned revision is stored' );
  $after = ps_state();
  assert_eq( $cat['experiment'], $after['experiment'], 'experiments untouched' );
  assert_eq( $cat['projectPerson'], $after['projectPerson'], 'links untouched' );
  assert_eq( array_slice( $cat['project'], 1 ), array_slice( $after['project'], 1 ), 'other projects untouched' );
  $log = array_map( function ( $r ) { return $r['tbl'] . $r['op']; }, ps_obs() );
  assert_eq( array( 'operationRecordI', 'projectU', 'operationRecordU' ), $log, 'the root is written once, after the claim, before the receipt' );
}

function test_ps_a_project_with_experiments_can_be_edited()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  $row    = ps_save( $db, 'alice', uuid(), ps_rev( 2 ), ps_edit_body( ps_ids()['P2'], array( 'description' => 'edited in use' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'the edit saves' );
  $after = ps_state();
  assert_eq( $before['experiment'], $after['experiment'], 'the experiment row and its project link are untouched' );
  assert_eq( 1, ps_count( 'SELECT COUNT(*) FROM experiment WHERE projectID = 2' ), 'the link remains' );
}

function test_ps_an_edit_that_repeats_stored_values_still_advances_the_revision()
{
  ps_seed();
  $db  = ps_connect();
  $rev = ps_rev( 1 );
  $row = ps_save( $db, 'alice', uuid(), $rev, ps_edit_body( ps_ids()['P1'], array( 'description' => 'Alice P1' ) ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  assert_true( (int) $row['revision'] > $rev, 'revision advanced' );
  assert_eq( 'INVALID_PAYLOAD', ps_save( $db, 'alice', uuid(), $row['revision'], ps_edit_body( ps_ids()['P1'], array() ) )['outcome'], 'empty edit' );
}

function test_ps_retry_with_the_same_key_commits_once()
{
  ps_seed();
  $db   = ps_connect();
  $key  = uuid();
  $body = ps_create_body( uuid() );
  $one  = ps_save( $db, 'alice', $key, null, $body );
  assert_eq( 'SAVED', $one['outcome'] );
  $state = ps_state();
  $two   = ps_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $two['outcome'], 'retry outcome' );
  assert_eq( array( $one['project_id'], $one['project_guid'], $one['revision'] ), array( $two['project_id'], $two['project_guid'], $two['revision'] ), 'original result' );
  assert_eq( $state, ps_state(), 'no new rows' );
  ps_save( $db, 'alice', uuid(), $one['revision'], ps_edit_body( $body['project_guid'], array( 'notes' => 'later' ) ) );
  $three = ps_save( $db, 'alice', $key, null, $body );
  assert_eq( 'REPLAYED', $three['outcome'], 'late retry' );
  assert_eq( (int) $one['revision'], (int) $three['revision'], 'the original revision' );
  assert_eq( 'KEY_CONFLICT', ps_save( $db, 'carol', $key, null, $body )['outcome'], 'another person cannot replay the key' );
  $root = ps_connect( 'root' );
  $root->query( "UPDATE projectPerson SET personID = 3 WHERE projectID = {$one['project_id']}" );
  assert_eq( 'NOT_PERMITTED', ps_save( $db, 'alice', $key, null, $body )['outcome'], 'a retry after the authority is gone is refused' );
  $root->query( "DELETE FROM projectPerson WHERE projectID = {$one['project_id']}" );
  $root->query( "DELETE FROM project WHERE projectID = {$one['project_id']}" );
  assert_eq( 'NOT_FOUND', ps_save( $db, 'alice', $key, null, $body )['outcome'], 'a retry for a project that is gone' );
}

function test_ps_same_key_with_changed_contents_conflicts()
{
  ps_seed();
  $db   = ps_connect();
  $key  = uuid();
  $body = ps_create_body( uuid() );
  $one  = ps_save( $db, 'alice', $key, null, $body );
  $cases = array(
    'changed text field' => array_merge( $body, array( 'fields' => (object) ps_fields( array( 'goals' => 'other' ) ) ) ),
    'changed status'     => array_merge( $body, array( 'fields' => (object) ps_fields( array( 'status' => 'paid' ) ) ) ),
    'changed target'     => array_merge( $body, array( 'project_guid' => uuid() ) ),
    'changed owner'      => array_merge( $body, array( 'owner_id' => 3 ) ),
  );
  foreach ( $cases as $label => $c )
    assert_eq( 'KEY_CONFLICT', ps_save( $db, 'alice', $key, null, $c )['outcome'], $label );
  $ekey  = uuid();
  $ebody = ps_edit_body( $body['project_guid'], array( 'notes' => 'e' ) );
  $e     = ps_save( $db, 'alice', $ekey, $one['revision'], $ebody );
  assert_eq( 'SAVED', $e['outcome'] );
  $after = ps_state();
  assert_eq( 'KEY_CONFLICT', ps_save( $db, 'alice', $ekey, $e['revision'], $ebody )['outcome'], 'changed expected revision' );
  assert_eq( $after, ps_state(), 'state unchanged by the conflicts' );
}

function test_ps_stale_revision_is_refused_and_changes_nothing()
{
  ps_seed();
  $db  = ps_connect();
  $rev = ps_rev( 1 );
  $ok  = ps_save( $db, 'alice', uuid(), $rev, ps_edit_body( ps_ids()['P1'], array( 'notes' => 'first' ) ) );
  assert_eq( 'SAVED', $ok['outcome'] );
  $before = ps_state();
  assert_eq( 'STALE_REVISION', ps_save( $db, 'alice', uuid(), $rev, ps_edit_body( ps_ids()['P1'], array( 'notes' => 'second' ) ) )['outcome'], 'the old revision' );
  assert_eq( $before, ps_state(), 'state unchanged' );
  // Another person's change moves the revision too
  assert_eq( 'SAVED', ps_save( $db, 'dave', uuid(), $ok['revision'], ps_edit_body( ps_ids()['P1'], array( 'notes' => 'dave' ), 6 ) )['outcome'], 'dave edits' );
  assert_eq( 'STALE_REVISION', ps_save( $db, 'alice', uuid(), $ok['revision'], ps_edit_body( ps_ids()['P1'], array( 'notes' => 'alice again' ) ) )['outcome'], 'alice is behind dave' );
}

// ---------------------------------------------------------------------------------------------
// Authority, and missing versus refused
// ---------------------------------------------------------------------------------------------

function test_ps_authority_is_enforced_and_refusals_change_nothing()
{
  ps_seed();
  $db  = ps_connect();
  $ids = ps_ids();
  $cases = array(
    'carol creates for alice'        => array( 'carol', null, ps_create_body( uuid() ), 'NOT_PERMITTED' ),
    'carol edits alice\'s project'   => array( 'carol', ps_rev( 1 ), ps_edit_body( $ids['P1'], array( 'notes' => 'hijack' ), 3 ), 'NOT_PERMITTED' ),
    'carol edits as the owner 2'     => array( 'carol', ps_rev( 1 ), ps_edit_body( $ids['P1'], array( 'notes' => 'hijack' ), 2 ), 'NOT_PERMITTED' ),
    'alice edits carol\'s project'   => array( 'alice', ps_rev( 3 ), ps_edit_body( $ids['P3'], array( 'notes' => 'x' ), 3 ), 'NOT_PERMITTED' ),
    'dave edits P2 he is not on'     => array( 'dave', ps_rev( 2 ), ps_edit_body( $ids['P2'], array( 'notes' => 'x' ), 6 ), 'NOT_PERMITTED' ),
    'level 0 person creates'         => array( 'zero', null, ps_body( 'create', uuid(), 5, ps_fields() ), 'NOT_PERMITTED' ),
    'level 0 person edits'           => array( 'zero', ps_rev( 1 ), ps_edit_body( $ids['P1'], array( 'notes' => 'x' ), 5 ), 'NOT_PERMITTED' ),
    'owner_id names no person'       => array( 'alice', null, ps_body( 'create', uuid(), 99, ps_fields() ), 'NOT_PERMITTED' ),
    'edit names a person not linked' => array( 'alice', ps_rev( 1 ), ps_edit_body( $ids['P1'], array( 'notes' => 'x' ), 3 ), 'INVALID_PAYLOAD' ),
  );
  foreach ( $cases as $label => $c )
  {
    $before = ps_state();
    assert_eq( $c[3], ps_save( $db, $c[0], uuid(), $c[1], $c[2] )['outcome'], $label );
    assert_eq( $before, ps_state(), "$label: durable state unchanged" );
  }
  // The owner, a permitted person and an administrator may edit
  $a = ps_save( $db, 'alice', uuid(), ps_rev( 1 ), ps_edit_body( $ids['P1'], array( 'notes' => 'by owner' ) ) );
  assert_eq( 'SAVED', $a['outcome'], 'owner edits' );
  $d = ps_save( $db, 'dave', uuid(), $a['revision'], ps_edit_body( $ids['P1'], array( 'notes' => 'by dave' ), 6 ) );
  assert_eq( 'SAVED', $d['outcome'], 'a person linked to the project edits' );
  $m = ps_save( $db, 'admin', uuid(), $d['revision'], ps_edit_body( $ids['P1'], array( 'notes' => 'by admin' ), 2 ) );
  assert_eq( 'SAVED', $m['outcome'], 'admin edits another investigator\'s project' );
  assert_eq( 'by admin', ps_project( $ids['P1'] )['project']['notes'], 'the admin edit is stored' );
  assert_eq( array( array( 'personID' => 2 ), array( 'personID' => 6 ) ), ps_project( $ids['P1'] )['person'], 'no owner link changed by any edit' );
  // Create: the person themselves, and an administrator for another person
  assert_eq( 'SAVED', ps_save( $db, 'carol', uuid(), null, ps_body( 'create', uuid(), 3, ps_fields() ) )['outcome'], 'carol creates her own' );
  assert_eq( 'SAVED', ps_save( $db, 'admin', uuid(), null, ps_body( 'create', uuid(), 3, ps_fields() ) )['outcome'], 'admin creates for carol' );
  // Permission to create for another person also comes from an instrument permit, as new_project2 allows
  $f = ps_connect( 'fixture' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $f->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 6, 1 )' );
  assert_eq( 'SAVED', ps_save( $db, 'dave', uuid(), null, ps_body( 'create', uuid(), 3, ps_fields() ) )['outcome'], 'a person with an instrument permit creates for carol' );
}

function test_ps_missing_is_distinct_from_refused()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  $ids    = ps_ids();
  // Save: a missing project is NOT_FOUND whoever asks; an existing one the caller may not touch is NOT_PERMITTED
  assert_eq( 'NOT_FOUND', ps_save( $db, 'alice', uuid(), 1, ps_edit_body( uuid(), array( 'notes' => 'x' ) ) )['outcome'], 'edit of a missing project' );
  assert_eq( 'NOT_FOUND', ps_save( $db, 'carol', uuid(), 1, ps_edit_body( uuid(), array( 'notes' => 'x' ), 3 ) )['outcome'], 'and for a person with no rights anywhere' );
  assert_eq( 'NOT_PERMITTED', ps_save( $db, 'carol', uuid(), ps_rev( 1 ), ps_edit_body( $ids['P1'], array( 'notes' => 'x' ), 3 ) )['outcome'], 'an existing project the caller may not edit' );
  assert_eq( 'DUPLICATE_GUID', ps_save( $db, 'carol', uuid(), null, ps_body( 'create', strtoupper( $ids['P1'] ), 3, ps_fields() ) )['outcome'], 'create with an existing GUID, by case' );
  // The existing routines give the same split: 515 for a missing project, 201 for a refused one
  assert_eq( 515, (int) ps_call( $db, 'delete_project', 'alice', array( 999 ) )[0][0]['status'], 'delete of a missing project' );
  assert_eq( 201, (int) ps_call( $db, 'delete_project', 'carol', array( 1 ) )[0][0]['status'], 'delete of a project the caller may not touch' );
  assert_eq( $before, ps_state(), 'nothing changed' );
}

function test_ps_a_wrong_credential_and_an_unsupported_version_are_refused_before_any_work()
{
  ps_seed();
  $db = ps_connect();
  $p  = ps_people()['alice'];
  $sets = multi( $db, 'CALL save_project( ' . sql_literal( $db, $p[0] ) . ", 'wrong', 1, '" . uuid() . "', NULL, " . sql_literal( $db, ps_json( ps_create_body( uuid() ) ) ) . ' )' );
  assert_eq( 'NOT_PERMITTED', $sets[0][0]['outcome'], 'wrong credential' );
  $key  = uuid();
  $body = ps_create_body( uuid() );
  assert_eq( 'SAVED', ps_save( $db, 'alice', $key, null, $body )['outcome'] );
  $state = ps_state();
  foreach ( array( 0, 2, 99 ) as $v )
    assert_eq( 'INCOMPATIBLE_CONTRACT', ps_save( $db, 'alice', $key, null, $body, $v )['outcome'], "version $v" );
  assert_eq( 'INCOMPATIBLE_CONTRACT', ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ), 2 )['outcome'], 'version 2 on a new key' );
  assert_eq( $state, ps_state(), 'no mutation and no replay by an unsupported version' );
  $caps = ps_call( $db, 'project_save_capabilities', 'alice', array() )[0];
  assert_eq( array( array( 'OK', 'save_project', 1 ), array( 'OK', 'save_project_in_import', 1 ) ),
             array_map( function ( $r ) { return array( $r['outcome'], $r['operation'], (int) $r['contract_version'] ); }, $caps ), 'supported pairs' );
  $bad = multi( $db, 'CALL project_save_capabilities( ' . sql_literal( $db, $p[0] ) . ", 'wrong' )" );
  assert_eq( 'NOT_PERMITTED', $bad[0][0]['outcome'], 'capabilities refuse a bad credential' );
}

// ---------------------------------------------------------------------------------------------
// Delete
// ---------------------------------------------------------------------------------------------

function test_ps_delete_refuses_a_project_that_experiments_reference()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  assert_eq( 563, (int) ps_call( $db, 'delete_project', 'alice', array( 2 ) )[0][0]['status'], 'PROJECT_IN_USE' );
  assert_eq( $before, ps_state(), 'a refused delete changed nothing, and the experiment keeps its project' );
  assert_eq( 563, (int) ps_call( $db, 'delete_project', 'admin', array( 2 ) )[0][0]['status'], 'an administrator is refused too' );
  // Once the experiment no longer references it, the delete goes through
  $f = ps_connect( 'fixture' );
  $f->query( 'UPDATE experiment SET projectID = NULL WHERE experimentID = 1' );
  assert_eq( 0, (int) ps_call( $db, 'delete_project', 'alice', array( 2 ) )[0][0]['status'], 'delete after the link is gone' );
  assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM project WHERE projectID = 2' ), 'project gone' );
  assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM projectPerson WHERE projectID = 2' ), 'owner link gone' );
  assert_eq( 2, ps_count( 'SELECT COUNT(*) FROM experiment' ), 'experiments kept' );
  // A project nobody uses is deleted with every person link
  assert_eq( 0, (int) ps_call( $db, 'delete_project', 'dave', array( 1 ) )[0][0]['status'], 'a linked person deletes P1' );
  assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM projectPerson WHERE projectID = 1' ), 'both links gone' );
  assert_eq( 1, ps_count( 'SELECT COUNT(*) FROM project' ), 'only P3 remains' );
}

// A delete that finds the project gone after the permission check answers OK, as the base procedure did
function test_ps_a_delete_whose_project_is_deleted_meanwhile_answers_ok()
{
  ps_seed();
  $a = ps_connect();
  $b = ps_connect( 'fixture' );
  $b->query( 'START TRANSACTION' );
  $b->query( 'DELETE FROM projectPerson WHERE projectID = 1' );
  $b->query( 'DELETE FROM project WHERE projectID = 1' );
  $p = ps_people()['alice'];
  ps_async( $a, "CALL delete_project('{$p[0]}', '{$p[1]}', 1)" );
  $root = connect( 'root' );
  for ( $i = 0, $n = 0; $i < 100 && $n < 1; $i++ )
  {
    usleep( 100000 );
    $n = (int) q1( $root, 'SELECT COUNT(*) FROM information_schema.INNODB_LOCK_WAITS' );
  }
  $root->close();
  assert_true( $n >= 1, 'the delete waits for the uncommitted delete' );
  $b->query( 'COMMIT' );
  assert_eq( 0, (int) ps_reap( $a )[0]['status'], 'the project is already gone' );
}

function test_ps_delete_and_save_do_not_deadlock_and_leave_one_consistent_result()
{
  ps_without_claim_trigger( function () {
    $ids = ps_ids();
    for ( $round = 0; $round < 8; $round++ )
    {
      ps_seed();
      $a = ps_connect();
      $b = ps_connect();
      ps_async( $a, ps_save_sql( $a, 'alice', uuid(), ps_rev( 1 ), ps_edit_body( $ids['P1'], array( 'notes' => "r$round" ) ) ) );
      $p = ps_people()['alice'];
      ps_async( $b, 'CALL delete_project(' . implode( ', ', array_map( function ( $v ) use ( $b ) { return sql_literal( $b, $v ); }, array( $p[0], $p[1], 1 ) ) ) . ')' );
      $ra = ps_reap( $a )[0];
      $rb = ps_reap( $b )[0];
      assert_true( in_array( $ra['outcome'], array( 'SAVED', 'NOT_FOUND' ) ), "round $round: save outcome {$ra['outcome']}" );
      assert_eq( 0, (int) $rb['status'], "round $round: the delete completes" );
      assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM project WHERE projectID = 1' ), "round $round: project gone" );
      assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM projectPerson WHERE projectID = 1' ), "round $round: links gone" );
    }
  } );
}

// A delete and an experiment that links the project at the same time: either the experiment is
// linked and the delete is refused, or the delete wins and the link is refused. Never a silent unlink.
function test_ps_delete_and_a_concurrent_experiment_link_never_unlink_silently()
{
  for ( $round = 0; $round < 8; $round++ )
  {
    ps_seed();
    $a = ps_connect();
    $f = ps_connect( 'fixture' );
    $p = ps_people()['alice'];
    ps_async( $a, 'CALL delete_project(' . implode( ', ', array_map( function ( $v ) use ( $a ) { return sql_literal( $a, $v ); }, array( $p[0], $p[1], 1 ) ) ) . ')' );
    $linked = true;
    try
    {
      $f->query( 'UPDATE experiment SET projectID = 1 WHERE experimentID = 2' );
    }
    catch ( mysqli_sql_exception $e )
    {
      $linked = false;
    }
    $r = ps_reap( $a )[0];
    $linkedNow = ps_count( 'SELECT COUNT(*) FROM experiment WHERE experimentID = 2 AND projectID = 1' );
    $exists    = ps_count( 'SELECT COUNT(*) FROM project WHERE projectID = 1' );
    if ( $linked )
      assert_eq( array( 563, 1, 1 ), array( (int) $r['status'], $linkedNow, $exists ), "round $round: linked first, delete refused" );
    else
      assert_eq( array( 0, 0, 0 ), array( (int) $r['status'], $linkedNow, $exists ), "round $round: delete first, link refused" );
    assert_eq( 1, ps_count( 'SELECT COUNT(*) FROM experiment WHERE projectID = 2 AND experimentID = 1' ), "round $round: the other experiment keeps its project" );
  }
}

// ---------------------------------------------------------------------------------------------
// Failure at every write boundary leaves the previous aggregate
// ---------------------------------------------------------------------------------------------

function test_ps_failure_at_each_write_leaves_the_previous_state()
{
  $ids    = ps_ids();
  $create = array( array( 'operationRecord', 1 ), array( 'project', 1 ), array( 'projectPerson', 1 ), array( 'project', 2 ), array( 'operationRecord', 2 ) );
  $edit   = array( array( 'operationRecord', 1 ), array( 'project', 1 ), array( 'operationRecord', 2 ) );
  foreach ( array( 'create' => $create, 'edit' => $edit ) as $mode => $points )
    foreach ( $points as $pt )
    {
      list( $tbl, $n ) = $pt;
      ps_seed();
      $db   = ps_connect();
      $rev  = ps_rev( 1 );
      $body = $mode === 'create' ? ps_create_body( uuid() ) : ps_edit_body( $ids['P1'], array( 'goals' => 'replaced', 'status' => 'paid' ) );
      $before = ps_state();
      ps_arm( $tbl, $n );
      $row = ps_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body );
      assert_eq( 'WRITE_FAILED', $row['outcome'], "$mode failing write $n on $tbl: outcome" );
      assert_eq( null, $row['project_id'], "$mode $tbl#$n no identity" );
      assert_eq( $before, ps_state(), "$mode $tbl#$n: the complete previous aggregate, no revision, no operation record" );
      assert_true( count( ps_obs( "tbl = '$tbl'" ) ) >= $n, "$mode $tbl#$n: the observation log shows the writes that happened" );
      assert_eq( 0, (int) q1( $db, 'SELECT @@in_transaction' ), "$mode $tbl#$n: no transaction left open" );
      ps_disarm();
      assert_eq( 'SAVED', ps_save( $db, 'alice', uuid(), $mode === 'create' ? null : $rev, $body )['outcome'], "$mode $tbl#$n: a clean retry saves" );
    }
}

function test_ps_an_observer_sees_only_complete_states_during_the_save()
{
  ps_seed();
  $db     = ps_connect();
  $obs    = ps_connect( 'reader' );
  $guid   = uuid();
  $before = ps_state();
  ps_arm( 'projectPerson', 1, 'sleep', 3 );
  ps_async( $db, ps_save_sql( $db, 'alice', uuid(), null, ps_create_body( $guid ) ) );
  // The observation table is MyISAM and locked by the open statement, so wait on the sleeping session instead
  $deadline = microtime( true ) + 10;
  $asleep   = 0;
  while ( microtime( true ) < $deadline && $asleep < 1 )
  {
    usleep( 100000 );
    $root   = ps_connect( 'root' );
    $asleep = (int) q1( $root, "SELECT COUNT(*) FROM information_schema.processlist WHERE state = 'User sleep'" );
    $root->close();
  }
  assert_true( $asleep >= 1, 'the save is asleep inside its owner link write' );
  assert_eq( $before, ps_state( $obs ), 'during the open transaction the observer sees the previous state only' );
  assert_eq( 'SAVED', ps_reap( $db )[0]['outcome'], 'save finishes' );
  ps_disarm();
  assert_eq( 1, count( ps_project( $guid )['person'] ), 'the committed state is complete' );
}

// ---------------------------------------------------------------------------------------------
// Races
// ---------------------------------------------------------------------------------------------

function test_ps_concurrent_identical_requests_commit_once()
{
  ps_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      ps_seed();
      $a   = ps_connect();
      $b   = ps_connect();
      $sql = ps_save_sql( $a, 'alice', uuid(), null, ps_create_body( uuid() ) );
      ps_async( $a, $sql );
      ps_async( $b, $sql );
      $ra = ps_reap( $a )[0];
      $rb = ps_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'REPLAYED', 'SAVED' ), $o, "round $round outcomes" );
      assert_eq( array( $ra['project_id'], $ra['project_guid'], $ra['revision'] ), array( $rb['project_id'], $rb['project_guid'], $rb['revision'] ), "round $round same identity and revision" );
      assert_eq( 4, ps_count( 'SELECT COUNT(*) FROM project' ), "round $round one new project" );
      assert_eq( 1, ps_count( 'SELECT COUNT(*) FROM operationRecord' ), "round $round one record" );
    }
  } );
}

function test_ps_racing_edits_from_one_revision_commit_one()
{
  ps_without_claim_trigger( function () {
    for ( $round = 0; $round < 5; $round++ )
    {
      ps_seed();
      $g   = ps_ids()['P1'];
      $rev = ps_rev( 1 );
      $a   = ps_connect();
      $b   = ps_connect();
      ps_async( $a, ps_save_sql( $a, 'alice', uuid(), $rev, ps_edit_body( $g, array( 'goals' => 'from A' ) ) ) );
      ps_async( $b, ps_save_sql( $b, 'alice', uuid(), $rev, ps_edit_body( $g, array( 'notes' => 'from B' ) ) ) );
      $ra = ps_reap( $a )[0];
      $rb = ps_reap( $b )[0];
      $o  = array( $ra['outcome'], $rb['outcome'] );
      sort( $o );
      assert_eq( array( 'SAVED', 'STALE_REVISION' ), $o, "round $round exactly one commits" );
      $s = ps_project( $g )['project'];
      if ( $ra['outcome'] === 'SAVED' )
        assert_eq( array( 'from A', 'n1' ), array( $s['goals'], $s['notes'] ), 'winner A only' );
      else
        assert_eq( array( 'g1', 'from B' ), array( $s['goals'], $s['notes'] ), 'winner B only' );
      $win = $ra['outcome'] === 'SAVED' ? $ra : $rb;
      assert_eq( (int) $win['revision'], (int) $s['rowVersion'], 'winner revision is stored' );
    }
  } );
}

// A copy of the SQL with the project lock removed must lose an update: the racing test above can fail.
function test_ps_negative_control_without_the_project_lock_both_racing_edits_commit()
{
  $src = cfg( 'sqldir' );
  $tmp = sys_get_temp_dir() . '/us3_ps_nolock_' . getmypid();
  mkdir( $tmp );
  foreach ( array_merge( glob( "$src/*.sql" ), glob( "$src/*.tsv" ) ) as $f )
    copy( $f, "$tmp/" . basename( $f ) );
  $sql    = file_get_contents( "$tmp/us3_project_save_procs.sql" );
  $needle = "FROM   project WHERE projectID = l_project_id AND projectGUID = l_project_guid FOR UPDATE;";
  assert_true( strpos( $sql, $needle ) !== false, 'the lock statement is where the control expects it' );
  file_put_contents( "$tmp/us3_project_save_procs.sql", str_replace( $needle, "FROM   project WHERE projectID = l_project_id AND projectGUID = l_project_guid;", $sql ) );

  $name = cfg( 'db' ) . '_psnl';
  load_instance( $name, null, $tmp );
  $root = connect( 'root' );
  $root->select_db( $name );
  ps_insert_people( $root );
  $ids = ps_ids();
  $root->query( "INSERT INTO project ( projectID, projectGUID, description ) VALUES ( 1, '{$ids['P1']}', 'P1' )" );
  $root->query( 'INSERT INTO projectPerson ( projectID, personID ) VALUES ( 1, 2 )' );
  $both = 0;
  for ( $round = 0; $round < 10 && $both === 0; $round++ )
  {
    $rev = (int) q1( $root, 'SELECT rowVersion FROM project WHERE projectID = 1' );
    $a   = ps_connect( 'root', $name );
    $b   = ps_connect( 'root', $name );
    ps_async( $a, ps_save_sql( $a, 'alice', uuid(), $rev, ps_edit_body( $ids['P1'], array( 'goals' => "A$round" ) ) ) );
    ps_async( $b, ps_save_sql( $b, 'alice', uuid(), $rev, ps_edit_body( $ids['P1'], array( 'notes' => 'B' ) ) ) );
    $o = array( ps_reap( $a )[0]['outcome'], ps_reap( $b )[0]['outcome'] );
    if ( $o === array( 'SAVED', 'SAVED' ) )
      $both++;
  }
  $root->query( "DROP DATABASE `$name`" );
  foreach ( glob( "$tmp/*" ) as $f )
    unlink( $f );
  rmdir( $tmp );
  assert_true( $both > 0, 'without the lock both edits from one revision committed in some round (lost update)' );
}

// ---------------------------------------------------------------------------------------------
// Grants
// ---------------------------------------------------------------------------------------------

function test_ps_the_execute_only_account_saves_and_cannot_write_directly()
{
  ps_seed();
  $db = ps_connect();
  $g  = uuid();
  $c  = ps_save( $db, 'alice', uuid(), null, ps_create_body( $g ) );
  assert_eq( 'SAVED', $c['outcome'], 'create under the allowlist' );
  assert_eq( 'SAVED', ps_save( $db, 'alice', uuid(), $c['revision'], ps_edit_body( $g, array( 'notes' => 'ok' ) ) )['outcome'], 'edit under the allowlist' );

  $before = ps_state();
  foreach ( array( 'INSERT INTO project ( projectGUID ) VALUES ( UUID() )', 'UPDATE project SET goals = \'x\'', 'DELETE FROM project',
                   'INSERT INTO projectPerson ( projectID, personID ) VALUES ( 3, 2 )', 'UPDATE projectPerson SET personID = 2',
                   'DELETE FROM projectPerson', 'UPDATE experiment SET projectID = NULL', 'DELETE FROM operationRecord' ) as $stmt )
    assert_eq( 1142, ps_error_code( function () use ( $db, $stmt ) { $db->query( $stmt ); } ), "direct write refused: $stmt" );
  $legacy = array( 'new_project2' => array( uuid(), 'g', 'm', 'p', 'e', 'b', 's', 'q', 'd', 'n', 'x', 'submitted', 2 ),
                   'update_project2' => array( 1, ps_ids()['P1'], 'g', 'm', 'p', 'e', 'b', 's', 'q', 'd', 'n', 'x', 'submitted' ),
                   'new_project' => array( uuid(), 'g', 'm', 'p', 'e', 'b', 's', 'q', 'n', 'x', 'submitted', 2 ) );
  foreach ( $legacy as $proc => $args )
    assert_eq( 1370, ps_error_code( function () use ( $db, $proc, $args ) { ps_call( $db, $proc, 'alice', $args ); } ), "$proc is refused (routine permission denied)" );
  assert_eq( 1370, ps_error_code( function () use ( $db ) {
    ps_call( $db, 'project_save_core', 'alice', array( 'standalone', 1, uuid(), null, ps_json( ps_create_body( uuid() ) ) ) ); } ), 'the shared body is not callable' );
  assert_eq( $before, ps_state(), 'refused calls changed nothing' );
  assert_eq( 563, (int) ps_call( $db, 'delete_project', 'alice', array( 2 ) )[0][0]['status'], 'the allowlisted delete refuses a project in use' );
  $legacyDb = ps_connect( 'legacy' );
  $sets = ps_call( $legacyDb, 'update_project2', 'alice', $legacy['update_project2'] );
  assert_eq( 0, (int) $sets[0][0]['status'], 'the legacy account can still call the mutators' );
}

// ---------------------------------------------------------------------------------------------
// Transaction mode and attribution
// ---------------------------------------------------------------------------------------------

function test_ps_the_standalone_entry_refuses_an_active_transaction()
{
  ps_seed();
  $db = ps_connect();
  $db->query( 'START TRANSACTION' );
  assert_eq( 563, (int) ps_call( $db, 'delete_project', 'alice', array( 2 ) )[0][0]['status'], 'a statement in the caller\'s transaction' );
  $row = ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ) );
  assert_eq( 'TRANSACTION_ACTIVE', $row['outcome'], 'standalone refused before any write' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction was not ended' );
  $db->query( 'ROLLBACK' );
  assert_eq( 0, ps_count( 'SELECT COUNT(*) FROM operationRecord' ), 'no operation record' );
  $row = ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ), 1, 'save_project_in_import' );
  assert_eq( 'TRANSACTION_REQUIRED', $row['outcome'], 'import refused without a transaction' );
  assert_eq( 3, ps_count( 'SELECT COUNT(*) FROM project' ), 'still the three seed projects' );
  $db->query( 'SET autocommit = 0' );
  assert_eq( 'SAVED', ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ) )['outcome'], 'autocommit off, no active transaction' );
  $db->query( 'SET autocommit = 1' );
  assert_eq( 4, ps_count( 'SELECT COUNT(*) FROM project' ), 'and it committed' );
}

function test_ps_an_import_save_rolls_back_with_its_parent()
{
  ps_seed();
  $db     = ps_connect();
  $before = ps_state();
  $db->query( 'SET @US3_COORDINATED = 1' );
  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) ps_call( $db, 'delete_project', 'carol', array( 3 ) )[0][0]['status'], 'an unrelated write in the outer action' );
  $row = ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ), 1, 'save_project_in_import' );
  assert_eq( 'SAVED', $row['outcome'], 'the import entry saves' );
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'it left the transaction open' );
  assert_eq( $before, ps_state(), 'nothing is visible before the outer commit' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ps_state(), 'the project, link, record and the unrelated write are all gone' );

  $db->query( 'START TRANSACTION' );
  assert_eq( 0, (int) ps_call( $db, 'delete_project', 'carol', array( 3 ) )[0][0]['status'], 'unrelated write again' );
  ps_arm( 'projectPerson', 1 );
  $fail = ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ), 1, 'save_project_in_import' );
  assert_eq( 'WRITE_FAILED', $fail['outcome'], 'child failure' );
  ps_disarm();
  assert_eq( 1, (int) q1( $db, 'SELECT @@in_transaction' ), 'the caller\'s transaction is still open' );
  $db->query( 'ROLLBACK' );
  assert_eq( $before, ps_state(), 'the outer rollback removes everything' );

  $db->query( 'START TRANSACTION' );
  $ok = ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ), 1, 'save_project_in_import' );
  assert_eq( 'SAVED', $ok['outcome'] );
  $db->query( 'COMMIT' );
  assert_eq( 4, ps_count( 'SELECT COUNT(*) FROM project' ), 'committed by the caller' );
}

function test_ps_every_write_is_attributed_to_the_verified_person()
{
  ps_seed();
  $db   = ps_connect();
  $conn = (int) q1( $db, 'SELECT CONNECTION_ID()' );
  $expected = array( array( 'operationRecord', 'I', 'claim' ), array( 'project', 'I', 'create_root' ), array( 'projectPerson', 'I', 'link_owner' ),
                     array( 'project', 'U', 'touch_root' ), array( 'operationRecord', 'U', 'record' ) );
  $seq   = function () { $r = ps_obs(); return $r ? (int) end( $r )['seq'] : 0; };
  $check = function ( $label, $actor, $from ) use ( $conn, $expected ) {
    $rows = ps_obs( "seq > $from" );
    assert_eq( $expected, array_map( function ( $r ) { return array( $r['tbl'], $r['op'], $r['stage'] ); }, $rows ), "$label: the write set is exactly the expected one" );
    foreach ( $rows as $r )
    {
      assert_eq( $actor, (int) $r['actor'], "$label: {$r['tbl']} {$r['op']} carries the verified person" );
      assert_eq( $conn, (int) $r['conn_id'], "$label: the connection" );
      assert_eq( 'us3t_ps_app', $r['sql_login'], "$label: the SQL login is distinct from the person" );
    }
  };
  $db->query( 'SET @US3_ACTING_ID = 3' );
  $from = $seq();
  $a    = ps_save( $db, 'alice', uuid(), null, ps_create_body( uuid() ) );
  assert_eq( 'SAVED', $a['outcome'] );
  $check( 'alice', 2, $from );

  $db->query( 'SET @US3_ACTING_ID = 2' );
  $from = $seq();
  $c    = ps_save( $db, 'carol', uuid(), null, ps_body( 'create', uuid(), 3, ps_fields() ) );
  assert_eq( 'SAVED', $c['outcome'], 'carol saves her own' );
  $check( 'carol', 3, $from );
  $reader = ps_connect( 'reader' );
  assert_eq( array( 2, 3 ), array( (int) q1( $reader, "SELECT rowUpdatedBy FROM project WHERE projectID = {$a['project_id']}" ),
                                   (int) q1( $reader, "SELECT rowUpdatedBy FROM project WHERE projectID = {$c['project_id']}" ) ), 'stored attribution follows the verified person' );
  assert_eq( null, $db->query( 'SELECT @s1_verified_actor' )->fetch_row()[0], 'the mirror is cleared on exit' );
}

// ---------------------------------------------------------------------------------------------
// Invalid requests and the values the columns accept
// ---------------------------------------------------------------------------------------------

function test_ps_invalid_requests_are_refused_without_a_write()
{
  ps_seed();
  $db  = ps_connect();
  $ids = ps_ids();
  $rev = ps_rev( 1 );
  $mut = function ( $base, $fn ) { $b = $base; $fn( $b ); return $b; };
  $create = ps_create_body( uuid() );
  $edit   = ps_edit_body( $ids['P1'], array( 'notes' => 'n' ) );
  $raw    = function ( $body, $from, $to ) { return str_replace( $from, $to, ps_json( $body ) ); };
  $fl     = function ( $over ) { return (object) ps_fields( $over ); };
  $bad = array(
    'unknown top-level member'  => array( null, $mut( $create, function ( &$b ) { $b['extra'] = 1; } ) ),
    'missing member'            => array( null, $mut( $create, function ( &$b ) { unset( $b['fields'] ); } ) ),
    'unknown field'             => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'colour' => 'red' ) ); } ) ),
    'repeated field'            => array( null, $raw( $create, '"status":"submitted"', '"status":"submitted","status":"paid"' ) ),
    'create omits a field'      => array( null, $mut( $create, function ( &$b ) { $b['fields'] = (object) array( 'description' => 'x' ); } ) ),
    'text as number'            => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'goals' => 5 ) ); } ) ),
    'text as null'              => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'notes' => null ) ); } ) ),
    'purity beyond the column'  => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'purity' => '12345678901' ) ); } ) ),
    'text beyond the column'    => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'goals' => str_repeat( 'x', 65536 ) ) ); } ) ),
    'status not in the enum'    => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'status' => 'done' ) ); } ) ),
    'status in another case'    => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'status' => 'Paid' ) ); } ) ),
    'status as number'          => array( null, $mut( $create, function ( &$b ) use ( $fl ) { $b['fields'] = $fl( array( 'status' => 1 ) ); } ) ),
    'bad intent'                => array( null, $mut( $create, function ( &$b ) { $b['intent'] = 'update'; } ) ),
    'bad GUID'                  => array( null, $mut( $create, function ( &$b ) { $b['project_guid'] = 'not-a-guid'; } ) ),
    'owner as text'             => array( null, $mut( $create, function ( &$b ) { $b['owner_id'] = '2'; } ) ),
    'owner zero'                => array( null, $mut( $create, function ( &$b ) { $b['owner_id'] = 0; } ) ),
    'not JSON'                  => array( null, '{"intent":' ),
    'JSON array'                => array( null, '[]' ),
    'create with a revision'    => array( 5, $create ),
    'edit without a revision'   => array( null, $edit ),
    'edit that changes nothing' => array( $rev, ps_edit_body( $ids['P1'], array() ) ),
    'edit names another owner'  => array( $rev, ps_edit_body( $ids['P1'], array( 'notes' => 'x' ), 3 ) ),
  );
  foreach ( $bad as $label => $c )
  {
    $before = ps_state();
    assert_eq( 'INVALID_PAYLOAD', ps_save( $db, 'alice', uuid(), $c[0], $c[1] )['outcome'], $label );
    assert_eq( $before, ps_state(), "$label: durable state unchanged" );
  }
  assert_eq( 'INVALID_PAYLOAD', ps_save( $db, 'alice', 'not-a-key', null, $create )['outcome'], 'bad request key' );

  $typed = array(
    'duplicate GUID on create' => array( null, ps_create_body( $ids['P1'] ), 'DUPLICATE_GUID' ),
    'edit of a missing project' => array( $rev, ps_edit_body( uuid(), array( 'notes' => 'x' ) ), 'NOT_FOUND' ),
    'stale revision'           => array( $rev - 1, ps_edit_body( $ids['P1'], array( 'notes' => 'x' ) ), 'STALE_REVISION' ),
  );
  foreach ( $typed as $label => $c )
  {
    $before = ps_state();
    assert_eq( $c[2], ps_save( $db, 'alice', uuid(), $c[0], $c[1] )['outcome'], $label );
    assert_eq( $before, ps_state(), "$label: durable state unchanged" );
  }
}

function test_ps_values_the_columns_accept_are_accepted()
{
  ps_seed();
  $db   = ps_connect();
  $long = str_repeat( 'x', 65535 );
  $cases = array(
    'empty text everywhere'  => array( 'goals' => '', 'molecules' => '', 'purity' => '', 'expense' => '', 'buffer_components' => '', 'salt_information' => '',
                                       'auc_questions' => '', 'exp_design' => '', 'notes' => '', 'description' => '' ),
    'text at the column size' => array( 'goals' => $long ),
    'purity at ten characters' => array( 'purity' => '1234567890' ),
    'multi-line text'         => array( 'notes' => "line1\nline2\r\n\ttabbed \"quoted\" 'single' \\ back" ),
    'leading and trailing space' => array( 'description' => '  padded  ' ),
    'a trailing legacy marker' => array( 'description' => 'Tris  [M]' ),
  );
  foreach ( array( 'submitted', 'designed', 'scheduled', 'uploaded', 'anlyzed', 'invoiced', 'paid', 'other' ) as $st )
    $cases[ "status $st" ] = array( 'status' => $st );
  $map = array( 'goals' => 'goals', 'molecules' => 'molecules', 'purity' => 'purity', 'expense' => 'expense', 'buffer_components' => 'bufferComponents',
                'salt_information' => 'saltInformation', 'auc_questions' => 'AUC_questions', 'exp_design' => 'expDesign', 'notes' => 'notes',
                'description' => 'description', 'status' => 'status' );
  foreach ( $cases as $label => $over )
  {
    $g = uuid();
    $r = ps_save( $db, 'alice', uuid(), null, ps_body( 'create', $g, 2, ps_fields( $over ) ) );
    assert_eq( 'SAVED', $r['outcome'], $label );
    $p = ps_project( $g )['project'];
    foreach ( $over as $k => $v )
      assert_eq( $v, $p[ $map[ $k ] ], "$label stored $k" );
  }
}

function test_ps_an_edit_keeps_columns_that_are_null_in_a_legacy_row()
{
  ps_seed();
  $root = ps_connect( 'root' );
  $root->query( 'UPDATE project SET expDesign = NULL, notes = NULL WHERE projectID = 3' );
  $db  = ps_connect();
  $row = ps_save( $db, 'carol', uuid(), ps_rev( 3 ), ps_edit_body( ps_ids()['P3'], array( 'description' => 'Renamed' ), 3 ) );
  assert_eq( 'SAVED', $row['outcome'], 'outcome' );
  $p = ps_project( ps_ids()['P3'] )['project'];
  assert_eq( array( null, null, 'Renamed' ), array( $p['expDesign'], $p['notes'], $p['description'] ), 'untouched NULL columns stay NULL' );
}

// ---------------------------------------------------------------------------------------------
// Create owner: the same decision as new_project2
// ---------------------------------------------------------------------------------------------

function test_ps_create_owner_decision_equals_new_project2()
{
  ps_seed();
  $db     = ps_connect();
  $legacy = ps_connect( 'legacy' );
  $f      = ps_connect( 'fixture' );
  $f->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  $f->query( 'INSERT INTO permits ( personID, instrumentID ) VALUES ( 6, 1 )' );
  list( $n, $accepted ) = compare_create_decisions( array( 'alice', 'carol', 'admin', 'dave', 'zero' ), array( 2, 3, 4, 99 ),
    function ( $who, $owner ) use ( $legacy ) {
      return (int) ps_call( $legacy, 'new_project2', $who, array( uuid(), 'g', 'm', 'p', 'e', 'b', 's', 'q', 'd', 'n', 'Legacy', 'submitted', $owner ) )[0][0]['status'];
    },
    function ( $who, $owner ) use ( $db ) {
      return ps_save( $db, $who, uuid(), null, ps_body( 'create', uuid(), $owner, ps_fields() ) )['outcome'];
    } );
  assert_eq( 20, $n, 'the whole matrix ran' );
  // alice and carol only for themselves, admin and the permitted operator for each of the three people
  assert_eq( 8, $accepted, 'owner, administrator and operator with a permit' );
}

// ---------------------------------------------------------------------------------------------
// Revision read: the value save_project expects, with the access of get_project_info
// ---------------------------------------------------------------------------------------------

function ps_revision_read( $db, $who, $id, $password = null )
{
  $p = ps_people()[ $who ];
  return multi( $db, 'CALL get_project_revision( ' . sql_literal( $db, $p[0] ) . ', ' . sql_literal( $db, $password ?? $p[1] ) . ", $id )" )[0][0];
}

function test_ps_get_project_revision_follows_get_project_info_access()
{
  ps_seed();
  $db     = ps_connect();
  $legacy = ps_connect( 'legacy' );
  $n      = 0;
  // P1 is alice's and dave's, P2 alice's, P3 carol's
  foreach ( array( 'alice', 'carol', 'admin', 'dave', 'zero' ) as $who )
    foreach ( array( 1, 2, 3 ) as $id )
    {
      $sets = ps_call( $legacy, 'get_project_info', $who, array( $id ) );
      $info = (int) $sets[0][0]['status'] === 0 && count( $sets ) > 1 ? 0 : 1;
      $row  = ps_revision_read( $db, $who, $id );
      assert_eq( $info === 0 ? 'OK' : 'NOT_PERMITTED', $row['outcome'], "$who reads project $id as get_project_info allows" );
      assert_eq( $info === 0 ? ps_rev( $id ) : null, $row['revision'] === null ? null : (int) $row['revision'], "$who reads project $id: the stored revision only when allowed" );
      $n++;
    }
  assert_eq( 15, $n, 'the whole matrix ran' );
  assert_eq( 'NOT_FOUND', ps_revision_read( $db, 'alice', 99 )['outcome'], 'no such project' );
  assert_eq( 'NOT_PERMITTED', ps_revision_read( $db, 'alice', 1, 'wrong' )['outcome'], 'bad credential' );
  assert_eq( 'NOT_PERMITTED', ps_revision_read( $db, 'alice', 99, 'wrong' )['outcome'], 'bad credential on a missing project' );
}

function test_ps_the_revision_read_is_the_revision_the_next_edit_expects()
{
  ps_seed();
  $db   = ps_connect();
  $ids  = ps_ids();
  $rev  = (int) ps_revision_read( $db, 'alice', 1 )['revision'];
  $edit = ps_save( $db, 'alice', uuid(), $rev, ps_edit_body( $ids['P1'], array( 'notes' => 'first' ) ) );
  assert_eq( 'SAVED', $edit['outcome'], 'an edit at the read revision' );
  assert_eq( (int) $edit['revision'], (int) ps_revision_read( $db, 'alice', 1 )['revision'], 'the read after the save equals the save result' );
  assert_eq( 'STALE_REVISION', ps_save( $db, 'alice', uuid(), $rev, ps_edit_body( $ids['P1'], array( 'notes' => 'second' ) ) )['outcome'], 'the earlier revision is stale' );
  $again = (int) ps_revision_read( $db, 'alice', 1 )['revision'];
  assert_eq( 'SAVED', ps_save( $db, 'alice', uuid(), $again, ps_edit_body( $ids['P1'], array( 'notes' => 'second' ) ) )['outcome'], 'an edit at the re-read revision' );
}
