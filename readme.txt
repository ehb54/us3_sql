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


UltraScan III registration
--------------------------
us3_register/us3_register.sql contains the schema for the separate website
registration database. It is independent of the per-institution us3.sql.
To reproduce the baseline on an isolated MariaDB server, run from this
repository's root:

    mariadb -u user -p < us3_register/us3_register.sql

The script selects us3_register explicitly. Use a new database or an empty
one already configured with utf8mb4 and utf8mb4_unicode_ci. Existing
tables will cause an error. Do not use this script to upgrade a populated database.

The 2026-12-22 source used latin1 and latin1_swedish_ci. This definition
uses the LIMS utf8mb4 standard for new installations. It retains MyISAM,
the original columns and indexes, and the text expiration format.
Converting existing records requires a separate migration that checks
stored encodings and email comparisons under the new collation.
