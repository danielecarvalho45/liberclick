-- Admin 04: configuração de agenda, grade recorrente, exceções e bloqueios.
-- Reutiliza estruturas comuns. Não altera o fluxo municipal.
create function lc_private.admin_calendar_require(p_company uuid,p_branch uuid)
returns void language plpgsql security invoker set search_path='' as $$
begin
 if not coalesce(lc_private.has_permission(p_company,'company.manage'),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Agenda não autorizada' using errcode='42501'; end if;
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.admin_registry_require(p_company,p_branch);
end $$;
revoke all on function lc_private.admin_calendar_require(uuid,uuid) from public,anon,authenticated,service_role;

create function lc_private.admin_calendar_create(p_company uuid,p_branch uuid,p_staff uuid,p_name text,p_timezone text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 perform lc_private.admin_calendar_require(p_company,p_branch);
 if p_name is null or length(btrim(p_name)) not between 1 and 160 or p_timezone is null or not exists(select 1 from pg_catalog.pg_timezone_names where name=p_timezone) then raise exception 'Agenda inválida' using errcode='22023'; end if;
 if not exists(select 1 from public.staff s join public.staff_branches b on (b.company_id,b.staff_id)=(s.company_id,s.id) where s.company_id=p_company and s.id=p_staff and s.active and b.branch_id=p_branch and b.active) then raise exception 'Profissional indisponível' using errcode='42501'; end if;
 if exists(select 1 from public.calendars where company_id=p_company and branch_id=p_branch and staff_id=p_staff and active) then raise exception 'Já existe agenda ativa' using errcode='23505'; end if;
 insert into public.calendars(company_id,branch_id,staff_id,name,timezone) values(p_company,p_branch,p_staff,btrim(p_name),p_timezone) returning id into v_id;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.calendar.created','calendars',v_id);
 return v_id;
end $$;

create function lc_private.admin_calendar_weekly(p_company uuid,p_branch uuid,p_calendar uuid,p_day smallint,p_start time,p_end time,p_from date,p_until date,p_slot integer,p_type text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; tz text;
begin
 perform lc_private.admin_calendar_require(p_company,p_branch);
 select c.timezone into tz from public.calendars c join public.staff s on (s.company_id,s.id)=(c.company_id,c.staff_id) join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(c.company_id,c.branch_id,c.staff_id) where c.company_id=p_company and c.branch_id=p_branch and c.id=p_calendar and c.active and s.active and b.active;
 if not found then raise exception 'Agenda indisponível' using errcode='42501'; end if;
 if p_day is null or p_day not between 1 and 7 or p_start is null or p_end is null or p_start>=p_end or p_from is null or (p_until is not null and p_until<p_from) or p_type is null or p_type not in ('available','break') or (p_type='available' and (p_slot is null or p_slot<=0 or p_slot*60::bigint>extract(epoch from p_end-p_start))) or (p_type='break' and p_slot is not null) then raise exception 'Grade inválida' using errcode='22023'; end if;
 if exists(select 1 from public.calendar_weekly_availability w where w.company_id=p_company and w.branch_id=p_branch and w.calendar_id=p_calendar and w.weekday=p_day and w.interval_type=p_type and w.starts_at<p_end and w.ends_at>p_start and daterange(w.valid_from,w.valid_until,'[]') && daterange(p_from,p_until,'[]')) then raise exception 'Intervalo semanal sobreposto' using errcode='23514'; end if;
 if p_type='break' and exists(select 1 from public.appointments a where a.company_id=p_company and a.branch_id=p_branch and a.calendar_id=p_calendar and a.status in ('scheduled','confirmed') and extract(isodow from a.starts_at at time zone tz)=p_day and (a.starts_at at time zone tz)::date>=p_from and (p_until is null or (a.starts_at at time zone tz)::date<=p_until) and (a.starts_at at time zone tz)::time<p_end and ((a.ends_at at time zone tz)::date>(a.starts_at at time zone tz)::date or (a.ends_at at time zone tz)::time>p_start)) then raise exception 'Existem agendamentos pendentes' using errcode='23514'; end if;
 insert into public.calendar_weekly_availability(company_id,branch_id,calendar_id,weekday,starts_at,ends_at,valid_from,valid_until,slot_minutes,interval_type) values(p_company,p_branch,p_calendar,p_day,p_start,p_end,p_from,p_until,p_slot,p_type) returning id into v_id;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.calendar.weekly_added','calendar_weekly_availability',v_id);
 return v_id;
end $$;

create function lc_private.admin_calendar_exception(p_company uuid,p_branch uuid,p_calendar uuid,p_date date,p_start time,p_end time,p_type text,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; tz text; a_start timestamptz; a_end timestamptz;
begin
 perform lc_private.admin_calendar_require(p_company,p_branch);
 select c.timezone into tz from public.calendars c join public.staff s on (s.company_id,s.id)=(c.company_id,c.staff_id) join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(c.company_id,c.branch_id,c.staff_id) where c.company_id=p_company and c.branch_id=p_branch and c.id=p_calendar and c.active and s.active and b.active;
 if not found then raise exception 'Agenda indisponível' using errcode='42501'; end if;
 if p_date is null or p_start is null or p_end is null or p_start>=p_end or p_type is null or p_type not in ('available','unavailable','break') or nullif(btrim(p_reason),'') is null then raise exception 'Exceção inválida' using errcode='22023'; end if;
 a_start:=(p_date+p_start) at time zone tz; a_end:=(p_date+p_end) at time zone tz;
 if a_end<=a_start then raise exception 'Horário local inválido' using errcode='22023'; end if;
 if exists(select 1 from public.calendar_date_exceptions e where e.company_id=p_company and e.branch_id=p_branch and e.calendar_id=p_calendar and e.local_date=p_date and e.starts_at<p_end and e.ends_at>p_start) then raise exception 'Exceção sobreposta' using errcode='23514'; end if;
 if p_type<>'available' and exists(select 1 from public.appointments a where a.company_id=p_company and a.branch_id=p_branch and a.calendar_id=p_calendar and a.status in ('scheduled','confirmed') and a.starts_at<a_end and a.ends_at>a_start) then raise exception 'Existem agendamentos pendentes' using errcode='23514'; end if;
 insert into public.calendar_date_exceptions(company_id,branch_id,calendar_id,local_date,starts_at,ends_at,interval_type,reason) values(p_company,p_branch,p_calendar,p_date,p_start,p_end,p_type,btrim(p_reason)) returning id into v_id;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.calendar.exception_added','calendar_date_exceptions',v_id);
 return v_id;
end $$;

create function lc_private.admin_calendar_block(p_company uuid,p_branch uuid,p_calendar uuid,p_start timestamptz,p_end timestamptz,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 perform lc_private.admin_calendar_require(p_company,p_branch);
 if p_calendar is not null and not exists(select 1 from public.calendars where company_id=p_company and branch_id=p_branch and id=p_calendar and active) then raise exception 'Agenda indisponível' using errcode='42501'; end if;
 if p_start is null or p_end is null or p_start>=p_end or nullif(btrim(p_reason),'') is null then raise exception 'Bloqueio inválido' using errcode='22023'; end if;
 if exists(select 1 from public.appointments a where a.company_id=p_company and a.branch_id=p_branch and (p_calendar is null or a.calendar_id=p_calendar) and a.status in ('scheduled','confirmed') and a.starts_at<p_end and a.ends_at>p_start) then raise exception 'Remaneje os agendamentos antes do bloqueio' using errcode='23514'; end if;
 insert into public.calendar_blocks(company_id,branch_id,calendar_id,starts_at,ends_at,reason) values(p_company,p_branch,p_calendar,p_start,p_end,btrim(p_reason)) returning id into v_id;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.calendar.block_added','calendar_blocks',v_id);
 return v_id;
end $$;
revoke all on function lc_private.admin_calendar_create(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_create(uuid,uuid,uuid,text,text) to authenticated;
create function public.admin_calendar_create(p_company uuid,p_branch uuid,p_staff uuid,p_name text,p_timezone text) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_create(p_company,p_branch,p_staff,p_name,p_timezone) $$;
revoke all on function public.admin_calendar_create(uuid,uuid,uuid,text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_create(uuid,uuid,uuid,text,text) to authenticated;
revoke all on function lc_private.admin_calendar_weekly(uuid,uuid,uuid,smallint,time,time,date,date,integer,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_weekly(uuid,uuid,uuid,smallint,time,time,date,date,integer,text) to authenticated;
create function public.admin_calendar_weekly(p_company uuid,p_branch uuid,p_calendar uuid,p_day smallint,p_start time,p_end time,p_from date,p_until date,p_slot integer,p_type text) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_weekly(p_company,p_branch,p_calendar,p_day,p_start,p_end,p_from,p_until,p_slot,p_type) $$;
revoke all on function public.admin_calendar_weekly(uuid,uuid,uuid,smallint,time,time,date,date,integer,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_weekly(uuid,uuid,uuid,smallint,time,time,date,date,integer,text) to authenticated;
revoke all on function lc_private.admin_calendar_exception(uuid,uuid,uuid,date,time,time,text,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_exception(uuid,uuid,uuid,date,time,time,text,text) to authenticated;
create function public.admin_calendar_exception(p_company uuid,p_branch uuid,p_calendar uuid,p_date date,p_start time,p_end time,p_type text,p_reason text) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_exception(p_company,p_branch,p_calendar,p_date,p_start,p_end,p_type,p_reason) $$;
revoke all on function public.admin_calendar_exception(uuid,uuid,uuid,date,time,time,text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_exception(uuid,uuid,uuid,date,time,time,text,text) to authenticated;
revoke all on function lc_private.admin_calendar_block(uuid,uuid,uuid,timestamptz,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_block(uuid,uuid,uuid,timestamptz,timestamptz,text) to authenticated;
create function public.admin_calendar_block(p_company uuid,p_branch uuid,p_calendar uuid,p_start timestamptz,p_end timestamptz,p_reason text) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_block(p_company,p_branch,p_calendar,p_start,p_end,p_reason) $$;
revoke all on function public.admin_calendar_block(uuid,uuid,uuid,timestamptz,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_block(uuid,uuid,uuid,timestamptz,timestamptz,text) to authenticated;
