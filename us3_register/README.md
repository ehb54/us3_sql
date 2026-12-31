# UltraScan registration database

This is independent of institutional installations. Use MariaDB 10.5.29 or a rehearsed compatible release. The supported source is the two-table schema in tests/legacy.sql or a fresh install. Keep new writers disabled. Confirm SHOW CREATE TABLE, review stored encodings, duplicate addresses and confirmation IDs, orphan licenses, ambiguous grant counts and available disk space on a restricted copy before scheduling downtime. Stop on unreviewed differences. Do not export real records to development.

Pause **all** registration writers, confirm quiescence and keep them stopped through verification. Use protected database client configuration and a restricted encrypted backup location. DDL is not transactional.

    umask 077
    mariadb-dump --lock-all-tables --databases us3_register > "$BACKUP"
    mariadb < us3_register.sql

Skip the dump only on a verified fresh installation. Check the dump exit status and rehearse restoring it on an isolated server before upgrade. Never use --force. The script converts existing people and license tables to InnoDB and utf8mb4, preserves old keys and text dates, and adds web metadata. NULL registration_id means legacy. Web writes set web_person to personID and must hold the shared registration lock. Keep the three registration tables private. Verify IDs, counts, timestamps, encodings, constraints and second run against the preflight snapshot. After interruption rerun only with a known matching intermediate schema and an intact backup.

## Rollback

Before reopening writes restore the verified dump into a **clean** isolated replacement database server with the original permissions and settings using `mariadb < "$BACKUP"`. Verify the old schema and records with the legacy handlers and switch back. Never import onto the upgraded schema as that leaves additional tables. After new writes, disable v1 and retain the compatible database and web handlers. A snapshot restore would lose newer registrations. Reconcile all subsequent writes before switching. Never feed a production backup to tests.

Run `tests/upgrade.sh` from this directory for a disposable Docker rehearsal. The synthetic post-upgrade record is deliberately discarded in the isolated restore to prove the rollback boundary.

## Desktop confirmation

Run the upgrade before deploying the profile-aware website. Existing challenge
rows retain a null pending profile. The new nullable column holds unverified
registration details until confirmation or expiry cleanup. Keep this table
out of reporting. Schedule deletion of expired challenges even on idle sites
with `DELETE FROM us3_register.registration_challenge WHERE expires_at <= UNIX_TIMESTAMP()`.
Verified reports use people and license, including the selected academic or
commercial license type. Older incomplete profiles are completed at renewal.

For earlier development installs, deploy the matching website while the writers
are paused. The migration removes the unused manual pairing column from
registration_device. Existing email requests retain their internal identifiers.
Do not resume a website build that inserts the removed column.
