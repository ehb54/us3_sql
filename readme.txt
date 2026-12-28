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

Since 4.3.0 the procedures use tables and columns that us3.sql creates and an
in-place upgrade adds (row versions, run ID reservations, report links). Reload
them on an existing instance only after it has the release's schema. Use
us3lims_dbutils' uslims_upgrade.php for upgrades. It loads the procedures
before the row-version triggers. Never reload us3.sql over an existing instance.

For a fresh instance or data import, keep writers stopped. Load us3.sql,
us3_procedures.sql and any instance data, then run us3_counter_reset.sql
as the loading account before installing us3_row_version_triggers.sql.
Check that the next version exceeds every loaded rowVersion and the next IDs
for autoflow, autoflowAnalysis and autoflowGMPReportEsign exceed the maximum
IDs in their respective history tables. Verify the triggers before enabling
writes. If interrupted after data loading, verify the load is complete before
repeating the counter reset and trigger installation. The reset only raises
counters. Restore the pre-upgrade backup if the migration is incomplete.

Signed GMP evidence. Triggers refuse changes to signed report evidence, and the web account can only read
and add rows to autoflowGMPReportEsignHistory. Before upgrading a production instance, run the read-only report of
signing anomalies already stored (it changes nothing; a section with no rows has no findings):

  mysql DBNAME < tools/gmp_integrity_report.sql

Instruments, labs and reference data. Every change to a rotor, rotor calibration, radial calibration, lab,
instrument or reference scan, and every read of an instrument's connection secret through
decode_instrument_passw, writes a row to access_audit (target types rotor, calibration, instrument, lab,
reference_scan). The delete procedures refuse while something still uses the item and name what it is in
@US3_LAST_ERROR: a rotor (experiments, saved protocols, experiments on its calibrations), a calibration
(experiments), an instrument (experiments, instrument permits, reference scans), a lab (instruments, rotors,
experiments). add_lab needs level 4; the web page uses lab_create, lab_update and lab_delete with the sign-in
token. Data that is already in a database is reported, not changed. To list permits and reference scans that
name an instrument that no longer exists:

  SELECT p.permitID, p.personID, p.instrumentID FROM permits p LEFT JOIN instrument i ON i.instrumentID = p.instrumentID
   WHERE p.instrumentID IS NOT NULL AND i.instrumentID IS NULL;
  SELECT r.ID, r.instrumentID FROM referenceScan r LEFT JOIN instrument i ON i.instrumentID = r.instrumentID
   WHERE i.instrumentID IS NULL;

Placeholder IDs. Before upgrading, run the read-only report of databases where the placeholder experiment and edited
data records (ID 1) hold real data; it changes nothing, and a count of 0 is no finding:

  CALL access_sentinel_check();

Sign-in tokens. One table, authSession, holds every sign-in: the desktop's (create_session, create_session_for) and the
web's. The web login opens a token with account_session_open or account_session_open_pam (method 'web' or 'webpam') and
closes it with account_session_close; the token is 64 lower-case hex digits and the database keeps its SHA-256. The
account_*, access_*, job_*, report_* and host procedures that take a token check it with us3_session_actor, which accepts
any live authSession row of an activated, enabled person. A web sign-in lasts 12 hours with no renewal, works at any user
level, and is not accepted by check_user in place of a password; a desktop session needs level 2 or above. A changed
password or a closed account ends the person's sessions in either system; the account_set_password caller keeps its own.
A token from another instance database is refused. The web account has no privilege on authSession. The old account_session
table is dropped when the sessions file loads, so web sign-ins open before an upgrade end and people sign in again.
