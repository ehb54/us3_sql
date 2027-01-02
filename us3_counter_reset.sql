-- Counter reset, run by every loader after data and before the triggers.
--  1. Raises the row-version sequence above the highest rowVersion in the instance.
--  2. Raises each live table's AUTO_INCREMENT above its history table's highest ID.
-- It only raises counters, so running it again changes nothing. Run as the loading account.

SET SESSION group_concat_max_len = 1048576;

-- 1. Row-version sequence
SELECT CONCAT( 'SELECT COALESCE( MAX( v ), 0 ) INTO @us3_max_row_version FROM ( ',
               GROUP_CONCAT( CONCAT( 'SELECT MAX( rowVersion ) AS v FROM `', TABLE_NAME, '`' )
                             SEPARATOR ' UNION ALL ' ),
               ' ) t' )
INTO   @us3_sql
FROM   information_schema.COLUMNS
WHERE  TABLE_SCHEMA = DATABASE() AND COLUMN_NAME = 'rowVersion';

PREPARE us3_stmt FROM @us3_sql;
EXECUTE us3_stmt;
DEALLOCATE PREPARE us3_stmt;

SELECT NEXT VALUE FOR us3_row_version_seq INTO @us3_next_row_version;
SET @us3_sql = CONCAT( 'ALTER SEQUENCE us3_row_version_seq RESTART WITH ',
                       CAST( GREATEST( @us3_next_row_version + 1, @us3_max_row_version + 1 ) AS UNSIGNED ) );
PREPARE us3_stmt FROM @us3_sql;
EXECUTE us3_stmt;
DEALLOCATE PREPARE us3_stmt;

-- 2. Live tables above their history tables
SELECT GREATEST( COALESCE( ( SELECT MAX( ID ) FROM autoflowHistory ), 0 ) + 1,
                 COALESCE( ( SELECT AUTO_INCREMENT FROM information_schema.TABLES
                             WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'autoflow' ), 1 ) )
INTO   @us3_next_id;
SET @us3_sql = CONCAT( 'ALTER TABLE autoflow AUTO_INCREMENT = ', CAST( @us3_next_id AS UNSIGNED ) );
PREPARE us3_stmt FROM @us3_sql;
EXECUTE us3_stmt;
DEALLOCATE PREPARE us3_stmt;

SELECT GREATEST( COALESCE( ( SELECT MAX( requestID ) FROM autoflowAnalysisHistory ), 0 ) + 1,
                 COALESCE( ( SELECT AUTO_INCREMENT FROM information_schema.TABLES
                             WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'autoflowAnalysis' ), 1 ) )
INTO   @us3_next_id;
SET @us3_sql = CONCAT( 'ALTER TABLE autoflowAnalysis AUTO_INCREMENT = ', CAST( @us3_next_id AS UNSIGNED ) );
PREPARE us3_stmt FROM @us3_sql;
EXECUTE us3_stmt;
DEALLOCATE PREPARE us3_stmt;

SELECT GREATEST( COALESCE( ( SELECT MAX( ID ) FROM autoflowGMPReportEsignHistory ), 0 ) + 1,
                 COALESCE( ( SELECT AUTO_INCREMENT FROM information_schema.TABLES
                             WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'autoflowGMPReportEsign' ), 1 ) )
INTO   @us3_next_id;
SET @us3_sql = CONCAT( 'ALTER TABLE autoflowGMPReportEsign AUTO_INCREMENT = ', CAST( @us3_next_id AS UNSIGNED ) );
PREPARE us3_stmt FROM @us3_sql;
EXECUTE us3_stmt;
DEALLOCATE PREPARE us3_stmt;
