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

3. Follow the dbutils 4.3.0 upgrade instructions. In uslims_upgrade.php,
   step 9 checks the instance schema before loading stored procedures.
   It adds instrumentChromaticProfile only when that is the sole missing
   table. If both tables are missing, complete steps 1 and 2 first.
   Stop if the schema check fails.

4. Step 9 reloads changed procedures. If loading procedures manually,
   use the instance account only after both tables are present:

   mysql -u user -p database <us3_procedures.sql

Do not reload the procedures before the table exists. delete_buffer then
fails with MySQL error 1146 after it has already removed the buffer's
ordinary ingredients from bufferLink, and it has no transaction to roll
that back.

A development database already at version 4.3.0 needs these steps too.
In-place upgrades of such a database stop until buffercosedLink exists.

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

LIMS version
------------
get_lims_version takes the usual person GUID and password. On status 0 the
second result set has the version, such as 4.3.0. Clients use it to choose
between procedures of different releases. A LIMS without this procedure is 4.2
or older, and the call fails there with server error 1305. The version
bump workflow keeps us3_version.sql the same as VERSION.

Run bash test/chromatic_profile.sh NEW_DATABASE [mysql client options] against
a test server. The script creates and drops its own database.
