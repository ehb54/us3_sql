<?php
// Access administration: the entitlement, flat groups, policy revisions and the owner's shares, all
// through definer procedures that take a verified sign-in token. Builds on the account fixture
// (accounts 101..108: level 0,1,2,3,4,5,9,0).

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

function test_only_a_superuser_publishes_the_entitlement_and_expiry_ends_it()
{
  access_reset();
  assert_eq( 0, access_valid(), 'no entitlement row means not valid' );
  $f = date( 'Y-m-d H:i:s', time() - 86400 );
  $u = date( 'Y-m-d H:i:s', time() + 86400 );
  $d = str_repeat( 'b', 64 );
  foreach ( array( 101, 103, 104 ) as $who )
    assert_true( astatus( 'access_entitlement_publish', $who, array( $f, $u, $d ) ) !== 0, "level of $who cannot publish" );
  assert_true( astatus( 'access_entitlement_publish', null, array( $f, $u, $d ) ) !== 0, 'a bad token cannot publish' );
  assert_eq( 0, astatus( 'access_entitlement_publish', 105, array( $f, $u, $d ) ), 'a superuser publishes' );
  assert_eq( 1, access_valid(), 'valid inside the window' );
  assert_true( astatus( 'access_entitlement_publish', 105, array( $u, $f, $d ) ) !== 0, 'an inverted window is refused' );
  assert_eq( 1, access_valid(), 'and changes nothing' );
  assert_eq( 0, astatus( 'access_entitlement_publish', 106, array( $f, date( 'Y-m-d H:i:s', time() - 60 ), $d ) ), 'a host operator renews with a past end' );
  assert_eq( 0, access_valid(), 'past the end the entitlement no longer applies' );
  assert_eq( array( 'ENTITLEMENT_PUBLISH', 'ENTITLEMENT_PUBLISH' ), access_audit_actions(), 'each publish is audited' );
}

function test_the_database_clock_cannot_be_moved_back_to_extend_the_entitlement()
{
  access_reset();
  access_entitle( -2, -1 );
  $db = connect( 'app' );
  assert_eq( 0, (int) q1( $db, 'SELECT us3_access_valid()' ), 'expired' );
  $db->query( 'SET timestamp = ' . ( time() - 3 * 86400 ) );
  assert_eq( 0, (int) q1( $db, 'SELECT us3_access_valid()' ), 'a session clock set into the past does not revive it' );
  $db->query( 'SET timestamp = DEFAULT' );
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

function test_groups_are_managed_by_account_administrators_and_superusers_inside_an_entitlement()
{
  access_reset();
  $r = acall( 'access_group_create', 101, array( 'Core Lab', 'operators', 2 ) );
  assert_true( (int) $r[0][0]['status'] !== 0, 'no entitlement: refused' );
  access_entitle();
  foreach ( array( 102, 103, 104 ) as $who )
    assert_true( astatus( 'access_group_create', $who, array( "G$who", '', 2 ) ) !== 0, "level of $who cannot create" );
  assert_true( astatus( 'access_group_create', 101, array( 'Too high', '', 4 ) ) !== 0, 'a group cannot carry level 4' );
  assert_true( astatus( 'access_group_create', 101, array( 'Floor', '', 0 ) ) !== 0, 'a group cannot carry level 0' );
  $r = acall( 'access_group_create', 101, array( 'Core Lab', 'operators', 2 ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'an account administrator creates a group' );
  $gid = (int) $r[0][0]['groupID'];
  assert_true( astatus( 'access_group_create', 105, array( 'Core Lab', '', 2 ) ) !== 0, 'a duplicate name is refused' );
  assert_eq( 0, astatus( 'access_group_update', 105, array( $gid, 'Core Lab', 'edited', 3 ) ), 'a superuser edits it' );
  assert_eq( 0, astatus( 'access_group_delete', 105, array( $gid ) ), 'and deletes it' );
  assert_eq( array( 'GROUP_CREATE', 'GROUP_UPDATE', 'GROUP_DELETE' ), access_audit_actions(), 'each change is audited' );
}

function test_a_group_role_is_the_union_with_the_direct_role_and_ends_with_the_membership()
{
  access_reset();
  access_entitle();
  $g1 = (int) acall( 'access_group_create', 105, array( 'Operators', '', 2 ) )[0][0]['groupID'];
  $g2 = (int) acall( 'access_group_create', 105, array( 'Managers', '', 3 ) )[0][0]['groupID'];
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'no membership: stored level' );
  assert_eq( 0, astatus( 'access_group_member_add', 101, array( $g1, 102 ) ), 'level 0 adds a registered user' );
  assert_eq( 2, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'the group raises the working level' );
  assert_true( astatus( 'access_group_member_add', 101, array( $g1, 102 ) ) !== 0, 'a second add is a duplicate' );
  assert_eq( 0, astatus( 'access_group_member_add', 101, array( $g2, 102 ) ), 'a second group' );
  assert_eq( 3, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'union of both groups' );
  assert_eq( 0, astatus( 'access_group_member_remove', 101, array( $g2, 102 ) ), 'removing one source' );
  assert_eq( 2, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'leaves the other' );
  assert_eq( 0, astatus( 'access_group_member_remove', 101, array( $g1, 102 ) ), 'removing the last' );
  assert_eq( 1, (int) q1( $app, 'SELECT us3_effective_level( 102, 1 )' ), 'back to the stored level' );
  // A group never changes level 0, 4 or above, or a person the actor may not manage
  assert_true( astatus( 'access_group_member_add', 101, array( $g1, 101 ) ) !== 0, 'an account administrator cannot be a member' );
  assert_true( astatus( 'access_group_member_add', 101, array( $g1, 105 ) ) !== 0, 'level 0 cannot add a superuser' );
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g1, 104 ) ), 'a superuser adds a data manager' );
  assert_eq( 3, (int) q1( $app, 'SELECT us3_effective_level( 104, 3 )' ), 'a group below the stored level changes nothing' );
}

function test_a_group_role_signs_a_registered_user_into_the_science_procedures_only_while_entitled()
{
  access_reset();
  access_entitle();
  $g = (int) acall( 'access_group_create', 105, array( 'Operators', '', 2 ) )[0][0]['groupID'];
  assert_eq( 0, astatus( 'access_group_member_add', 105, array( $g, 102 ) ), 'member added' );
  $app = connect( 'app' );
  $check = function () use ( $app ) { return (int) q1( $app, "SELECT check_user( '" . acct_guid( 102 ) . "', '" . acct_pw( 102 ) . "' )" ); };
  assert_eq( 0, $check(), 'the member passes the scientific floor through the group' );
  access_entitle( -3, -1 );
  assert_true( $check() !== 0, 'at expiry the stored level 1 applies again' );
  assert_eq( 1, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM access_group_member WHERE personID = 102' ), 'the membership is kept' );
  access_entitle();
  assert_eq( 0, $check(), 'renewal restores it' );
}

function test_the_account_administrator_floor_survives_a_group()
{
  access_reset();
  access_entitle();
  assert_eq( 0, (int) q1( connect( 'app' ), 'SELECT us3_effective_level( 101, 0 )' ), 'level 0 stays 0' );
}

function test_editable_cells_follow_the_baseline_until_an_override_is_published()
{
  access_reset();
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'baseline allows analyst' );
  assert_eq( 0, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 1 )" ), 'baseline: registered user holds nothing' );
  assert_true( q1( $app, "SELECT us3_policy_allows( 'nope.action', 2 )" ) === null, 'an unknown action is neither allow nor deny' );
  assert_true( astatus( 'access_policy_publish', 105, array( 'why', 'protocols.run_shared:2:0' ) ) !== 0, 'no entitlement: refused' );
  access_entitle();
  assert_true( astatus( 'access_policy_publish', 104, array( 'why', 'protocols.run_shared:2:0' ) ) !== 0, 'level 3 cannot publish' );
  assert_true( astatus( 'access_policy_publish', 105, array( '', 'protocols.run_shared:2:0' ) ) !== 0, 'a reason is required' );
  assert_true( astatus( 'access_policy_publish', 105, array( 'why', 'accounts.manage:0:0' ) ) !== 0, 'a fixed cell is refused' );
  assert_true( astatus( 'access_policy_publish', 105, array( 'why', 'protocols.run_shared:2:0,accounts.manage:0:0' ) ) !== 0, 'one bad item refuses the whole revision' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'and nothing was applied' );
  assert_eq( 0, astatus( 'access_policy_publish', 105, array( 'restrict analysts', 'protocols.run_shared:2:0' ) ), 'a valid revision publishes' );
  assert_eq( 0, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'the override applies' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 3 )" ), 'other levels are untouched' );
  access_entitle( -3, -1 );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'after expiry the baseline applies; the revision is kept' );
  assert_eq( 1, (int) q1( $app, 'SELECT COUNT(*) FROM access_policy_override' ), 'nothing was deleted' );
  access_entitle();
  assert_eq( 0, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'renewal restores the override' );
  assert_eq( 0, astatus( 'access_policy_publish', 105, array( 'restore', '' ) ), 'publishing an empty set restores the baseline' );
  assert_eq( 1, (int) q1( $app, "SELECT us3_policy_allows( 'protocols.run_shared', 2 )" ), 'cleared' );
  $acts = access_audit_actions();
  assert_eq( 2, count( array_keys( $acts, 'POLICY_PUBLISH' ) ), 'both revisions are audited with their reason' );
}

function test_the_effective_view_names_the_source_of_each_value()
{
  access_reset();
  access_entitle();
  acall( 'access_policy_publish', 105, array( 'restrict', 'components.reuse:2:0' ) );
  $res = acall( 'access_policy_effective', 104 );
  $rows = $res[1];
  $cell = null;
  foreach ( $rows as $r )
    if ( $r['action_key'] === 'components.reuse' && (int) $r['userlevel'] === 2 )
      $cell = $r;
  assert_true( $cell !== null && $cell['source'] === 'override' && (int) $cell['effective_allowed'] === 0, 'override shown with its source' );
  assert_true( astatus( 'access_policy_effective', 102 ) !== 0, 'a registered user cannot read the matrix' );
}

function test_a_protocol_run_grant_needs_the_owner_the_entitlement_and_the_policy()
{
  access_reset();
  $p = access_protocol( 103 );
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 104 ) ) !== 0, 'no entitlement: refused' );
  access_entitle();
  assert_true( astatus( 'access_run_grant_create', 104, array( $p, 103 ) ) !== 0, 'a non-owner cannot share' );
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 103 ) ) !== 0, 'not to themself' );
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 102 ) ) !== 0, 'a registered user holds no run right' );
  $r = acall( 'access_run_grant_create', 103, array( $p, 104 ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'the owner shares with an eligible operator' );
  $gid = (int) $r[0][0]['grantID'];
  assert_true( astatus( 'access_run_grant_create', 103, array( $p, 104 ) ) !== 0, 'one active grant per recipient' );
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_run_shared( 104, $p )" ), 'the recipient may run' );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_run_shared( 105, $p )" ), 'a stranger may not' );
  access_entitle( -3, -1 );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_run_shared( 104, $p )" ), 'at expiry the grant stops authorizing new runs' );
  assert_eq( 1, (int) q1( $app, 'SELECT COUNT(*) FROM protocol_run_grant WHERE revoked_at_utc IS NULL' ), 'the grant is kept' );
  assert_eq( 0, astatus( 'access_run_grant_revoke', 103, array( $gid ) ), 'the owner revokes even when expired' );
  access_entitle();
  assert_eq( 0, (int) q1( $app, "SELECT access_can_run_shared( 104, $p )" ), 'revoked stays revoked' );
  assert_true( astatus( 'access_run_grant_revoke', 103, array( $gid ) ) !== 0, 'a second revoke finds nothing' );
  assert_eq( array( 'RUN_GRANT', 'RUN_REVOKE' ), access_audit_actions(), 'audited' );
}

function test_a_policy_override_removes_the_right_to_share_or_run()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 103 );
  acall( 'access_policy_publish', 105, array( 'no analyst runs', 'protocols.run_shared:2:0' ) );
  assert_true( astatus( 'access_run_grant_create', 104, array( $p, 103 ) ) !== 0, 'non-owner anyway' );
  $p2 = access_protocol( 104, 9002 );
  assert_true( astatus( 'access_run_grant_create', 104, array( $p2, 103 ) ) !== 0, 'the recipient at level 2 cannot be granted a run right the policy removed' );
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p2, 105 ) ), 'a level it still allows can be' );
}

function test_delegation_is_the_investigators_own_scoped_and_revocable()
{
  access_reset();
  access_entitle();
  $p = access_protocol( 103 );
  assert_true( astatus( 'access_delegation_create', 104, array( 103, $p, null ) ) !== 0, 'a non-owner cannot delegate' );
  assert_true( astatus( 'access_delegation_create', 103, array( 104, $p, date( 'Y-m-d H:i:s', time() - 60 ) ) ) !== 0, 'a past end is refused' );
  $r = acall( 'access_delegation_create', 103, array( 104, $p, date( 'Y-m-d H:i:s', time() + 3600 ) ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'the investigator delegates a protocol' );
  $d = (int) $r[0][0]['delegationID'];
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT access_delegation_active( 103, 104, $p )" ), 'active' );
  assert_eq( 0, (int) q1( $app, "SELECT access_delegation_active( 103, 105, $p )" ), 'only for that operator' );
  assert_true( astatus( 'access_delegation_revoke', 102, array( $d ) ) !== 0, 'a stranger cannot revoke' );
  assert_eq( 0, astatus( 'access_delegation_revoke', 103, array( $d ) ), 'the investigator revokes' );
  assert_eq( 0, (int) q1( $app, "SELECT access_delegation_active( 103, 104, $p )" ), 'and it stops' );
}

function test_component_reuse_follows_owner_public_and_active_grants()
{
  access_reset();
  access_entitle();
  $root = connect( 'root' );
  $root->select_db( cfg( 'db' ) );
  $root->query( 'DELETE FROM bufferPerson WHERE bufferID = 9101' );
  $root->query( 'DELETE FROM buffer WHERE bufferID = 9101' );
  $root->query( "INSERT INTO buffer ( bufferID, bufferGUID, description ) VALUES ( 9101, UUID(), 'b' )" );
  $root->query( 'INSERT INTO bufferPerson ( bufferID, personID, private ) VALUES ( 9101, 103, 1 )' );
  $root->close();
  $app = connect( 'app' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_reuse( 103, 'buffer', 9101 )" ), 'the owner' );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'a private item is not reusable by another' );
  assert_true( astatus( 'access_component_grant_create', 104, array( 'buffer', 9101, 105 ) ) !== 0, 'a non-owner cannot grant' );
  $r = acall( 'access_component_grant_create', 103, array( 'buffer', 9101, 104 ) );
  assert_eq( 0, (int) $r[0][0]['status'], 'the owner grants reuse' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'the recipient reuses it' );
  access_entitle( -3, -1 );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'at expiry the grant stops authorizing' );
  assert_eq( 1, (int) q1( $app, "SELECT access_can_reuse( 103, 'buffer', 9101 )" ), 'the owner is unaffected' );
  access_entitle();
  assert_eq( 0, astatus( 'access_component_grant_revoke', 103, array( (int) $r[0][0]['grantID'] ) ), 'revoked' );
  assert_eq( 0, (int) q1( $app, "SELECT access_can_reuse( 104, 'buffer', 9101 )" ), 'and gone' );
}

function test_the_audit_is_read_by_superusers_and_lists_the_actor()
{
  access_reset();
  access_entitle();
  acall( 'access_group_create', 105, array( 'Operators', '', 2 ) );
  assert_true( astatus( 'access_audit_list', 104 ) !== 0, 'level 3 cannot read the audit' );
  $res = acall( 'access_audit_list', 105 );
  assert_eq( 0, (int) $res[0][0]['status'], 'a superuser reads it' );
  assert_eq( 105, (int) $res[1][0]['actor_personID'], 'with the actor' );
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
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'granted' );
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
  assert_eq( 0, astatus( 'access_component_grant_create', 104, array( 'buffer', 9101, 103 ) ), 'the owner grants reuse' );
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
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'shared with Bob' );
  $r = accept_call( 103, $p, 103, 'bob-3', $d );
  assert_eq( 0, (int) $r['status'], 'Bob runs for himself under the share' );
  assert_eq( $r['acceptID'], accept_call( 103, $p, 103, 'bob-3', $d )['acceptID'], 'a repeat returns the first result' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-3', str_repeat( 'c', 64 ) )['status'] !== 0, 'the same submission with another digest is refused' );
  assert_true( (int) accept_call( 103, $p, 103, 'bob-4', str_repeat( 'c', 64 ) )['status'] !== 0, 'a changed protocol (digest) is refused' );
  assert_true( (int) accept_call( 103, $p, 104, 'bob-5', $d )['status'] !== 0, 'a share is not a delegation' );
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'Alice delegates to Bob' );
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

function test_the_entitlement_status_has_a_status_on_a_fresh_connection_and_a_missing_component_cannot_be_granted()
{
  access_reset();
  access_entitle();
  $res = multi( connect( 'app' ), 'CALL access_entitlement_status()' );
  assert_eq( 0, (int) $res[0][0]['status'], 'status is 0, not NULL' );
  assert_eq( 1, (int) $res[0][0]['valid'], 'valid' );
  assert_true( astatus( 'access_component_grant_create', 103, array( 'buffer', 987654, 104 ) ) !== 0, 'a component that does not exist is refused' );
  assert_eq( 0, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM component_reuse_grant' ), 'and no grant row is made' );
}

function test_the_institution_policy_decides_who_adds_buffer_components_among_levels_2_to_4()
{
  access_reset();
  access_entitle();
  $app = connect( 'app' );
  $add = function ( $who, $n ) use ( $app ) {
    return (int) multi( $app, "CALL create_buffer_component( '" . acct_guid( $who ) . "', '" . acct_pw( $who ) . "', UUID(), 'comp-$n', 'M', '0-1', 0, '1', '1' )" )[0][0]['status'];
  };
  assert_eq( 0, $add( 103, 1 ), 'an analyst adds a component by default' );
  assert_eq( 0, astatus( 'access_policy_publish', 105, array( 'no analyst components', 'buffer_components.create:2:0' ) ), 'policy removes it for analysts' );
  assert_true( $add( 103, 2 ) !== 0, 'an analyst is now refused' );
  assert_eq( 0, $add( 104, 3 ), 'a data manager still may' );
  assert_eq( 0, $add( 106, 4 ), 'a host operator is not governed by the editable cells' );
  access_entitle( -3, -1 );
  assert_eq( 0, $add( 103, 5 ), 'at expiry the baseline applies again' );
}

// Protocol 9001 (owner Alice 104) names solution 'solA' (9201, Alice's), which uses buffer 9101 owned by
// $buffer_owner with the given private flag, and optionally analyte 9301 owned by $analyte_owner.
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
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'shared with Bob' );
  $r = accept_call( 103, $p, 103, 'dis-1', $d );
  assert_eq( 0 + config_code( 'NOTPERMITTED' ), (int) $r['status'], 'a private third-party buffer blocks the share run' );
  assert_eq( 0, (int) q1( connect( 'app' ), 'SELECT COUNT(*) FROM access_accepted_run' ), 'and nothing is accepted' );
  assert_eq( 0, (int) q1( connect( 'app' ), "SELECT us3_protocol_disclosure_ok( 103, 103, $p )" ), 'the check itself reports the block' );
  assert_eq( 0, astatus( 'access_component_grant_create', 105, array( 'buffer', 9101, 103 ) ), 'Carol grants Bob reuse' );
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
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'shared again' );
  assert_eq( 0, (int) accept_call( 103, $p, 103, 'dis-4', $d )['status'], 'a public buffer is disclosed' );

  // A private third-party analyte blocks too, and a delegated run is checked the same way
  access_reset();
  access_entitle();
  $p = disclosure_fixture( 104, 1, 105 );
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'Alice delegates to Bob' );
  assert_true( (int) accept_call( 103, $p, 104, 'dis-5', $d )['status'] !== 0, 'a private third-party analyte blocks the delegated run' );
  assert_eq( 0, astatus( 'access_component_grant_create', 105, array( 'analyte', 9301, 103 ) ), 'Carol grants reuse of the analyte' );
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
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'Alice delegates to Bob' );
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
  assert_eq( 0, astatus( 'access_delegation_revoke', 104, array( $deleg ) ), 'Alice revokes' );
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
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'delegated' );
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
  assert_eq( 0, astatus( 'access_delegation_create', 104, array( 103, $p, null ) ), 'Alice delegates to Bob' );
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
  assert_eq( 0, astatus( 'access_delegation_revoke', 104, array( $deleg ) ), 'Alice revokes' );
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
  assert_eq( 0, astatus( 'access_run_grant_create', 104, array( $p, 103 ) ), 'shared with Bob' );
  $app = connect( 'app' );
  $own = multi( $app, "CALL get_protocol_desc( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', 103 )" );
  assert_true( ! isset( $own[1] ) || count( $own[1] ) === 0, 'the own-protocol listing the desktop matches names against does not include it' );
  $other = multi( $app, "CALL get_protocol_desc( '" . acct_guid( 103 ) . "', '" . acct_pw( 103 ) . "', 104 )" );
  assert_true( (int) $other[0][0]['status'] !== 0, 'and the owner\'s listing is closed to the recipient' );
}
