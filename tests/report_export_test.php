<?php
// Reporting and export: one rule for who reads an ordinary report in the web pages, a delete that
// is audited and refused for a bound run, the actor binding of the report writers, and the export check.
// Builds on the account fixture (accounts 101..108: level 0,1,2,3,4,5,9,0) and import_fixture() of access_test.php
// (experiments 9401..9403, permit of 103 on instrument 9501) and adds 109 (level 2, outsider) and 110 (level 2,
// owner of the second report). Each test names the 4.2 behavior it differs from.

function s5_root()
{
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  return $root;
}

// Report 9701 (experiment 9401, owner 103) with a triple 9711, a combination 9712 and documents 9721, 9722;
// report 9702 (experiment 9402, owner 110) with a triple 9713 and a document 9723; 9729 has no link.
// Collaboration grants: 103 granted 102 (level 1), 108 (level 0), 109 (level 2) and 107 (level 9).
function s5_fixture()
{
  access_reset();
  import_fixture();
  $root = s5_root();
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  foreach ( array( 'documentLink', 'reportDocument', 'reportTriple', 'reportPerson', 'report', 'access_run_import' ) as $t )
    $root->query( "DELETE FROM $t" );
  $root->query( 'DELETE FROM people WHERE personID IN ( 109, 110 )' );
  foreach ( array( 109, 110 ) as $id )
    make_person( $root, $id, 2 );
  $root->query( "INSERT INTO report ( reportID, reportGUID, experimentID, runID, title ) VALUES
                 ( 9701, '" . uuid() . "', 9401, 'run9401', 't1' ), ( 9702, '" . uuid() . "', 9402, 'run9402', 't2' )" );
  $root->query( 'INSERT INTO reportPerson ( reportID, personID ) VALUES ( 9701, 103 ), ( 9702, 110 )' );
  $root->query( "INSERT INTO reportTriple ( reportTripleID, reportTripleGUID, reportID, triple ) VALUES
                 ( 9711, '" . uuid() . "', 9701, '1/A/280' ), ( 9712, '" . uuid() . "', 9701, '0/Z/9999' ),
                 ( 9713, '" . uuid() . "', 9702, '1/A/280' )" );
  foreach ( array( 9721, 9722, 9723, 9729 ) as $d )
    $root->query( "INSERT INTO reportDocument ( reportDocumentID, reportDocumentGUID, editedDataID, label, filename, contents )
                   VALUES ( $d, '" . uuid() . "', 1, '2DSA:report:html', 'f$d', 'secret$d' )" );
  $root->query( 'INSERT INTO documentLink ( reportTripleID, reportDocumentID ) VALUES ( 9711, 9721 ), ( 9712, 9722 ), ( 9713, 9723 )' );
  $root->query( 'INSERT INTO permits ( personID, collaboratorID ) VALUES ( 103, 102 ), ( 103, 108 ), ( 103, 109 ), ( 103, 107 )' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  $root->close();
}

function s5_ok( $proc, $actor, $id )
{
  return astatus( $proc, $actor, array( $id ) ) === 0;
}

// Who passes for a report, one of its triples, a combination and a document
function s5_readers( $report, $triple, $combo, $doc )
{
  $out = array();
  foreach ( array( 101, 102, 103, 104, 105, 106, 107, 108, 109, 110 ) as $who )
  {
    $a = array( s5_ok( 'report_read_authorize', $who, $report ), s5_ok( 'report_read_authorize_triple', $who, $triple ),
                s5_ok( 'report_read_authorize_triple', $who, $combo ), s5_ok( 'report_read_authorize_document', $who, $doc ) );
    assert_true( count( array_unique( $a ) ) === 1, "report, triple, combination and document agree for $who" );
    if ( $a[0] )
      $out[] = $who;
  }
  return $out;
}

function test_report_documents_are_read_only_through_an_authorized_parent()
{
  s5_fixture();
  // 4.2: report_detail.php and the triple pages checked only for a session, so any account read any document by number
  assert_eq( 'secret9723', q1( connect( 'app' ), 'SELECT contents FROM reportDocument WHERE reportDocumentID = 9723' ), 'the data is there for any ID' );

  // Report 9701 (owner 103): the owner, the level 2 collaborator, the level 1 collaborator and levels 3 to 5.
  // Level 0 with a grant and level 9 with a grant are refused; an outsider is refused.
  assert_eq( array( 102, 103, 104, 105, 106, 109 ), s5_readers( 9701, 9711, 9712, 9721 ), 'readers of the first report' );
  // Report 9702 (owner 110): only the owner and levels 3 to 5. Level 1 without a grant is refused.
  assert_eq( array( 104, 105, 106, 110 ), s5_readers( 9702, 9713, 9713, 9723 ), 'readers of the second report' );
  assert_true( ! s5_ok( 'report_read_authorize', null, 9701 ), 'a bad token is refused' );

  // A level 1 person reads their own report, and nobody else's without a grant
  $root = s5_root();
  make_person( $root, 111, 1 );
  $root->query( "INSERT INTO report ( reportID, reportGUID, experimentID, runID, title ) VALUES ( 9703, '" . uuid() . "', 9401, 'run9403', 't3' )" );
  $root->query( 'INSERT INTO reportPerson ( reportID, personID ) VALUES ( 9703, 111 )' );
  assert_true( s5_ok( 'report_read_authorize', 111, 9703 ), 'a level 1 owner reads their own report' );
  assert_true( ! s5_ok( 'report_read_authorize', 111, 9701 ), 'a level 1 person does not read another owner\'s report' );
  assert_true( ! s5_ok( 'report_read_authorize', 102, 9703 ), 'nor does a level 1 person without a grant read the level 1 owner\'s' );
  $root->query( 'DELETE FROM reportPerson WHERE reportID = 9703' );
  $root->query( 'DELETE FROM report WHERE reportID = 9703' );
  $root->query( 'DELETE FROM people WHERE personID = 111' );
  $root->close();
  assert_eq( 103, (int) acall( 'report_read_authorize', 104, array( 9701 ) )[0][0]['ownerID'], 'the owner comes back' );

  // A document with no link has no parent: refused for everyone, administrators too. So is an ID that does not exist
  foreach ( array( 101, 103, 104, 105, 106 ) as $who )
  {
    assert_true( ! s5_ok( 'report_read_authorize_document', $who, 9729 ), "an unlinked document is refused for $who" );
    assert_true( ! s5_ok( 'report_read_authorize_document', $who, 987654 ), "an unknown document is refused for $who" );
    assert_true( ! s5_ok( 'report_read_authorize', $who, 987654 ), "an unknown report is refused for $who" );
    assert_true( ! s5_ok( 'report_read_authorize_triple', $who, 987654 ), "an unknown triple is refused for $who" );
  }

  // A document linked to triples of two reports must pass for both
  $root = s5_root();
  $root->query( 'INSERT INTO documentLink ( reportTripleID, reportDocumentID ) VALUES ( 9713, 9721 )' );
  assert_true( ! s5_ok( 'report_read_authorize_document', 109, 9721 ), 'the collaborator of one report does not pass for a shared document' );
  assert_true( s5_ok( 'report_read_authorize_document', 104, 9721 ), 'level 3 passes for both' );
  $root->query( 'DELETE FROM documentLink WHERE reportTripleID = 9713 AND reportDocumentID = 9721' );

  // A revoked grant stops the report, its triples and its documents together
  $root->query( 'DELETE FROM permits WHERE personID = 103 AND collaboratorID IN ( 102, 109 )' );
  assert_eq( array( 103, 104, 105, 106 ), s5_readers( 9701, 9711, 9712, 9721 ), 'after the grants are revoked' );
  $root->close();
}

function test_the_report_picker_and_list_follow_the_same_scope()
{
  s5_fixture();
  $owners = function ( $who ) {
    $r = acall( 'report_picker_owners', $who );
    return array( (int) $r[0][0]['status'], array_map( 'intval', array_column( $r[1] ?? array(), 'personID' ) ) );
  };
  assert_true( $owners( 101 )[0] !== 0, 'level 0 has no picker' );
  assert_true( $owners( 108 )[0] !== 0, 'nor with a grant' );
  assert_true( $owners( 107 )[0] !== 0, 'nor level 9' );
  assert_eq( array( 0, array( 103 ) ), $owners( 102 ), 'level 1 sees the investigators that granted them' );
  assert_eq( array( 0, array( 103 ) ), $owners( 109 ), 'level 2 sees the investigators that granted them' );
  assert_eq( array( 0, array() ), $owners( 110 ), 'level 2 without grants sees nobody else' );
  $l3 = $owners( 104 );
  assert_eq( 0, $l3[0] );
  assert_true( in_array( 110, $l3[1] ) && in_array( 103, $l3[1] ) && ! in_array( 104, $l3[1] ), 'level 3 sees every investigator but themselves' );
  $l5 = $owners( 106 );
  assert_true( $l5[0] === 0 && in_array( 104, $l5[1] ) && ! in_array( 106, $l5[1] ) && count( $l5[1] ) === count( $l3[1] ), 'and so do levels 4 and 5' );

  $list = function ( $who, $owner ) {
    $r = acall( 'report_list', $who, array( $owner ) );
    return array( (int) $r[0][0]['status'], array_map( 'intval', array_column( $r[1] ?? array(), 'reportID' ) ) );
  };
  assert_eq( array( 0, array( 9701 ) ), $list( 103, 103 ), 'level 2 lists their own, as in 4.2' );
  assert_eq( array( 0, array( 9701 ) ), $list( 109, 103 ), 'and those of an investigator that granted them' );
  assert_true( $list( 109, 110 )[0] !== 0, 'but not those of another investigator' );
  assert_eq( array( 0, array( 9701 ) ), $list( 102, 103 ), 'level 1 lists a grantor' );
  assert_eq( array( 0, array() ), $list( 102, 102 ), 'level 1 may list their own reports, of which there are none here' );
  assert_true( $list( 101, 103 )[0] !== 0, 'level 0 lists nothing' );
  assert_eq( array( 0, array( 9702 ) ), $list( 104, 110 ), 'level 3 lists any investigator, as in 4.2' );
  assert_true( $list( 108, 103 )[0] !== 0, 'level 0 with a grant lists nothing' );
}

function test_a_group_conveyed_level_reads_reports_as_its_effective_level()
{
  s5_fixture();
  $root = s5_root();
  $root->query( 'DELETE FROM permits WHERE collaboratorID = 102' );
  $root->close();
  access_entitle();
  assert_true( ! s5_ok( 'report_read_authorize', 102, 9702 ), 'level 1 without a grant is refused' );
  $g = (int) acall( 'access_group_create', 105, array( 'Readers', '', 3 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 101, array( $g, 102 ) ), 'added to a level 3 group' );
  assert_true( s5_ok( 'report_read_authorize', 102, 9702 ), 'the group level reads every investigator' );
  assert_true( s5_ok( 'report_read_authorize_document', 102, 9723 ), 'and the document' );
  assert_eq( 0, acall( 'report_picker_owners', 102 )[0][0]['status'], 'and has a picker' );
  access_entitle( -2, -1 );
  assert_true( ! s5_ok( 'report_read_authorize', 102, 9702 ), 'with the entitlement expired the stored level 1 applies' );
  assert_true( ! s5_ok( 'report_read_authorize_document', 102, 9723 ), 'for the document too' );
}

// The 4.2 SQL in a second database, with the tables it needs for this report
function s5_old_database()
{
  $base = env( 'US3_TEST_BASE_SQL_DIR', '' );
  if ( $base === '' )
    return null;
  $name = cfg( 'db' ) . '_s5old';
  load_instance( $name, null, $base );
  $root = connect( 'root' );
  $root->select_db( $name );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 0' );
  make_person( $root, 103, 2, 'u@example.org' );
  $root->query( "INSERT INTO experiment ( experimentID, runID, instrumentID, operatorID, dateBegin ) VALUES ( 9401, 'run9401', 9501, 103, CURDATE() )" );
  $root->query( "INSERT INTO report ( reportID, reportGUID, experimentID, runID, title ) VALUES ( 9701, '" . uuid() . "', 9401, 'run9401', 't' )" );
  $root->query( 'INSERT INTO reportPerson ( reportID, personID ) VALUES ( 9701, 103 )' );
  // A table the 4.2 procedures never look at: the run is bound
  $root->query( 'CREATE TABLE access_run_import ( importID INT NOT NULL AUTO_INCREMENT PRIMARY KEY, acceptID INT, experimentID INT )' );
  $root->query( 'INSERT INTO access_run_import ( acceptID, experimentID ) VALUES ( 1, 9401 )' );
  $root->query( 'SET FOREIGN_KEY_CHECKS = 1' );
  return array( $name, $root );
}

function test_report_delete_audits_counts_and_refuses_a_bound_run()
{
  // 4.2: the owner deletes the report of a bound run, and nothing is recorded
  $old = s5_old_database();
  if ( $old )
  {
    list( $name, $root ) = $old;
    $db = new mysqli( cfg( 'host' ), 'root', cfg( 'rootpw' ), $name, cfg( 'port' ) );
    $st = (int) multi( $db, "CALL delete_report( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', 9701 )" )[0][0]['status'];
    assert_eq( 0, $st, '4.2 deletes the report of a run bound to an accepted run' );
    assert_eq( 0, q1( $root, 'SELECT COUNT(*) FROM report WHERE reportID = 9701' ), '4.2: the report is gone' );
    assert_eq( 0, q1( $root, "SELECT COUNT(*) FROM information_schema.TABLES WHERE TABLE_SCHEMA = '$name' AND TABLE_NAME = 'access_audit'" ),
               '4.2 has no audit' );
    $db->close();
    $root->query( "DROP DATABASE `$name`" );
    $root->close();
  }

  s5_fixture();
  $root = s5_root();
  $root->query( "INSERT INTO access_run_import ( acceptID, experimentID, operatorID, investigatorID, imported_at_utc )
                 VALUES ( 9901, 9401, 103, 104, UTC_TIMESTAMP() )" );
  $count = function ( $r ) use ( $root ) { return (int) q1( $root, "SELECT COUNT(*) FROM report WHERE reportID = $r" ); };
  $del = function ( $who, $r ) { return (int) s2call( 'delete_report', $who, array( $r ) )[0][0]['status']; };

  assert_true( $del( 103, 9701 ) !== 0, 'the owner cannot delete the report of a bound run' );
  assert_true( $del( 105, 9701 ) !== 0, 'nor a level 4 account' );
  assert_eq( 1, $count( 9701 ), 'the report stays' );
  assert_eq( 1, (int) q1( $root, 'SELECT COUNT(*) FROM reportDocument WHERE reportDocumentID = 9721' ), 'with its documents' );
  assert_eq( array(), access_audit_actions(), 'a refusal is not a delete and is not audited' );

  // Unbound: who may delete is as in 4.2, plus one audit row
  assert_true( $del( 109, 9702 ) !== 0, 'an outsider cannot delete' );
  assert_true( $del( 101, 9702 ) !== 0, 'nor level 0' );
  assert_eq( 1, $count( 9702 ) );
  assert_eq( 0, $del( 110, 9702 ), 'the owner deletes' );
  assert_eq( 0, $count( 9702 ), 'the report is gone' );
  assert_eq( 0, (int) q1( $root, 'SELECT COUNT(*) FROM reportTriple WHERE reportID = 9702' ), 'with its triples' );
  assert_eq( 0, (int) q1( $root, 'SELECT COUNT(*) FROM reportDocument WHERE reportDocumentID = 9723' ), 'and its documents' );
  assert_eq( array( 'REPORT_DELETE' ), access_audit_actions(), 'one audit row' );
  $row = q( $root, "SELECT actor_personID, target_type, target_id, new_values FROM access_audit WHERE action = 'REPORT_DELETE'" )[0];
  assert_eq( 110, (int) $row['actor_personID'] );
  assert_eq( 'report:9702', $row['target_type'] . ':' . $row['target_id'] );
  $n = json_decode( $row['new_values'], true );
  assert_eq( array( 1, 1, 'run9402' ), array( (int) $n['triples'], (int) $n['documents'], $n['runID'] ), 'the counts' );

  // Release the run, and a level 3 account deletes the other report, as in 4.2
  $root->query( 'DELETE FROM access_run_import' );
  assert_eq( 0, $del( 104, 9701 ), 'level 3 deletes any report, as in 4.2' );
  assert_eq( 0, $count( 9701 ) );
  assert_eq( array( 'REPORT_DELETE', 'REPORT_DELETE' ), access_audit_actions() );
  $n = json_decode( q1( $root, "SELECT new_values FROM access_audit WHERE target_id = '9701'" ), true );
  assert_eq( array( 2, 2 ), array( (int) $n['triples'], (int) $n['documents'] ), 'the counts of the second report' );
  $root->close();
}

function s5_upload( $who, $doc, $contents = 'new bytes' )
{
  return (int) s2call( 'upload_reportContents', $who, array( $doc, $contents, md5( $contents ) ) )[0][0]['status'];
}

function test_upload_report_contents_needs_authority_on_the_linked_report()
{
  s5_fixture();
  $root = s5_root();
  $contents = function ( $d ) use ( $root ) { return q1( $root, "SELECT contents FROM reportDocument WHERE reportDocumentID = $d" ); };
  $app = connect( 'app' );
  $app->query( 'CALL config()' );
  $no_report = (int) q1( $app, 'SELECT @NO_REPORT' );

  foreach ( array( 101 => 'level 0', 102 => 'level 1 with a grant', 108 => 'level 0 with a grant', 109 => 'an outsider' ) as $who => $why )
  {
    assert_true( s5_upload( $who, 9721 ) !== 0, "$why cannot upload into another person's report document" );
    assert_eq( 'secret9721', $contents( 9721 ), "and nothing changed ($why)" );
  }
  assert_eq( 0, s5_upload( 103, 9721, 'by the owner' ), 'the owner uploads' );
  assert_eq( 'by the owner', $contents( 9721 ) );
  assert_eq( 0, s5_upload( 104, 9721, 'by level 3' ), 'level 3 uploads, as in 4.2' );
  assert_eq( 0, s5_upload( 106, 9721, 'by level 5' ), 'and level 5' );

  // A document with no link has no report to hold the authority: refused for everyone
  foreach ( array( 103, 104, 105, 106 ) as $who )
  {
    assert_eq( $no_report, s5_upload( $who, 9729 ), "an unlinked document is refused for $who" );
    assert_eq( 'secret9729', $contents( 9729 ), 'and untouched' );
  }

  // The caller is p_personGUID, not a value an earlier statement on the connection left in @US3_ID
  $db = connect( 'app' );
  $db->query( 'SET @US3_ID = 103' );
  $st = (int) multi( $db, "CALL upload_reportContents( '" . acct_guid( 109 ) . "', '" . acct_pw( 109 ) . "', 9721, 'x', '" . md5( 'x' ) . "' )" )[0][0]['status'];
  assert_true( $st !== 0, 'a stale session variable of another person does not authorize the upload' );
  assert_true( $contents( 9721 ) !== 'x', 'nothing was written' );

  // The other document writers refuse the same people
  $guid = uuid();
  foreach ( array( 101, 109 ) as $who )
  {
    assert_true( (int) s2call( 'new_reportDocument', $who, array( 9711, $guid, 1, 'l', 'f', 'a', 's', 'png' ) )[0][0]['status'] !== 0, "new_reportDocument refuses $who" );
    assert_true( (int) s2call( 'update_reportDocument', $who, array( 9721, 1, 'l', 'f', 'a', 's', 'png' ) )[0][0]['status'] !== 0, "update_reportDocument refuses $who" );
    assert_true( (int) s2call( 'delete_reportDocument', $who, array( 9721 ) )[0][0]['status'] !== 0, "delete_reportDocument refuses $who" );
  }
  assert_eq( 0, (int) q1( $root, "SELECT COUNT(*) FROM reportDocument WHERE reportDocumentGUID = '$guid'" ), 'no document was created' );
  assert_eq( 1, (int) q1( $root, 'SELECT COUNT(*) FROM reportDocument WHERE reportDocumentID = 9721' ), 'none was deleted' );
  assert_true( (int) s2call( 'new_reportDocument', 104, array( 987654, uuid(), 1, 'l', 'f', 'a', 's', 'png' ) )[0][0]['status'] !== 0, 'a triple that does not exist has no report' );
  $root->close();
}

function test_creating_a_report_for_another_owner_keeps_the_4_2_operator_exception()
{
  s5_fixture();
  $root = s5_root();
  $root->query( 'DELETE FROM report WHERE reportID IN ( 9701, 9702 )' );
  // 103 holds an operator permit on instrument 9501; 109 holds none. 104 owns run9403 (and the others)
  $new = function ( $who, $owner, $run ) {
    return (int) s2call( 'new_report', $who, array( uuid(), $run, 'title', '<p/>', $owner ) )[0][0]['status'];
  };
  assert_true( $new( 109, 104, 'run9401' ) !== 0, 'an analyst with no instrument permit cannot create for another owner' );
  assert_eq( 0, $new( 103, 104, 'run9401' ), 'an operator with a permit on any instrument can (the known limit, as in 4.2)' );
  assert_eq( 0, $new( 104, 104, 'run9402' ), 'the owner can' );
  assert_eq( 0, $new( 105, 104, 'run9403' ), 'an administrator can' );
  assert_true( $new( 101, 104, 'run9401' ) !== 0, 'level 0 cannot' );
  $root->close();
}

function test_export_needs_the_producing_pages_authority_and_is_audited()
{
  s5_fixture();
  // 4.2: levels 3, 4, 5 and 6 passed the page gate and levels 4 and 5 produced the data. Now only the host operator
  $ok = function ( $who, $page = 'globaldb_stats' ) { return astatus( 'export_authorize', $who, array( $page ) ) === 0; };
  assert_eq( array( 106 ), array_values( array_filter( array( 101, 102, 103, 104, 105, 106, 107, 108 ), $ok ) ), 'only level 5 may take the statistics export' );
  assert_true( ! $ok( 106, 'something_else' ), 'another page has no export' );
  assert_true( ! $ok( null ), 'a bad token has none' );

  assert_eq( array(), access_audit_actions() );
  assert_true( astatus( 'export_audit', 105, array( 'globaldb_stats', 10 ) ) !== 0, 'level 4 is refused at delivery' );
  assert_true( astatus( 'export_audit', 104, array( 'globaldb_stats', 10 ) ) !== 0, 'and level 3' );
  assert_eq( array(), access_audit_actions(), 'a refusal writes no audit row' );
  assert_eq( 0, astatus( 'export_audit', 106, array( 'globaldb_stats', 42 ) ), 'level 5 delivers' );
  assert_eq( array( 'DATA_EXPORT' ), access_audit_actions(), 'one audit row per export' );
  $row = q( connect( 'app' ), "SELECT actor_personID, target_id, new_values FROM access_audit WHERE action = 'DATA_EXPORT'" )[0];
  assert_eq( array( 106, 'globaldb_stats', 42 ), array( (int) $row['actor_personID'], $row['target_id'], (int) json_decode( $row['new_values'], true )['rows'] ) );
  // A session that ended refuses at delivery, as does a person demoted since the page built the data
  $root = s5_root();
  $root->query( 'UPDATE people SET userlevel = 3 WHERE personID = 106' );
  assert_true( astatus( 'export_audit', 106, array( 'globaldb_stats', 1 ) ) !== 0, 'a person demoted since is refused at delivery' );
  $root->query( 'UPDATE people SET userlevel = 5 WHERE personID = 106' );
  $root->close();
}
