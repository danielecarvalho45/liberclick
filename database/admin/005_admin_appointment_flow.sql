-- Admin 05: transições individuais e remarcação atômica, sem alterar fluxos municipais.
create function lc_private.admin_appointment_transition(p_company uuid,p_branch uuid,p_id uuid,p_expected text,p_next text,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare a public.appointments%rowtype;
begin
 if auth.uid() is null or not coalesce(lc_private.has_permission(p_company,'scheduling.write',p_branch),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.require_scheduling_write(p_company,p_branch);
 if not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_id for update;
 if not found then raise exception 'Agendamento indisponível' using errcode='42501'; end if;
 if a.appointment_type<>'individual' or (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_id)<>1 then raise exception 'Fluxo individual obrigatório' using errcode='22023'; end if;
 if p_expected is null or p_next is null or a.status<>p_expected then raise exception 'Estado divergente' using errcode='23514'; end if;
 if not ((p_expected='scheduled' and p_next in ('confirmed','cancelled','attended','no_show')) or (p_expected='confirmed' and p_next in ('attended','no_show','cancelled'))) then raise exception 'Transição inválida' using errcode='22023'; end if;
 if p_next in ('cancelled','no_show') and nullif(btrim(p_reason),'') is null then raise exception 'Justificativa obrigatória' using errcode='22023'; end if;
 if p_next in ('attended','no_show') and a.starts_at>statement_timestamp() then raise exception 'Atendimento ainda não iniciado' using errcode='23514'; end if;
 update public.appointment_participants set status=p_next where company_id=p_company and branch_id=p_branch and appointment_id=p_id and status=p_expected;
 if not found then raise exception 'Estado do participante divergente' using errcode='23514'; end if;
 update public.appointments set status=p_next where company_id=p_company and branch_id=p_branch and id=p_id;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code,reason) values(p_company,p_branch,p_id,auth.uid(),p_next,p_reason);
end $$;

create function lc_private.admin_appointment_reschedule(p_company uuid,p_branch uuid,p_old uuid,p_new uuid,p_calendar uuid,p_start timestamptz,p_end timestamptz,p_expected text,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare a public.appointments%rowtype; customer uuid; v_id uuid;
begin
 if auth.uid() is null or not coalesce(lc_private.has_permission(p_company,'scheduling.write',p_branch),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.require_scheduling_write(p_company,p_branch);
 if not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Operação não autorizada' using errcode='42501'; end if;
 if p_new is null or p_old=p_new or p_start is null or p_end is null or p_start<=statement_timestamp() or p_end<=p_start or nullif(btrim(p_reason),'') is null then raise exception 'Remarcação inválida' using errcode='22023'; end if;
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_old for update;
 if not found then raise exception 'Agendamento indisponível' using errcode='42501'; end if;
 if a.appointment_type<>'individual' or a.series_id is not null or exists(select 1 from public.appointment_resources where company_id=p_company and branch_id=p_branch and appointment_id=p_old) or (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_old)<>1 then raise exception 'Fluxo específico obrigatório' using errcode='22023'; end if;
 if p_expected is null or a.status<>p_expected or p_expected not in ('scheduled','confirmed') then raise exception 'Estado divergente' using errcode='23514'; end if;
 select customer_id into customer from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_old and status=p_expected;
 if not found then raise exception 'Participante divergente' using errcode='23514'; end if;
 if exists(select 1 from public.appointments where id=p_new) then raise exception 'Identificador já utilizado' using errcode='23505'; end if;
 update public.appointments set status='rescheduled' where id=p_old;
 update public.appointment_participants set status='rescheduled' where company_id=p_company and branch_id=p_branch and appointment_id=p_old;
 v_id:=lc_private.admin_calendar_book(p_company,p_branch,p_new,p_calendar,a.service_id,customer,p_start,p_end);
 update public.appointments set previous_appointment_id=p_old where id=v_id and company_id=p_company and branch_id=p_branch;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code,reason) values(p_company,p_branch,p_old,auth.uid(),'rescheduled',p_reason);
 return v_id;
end $$;
revoke all on function lc_private.admin_appointment_transition(uuid,uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_appointment_transition(uuid,uuid,uuid,text,text,text) to authenticated;
create function public.admin_appointment_transition(p_company uuid,p_branch uuid,p_id uuid,p_expected text,p_next text,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_appointment_transition(p_company,p_branch,p_id,p_expected,p_next,p_reason) $$;
revoke all on function public.admin_appointment_transition(uuid,uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_appointment_transition(uuid,uuid,uuid,text,text,text) to authenticated;
revoke all on function lc_private.admin_appointment_reschedule(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_appointment_reschedule(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text) to authenticated;
create function public.admin_appointment_reschedule(p_company uuid,p_branch uuid,p_old uuid,p_new uuid,p_calendar uuid,p_start timestamptz,p_end timestamptz,p_expected text,p_reason text) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_appointment_reschedule(p_company,p_branch,p_old,p_new,p_calendar,p_start,p_end,p_expected,p_reason) $$;
revoke all on function public.admin_appointment_reschedule(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_appointment_reschedule(uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,text,text) to authenticated;
