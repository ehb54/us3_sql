#!/bin/bash
# Regression test for the co-sedimenting buffer component procedures
# (ultrascan-tickets#121, ultrascan-tickets#1484).
#
# Covers adding, reading and listing components; refused GUIDs, NULLs, users
# and buffers; rollback of a caller's transaction; and the two ways a desktop
# edits a buffer.  Older desktops call only delete_buffer_components, which
# must keep the co-sedimenting components.  Newer ones also call
# delete_buffer_cosed_components to replace them.  delete_buffer removes both.
#
# usage: test/cosed_buffer_procs.sh <database> <mysql client options>
#   e.g. test/cosed_buffer_procs.sh us3_cosed_test -h127.0.0.1 -uroot -psecret
#
# The database must not exist yet.  The test creates it from us3.sql and
# us3_procedures.sql in this checkout, and drops it at the end; set KEEP_DB=1
# to keep it.  The account needs CREATE, DROP and CREATE ROUTINE.  The server
# must run in strict mode, which is its default.

set -u

if [ $# -lt 1 ]; then
   sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'
   exit 2
fi

DB=$1
shift
MYSQL=( mysql "$@" )
ROOT=$( cd "$( dirname "$0" )/.." && pwd )
FAILED=0
# Set only once this run has created the database, so cleanup never drops
# one it did not create, whatever the environment holds
CREATED_DB=0

OWNER=11111111-1111-1111-1111-111111111111
ADMIN=22222222-2222-2222-2222-222222222222
OTHER=33333333-3333-3333-3333-333333333333

# A: private, the owner's.  B: private, the other user's.  C: public, the owner's
BUF_A=1
BUF_B=2
BUF_C=3
NO_BUF=999

COMP_A1=11
COMP_A2=12
COMP_C1=31

NEW_GUID=cccccccc-0000-0000-0000-000000000099

if ! [[ $DB =~ ^[A-Za-z0-9_]+$ ]]; then
   echo "database name must be letters, digits and _ only: $DB"
   exit 2
fi

cleanup()
{
   if [ "${KEEP_DB:-0}" != 1 ] && [ $CREATED_DB = 1 ]; then
      "${MYSQL[@]}" -e "DROP DATABASE \`$DB\`"
   fi
}
trap cleanup EXIT

# Runs SQL in the test database and prints the result rows and any errors
q()
{
   "${MYSQL[@]}" -N -B "$DB" -e "$1" 2>&1 |
      grep -v -e '^mysql: \[Warning\]' -e '^mysql: Deprecated program name' \
              -e '^WARNING: option --ssl-verify-server-cert'
}

# The status a procedure call returns, which is its first row
status()
{
   q "$1" | head -n 1
}

check()
{
   local name=$1 got=$2 want=$3
   if [ "$got" = "$want" ]; then
      echo "  ok    $name: ${got//$'\n'/ | }"
   else
      echo "  FAIL  $name: got \"$got\", want \"$want\""
      FAILED=1
   fi
}

# Procedure calls.  The first two arguments are always personGUID and password
add_call()     # guid pw componentGUID bufferID name overlaying
{
   echo "CALL add_cosed_component( '$1', '$2', '$3', $4, '$5', 0.5, 4.5, 6.5, $6,
                                   '1 0 0 0 0 0', '1 0 0 0 0 0', 0.72 )"
}

update_call()  # guid pw bufferID componentID name overlaying
{
   echo "CALL update_cosed_component( '$1', '$2', $3, $4, '$5', 0.25, 2.5, 3.5, $6,
                                      '2 0 0 0 0 0', '2 0 0 0 0 0', 0.55 )"
}

id_call()     { echo "CALL get_cosed_componentID( '$1', '$2', '$3' )"; }
info_call()   { echo "CALL get_cosed_component_info( '$1', '$2', $3 )"; }
list_call()   { echo "CALL get_cosed_components( '$1', '$2', $3 )"; }
links_call()  { echo "CALL delete_buffer_components( '$1', '$2', $3 )"; }
coseds_call() { echo "CALL delete_buffer_cosed_components( '$1', '$2', $3 )"; }
buffer_call() { echo "CALL delete_buffer( '$1', '$2', $3 )"; }

# Every column of a buffer's co-sedimenting components
cosed_rows()
{
   q "SELECT * FROM buffercosedLink WHERE bufferID = $1 ORDER BY cosedComponentID"
}

# A buffer's rows: "<buffer> <bufferPerson> <bufferLink> <buffercosedLink>"
counts_sql()
{
   echo "SELECT CONCAT_WS( ' ',
      ( SELECT COUNT(*) FROM buffer          WHERE bufferID = $1 ),
      ( SELECT COUNT(*) FROM bufferPerson    WHERE bufferID = $1 ),
      ( SELECT COUNT(*) FROM bufferLink      WHERE bufferID = $1 ),
      ( SELECT COUNT(*) FROM buffercosedLink WHERE bufferID = $1 ) )"
}

counts()
{
   q "$( counts_sql "$1" )"
}

# Everything the buffer procedures can change
snapshot()
{
   q "SELECT * FROM buffer          ORDER BY bufferID;
      SELECT * FROM bufferPerson    ORDER BY bufferID;
      SELECT * FROM bufferLink      ORDER BY bufferID, bufferComponentID;
      SELECT * FROM buffercosedLink ORDER BY cosedComponentID;"
}

# Three users and three buffers.  A has two ordinary and two co-sedimenting
# components, C has one of each and B has none
reset_rows()
{
   local out
   out=$( q "DELETE FROM buffercosedLink;
      DELETE FROM bufferLink;
      DELETE FROM bufferPerson;
      DELETE FROM buffer;
      DELETE FROM bufferComponent WHERE bufferComponentID IN ( 900001, 900002 );
      DELETE FROM people;
      INSERT INTO people ( personID, personGUID, fname, lname, email, password, activated,
                           account_enabled, userlevel, gmpReviewerRole, authenticatePAM, userNamePAM )
        VALUES ( 1, '$OWNER', 'Buffer', 'Owner', 'owner@test.invalid', MD5( 'pw' ), 1, 1, 2, 'NONE', 0, 'owner' ),
               ( 2, '$ADMIN', 'Buffer', 'Admin', 'admin@test.invalid', MD5( 'pw' ), 1, 1, 3, 'NONE', 0, 'admin' ),
               ( 3, '$OTHER', 'Other',  'User',  'other@test.invalid', MD5( 'pw' ), 1, 1, 2, 'NONE', 0, 'other' );
      INSERT INTO bufferComponent ( bufferComponentID, description )
        VALUES ( 900001, 'test salt' ), ( 900002, 'test buffer' );
      INSERT INTO buffer ( bufferID, bufferGUID, description )
        VALUES ( $BUF_A, 'bbbbbbbb-0000-0000-0000-000000000001', 'private A' ),
               ( $BUF_B, 'bbbbbbbb-0000-0000-0000-000000000002', 'private B' ),
               ( $BUF_C, 'bbbbbbbb-0000-0000-0000-000000000003', 'public C' );
      INSERT INTO bufferPerson ( bufferID, personID, private )
        VALUES ( $BUF_A, 1, 1 ), ( $BUF_B, 3, 1 ), ( $BUF_C, 1, 0 );
      INSERT INTO bufferLink ( bufferID, bufferComponentID, concentration )
        VALUES ( $BUF_A, 900001, 100 ), ( $BUF_A, 900002, 20 ), ( $BUF_C, 900001, 50 );
      INSERT INTO buffercosedLink ( cosedComponentID, cosedComponentGUID, bufferID, name, concentration,
                                    s_value, d_value, density, viscosity, overlaying, vbar )
        VALUES ( $COMP_A1, 'cccccccc-0000-0000-0000-000000000011', $BUF_A, 'zeta',  1.5, 0.5, 10.5,
                 '1 0 0 0 0 0', '1 0 0 0 0 0', 0, 0.5 ),
               ( $COMP_A2, 'cccccccc-0000-0000-0000-000000000012', $BUF_A, 'alpha', 2.5, 1.5, 11.5,
                 '1 0 0 0 0 0', '1 0 0 0 0 0', 1, 0.6 ),
               ( $COMP_C1, 'cccccccc-0000-0000-0000-000000000031', $BUF_C, 'gamma', 3.5, 2.5, 12.5,
                 '1 0 0 0 0 0', '1 0 0 0 0 0', 0, 0.7 );" )
   if [ -n "$out" ]; then
      echo "could not seed the test rows: $out"
      exit 2
   fi
}

if ! "${MYSQL[@]}" -e "CREATE DATABASE \`$DB\`"; then
   echo "could not create database $DB; it must not exist yet"
   exit 2
fi
CREATED_DB=1

( cd "$ROOT" && "${MYSQL[@]}" "$DB" < us3.sql && "${MYSQL[@]}" "$DB" < us3_procedures.sql ) || exit 2
echo "server $( q 'SELECT VERSION()' )"

echo "1. add, look up, read and list"
reset_rows
q "DELETE FROM buffercosedLink"
GUID1=cccccccc-0000-0000-0000-000000000101
GUID2=cccccccc-0000-0000-0000-000000000102
# Added out of name order; twelve digits would not survive a FLOAT column
OUT=$( q "CALL add_cosed_component( '$OWNER', 'pw', '$GUID1', $BUF_A, 'zeta', 0.123456789012, 4.56789012345,
             7.89012345678, 1, '1.1 0.2 0 0 0 0', '1.3 0.4 0 0 0 0', 0.623456789012 );
          SELECT last_insertID();" )
ID1=$( echo "$OUT" | sed -n 2p )
check "add status" "$( echo "$OUT" | head -n 1 )" 0
check "add returns an ID" "$( [[ $ID1 =~ ^[1-9][0-9]*$ ]] && echo yes || echo "no: $ID1" )" yes
OUT=$( q "$( add_call "$OWNER" pw $GUID2 $BUF_A alpha 0 ); SELECT last_insertID();" )
ID2=$( echo "$OUT" | sed -n 2p )
check "second add status" "$( echo "$OUT" | head -n 1 )" 0
check "look up by GUID" "$( q "$( id_call "$OWNER" pw $GUID1 )" )" "$( printf '0\n%s' "$ID1" )"
check "info" "$( q "$( info_call "$OWNER" pw "$ID1" )" )" \
      "$( printf '0\nzeta\t0.123456789012\t4.56789012345\t7.89012345678\t1.1 0.2 0 0 0 0\t1.3 0.4 0 0 0 0\t1\t%s\t0.623456789012' $GUID1 )"
check "list, ordered by name" "$( q "$( list_call "$OWNER" pw $BUF_A )" )" \
      "$( printf '0\n%s\talpha\t1 0 0 0 0 0\t1 0 0 0 0 0\t0.5\t4.5\t6.5\t0\t0.72\n%s\tzeta\t1.3 0.4 0 0 0 0\t1.1 0.2 0 0 0 0\t0.123456789012\t4.56789012345\t7.89012345678\t1\t0.623456789012' "$ID2" "$ID1" )"

echo "2. refused GUIDs"
reset_rows
BEFORE=$( snapshot )
check "duplicate GUID" \
      "$( status "$( add_call "$OWNER" pw cccccccc-0000-0000-0000-000000000011 $BUF_A copy 0 )" )" 402
check "empty GUID" "$( status "$( id_call "$OWNER" pw '' )" )" 105
check "blank GUID" "$( status "$( id_call "$OWNER" pw '   ' )" )" 105
check "unknown GUID" "$( status "$( id_call "$OWNER" pw $NEW_GUID )" )" 301
check "malformed GUID" "$( status "$( add_call "$OWNER" pw not-a-guid $BUF_A bad 0 )" )" 204
check "rows unchanged" "$( snapshot )" "$BEFORE"

echo "3. permissions and privacy"
reset_rows
check "owner info" "$( status "$( info_call "$OWNER" pw $COMP_A1 )" )" 0
check "owner list" "$( status "$( list_call "$OWNER" pw $BUF_A )" )" 0
check "owner add" "$( status "$( add_call "$OWNER" pw $NEW_GUID $BUF_A mine 0 )" )" 0
check "owner update" "$( status "$( update_call "$OWNER" pw $BUF_A $COMP_A1 mine2 1 )" )" 0
check "owner updated row" \
      "$( q "SELECT name, concentration, s_value, d_value, density, viscosity, overlaying, vbar
             FROM buffercosedLink WHERE cosedComponentID = $COMP_A1" )" \
      "$( printf 'mine2\t0.25\t2.5\t3.5\t2 0 0 0 0 0\t2 0 0 0 0 0\t1\t0.55' )"
check "owner delete components" "$( status "$( links_call "$OWNER" pw $BUF_A )" )" 0
check "owner delete co-sedimenting" "$( status "$( coseds_call "$OWNER" pw $BUF_A )" )" 0

reset_rows
check "admin info" "$( status "$( info_call "$ADMIN" pw $COMP_A1 )" )" 0
check "admin list" "$( status "$( list_call "$ADMIN" pw $BUF_A )" )" 0
check "admin add" "$( status "$( add_call "$ADMIN" pw $NEW_GUID $BUF_A theirs 0 )" )" 0
check "admin update" "$( status "$( update_call "$ADMIN" pw $BUF_A $COMP_A1 theirs2 0 )" )" 0
check "admin delete components" "$( status "$( links_call "$ADMIN" pw $BUF_A )" )" 0
check "admin delete co-sedimenting" "$( status "$( coseds_call "$ADMIN" pw $BUF_A )" )" 0
check "admin delete buffer" "$( status "$( buffer_call "$ADMIN" pw $BUF_A )" )" 0

reset_rows
BEFORE=$( snapshot )
check "non-owner private info" "$( q "$( info_call "$OTHER" pw $COMP_A1 )" )" 201
check "non-owner private list" "$( q "$( list_call "$OTHER" pw $BUF_A )" )" 201
check "non-owner public info" "$( status "$( info_call "$OTHER" pw $COMP_C1 )" )" 0
check "non-owner public list" "$( status "$( list_call "$OTHER" pw $BUF_C )" )" 0
for target in "private $BUF_A $COMP_A1" "public $BUF_C $COMP_C1"; do
   read -r kind buf comp <<< "$target"
   check "non-owner $kind add" "$( status "$( add_call "$OTHER" pw $NEW_GUID "$buf" no 0 )" )" 201
   check "non-owner $kind update" "$( status "$( update_call "$OTHER" pw "$buf" "$comp" no 0 )" )" 201
   check "non-owner $kind delete components" "$( status "$( links_call "$OTHER" pw "$buf" )" )" 201
   check "non-owner $kind delete co-sedimenting" "$( status "$( coseds_call "$OTHER" pw "$buf" )" )" 201
   check "non-owner $kind delete buffer" "$( status "$( buffer_call "$OTHER" pw "$buf" )" )" 201
done

# Reads that verify the user first report the bad password (104); the rest
# report the refusal (201)
check "bad password look up" \
      "$( q "$( id_call "$OWNER" wrong cccccccc-0000-0000-0000-000000000011 )" )" 104
check "bad password info" "$( q "$( info_call "$OWNER" wrong $COMP_A1 )" )" 104
check "bad password private list" "$( q "$( list_call "$OWNER" wrong $BUF_A )" )" 201
check "bad password public list" "$( q "$( list_call "$OWNER" wrong $BUF_C )" )" 104
check "bad password add" "$( status "$( add_call "$OWNER" wrong $NEW_GUID $BUF_A no 0 )" )" 201
check "bad password update" "$( status "$( update_call "$OWNER" wrong $BUF_A $COMP_A1 no 0 )" )" 201
check "bad password delete components" "$( status "$( links_call "$OWNER" wrong $BUF_A )" )" 201
check "bad password delete co-sedimenting" "$( status "$( coseds_call "$OWNER" wrong $BUF_A )" )" 201
check "bad password delete buffer" "$( status "$( buffer_call "$OWNER" wrong $BUF_A )" )" 201

check "no component info" "$( q "$( info_call "$OWNER" pw 999 )" )" 301
check "no buffer list" "$( q "$( list_call "$OWNER" pw $NO_BUF )" )" 501
check "no buffer add" "$( status "$( add_call "$OWNER" pw $NEW_GUID $NO_BUF no 0 )" )" 501
check "no buffer update" "$( status "$( update_call "$OWNER" pw $NO_BUF $COMP_A1 no 0 )" )" 501
check "no buffer delete components" "$( status "$( links_call "$OWNER" pw $NO_BUF )" )" 501
check "no buffer delete co-sedimenting" "$( status "$( coseds_call "$OWNER" pw $NO_BUF )" )" 501
check "no buffer delete buffer" "$( status "$( buffer_call "$OWNER" pw $NO_BUF )" )" 501
check "rows unchanged by every refusal" "$( snapshot )" "$BEFORE"

echo "4. update through the wrong buffer"
reset_rows
BEFORE=$( snapshot )
check "owner of B updates A's component" \
      "$( status "$( update_call "$OTHER" pw $BUF_B $COMP_A1 stolen 0 )" )" 502
check "rows unchanged" "$( snapshot )" "$BEFORE"

echo "5. NULL in a NOT NULL column"
reset_rows
BEFORE=$( snapshot )
check "add with NULL overlaying" "$( status "$( add_call "$OWNER" pw $NEW_GUID $BUF_A null NULL )" )" 401
check "update with NULL overlaying" \
      "$( status "$( update_call "$OWNER" pw $BUF_A $COMP_A2 null NULL )" )" 401
check "rows unchanged" "$( snapshot )" "$BEFORE"

echo "6. rollback of the caller's transaction"
reset_rows
BEFORE=$( snapshot )
OUT=$( q "START TRANSACTION;
          $( links_call "$OWNER" pw $BUF_A );
          $( coseds_call "$OWNER" pw $BUF_A );
          $( add_call "$OWNER" pw $NEW_GUID $BUF_A fresh 0 );
          $( counts_sql $BUF_A );
          ROLLBACK;" )
check "statuses and counts inside it" "$OUT" "$( printf '0\n0\n0\n1 1 0 1' )"
check "rows restored" "$( snapshot )" "$BEFORE"

echo "7. older desktop edit keeps the co-sedimenting components"
reset_rows
BEFORE=$( cosed_rows $BUF_A )
check "delete components" "$( status "$( links_call "$OWNER" pw $BUF_A )" )" 0
check "buffer person link cosed" "$( counts $BUF_A )" "1 1 0 2"
check "co-sedimenting rows untouched" "$( cosed_rows $BUF_A )" "$BEFORE"

echo "8. newer desktop edit replaces both"
reset_rows
check "delete components" "$( status "$( links_call "$OWNER" pw $BUF_A )" )" 0
check "delete co-sedimenting" "$( status "$( coseds_call "$OWNER" pw $BUF_A )" )" 0
check "buffer person link cosed" "$( counts $BUF_A )" "1 1 0 0"
check "delete co-sedimenting again" "$( status "$( coseds_call "$OWNER" pw $BUF_A )" )" 0
check "delete for a buffer with none" "$( status "$( coseds_call "$OTHER" pw $BUF_B )" )" 0
check "other buffer untouched" "$( counts $BUF_C )" "1 1 1 1"

echo "9. delete_buffer removes everything"
reset_rows
check "delete buffer" "$( status "$( buffer_call "$OWNER" pw $BUF_A )" )" 0
check "buffer person link cosed" "$( counts $BUF_A )" "0 0 0 0"
check "other buffer untouched" "$( counts $BUF_C )" "1 1 1 1"

if [ $FAILED = 0 ]; then
   echo "PASS"
else
   echo "FAIL"
fi
exit $FAILED
