-- Admin 04a: availability and controlled schedule changes.
create function lc_private.admin_calendar_available(p_company uuid,p_branch uuid,p_calendar uuid,p_start timestamptz,p_end timestamptz) returns boolean language plpgsql security definer set search_path='' as $$ declare tz text; d date; st time; en time; prof uuid;
begin
 if not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Agenda não autorizada' using errcode='42501'; end if;
 select c.timezone,c.staff_id into tz,prof from public.calendars c join public.staff s on (s.company_id,s.id)=(c.company_id,c.staff_id) join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(c.company_id,c.branch_id,c.staff_id) where c.company_id=p_company and c.branch_id=p_branch and c.id=p_calendar and c.active and s.active and b.active;
 if not found or p_start is null or p_end is null or p_end<=p_start then return false; end if;
 d:=(p_start at time zone tz)::date; st:=(p_start at time zone tz)::time; en:=(p_end at time zone tz)::time;
 if (p_end at time zone tz)::date<>d or en<=st then return false; end if;
 if exists(select 1 from public.calendar_blocks b where b.company_id=p_company and b.branch_id=p_branch and (b.calendar_id is null or b.calendar_id=p_calendar) and b.active and b.starts_at<p_end and b.ends_at>p_start) then return false; end if;
 if exists(select 1 from public.calendar_date_exceptions e where e.company_id=p_company and e.branch_id=p_branch and e.calendar_id=p_calendar and e.local_date=d and e.interval_type in ('break','unavailable') and e.starts_at<en and e.ends_at>st) then return false; end if;
 if not exists(select 1 from public.calendar_date_exceptions e where e.company_id=p_company and e.branch_id=p_branch and e.calendar_id=p_calendar and e.local_date=d and e.interval_type='available' and e.starts_at<=st and e.ends_at>=en) then
 if not exists(select 1 from public.calendar_weekly_availability w where w.company_id=p_company and w.branch_id=p_branch and w.calendar_id=p_calendar and w.weekday=extract(isodow from d) and w.valid_from<=d and (w.valid_until is null or w.valid_until>=d) and w.interval_type='available' and w.starts_at<=st and w.ends_at>=en and mod(extract(epoch from st-w.starts_at)::numeric,w.slot_minutes*60::numeric)=0) then return false; end if;
 if exists(select 1 from public.calendar_weekly_availability w where w.company_id=p_company and w.branch_id=p_branch and w.calendar_id=p_calendar and w.weekday=extract(isodow from d) and w.valid_from<=d and (w.valid_until is null or w.valid_until>=d) and w.interval_type='break' and w.starts_at<en and w.ends_at>st) then return false; end if;
 end if;
 return not exists(select 1 from public.appointments a where a.company_id=p_company and a.staff_id=prof and a.status in ('scheduled','confirmed') and a.starts_at<p_end and a.ends_at>p_start);
end $$;
revoke all on function lc_private.admin_calendar_available(uuid,uuid,uuid,timestamptz,timestamptz) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_available(uuid,uuid,uuid,timestamptz,timestamptz) to authenticated;
create function public.admin_calendar_available(p_company uuid,p_branch uuid,p_calendar uuid,p_start timestamptz,p_end timestamptz) returns boolean language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_available(p_company,p_branch,p_calendar,p_start,p_end) $$;
revoke all on function public.admin_calendar_available(uuid,uuid,uuid,timestamptz,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_available(uuid,uuid,uuid,timestamptz,timestamptz) to authenticated;
create function lc_private.admin_calendar_close_weekly(p_company uuid,p_branch uuid,p_id uuid,p_until date) returns void language plpgsql security definer set search_path='' as $$ declare w public.calendar_weekly_availability%rowtype; tz text;
begin
 perform lc_private.admin_calendar_require(p_company,p_branch);
 select * into w from public.calendar_weekly_availability where company_id=p_company and branch_id=p_branch and id=p_id for update;
 if not found then raise exception 'Grade indisponível' using errcode='42501'; end if;
 if p_until is null or p_until<w.valid_from or (w.valid_until is not null and p_until>w.valid_until) then raise exception 'Vigência inválida' using errcode='22023'; end if;
 select timezone into tz from public.calendars where company_id=p_company and branch_id=p_branch and id=w.calendar_id;
 if w.interval_type='available' and exists(select 1 from public.appointments a where a.company_id=p_company and a.branch_id=p_branch and a.calendar_id=w.calendar_id and a.status in ('scheduled','confirmed') and (a.starts_at at time zone tz)::date>p_until and (w.valid_until is null or (a.starts_at at time zone tz)::date<=w.valid_until) and extract(isodow from a.starts_at at time zone tz)=w.weekday and (a.starts_at at time zone tz)::time<w.ends_at and (a.ends_at at time zone tz)::time>w.starts_at) then raise exception 'Existem agendamentos pendentes' using errcode='23514'; end if;
 update public.calendar_weekly_availability set valid_until=p_until where id=p_id;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.calendar.weekly_closed','calendar_weekly_availability',p_id);
end $$;
revoke all on function lc_private.admin_calendar_close_weekly(uuid,uuid,uuid,date) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_close_weekly(uuid,uuid,uuid,date) to authenticated;
create function public.admin_calendar_close_weekly(p_company uuid,p_branch uuid,p_id uuid,p_until date) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_close_weekly(p_company,p_branch,p_id,p_until) $$;
revoke all on function public.admin_calendar_close_weekly(uuid,uuid,uuid,date) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_close_weekly(uuid,uuid,uuid,date) to authenticated;
create function lc_private.admin_calendar_release_block(p_company uuid,p_branch uuid,p_id uuid,p_reason text) returns void language plpgsql security definer set search_path='' as $$ begin
 perform lc_private.admin_calendar_require(p_company,p_branch);
 if nullif(btrim(p_reason),'') is null then raise exception 'Justificativa obrigatória' using errcode='22023'; end if;
 update public.calendar_blocks set active=false where company_id=p_company and branch_id=p_branch and id=p_id and active;
 if not found then raise exception 'Bloqueio indisponível' using errcode='42501'; end if;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id,commercial_details) values(p_company,auth.uid(),'admin.calendar.block_released','calendar_blocks',p_id,jsonb_build_object('reason',p_reason));
end $$;
revoke all on function lc_private.admin_calendar_release_block(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_release_block(uuid,uuid,uuid,text) to authenticated;
create function public.admin_calendar_release_block(p_company uuid,p_branch uuid,p_id uuid,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_release_block(p_company,p_branch,p_id,p_reason) $$;
revoke all on function public.admin_calendar_release_block(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_release_block(uuid,uuid,uuid,text) to authenticated;
create function lc_private.admin_calendar_book(p_company uuid,p_branch uuid,p_id uuid,p_calendar uuid,p_service uuid,p_customer uuid,p_start timestamptz,p_end timestamptz) returns uuid language plpgsql security definer set search_path='' as $$ begin
 if not coalesce(lc_private.has_permission(p_company,'scheduling.write',p_branch),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Agendamento não autorizado' using errcode='42501'; end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.require_scheduling_write(p_company,p_branch);
 if exists(select 1 from public.appointments a join public.appointment_participants b on (a.company_id,a.branch_id,a.id)=(b.company_id,b.branch_id,b.appointment_id) where (a.company_id,a.branch_id,a.id,a.calendar_id,a.service_id,b.customer_id,a.starts_at,a.ends_at)=(p_company,p_branch,p_id,p_calendar,p_service,p_customer,p_start,p_end)) then return p_id; end if;
 if not lc_private.admin_calendar_available(p_company,p_branch,p_calendar,p_start,p_end) then raise exception 'Horário indisponível' using errcode='23514'; end if;
 if exists(select 1 from public.appointments a join public.appointment_participants b on (a.company_id,a.branch_id,a.id)=(b.company_id,b.branch_id,b.appointment_id) where a.company_id=p_company and b.customer_id=p_customer and a.status in ('scheduled','confirmed') and b.status in ('scheduled','confirmed') and a.starts_at<p_end and a.ends_at>p_start) then raise exception 'Cliente já possui agendamento' using errcode='23514'; end if;
 return lc_private.scheduling_book(p_company,p_branch,p_id,p_calendar,p_service,p_customer,p_start,p_end);
end $$;
revoke all on function lc_private.admin_calendar_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_calendar_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz) to authenticated;
create function public.admin_calendar_book(p_company uuid,p_branch uuid,p_id uuid,p_calendar uuid,p_service uuid,p_customer uuid,p_start timestamptz,p_end timestamptz) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_calendar_book(p_company,p_branch,p_id,p_calendar,p_service,p_customer,p_start,p_end) $$;
revoke all on function public.admin_calendar_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.admin_calendar_book(uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz) to authenticated;