-- Admin 04b: lista de vagas por data e duração do serviço.
create function lc_private.admin_calendar_slots(p_company uuid,p_branch uuid,p_calendar uuid,p_service uuid,p_date date)
returns table(starts_at timestamptz,ends_at timestamptz) language plpgsql security definer set search_path='' as $$
declare tz text; prof uuid; duration integer;
begin
 if not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Agenda não autorizada' using errcode='42501'; end if;
 if p_date is null or not isfinite(p_date) then raise exception 'Data inválida' using errcode='22023'; end if;
 select c.timezone,c.staff_id into tz,prof from public.calendars c where c.company_id=p_company and c.branch_id=p_branch and c.id=p_calendar and c.active;
 if not found then return; end if;
 select s.default_duration_minutes into duration from public.services s join public.branch_services b on (b.company_id,b.service_id)=(s.company_id,s.id) join public.staff_services ss on (ss.company_id,ss.branch_id,ss.service_id)=(b.company_id,b.branch_id,b.service_id) where s.company_id=p_company and s.id=p_service and s.active and b.branch_id=p_branch and b.active and ss.staff_id=prof and ss.active;
 if not found then return; end if;
 if duration is null or duration not between 1 and 1440 then raise exception 'Configure a duração do serviço' using errcode='22023'; end if;
 return query with candidates as (
 select gs as local_start from public.calendar_weekly_availability w cross join lateral generate_series(p_date+w.starts_at,p_date+w.ends_at-make_interval(mins=>duration),make_interval(mins=>w.slot_minutes)) gs where w.company_id=p_company and w.branch_id=p_branch and w.calendar_id=p_calendar and w.weekday=extract(isodow from p_date) and w.valid_from<=p_date and (w.valid_until is null or w.valid_until>=p_date) and w.interval_type='available' and w.slot_minutes between 1 and 1440
 union
 select gs as local_start from public.calendar_date_exceptions e cross join lateral generate_series(p_date+e.starts_at,p_date+e.ends_at-make_interval(mins=>duration),make_interval(mins=>duration)) gs where e.company_id=p_company and e.branch_id=p_branch and e.calendar_id=p_calendar and e.local_date=p_date and e.interval_type='available'
 ), instants as (
 select local_start at time zone tz as s,(local_start+make_interval(mins=>duration)) at time zone tz as e,local_start from candidates
 )
 select distinct i.s,i.e from instants i where (i.s at time zone tz)=i.local_start and i.e-i.s=make_interval(mins=>duration) and lc_private.admin_calendar_available(p_company,p_branch,p_calendar,i.s,i.e) order by 1,2;
end $$;
revoke all on function lc_private.admin_calendar_slots(uuid,uuid,uuid,uuid,date) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_slots(uuid,uuid,uuid,uuid,date) to authenticated;
create function public.admin_calendar_slots(p_company uuid,p_branch uuid,p_calendar uuid,p_service uuid,p_date date)
returns table(starts_at timestamptz,ends_at timestamptz) language sql security invoker set search_path='' as $$ select * from lc_private.admin_calendar_slots(p_company,p_branch,p_calendar,p_service,p_date) $$;
revoke all on function public.admin_calendar_slots(uuid,uuid,uuid,uuid,date) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_slots(uuid,uuid,uuid,uuid,date) to authenticated;
