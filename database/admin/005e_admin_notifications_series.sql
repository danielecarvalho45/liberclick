-- Admin 05e: avisos internos e cancelamento de séries, preservando histórico.
create or replace function lc_private.admin_appointment_followup(p_company uuid,p_branch uuid,p_id uuid,p_customer uuid) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if not exists(select 1 from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_id and customer_id=p_customer and status='no_show') then raise exception 'Falta não registrada' using errcode='23514'; end if;
 insert into public.no_show_cases(company_id,branch_id,appointment_id,customer_id,reported_by) values(p_company,p_branch,p_id,p_customer,auth.uid()) on conflict(company_id,branch_id,appointment_id,customer_id) do nothing returning id into v_id;
 if v_id is not null then
 insert into public.notifications(company_id,branch_id,recipient_id,event_code,title,message)
 select distinct p_company,p_branch,m.user_id,'admin.no_show','Falta registrada','Há um caso de falta aguardando acompanhamento.'
 from public.memberships m join public.roles r on (r.company_id,r.id)=(m.company_id,m.role_id)
 join public.profiles pr on pr.user_id=m.user_id
 where m.company_id=p_company and m.active and r.active and pr.active
 and (m.all_branches or exists(select 1 from public.branch_memberships b where b.company_id=p_company and b.branch_id=p_branch and b.user_id=m.user_id))
 and exists(select 1 from public.role_permissions rp where rp.company_id=p_company and rp.role_id=m.role_id and rp.permission_code='admin.read')
 and exists(select 1 from public.role_permissions rp where rp.company_id=p_company and rp.role_id=m.role_id and rp.permission_code='scheduling.write')
 and not exists(select 1 from public.platform_memberships pm where pm.user_id=m.user_id and pm.active);
 else select id into v_id from public.no_show_cases where company_id=p_company and branch_id=p_branch and appointment_id=p_id and customer_id=p_customer; end if;
 return v_id;
end $$;

create function lc_private.admin_series_cancel(p_company uuid,p_branch uuid,p_series uuid,p_reason text) returns integer language plpgsql security definer set search_path='' as $$
declare a record; n integer:=0;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if nullif(btrim(p_reason),'') is null then raise exception 'Justificativa obrigatória' using errcode='22023'; end if;
 perform 1 from public.appointment_series where company_id=p_company and branch_id=p_branch and id=p_series and active for update;
 if not found then raise exception 'Série indisponível' using errcode='42501'; end if;
 for a in select id,status from public.appointments where company_id=p_company and branch_id=p_branch and series_id=p_series and starts_at>statement_timestamp() and status in ('scheduled','confirmed') order by starts_at loop
 perform lc_private.admin_appointment_transition(p_company,p_branch,a.id,a.status,'cancelled',p_reason);
 n:=n+1;
 end loop;
 update public.appointment_series set active=false where company_id=p_company and branch_id=p_branch and id=p_series;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.series.cancelled','appointment_series',p_series);
 return n;
end $$;
revoke all on function lc_private.admin_series_cancel(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_series_cancel(uuid,uuid,uuid,text) to authenticated;
create function public.admin_series_cancel(p_company uuid,p_branch uuid,p_series uuid,p_reason text) returns integer language sql security invoker set search_path='' as $$ select lc_private.admin_series_cancel(p_company,p_branch,p_series,p_reason) $$;
revoke all on function public.admin_series_cancel(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_series_cancel(uuid,uuid,uuid,text) to authenticated;
