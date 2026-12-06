-- Admin 05: transições individuais e remarcação atômica, sem alterar fluxos municipais.
create or replace function lc_private.admin_appointment_transition(p_company uuid,p_branch uuid,p_id uuid,p_expected text,p_next text,p_reason text)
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
 if p_next='no_show' then perform lc_private.admin_appointment_followup(p_company,p_branch,p_id,(select customer_id from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_id)); end if;
end $$;

