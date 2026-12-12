#!/bin/bash
# Two-connection regression test for delete_project (ultrascan-tickets#1143).
#
# delete_project refuses while any experiment is linked to the project.  The
# check and the delete must be atomic with respect to an experiment save that
# links to the same project, or the foreign key (ON DELETE SET NULL) silently
# unlinks the experiment that was just saved.  This test runs both orders:
#
#   save first    the delete waits for the save, then refuses with 556 and
#                 keeps the project, its owner and the link
#   delete first  the save waits for the delete, then fails on the foreign
#                 key (1452), and the experiment stays unlinked
#
# and, as a baseline, a project that is already linked (556, nothing deleted)
# and an empty project (0, project and owner deleted).  A delete that times
# out waiting for the project must not leave its transaction open on the
# connection.  Last, a delete called inside the caller's own transaction
# (START TRANSACTION, or autocommit off) must refuse (-1) and leave that
# transaction for the caller to roll back.
#
# usage: test/delete_project_race.sh <database> <mysql client options>
#   e.g. test/delete_project_race.sh us3_race_test -h127.0.0.1 -uroot -psecret
#
# The database must not exist yet.  The test creates it from us3.sql and
# us3_procedures.sql in this checkout, and drops it at the end; set KEEP_DB=1
# to keep it.  The account needs CREATE, DROP and CREATE ROUTINE, and PROCESS
# to see lock waits in information_schema.INNODB_TRX.

set -u

if [ $# -lt 1 ]; then
   sed -n '2,28p' "$0" | sed 's/^# \{0,1\}//'
   exit 2
fi

DB=$1
shift
MYSQL=( mysql "$@" )
ROOT=$( cd "$( dirname "$0" )/.." && pwd )
TMP=$( mktemp -d )
HOLD_FD_OPEN=0
FAILED=0
# Set only once this run has created the database, so cleanup never drops
# one it did not create, whatever the environment holds
CREATED_DB=0

GUID=11111111-1111-1111-1111-111111111111
PROJECT=2
EXPERIMENT=4

if ! [[ $DB =~ ^[A-Za-z0-9_]+$ ]]; then
   echo "database name must be letters, digits and _ only: $DB"
   exit 2
fi

cleanup()
{
   [ $HOLD_FD_OPEN = 1 ] && exec 3>&-
   kill $( jobs -p ) 2> /dev/null
   wait 2> /dev/null
   if [ "${KEEP_DB:-0}" != 1 ] && [ $CREATED_DB = 1 ]; then
      "${MYSQL[@]}" -e "DROP DATABASE \`$DB\`"
   fi
   rm -rf "$TMP"
}
trap cleanup EXIT

# Runs SQL in the test database and prints the result rows
q()
{
   "${MYSQL[@]}" -N -B "$DB" -e "$1"
}

# Polls a count query until it reaches the given value; 0 if it did
wait_for()
{
   local sql=$1 want=$2 i
   for i in $( seq 1 100 ); do
      [ "$( q "$sql" )" -ge "$want" ] && return 0
      sleep 0.1
   done
   return 1
}

LOCK_WAITS="SELECT COUNT(*) FROM information_schema.INNODB_TRX WHERE trx_state = 'LOCK WAIT'"
HOLDER_LOCKED="SELECT COUNT(*) FROM information_schema.INNODB_TRX
               WHERE trx_state = 'RUNNING' AND trx_rows_locked > 0
               AND trx_mysql_thread_id <> CONNECTION_ID()"

# Project, owner and link: "<projects> <owners> <experiment's projectID>"
state()
{
   q "SELECT CONCAT_WS( ' ',
         ( SELECT COUNT(*) FROM project WHERE projectID = $PROJECT ),
         ( SELECT COUNT(*) FROM projectPerson WHERE projectID = $PROJECT ),
         ( SELECT IFNULL( projectID, 'NULL' ) FROM experiment WHERE experimentID = $EXPERIMENT ) )"
}

# An owner (not an admin), the project they own and one experiment, linked
# to the project or not
reset_rows()
{
   q "SET FOREIGN_KEY_CHECKS = 0;
      DELETE FROM experiment;
      DELETE FROM projectPerson;
      DELETE FROM project;
      DELETE FROM people;
      INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                           account_enabled, userlevel, gmpReviewerRole, authenticatePAM, userNamePAM )
        VALUES ( 1, '$GUID', 'Race', 'Test', 'race@test.invalid', MD5( 'pw' ), 1, 1, 2, 'NONE', 0, 'race' );
      INSERT INTO project ( projectID, projectGUID, description, status )
        VALUES ( $PROJECT, 'aaaaaaaa-0000-0000-0000-000000000002', 'race test project', 'submitted' );
      INSERT INTO projectPerson ( projectID, personID ) VALUES ( $PROJECT, 1 );
      INSERT INTO experiment ( experimentID, projectID, runID, instrumentID, dateBegin, dateUpdated )
        VALUES ( $EXPERIMENT, $1, 'race-run', 1, NOW(), NOW() );
      SET FOREIGN_KEY_CHECKS = 1;"
}

# delete_project as the client calls it, after validate_user; prints the status
delete_call()
{
   q "CALL validate_user( '$GUID', '', 'pw' );
      CALL delete_project( '$GUID', 'pw', $PROJECT );" 2>&1 | tail -n 1
}

LINK="UPDATE experiment SET projectID = $PROJECT WHERE experimentID = $EXPERIMENT"

# A session that keeps its transaction open until hold_end
hold_start()
{
   mkfifo "$TMP/hold"
   "${MYSQL[@]}" -N -B "$DB" < "$TMP/hold" > "$TMP/hold.out" 2>&1 &
   HOLD_PID=$!
   exec 3> "$TMP/hold"
   HOLD_FD_OPEN=1
   echo "START TRANSACTION; $1;" >&3
}

hold_end()
{
   echo "COMMIT;" >&3
   exec 3>&-
   HOLD_FD_OPEN=0
   wait $HOLD_PID
   rm -f "$TMP/hold"
}

check()
{
   local name=$1 got=$2 want=$3
   if [ "$got" = "$want" ]; then
      echo "  ok    $name: $got"
   else
      echo "  FAIL  $name: got \"$got\", want \"$want\""
      FAILED=1
   fi
}

note()
{
   echo "  note  $*"
}

if ! "${MYSQL[@]}" -e "CREATE DATABASE \`$DB\`"; then
   echo "could not create database $DB; it must not exist yet"
   exit 2
fi
CREATED_DB=1

( cd "$ROOT" && "${MYSQL[@]}" "$DB" < us3.sql && "${MYSQL[@]}" "$DB" < us3_procedures.sql ) || exit 2
echo "server $( q 'SELECT VERSION()' )"

echo "already linked"
reset_rows $PROJECT
check "delete status" "$( delete_call )" 556
check "project owner link" "$( state )" "1 1 $PROJECT"

echo "empty"
reset_rows NULL
check "delete status" "$( delete_call )" 0
check "project owner link" "$( state )" "0 0 NULL"

echo "save first: the save's transaction is open when the delete starts"
reset_rows NULL
hold_start "$LINK"
wait_for "$HOLDER_LOCKED" 1 || note "the save did not start"
delete_call > "$TMP/delete.out" &
DELETE_PID=$!
wait_for "$LOCK_WAITS" 1 || note "the delete did not wait for the save"
hold_end
wait $DELETE_PID
check "save" "$( cat "$TMP/hold.out" )" ""
check "delete status" "$( cat "$TMP/delete.out" )" 556
check "project owner link" "$( state )" "1 1 $PROJECT"

echo "delete first: the delete holds the project when the save starts"
reset_rows NULL
# A third session holds the owner row, so that the delete stops at it
hold_start "SELECT COUNT(*) FROM projectPerson WHERE projectID = $PROJECT FOR UPDATE"
wait_for "$HOLDER_LOCKED" 1 || note "the holder did not start"
delete_call > "$TMP/delete.out" &
DELETE_PID=$!
wait_for "$LOCK_WAITS" 1 || note "the delete did not wait for the holder"
q "$LINK" > "$TMP/save.out" 2>&1 &
SAVE_PID=$!
wait_for "$LOCK_WAITS" 2 || note "the save did not wait for the delete"
hold_end
wait $DELETE_PID
wait $SAVE_PID
check "save" "$( sed -n 's/^ERROR \([0-9]*\).*/\1/p' "$TMP/save.out" )" 1452
check "delete status" "$( cat "$TMP/delete.out" )" 0
check "project owner link" "$( state )" "0 0 NULL"

echo "error: the delete times out waiting for the project"
reset_rows NULL
hold_start "SELECT COUNT(*) FROM project WHERE projectID = $PROJECT FOR UPDATE"
wait_for "$HOLDER_LOCKED" 1 || note "the holder did not start"
"${MYSQL[@]}" --force -N -B "$DB" > "$TMP/error.out" 2>&1 <<SQL
SET SESSION innodb_lock_wait_timeout = 1;
CALL validate_user( '$GUID', '', 'pw' );
CALL delete_project( '$GUID', 'pw', $PROJECT );
SELECT CONCAT( 'open transactions ', COUNT(*) ) FROM information_schema.INNODB_TRX
  WHERE trx_mysql_thread_id = CONNECTION_ID();
SQL
hold_end
check "delete" "$( sed -n 's/^ERROR \([0-9]*\).*/\1/p' "$TMP/error.out" )" 1205
check "transaction left open" "$( sed -n 's/^open transactions //p' "$TMP/error.out" )" 0
check "project owner link" "$( state )" "1 1 NULL"

# An empty project, so a delete that ran would remove it
for begin in "START TRANSACTION" "SET autocommit = 0"; do
   echo "caller's transaction ($begin): the caller edits the project, then deletes it"
   reset_rows NULL
   "${MYSQL[@]}" --force -N -B "$DB" > "$TMP/caller.out" 2>&1 <<SQL
$begin;
UPDATE project SET description = 'edited' WHERE projectID = $PROJECT;
CALL validate_user( '$GUID', '', 'pw' );
CALL delete_project( '$GUID', 'pw', $PROJECT );
SELECT CONCAT( 'last error ', @US3_LAST_ERROR );
ROLLBACK;
SQL
   check "delete status" "$( grep -x -- '-\{0,1\}[0-9]\{1,\}' "$TMP/caller.out" | tail -n 1 )" -1
   check "last error" "$( sed -n 's/^last error //p' "$TMP/caller.out" )" \
         "MySQL: delete_project cannot run inside an open transaction"
   check "description after the caller's rollback" \
         "$( q "SELECT description FROM project WHERE projectID = $PROJECT" )" "race test project"
   check "project owner link" "$( state )" "1 1 NULL"
done

if [ $FAILED = 0 ]; then
   echo "PASS"
else
   echo "FAIL"
fi
exit $FAILED
