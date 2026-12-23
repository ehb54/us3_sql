#!/bin/bash
# Usage: bash test/chromatic_profile.sh NEW_DATABASE [mysql client options]
# Creates a disposable instance and exercises the public procedures on MariaDB.
set -euo pipefail
cd "$(dirname "$0")/.."
db=${1:?provide a new database name}
shift
[[ $db =~ ^[A-Za-z0-9_]+$ ]] || exit 2
client=(mysql "$@" -NBr)
"${client[@]}" -e "CREATE DATABASE \`$db\`"
trap '"${client[@]}" -e "DROP DATABASE \`$db\`"' EXIT
query() { "${client[@]}" "$db" "$@"; }
query < us3.sql
query < us3_procedures.sql

admin=11111111-1111-1111-1111-111111111111
reader=22222222-2222-2222-2222-222222222222
query <<SQL
INSERT INTO people (personGUID, fname, lname, email, password, activated, account_enabled,
                    userlevel, gmpReviewerRole, authenticatePAM, userNamePAM) VALUES
  ('$admin','Admin','Test','admin@test.invalid',MD5('pw'),1,1,3,'NONE',0,'admin'),
  ('$reader','Reader','Test','reader@test.invalid',MD5('pw'),1,1,2,'NONE',0,'reader');
INSERT INTO instrument (instrumentID, labID, name, RadCalWvl, chromaticAB)
  VALUES (101,1,'A',250,'legacy'), (102,1,'B',NULL,NULL);
SQL

expect() {
    local actual
    actual=$(query -e "$2")
    if [[ $actual != "$1" ]]; then
        printf 'FAIL %.150s\nexpected %.120s, got %.120s\n' "$2" "$1" "$actual" >&2
        exit 1
    fi
}
add="CALL add_instrument_chromatic_profile('$admin','pw'"
get="CALL get_instrument_chromatic_profile('$reader','pw'"
a='2020-03-15 09:00:00'
gap='2020-03-15 10:00:00'
b='2020-03-15 11:00:00'
zero=$(printf '(%s,0) ' {190..800})
zero=${zero% }
profile=${zero/190,0/190,0.001}
list="CALL list_instrument_chromatic_profiles('$reader','pw'"
expect 104 "CALL get_lims_features('$reader','bad')"
expect $'0\nlims\t'"$(cut -d. -f1,2 VERSION)"$'\ndated_calibration\t1' "CALL get_lims_features('$reader','pw')"
expect 5 "SELECT COUNT(*) FROM (
    SELECT routine_name FROM information_schema.routines WHERE routine_schema=DATABASE() AND routine_name IN
      ('add_instrument_chromatic_profile','record_instrument_optical_service',
       'get_instrument_chromatic_profile','list_instrument_chromatic_profiles')
    UNION ALL SELECT table_name FROM information_schema.tables
      WHERE table_schema=DATABASE() AND table_name='instrumentChromaticProfile') AS dated_calibration"
expect 104 "CALL list_instrument_chromatic_profiles('$reader','bad',101)"
expect 0 "$list,101)"
expect 201 "CALL add_instrument_chromatic_profile('$reader','pw',101,'$a',NULL,NULL)"
expect 104 "CALL get_instrument_chromatic_profile('$reader','bad',101,'$a')"
expect 404 "$add,101,NULL,NULL,NULL)"
expect 404 "$add,101,'$a',250,NULL)"
expect 404 "$add,101,'$a',NULL,'$zero')"
expect 404 "$add,101,'$a',801,'$zero')"
expect 404 "$add,101,'$a',250,'')"
expect 301 "$add,999,'$a',250,'$zero')"
expect 0 "$add,101,'$a',250,'$profile')"
expect 0 "$add,101,'$b',250,'$zero')"
expect 201 "CALL record_instrument_optical_service('$reader','pw',101,'$gap')"
expect 0 "CALL record_instrument_optical_service('$admin','pw',101,'$gap')"
expect 402 "CALL record_instrument_optical_service('$admin','pw',101,'$gap')"
expect 0 "$add,102,'$a',260,'$zero')"
expect 402 "$add,101,'$a',NULL,NULL)"
expect $'250\tlegacy' "SELECT RadCalWvl, chromaticAB FROM instrument WHERE instrumentID=101"
expect 0 "CALL update_instrument_new('$admin','pw',101,'Edited','SN',1,'host',1,'db','user','pw',
    'UV/visible','(not installed)','(not installed)',260,'changed',2)"
expect 301 "$get,101,NULL)"
expect 301 "$get,101,'2020-03-15 08:59:59.999999')"
first=$'0\n'"$a.000000"$'\t250\t'"$profile"
service=$'0\n'"$gap.000000"$'\tNULL\tNULL'
expect "$first" "$get,101,'$a')"
expect "$first" "SET time_zone='+09:00'; $get,101,'2020-03-15 09:59:59.999999')"
expect "$service" "$get,101,'$gap')"
expect "$service" "$get,101,'2020-03-15 10:59:59')"
expect $'0\n'"$b.000000"$'\t250\t'"$zero" "$get,101,'$b')"
expect $'0\n'"$a.000000"$'\t260\t'"$zero" "$get,102,'$b')"
expect 0 "$add,101,'2099-01-01',250,'$zero')"
future=$'0\n2099-01-01 00:00:00.000000\t250\t'"$zero"$'\tscheduled'
expect "$future"$'\n'"$b.000000"$'\t250\t'"$zero"$'\tcurrent\n'"$gap.000000"$'\tNULL\tNULL\tpast\n'"$a.000000"$'\t250\t'"$profile"$'\tpast' \
    "SET time_zone='-08:00'; $list,101)"
expect 0 "CALL record_instrument_optical_service('$admin','pw',102,'$gap')"
expect "$service"$'\tcurrent\n'"$a.000000"$'\t260\t'"$zero"$'\tpast' "$list,102)"
echo 'Chromatic profile history passed'
