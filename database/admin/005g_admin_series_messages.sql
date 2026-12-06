-- Admin 05g: extensão de séries e preparação de comunicações no banco.
create function lc_private.admin_series_extend(p_company uuid,p_branch uuid,p_series uuid,p_count integer) returns integer language plpgsql security definer set search_path='' as $$
declare s public.appointment_series%rowtype; a public.appointments%rowtype; tz text; d date; st timestamptz; en timestamptz; v_id uuid; i integer;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if p_count is null or p_count not between 1 and 26 then raise exception 'Quantidade inválida' using errcode='22023'; end if;
 select * into s from public.appointment_series where company_id=p_company and branch_id=p_branch and id=p_series and active for update;
 if not found then raise exception 'Série indisponível' using errcode='42501'; end if;
 if s.frequency<>'weekly' or s.repeat_interval not in (1,2) or s.ends_on is null or s.preferred_local_time is null then raise exception 'Série incompatível' using errcode='23514'; end if;
 select timezone into tz from public.calendars where company_id=p_company and branch_id=p_branch and id=s.calendar_id and active;
 if not found then raise exception 'Agenda indisponível' using errcode='23514'; end if;
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and series_id=p_series and (starts_at at time zone tz)::date=s.ends_on and appointment_type='individual' order by created_at desc limit 1;
 if not found or exists(select 1 from public.appointment_resources where company_id=p_company and branch_id=p_branch and appointment_id=a.id) then raise exception 'Ocorrência incompatível' using errcode='23514'; end if;
 for i in 1..p_count loop
 d:=s.ends_on+7*s.repeat_interval*i; st:=(d+s.preferred_local_time) at time zone tz; en:=st+(a.ends_at-a.starts_at);
 if st<=statement_timestamp() then raise exception 'Série vencida' using errcode='23514'; end if;
 v_id:=lc_private.admin_calendar_book(p_company,p_branch,gen_random_uuid(),s.calendar_id,a.service_id,s.customer_id,st,en);
 update public.appointments set series_id=p_series where company_id=p_company and branch_id=p_branch and id=v_id;
 end loop;
 update public.appointment_series set ends_on=s.ends_on+7*s.repeat_interval*p_count where id=p_series;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.series.extended','appointment_series',p_series);
 return p_count;
end $$;
revoke all on function lc_private.admin_series_extend(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_series_extend(uuid,uuid,uuid,integer) to authenticated;
create function public.admin_series_extend(p_company uuid,p_branch uuid,p_series uuid,p_count integer) returns integer language sql security invoker set search_path='' as $$ select lc_private.admin_series_extend(p_company,p_branch,p_series,p_count) $$;
revoke all on function public.admin_series_extend(uuid,uuid,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function public.admin_series_extend(uuid,uuid,uuid,integer) to authenticated;

create function lc_private.admin_prepare_messages(p_company uuid,p_branch uuid,p_id uuid,p_purpose text) returns integer language plpgsql security definer set search_path='' as $$
declare x record; n integer:=0; a public.appointments%rowtype;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_id;
 if not found then raise exception 'Agendamento indisponível' using errcode='42501'; end if;
 if p_purpose is null or p_purpose not in ('booking','return','reminder','no_show','cancellation','reschedule') then raise exception 'Finalidade inválida' using errcode='22023'; end if;
 for x in
 select distinct on (b.customer_id) b.customer_id,t.channel,t.id as template_id
 from public.appointment_participants b
 join public.customer_contact_preferences cp on (cp.company_id,cp.branch_id,cp.customer_id)=(b.company_id,b.branch_id,b.customer_id)
 join public.communication_channels ch on (ch.company_id,ch.branch_id,ch.channel)=(cp.company_id,cp.branch_id,cp.channel)
 join public.message_templates t on (t.company_id,t.branch_id,t.channel)=(ch.company_id,ch.branch_id,ch.channel)
 where b.company_id=p_company and b.branch_id=p_branch and b.appointment_id=p_id and cp.preference='allowed' and ch.enabled and t.active and t.template_code='admin.'||p_purpose
 and ((p_purpose='no_show' and b.status='no_show') or (p_purpose='cancellation' and b.status='cancelled') or (p_purpose in ('booking','return','reminder','reschedule') and a.status in ('scheduled','confirmed') and b.status in ('scheduled','confirmed')))
 order by b.customer_id,case when t.channel='whatsapp' then 0 when t.channel='email' then 1 else 2 end,t.version desc,t.id
 loop
 if not exists(select 1 from public.communications where company_id=p_company and branch_id=p_branch and appointment_id=p_id and customer_id=x.customer_id and purpose=p_purpose and status not in ('failed','cancelled')) then
 perform lc_private.admin_appointment_message(p_company,p_branch,p_id,x.customer_id,x.channel,x.template_id,p_purpose); n:=n+1;
 end if;
 end loop;
 return n;
end $$;
revoke all on function lc_private.admin_prepare_messages(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_prepare_messages(uuid,uuid,uuid,text) to authenticated;
create function public.admin_prepare_messages(p_company uuid,p_branch uuid,p_id uuid,p_purpose text) returns integer language sql security invoker set search_path='' as $$ select lc_private.admin_prepare_messages(p_company,p_branch,p_id,p_purpose) $$;
revoke all on function public.admin_prepare_messages(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_prepare_messages(uuid,uuid,uuid,text) to authenticated;
