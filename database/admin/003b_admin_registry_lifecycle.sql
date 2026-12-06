-- Admin 03b: lifecycle and staff assignment. No account provisioning or permission changes.
create function lc_private.admin_registry_status(p_company uuid,p_branch uuid,p_kind text,p_id uuid,p_active boolean)
returns void language plpgsql security definer set search_path='' as $$
declare v_table text; v_link text; v_fk text; v_id uuid;
begin
 if not coalesce(lc_private.has_permission(p_company,'company.manage'),false) or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false) then raise exception 'Cadastro não autorizado' using errcode='42501'; end if;
 if p_active is null then raise exception 'Estado inválido' using errcode='22023'; end if;
 -- Serialize against existing scheduling writes, which acquire a company SHARE lock.
 perform 1 from public.companies where id=p_company for update;
 perform lc_private.admin_registry_require(p_company,p_branch);
 case p_kind
 when 'customer' then v_table:='customers'; v_link:='customer_branches'; v_fk:='customer_id';
 when 'staff' then v_table:='staff'; v_link:='staff_branches'; v_fk:='staff_id';
 when 'service' then v_table:='services'; v_link:='branch_services'; v_fk:='service_id';
 else raise exception 'Tipo inválido' using errcode='22023';
 end case;
 execute format('select t.id from public.%I t join public.%I b on b.company_id=t.company_id and b.%I=t.id where t.company_id=$1 and b.branch_id=$2 and t.id=$3 for update of t',v_table,v_link,v_fk) into v_id using p_company,p_branch,p_id;
 if v_id is null then raise exception 'Cadastro indisponível' using errcode='42501'; end if;
 -- Company-wide changes require current entitlement for every linked branch.
 if exists(select 1 from public.branches b where b.company_id=p_company and b.active and not coalesce(lc_private.has_permission(p_company,'admin.read',b.id),false)) then
 raise exception 'Escopo empresarial incompleto' using errcode='42501'; end if;
 if not p_active and exists(
 select 1 from public.appointments a where a.company_id=p_company and a.status in ('scheduled','confirmed')
 and ((p_kind='staff' and a.staff_id=p_id) or (p_kind='service' and a.service_id=p_id) or
 (p_kind='customer' and exists(select 1 from public.appointment_participants ap where (ap.company_id,ap.branch_id,ap.appointment_id)=(a.company_id,a.branch_id,a.id) and ap.customer_id=p_id and ap.status in ('scheduled','confirmed'))))
 ) then raise exception 'Existem agendamentos pendentes' using errcode='23514'; end if;
 execute format('update public.%I set active=$1 where company_id=$2 and id=$3',v_table) using p_active,p_company,p_id;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id)
 values(p_company,auth.uid(),case when p_active then 'admin.registry.reactivated' else 'admin.registry.deactivated' end,v_table,p_id);
end $$;

create function lc_private.admin_registry_staff_assignment(p_company uuid,p_branch uuid,p_staff uuid,p_user uuid,p_department uuid)
returns void language plpgsql security definer set search_path='' as $$
declare old_user uuid;
begin
 perform lc_private.admin_registry_require(p_company,p_branch);
 if not coalesce(lc_private.has_permission(p_company,'users.manage'),false) then raise exception 'Gestão de usuários não autorizada' using errcode='42501'; end if;
 select s.user_id into old_user from public.staff s join public.staff_branches b on (b.company_id,b.staff_id)=(s.company_id,s.id)
 where s.company_id=p_company and s.id=p_staff and s.active and b.branch_id=p_branch and b.active for update of s;
 if not found then raise exception 'Profissional indisponível' using errcode='42501'; end if;
 if old_user is not null and old_user is distinct from p_user then raise exception 'Troca de identidade exige fluxo específico' using errcode='22023'; end if;
 if p_user is not null and (exists(select 1 from public.platform_memberships where user_id=p_user and active) or not exists(
 select 1 from public.memberships m join public.profiles p on p.user_id=m.user_id join public.roles r on (r.company_id,r.id)=(m.company_id,m.role_id)
 where m.company_id=p_company and m.user_id=p_user and m.active and p.active and r.active
 and (m.all_branches or not exists(select 1 from public.staff_branches sb where sb.company_id=p_company and sb.staff_id=p_staff and sb.active and not exists(select 1 from public.branch_memberships bm where (bm.company_id,bm.branch_id,bm.user_id)=(p_company,sb.branch_id,p_user))))
 )) then raise exception 'Identidade sem vínculo autorizado' using errcode='42501'; end if;
 if p_department is not null and not exists(select 1 from public.departments where company_id=p_company and branch_id=p_branch and id=p_department and active) then raise exception 'Departamento inválido' using errcode='23514'; end if;
 update public.staff set user_id=p_user where company_id=p_company and id=p_staff;
 update public.staff_branches set department_id=p_department where company_id=p_company and branch_id=p_branch and staff_id=p_staff;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.registry.staff_assignment','staff',p_staff);
end $$;
revoke all on function lc_private.admin_registry_status(uuid,uuid,text,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_registry_status(uuid,uuid,text,uuid,boolean) to authenticated;
create function public.admin_registry_status(p_company uuid,p_branch uuid,p_kind text,p_id uuid,p_active boolean) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_registry_status(p_company,p_branch,p_kind,p_id,p_active) $$;
revoke all on function public.admin_registry_status(uuid,uuid,text,uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function public.admin_registry_status(uuid,uuid,text,uuid,boolean) to authenticated;
revoke all on function lc_private.admin_registry_staff_assignment(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_registry_staff_assignment(uuid,uuid,uuid,uuid,uuid) to authenticated;
create function public.admin_registry_staff_assignment(p_company uuid,p_branch uuid,p_staff uuid,p_user uuid,p_department uuid) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_registry_staff_assignment(p_company,p_branch,p_staff,p_user,p_department) $$;
revoke all on function public.admin_registry_staff_assignment(uuid,uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.admin_registry_staff_assignment(uuid,uuid,uuid,uuid,uuid) to authenticated;
