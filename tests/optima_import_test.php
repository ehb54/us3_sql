<?php
// A published run is readable without installing the connector or its service account.
function test_desktop_can_import_published_files_without_the_acquisition_plugin()
{
  acct_fixture();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( "INSERT INTO autoflow ( protName, runName, expID, optimaName, status, gmpRun, invID, operatorID, created )
                 VALUES ( 'import', 'import', 7001, 'test', 'EDITING', 'YES', 103, 103, NOW() )" );
  $run = $root->insert_id;
  $root->query( "INSERT INTO optimaArtifact ( importIdentity, operationID, bindingID, instrumentID, autoflowID,
                   nativeExperimentID, nativeRunID, protocolRevision, inputSHA256, converterVersion, manifest,
                   manifestSHA256, dataPath, publishedBy, publishedAt )
                 VALUES ( UUID(), UUID(), 1, 0, $run, 7001, 1, 1, SHA2('input',256), 'test', '{}',
                          SHA2('{}',256), 'test', 103, NOW() )" );
  $art = $root->insert_id;
  $root->query( "INSERT INTO optimaArtifactFile VALUES ( $art, 0, 'run.auc', 3, SHA2('auc',256), 1 )" );
  $root->query( "INSERT INTO optimaArtifactChunk VALUES ( $art, 0, 0, 'auc' )" );
  $db = connect( 'app' );
  foreach ( array( 103, 102 ) as $id )
  {
    $auth = sql_literal( $db, acct_guid( $id ) ) . ', ' . sql_literal( $db, acct_pw( $id ) );
    $info = multi( $db, "CALL optima_artifact_get($auth, NULL, $run)" )[0][0];
    $file = multi( $db, "CALL optima_artifact_files($auth, $run)" )[0][0];
    $data = multi( $db, "CALL optima_artifact_file_read($auth, $run, 'run.auc', 0)" )[0][0];
    foreach ( array( $info, $file, $data ) as $row )
      assert_eq( $id === 103 ? 'OK' : 'NOT_PERMITTED', $row['outcome'], 'import authority' );
    assert_eq( $id === 103 ? 'run.auc' : null, $file['file_name'], 'file visibility' );
    assert_eq( $id === 103 ? 'auc' : null, $data['chunk'], 'chunk visibility' );
  }
  $root->query( "DELETE FROM autoflow WHERE ID = $run" );
  assert_eq( 0, (int) q1( $root, "SELECT COUNT(*) FROM optimaArtifactChunk WHERE artifactID = $art" ), 'removed with run' );
  $root->close();
}
