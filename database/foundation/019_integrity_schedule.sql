create extension if not exists pg_cron with schema pg_catalog;
grant usage on schema cron to postgres;
grant all privileges on all tables in schema cron to postgres;
select cron.schedule('liberclick_daily_integrity','0 6 * * *',$job$select lc_private.run_integrity_checks();$job$);
