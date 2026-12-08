
-- Persist administrative alerts on the existing task, without a parallel notification table.
alter table lc_private.management_tasks add column routine_alerts jsonb not null default '{}'::jsonb;
alter table lc_private.management_tasks add constraint management_routine_alerts_object check(jsonb_typeof(routine_alerts)='object');
create function lc_private.management_alert_snapshot(p_due date,p_appointment timestamptz,p_status text,p_now timestamptz) returns jsonb language sql stable set search_path='' as $f$
select case when p_status='done' then '{}'::jsonb else jsonb_strip_nulls(jsonb_build_object(
 'deadline',case when p_due<(p_now at time zone 'America/Sao_Paulo')::date then 'overdue' when p_due=(p_now at time zone 'America/Sao_Paulo')::date then 'today' when p_due=(p_now at time zone 'America/Sao_Paulo')::date+1 then 'tomorrow' end,
 'appointment',case when p_appointment<=p_now and (p_appointment at time zone 'America/Sao_Paulo')::date=(p_now at time zone 'America/Sao_Paulo')::date then 'started' when p_appointment>p_now and p_appointment<=p_now+interval '1 hour' then 'soon' end)) end
$f$;
revoke all on function lc_private.management_alert_snapshot(date,timestamptz,text,timestamptz) from public,anon,authenticated,service_role;
create function lc_private.management_refresh_alerts() returns integer language plpgsql set search_path='' as $f$
declare n integer;
begin
 update lc_private.management_tasks t set routine_alerts=lc_private.management_alert_snapshot(t.due_on,t.appointment_at,t.status,statement_timestamp())
 where t.routine_alerts is distinct from lc_private.management_alert_snapshot(t.due_on,t.appointment_at,t.status,statement_timestamp());
 get diagnostics n=row_count;return n;
end;$f$;
revoke all on function lc_private.management_refresh_alerts() from public,anon,authenticated,service_role;
create function lc_private.management_alert_on_write() returns trigger language plpgsql set search_path='' as $f$
begin new.routine_alerts:=lc_private.management_alert_snapshot(new.due_on,new.appointment_at,new.status,statement_timestamp());return new;end;$f$;
revoke all on function lc_private.management_alert_on_write() from public,anon,authenticated,service_role;
create trigger management_alert_on_write before insert or update of due_on,appointment_at,status on lc_private.management_tasks for each row execute function lc_private.management_alert_on_write();
create function lc_private.management_alert_list() returns jsonb language plpgsql security definer set search_path='' as $f$
begin
 if not lc_private.is_platform_owner() then raise exception 'owner required' using errcode='42501';end if;
 return coalesce((select jsonb_agg(jsonb_build_object('id',t.id,'subject',t.subject,'area',t.area,'due_on',t.due_on,'appointment_at',t.appointment_at,'responsible',coalesce(p.name,'Gestora titular'),'alerts',t.routine_alerts) order by t.due_on nulls last,t.appointment_at nulls last,t.id) from lc_private.management_tasks t left join lc_private.management_people p on p.id=t.assigned_to and p.active where t.status<>'done' and t.routine_alerts<>'{}'::jsonb),'[]'::jsonb);
end;$f$;
revoke all on function lc_private.management_alert_list() from public,anon,authenticated,service_role;
grant execute on function lc_private.management_alert_list() to authenticated;
create function public.management_alert_list() returns jsonb language sql security invoker set search_path='' as $f$ select lc_private.management_alert_list() $f$;
revoke all on function public.management_alert_list() from public,anon,authenticated,service_role;
grant execute on function public.management_alert_list() to authenticated;
select lc_private.management_refresh_alerts();
select cron.schedule('liberclick_management_alerts_5min','*/5 * * * *','select lc_private.management_refresh_alerts();');
