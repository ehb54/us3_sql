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

For a fresh instance or data import, keep writers stopped. Load us3.sql,
us3_procedures.sql and any instance data, then run us3_counter_reset.sql
as the loading account before installing us3_row_version_triggers.sql.
Check that the next version exceeds every loaded rowVersion and the next IDs
for autoflow, autoflowAnalysis and autoflowGMPReportEsign exceed the maximum
IDs in their respective history tables. Verify the triggers before enabling
writes. If interrupted after data loading, verify the load is complete before
repeating the counter reset and trigger installation. The reset only raises
counters. Restore the pre-upgrade backup if the migration is incomplete.
