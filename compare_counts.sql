-- ====================================================================
-- compare_counts.sql - Fingerprint a database for source-vs-restored comparison
--
-- Run the SAME script on both databases (as a DBA user), with a different label:
--   sqlplus / as sysdba @compare_counts.sql PROD     D:\
--   sqlplus / as sysdba @compare_counts.sql RESTORED D:\
--
--   &1 = label used in the output file names
--   &2 = output directory, WITH a trailing backslash
--
-- Produces three files in the output directory:
--   rowcounts_<label>.txt   exact row count of every table in non-Oracle-maintained schemas
--   segsizes_<label>.txt    size in bytes of every segment / partition
--   objcounts_<label>.txt   object counts by owner / type / status, plus total data file size (GB)
--
-- Then compare the pairs, e.g.:  fc /N D:\rowcounts_PROD.txt D:\rowcounts_RESTORED.txt
--
-- Notes: the row-count query does a full COUNT(*) on every table, so it can take a long
-- time and generate I/O on a large database - run it in a quiet period. Make sure the
-- source is no longer changing (cutover done) or counts will legitimately differ.
-- ====================================================================
set verify off
set pagesize 0 linesize 300 feedback off heading off timing off trimspool on

define label  = &1
define outdir = &2

spool &outdir.rowcounts_&label..txt
select owner||'.'||table_name||';'||
  to_char(to_number(extractvalue(xmltype(dbms_xmlgen.getxml(
  'select count(*) c from "'||owner||'"."'||table_name||'"')),'/ROWSET/ROW/C')))
from dba_tables
where owner in (select username from dba_users where oracle_maintained='N')
  and temporary='N' and nested='NO'
  and table_name not like 'BIN$%'
  and nvl(iot_type,'X')<>'IOT_OVERFLOW'
  and (owner,table_name) not in (select owner,table_name from dba_external_tables)
order by owner, table_name;
spool off

spool &outdir.segsizes_&label..txt
select owner||'.'||segment_name||'.'||nvl(partition_name,'-')||';'||segment_type||';'||bytes
from dba_segments
where owner in (select username from dba_users where oracle_maintained='N')
order by owner, segment_name, partition_name, segment_type;
spool off

spool &outdir.objcounts_&label..txt
select owner||';'||object_type||';'||status||';'||count(*)
from dba_objects
where owner in (select username from dba_users where oracle_maintained='N')
group by owner, object_type, status order by 1;
select 'DBSIZE_GB;'||round(sum(bytes)/1024/1024/1024,2) from dba_data_files;
spool off

exit
