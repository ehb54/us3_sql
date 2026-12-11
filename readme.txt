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
them on an existing instance only after it has the release's schema: on an
upgraded host, us3lims_dbutils' uslims_upgrade.php loads them, then the row-version
triggers (us3_row_version_triggers.sql), in that order.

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

Sign-in tokens. The web login opens an account_session token with account_session_open or account_session_open_pam, and
the account_*, access_*, job_*, report_* and host procedures that take a token check it with us3_session_actor. The token
lasts 12 hours and has no renewal. A token from another instance database is refused. The desktop's
authSession token (the data-save procedures) is a separate system; signing in on the web issues only an account_session token.
