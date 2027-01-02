readme.txt

US3 Database and Stored Procedures Reference

For notes and a US3 Stored Procedures API reference see the US3 wiki.

the new instance creation relies on the database definition
(us3.sql), all the stored procedures, and the lims code to create a new
instance. The way I do it, I become the us3 user and run the
update-local.sh script first thing. This will update the us3 user's copy of
all of these files from subversion. Then I run the create new instance
stuff.

If any time you forget to update the code first it's not a terribly big
deal. You can do a subversion update of the lims code, and you can update
the stored procedures like this:

mysql -u user -p database <us3_procedures.sql

That file sources all the other sql files. If the us3.sql file was out of
date it's a little more difficult, because there are some records that get
populated in there as part of the setup process too. However, I believe I
have scripts that can be used to refresh that too.

Before installing the 4.3.0 procedures, the instance administrator should
check for an existing experiment 1 in each database.

SELECT experimentID, runID, label, dateBegin FROM experiment WHERE experimentID = 1;

Keep any matching record and its links. Experiment 1 now has the same
ownership and access checks as every other experiment. Older desktops
can still pass 1 when creating a standalone solution.

Since 4.3.0 the procedures use tables and columns that us3.sql creates and an
in-place upgrade adds (row versions, run ID reservations, report links). Reload
them on an existing instance only after it has the release's schema. Use
us3lims_dbutils' uslims_upgrade.php for upgrades. Never reload us3.sql over
an existing instance.

Run IDs are unique per investigator using the database collation. Different
investigators may use the same name. Older experiments sharing a name for one
investigator are preserved. get_experiment_info_by_runID returns DUPFIELD
(403) without an experiment row for an ambiguous match. Identify the intended
experiment by ID before resolving duplicate names. A save cannot replace a
stored experiment GUID. A legacy blank GUID may be assigned once.

Reservations follow the investigator account. If the existing account policy
allows deletion, its reservations are removed with it. This foreign key does
not delete experiments or change other account deletion rules.

For a fresh instance or data import, keep writers stopped. Load us3.sql,
load and repair the instance data, then load us3_procedures.sql. Run us3_counter_reset.sql
as the loading account before installing us3_row_version_triggers.sql.
Check that the next version exceeds every loaded rowVersion and the next IDs
for autoflow, autoflowAnalysis and autoflowGMPReportEsign exceed the maximum
IDs in their respective history tables. Verify the triggers before enabling
writes. If interrupted after data loading, verify the load is complete before
repeating the counter reset and trigger installation. The reset only raises
counters. Restore the pre-upgrade backup if the migration is incomplete.

Upgrading an existing database for co-sedimenting buffer components

Do these steps in this order. Never load the whole of us3.sql into an
existing database, since it drops and recreates the tables.

1. Check that the database defaults are utf8mb4 and utf8mb4_unicode_ci,
   because buffercosedLink inherits them:

   SELECT DEFAULT_CHARACTER_SET_NAME, DEFAULT_COLLATION_NAME
   FROM information_schema.SCHEMATA WHERE SCHEMA_NAME = DATABASE();

   If they differ, set them as us3.sql does before creating the table:

   ALTER DATABASE CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;

2. From us3.sql, run only the statement that creates the table,
   CREATE TABLE IF NOT EXISTS buffercosedLink (...) ENGINE = InnoDB;
   Leave out the DROP TABLE IF EXISTS buffercosedLink ; line before it.

3. Reload the stored procedures:

   mysql -u user -p database <us3_procedures.sql

Do not reload the procedures before the table exists. delete_buffer then
fails with MySQL error 1146 after it has already removed the buffer's
ordinary ingredients from bufferLink, and it has no transaction to roll
that back.

A development database already at version 4.3.0 needs these steps too.
In-place upgrades of such a database stop until buffercosedLink exists.

Recovering an interrupted signature on an older desktop

A legacy signer can leave autoflowStages.esigning set to STARTED. This
flag has no automatic expiry. Confirm the run ID with the reviewer and
verify that no one is still signing. Until a client provides recovery,
an instance administrator with database support should use one connection
and bind the administrator's person GUID, password and numeric autoflow ID
to the statement below. Keep credentials out of command history and logs.

  START TRANSACTION;
  CALL claim_break(?, ?, 'esigning', ?);

Commit only if status is 0 and holder is STARTED. Otherwise roll back,
including on errors or an unexpected holder. Check the recorded signatures
before asking the reviewer to retry. This releases the stage lock only.
