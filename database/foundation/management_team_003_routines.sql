alter table lc_private.management_tasks add column appointment_at timestamptz, add column repeat_days integer check(repeat_days between 1 and 365), add column previous_task_id uuid unique references lc_private.management_tasks(id);
alter table lc_private.management_tasks add constraint management_repeat_due check(repeat_days is null or due_on is not null);
alter table lc_private.management_events add column details jsonb not null default '{}'::jsonb;
-- A single successor per completed occurrence; row locking serializes updates.
create function lc_private.management_repeat_on_completion() returns trigger language plpgsql security definer set search_path='' as $fn$
declare next_id uuid; assignee uuid;
begin
 if new.status='done' and old.status is distinct from 'done' and new.repeat_days is not null then
 select id into assignee from lc_private.management_people where id=new.assigned_to and area=new.area and active;
 insert into lc_private.management_tasks(area,subject,description,due_on,assigned_to,created_by,appointment_at,repeat_days,previous_task_id)
 values(new.area,new.subject,new.description,new.due_on+new.repeat_days,assignee,new.created_by,case when new.appointment_at is not null then ((new.appointment_at at time zone 'America/Sao_Paulo')+make_interval(days=>new.repeat_days)) at time zone 'America/Sao_Paulo' end,new.repeat_days,new.id)
 on conflict(previous_task_id) do nothing returning id into next_id;
 if next_id is not null then insert into lc_private.management_events(entity_id,action,actor_id,details) values(next_id,'recurrence',auth.uid(),jsonb_build_object('previous_task_id',new.id));end if;
 end if;
 return new;
end;$fn$;
revoke all on function lc_private.management_repeat_on_completion() from public,anon,authenticated;
create trigger management_repeat_completion after update of status on lc_private.management_tasks for each row execute function lc_private.management_repeat_on_completion();
CREATE OR REPLACE FUNCTION lc_private.management_action(p_action text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare old_assignee uuid; task_area text; old_due date; rid uuid; ar text:=p_data->>'area'; oid uuid; aid uuid; result jsonb;
begin
 if not lc_private.is_platform_owner() then raise exception 'owner required' using errcode='42501'; end if;
 if p_action='list' then
 return jsonb_build_object('offices',(select coalesce(jsonb_agg(to_jsonb(o) order by o.name),'[]') from lc_private.management_offices o),'people',(select coalesce(jsonb_agg(to_jsonb(p) order by p.name),'[]') from lc_private.management_people p),'tasks',(select coalesce(jsonb_agg(to_jsonb(t) order by t.created_at desc),'[]') from lc_private.management_tasks t));
 elsif p_action='office' then
 if coalesce(p_data->>'email','') !~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$' then raise exception 'invalid email'; end if;
 insert into lc_private.management_offices(area,name,document,contact_email,phone,created_by) values(ar,trim(p_data->>'name'),nullif(trim(p_data->>'document'),''),lower(trim(p_data->>'email')),nullif(trim(p_data->>'phone'),''),auth.uid()) returning id into rid;
 elsif p_action='person' then
 oid:=nullif(p_data->>'office_id','')::uuid;
 if oid is not null and not exists(select 1 from lc_private.management_offices where id=oid and area=ar and active) then raise exception 'invalid office'; end if;
 if coalesce(p_data->>'email','') !~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$' or (ar in ('accounting','legal') and coalesce(length(trim(p_data->>'registration')),0)=0) then raise exception 'invalid professional'; end if;
 insert into lc_private.management_people(area,office_id,name,email,registration,created_by) values(ar,oid,trim(p_data->>'name'),lower(trim(p_data->>'email')),nullif(trim(p_data->>'registration'),''),auth.uid()) returning id into rid;
 elsif p_action='task' then
 aid:=nullif(p_data->>'assigned_to','')::uuid;
 if aid is not null and not exists(select 1 from lc_private.management_people where id=aid and area=ar and active) then raise exception 'invalid assignee'; end if;
 insert into lc_private.management_tasks(area,subject,description,due_on,assigned_to,created_by,appointment_at,repeat_days) values(ar,trim(p_data->>'subject'),coalesce(p_data->>'description',''),nullif(p_data->>'due_on','')::date,aid,auth.uid(),nullif(p_data->>'appointment_at','')::timestamptz,nullif(p_data->>'repeat_days','')::integer) returning id into rid;
 elsif p_action='reassign' then
 select area,assigned_to into task_area,old_assignee from lc_private.management_tasks where id=(p_data->>'id')::uuid and status<>'done' for update;
 if not found then raise exception 'open task required';end if;
 aid:=nullif(p_data->>'assigned_to','')::uuid;
 if aid is not null then perform 1 from lc_private.management_people where id=aid and area=task_area and active for share; if not found then raise exception 'invalid assignee';end if;end if;
 update lc_private.management_tasks set assigned_to=aid where id=(p_data->>'id')::uuid returning id into rid;
 insert into lc_private.management_events(entity_id,action,actor_id,details) values(rid,'reassign',auth.uid(),jsonb_build_object('previous',old_assignee,'new',aid));
 return jsonb_build_object('id',rid);
 elsif p_action='reschedule' then
 select due_on into old_due from lc_private.management_tasks where id=(p_data->>'id')::uuid and status<>'done' for update;
 if not found then raise exception 'open task required';end if;
 update lc_private.management_tasks set due_on=nullif(p_data->>'due_on','')::date,appointment_at=nullif(p_data->>'appointment_at','')::timestamptz where id=(p_data->>'id')::uuid returning id into rid;
 insert into lc_private.management_events(entity_id,action,actor_id,details) values(rid,'reschedule',auth.uid(),jsonb_build_object('previous_due',old_due,'new_due',p_data->>'due_on'));
 return jsonb_build_object('id',rid);
 elsif p_action='agenda' then
 return jsonb_build_object('today',(now() at time zone 'America/Sao_Paulo')::date,'tasks',(select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'area',t.area,'subject',t.subject,'due_on',t.due_on,'appointment_at',t.appointment_at,'status',t.status,'responsible',coalesce(p.name,'Gestora titular'),'overdue',coalesce(t.due_on<(now() at time zone 'America/Sao_Paulo')::date,false)) order by t.due_on nulls last,t.appointment_at nulls last),'[]'::jsonb) from lc_private.management_tasks t left join lc_private.management_people p on p.id=t.assigned_to where t.status<>'done'));
 elsif p_action='status' then
 update lc_private.management_tasks set status=p_data->>'status' where id=(p_data->>'id')::uuid returning id into rid;
 elsif p_action='revoke' then
 update lc_private.management_people set active=false where id=(p_data->>'id')::uuid returning id into rid;
 insert into lc_private.management_events(entity_id,action,actor_id,details) select id,'reassign_revoked',auth.uid(),jsonb_build_object('previous',rid,'new',null) from lc_private.management_tasks where assigned_to=rid and status<>'done';
 update lc_private.management_tasks set assigned_to=null where assigned_to=rid and status<>'done';
 else raise exception 'invalid action';
 end if;
 if rid is null then raise exception 'record not found'; end if;
 insert into lc_private.management_events(entity_id,action,actor_id) values(rid,p_action,auth.uid());
 return jsonb_build_object('id',rid);
end;$function$
;
