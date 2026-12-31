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

3. Reload the stored procedures:

   mysql -u user -p database <us3_procedures.sql

Do not reload the procedures before the table exists. delete_buffer then
fails with MySQL error 1146 after it has already removed the buffer's
ordinary ingredients from bufferLink, and it has no transaction to roll
that back.

A development database already at version 4.3.0 needs these steps too.
In-place upgrades of such a database stop until buffercosedLink exists.

UltraScan III registration
--------------------------
us3_register/us3_register.sql contains the schema for the separate website
registration database. It is independent of the per-institution us3.sql.

The registration script creates or upgrades only us3_register. See
us3_register/README.md for mandatory backup, migration and rollback steps.
