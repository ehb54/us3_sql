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

Optima chromatic calibration history
------------------------------------
Fresh installs and the dbutils instance upgrade use us3_chromatic_profile.sql.
Load the table before the hardware procedures. Existing instrument settings
remain undated and independent. The upgrade does not backfill calibration dates.

After the usual person GUID and password, add_instrument_chromatic_profile
takes instrument ID, effective UTC time, reference wavelength and chromaticAB.
Administrators supply the same validated, referenced 611-entry text as the
instrument editor. Pass SQL NULL for both reference and profile to mark optical
service. Text-only callers can call record_instrument_optical_service with
the credentials, instrument ID and effective UTC time. A duplicate start returns 402 without changing history.

get_instrument_chromatic_profile takes the same credentials, instrument ID and
experiment start in UTC. Convert both times to UTC at the caller. DATETIME(6)
does not convert them based on the database session time zone. Status 301 means
the start is missing or no entry covers it. On status 0 the second result set
contains effectiveFromUTC, RadCalWvl and chromaticAB for the latest entry at or
before the start. Two NULLs mean a service gap. An all-zero profile is data.

list_instrument_chromatic_profiles takes the same credentials and an instrument
ID. On status 0 it returns all dated entries newest first, including service
and future entries. Columns are effectiveFromUTC, RadCalWvl, chromaticAB and
period (scheduled, current or past at query time in UTC). An empty result
means no dated history. A current service row means no active calibration.
Use get_instrument_chromatic_profile for experiment-specific selection.

LIMS version and optional features
----------------------------------
get_lims_features takes the usual person GUID and password. On status 0 the
second result set has the row lims with the release line, such as 4.3, then
each optional feature with the version of its interface. Update the release
line in us3_features.sql when the first two numbers in VERSION change.
Clients check it before using a feature. A LIMS without this procedure offers
none, and the call fails there with server error 1305. List a new feature in
us3_features.sql together with its procedures and a test that they exist.

Run bash test/chromatic_profile.sh NEW_DATABASE [mysql client options] against
a test server. The script creates and drops its own database.
