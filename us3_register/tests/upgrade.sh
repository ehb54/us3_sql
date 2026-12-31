#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
db=$(docker run --rm -d --network none -e MYSQL_ALLOW_EMPTY_PASSWORD=1 "${1:-mariadb:10.5.29}")
trap 'docker stop -t 5 "$db" >/dev/null' EXIT
sql() { docker exec -i "$db" mariadb -BNr --default-character-set=utf8mb4 "$@"; }
run_sql() { sql us3_register -e "$1"; }
schema() { docker exec "$db" mariadb-dump --skip-comments --skip-dump-date --databases us3_register; }
for i in {1..60}; do
    if docker exec "$db" mariadb -h127.0.0.1 -e 'SELECT 1' >/dev/null 2>&1; then break; fi
    sleep 1
done
sql -e 'SELECT VERSION()'
for fixture in absent empty populated interrupted; do
    sql -e 'DROP DATABASE IF EXISTS us3_register'
    if [[ $fixture != absent ]]; then sql < legacy.sql; fi
    if [[ $fixture == populated || $fixture == interrupted ]]; then
        run_sql "INSERT INTO people (personID,email,city,random,validated) VALUES (42,'lab+old@example.invalid','Montréal',13579,'y');
            INSERT INTO license (licenseID,personID,os,expiration) VALUES (17,42,'linux','Sun Dec 20 2026')"
        backup=$(schema)
        before=$(run_sql "SELECT personID,email,city,random,validated,people.time,licenseID,os,expiration,license.time FROM people JOIN license USING(personID)")
    fi
    if [[ $fixture == interrupted ]]; then
        run_sql 'ALTER TABLE people ENGINE=InnoDB, CONVERT TO CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci'
    fi
    sql < ../us3_register.sql
    [[ $(run_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=DATABASE() AND engine='InnoDB'") == 5 ]]
    [[ $(run_sql "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema=DATABASE() AND table_collation='utf8mb4_unicode_ci' AND table_name IN ('people','license')") == 2 ]]
    run_sql "ALTER TABLE registration_device ADD COLUMN user_code CHAR(10) NOT NULL UNIQUE;
        INSERT INTO registration_device(device_hash,user_code,expires_at,next_poll)
          VALUES(UNHEX(REPEAT('03',32)),'0123456789',600,5);
        ALTER TABLE registration_challenge DROP COLUMN pending_profile;
        INSERT INTO registration_challenge VALUES (UNHEX(REPEAT('01',32)),'test@example.invalid',100,1,UNHEX(REPEAT('02',32)))"
    sql < ../us3_register.sql
    [[ $(run_sql 'SELECT COUNT(*) FROM registration_challenge WHERE pending_profile IS NULL') == 1 ]]
    [[ -z $(run_sql "SHOW COLUMNS FROM registration_device LIKE 'user_code'") ]]
    [[ $(run_sql "SELECT COUNT(*) FROM registration_device WHERE device_hash=UNHEX(REPEAT('03',32)) AND expires_at=600 AND next_poll=5") == 1 ]]
    upgraded=$(schema)
    sql < ../us3_register.sql
    [[ $(schema) == "$upgraded" ]]
    if [[ $fixture == populated || $fixture == interrupted ]]; then
        [[ $(run_sql "SELECT personID,email,city,random,validated,people.time,licenseID,os,expiration,license.time FROM people JOIN license USING(personID)") == "$before" ]]
        run_sql "INSERT INTO people(email) VALUES('after@example.invalid')"
        # Full restore discards later writes. Only the isolated test database is dropped.
        sql -e 'DROP DATABASE us3_register'
        sql <<<"$backup"
        [[ $(schema) == "$backup" ]]
        sql < ../us3_register.sql
    fi
    echo "PASS $fixture"
done
for problem in duplicate orphan partial; do
    sql -e 'DROP DATABASE us3_register'
    sql < legacy.sql
    case $problem in
        duplicate) run_sql "INSERT INTO people(email) VALUES('a@example.invalid'),('A@example.invalid')" ;;
        orphan) run_sql 'INSERT INTO license(personID) VALUES(123)' ;;
        partial) run_sql 'DROP TABLE people' ;;
    esac
    baseline=$(schema)
    if sql < ../us3_register.sql 2>/dev/null; then exit 1; fi
    [[ $(schema) == "$baseline" ]]
    echo "PASS rejected $problem"
done
