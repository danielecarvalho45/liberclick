-- Admin 03a: complementação cadastral e vínculos ativos.
create function lc_private.admin_registry_require(p_company uuid,p_branch uuid)
returns void language plpgsql security invoker set search_path='' as $$
begin
 if auth.uid() is null or p_company is null or p_branch is null
 or exists(select 1 from public.platform_memberships where user_id=auth.uid() and active)
 or not coalesce(lc_private.has_permission(p_company,'company.manage'),false)
 or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false)
 then raise exception 'Cadastro não autorizado' using errcode='42501'; end if;
 if current_setting('transaction_isolation') <> 'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for share;
 if not coalesce(lc_private.has_permission(p_company,'company.manage'),false)
 or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false)
 then raise exception 'Cadastro não autorizado' using errcode='42501'; end if;
end $$;
revoke all on function lc_private.admin_registry_require(uuid,uuid) from public,anon,authenticated,service_role;

create function lc_private.admin_registry_details(p_company uuid,p_branch uuid,p_kind text,p_id uuid,p_details jsonb)
returns void language plpgsql security definer set search_path='' as $$
begin
 perform lc_private.admin_registry_require(p_company,p_branch);
 if p_details is null or jsonb_typeof(p_details)<>'object' then raise exception 'Dados inválidos' using errcode='22023'; end if;
 case p_kind
 when 'customer' then
 if p_details - array['email','phone','customer_code'] <> '{}'::jsonb then raise exception 'Campo inválido' using errcode='22023'; end if;
 update public.customers c set email=case when p_details?'email' then nullif(btrim(p_details->>'email'),'') else c.email end,
 phone=case when p_details?'phone' then nullif(btrim(p_details->>'phone'),'') else c.phone end,
 customer_code=case when p_details?'customer_code' then nullif(btrim(p_details->>'customer_code'),'') else c.customer_code end
 where c.company_id=p_company and c.id=p_id and c.active and exists(select 1 from public.customer_branches b where b.company_id=p_company and b.branch_id=p_branch and b.customer_id=c.id and b.active);
 when 'staff' then
 if p_details - array['staff_code'] <> '{}'::jsonb then raise exception 'Campo inválido' using errcode='22023'; end if;
 update public.staff s set staff_code=case when p_details?'staff_code' then nullif(btrim(p_details->>'staff_code'),'') else s.staff_code end
 where s.company_id=p_company and s.id=p_id and s.active and exists(select 1 from public.staff_branches b where b.company_id=p_company and b.branch_id=p_branch and b.staff_id=s.id and b.active);
 when 'service' then
 if p_details - array['description','default_duration_minutes'] <> '{}'::jsonb then raise exception 'Campo inválido' using errcode='22023'; end if;
 update public.services s set description=case when p_details?'description' then p_details->>'description' else s.description end,
 default_duration_minutes=case when p_details?'default_duration_minutes' then (p_details->>'default_duration_minutes')::integer else s.default_duration_minutes end
 where s.company_id=p_company and s.id=p_id and s.active and exists(select 1 from public.branch_services b where b.company_id=p_company and b.branch_id=p_branch and b.service_id=s.id and b.active);
 else raise exception 'Tipo inválido' using errcode='22023';
 end case;
 if not found then raise exception 'Cadastro indisponível' using errcode='42501'; end if;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.registry.details',p_kind,p_id);
end $$;
create function lc_private.admin_registry_link(p_company uuid,p_source uuid,p_target uuid,p_kind text,p_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 perform lc_private.admin_registry_require(p_company,p_source);
 perform lc_private.admin_registry_require(p_company,p_target);
 case p_kind
 when 'customer' then
 perform 1 from public.customers c join public.customer_branches b on (b.company_id,b.customer_id)=(c.company_id,c.id) where c.company_id=p_company and c.id=p_id and c.active and b.branch_id=p_source and b.active for update of c;
 if not found then raise exception 'Cadastro indisponível' using errcode='42501'; end if;
 insert into public.customer_branches(company_id,branch_id,customer_id) values(p_company,p_target,p_id) on conflict(company_id,branch_id,customer_id) do update set active=true;
 when 'staff' then
 perform 1 from public.staff c join public.staff_branches b on (b.company_id,b.staff_id)=(c.company_id,c.id) where c.company_id=p_company and c.id=p_id and c.active and b.branch_id=p_source and b.active for update of c;
 if not found then raise exception 'Cadastro indisponível' using errcode='42501'; end if;
 insert into public.staff_branches(company_id,branch_id,staff_id) values(p_company,p_target,p_id) on conflict(company_id,branch_id,staff_id) do update set active=true;
 when 'service' then
 perform 1 from public.services c join public.branch_services b on (b.company_id,b.service_id)=(c.company_id,c.id) where c.company_id=p_company and c.id=p_id and c.active and b.branch_id=p_source and b.active for update of c;
 if not found then raise exception 'Cadastro indisponível' using errcode='42501'; end if;
 insert into public.branch_services(company_id,branch_id,service_id) values(p_company,p_target,p_id) on conflict(company_id,branch_id,service_id) do update set active=true;
 else raise exception 'Tipo inválido' using errcode='22023';
 end case;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.registry.link',p_kind,p_id);
end $$;
create function lc_private.admin_registry_staff_service(p_company uuid,p_branch uuid,p_staff uuid,p_service uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 perform lc_private.admin_registry_require(p_company,p_branch);
 perform 1 from public.staff s join public.staff_branches b on (b.company_id,b.staff_id)=(s.company_id,s.id) where s.company_id=p_company and s.id=p_staff and s.active and b.branch_id=p_branch and b.active for update of s;
 if not found then raise exception 'Profissional indisponível' using errcode='42501'; end if;
 perform 1 from public.services s join public.branch_services b on (b.company_id,b.service_id)=(s.company_id,s.id) where s.company_id=p_company and s.id=p_service and s.active and b.branch_id=p_branch and b.active for update of s;
 if not found then raise exception 'Serviço indisponível' using errcode='42501'; end if;
 insert into public.staff_services(company_id,branch_id,staff_id,service_id) values(p_company,p_branch,p_staff,p_service) on conflict(company_id,branch_id,staff_id,service_id) do update set active=true;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.registry.staff_service','staff',p_staff);
end $$;
revoke all on function lc_private.admin_registry_details(uuid,uuid,text,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_registry_details(uuid,uuid,text,uuid,jsonb) to authenticated;
create function public.admin_registry_details(p_company uuid,p_branch uuid,p_kind text,p_id uuid,p_details jsonb) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_registry_details(p_company,p_branch,p_kind,p_id,p_details) $$;
revoke all on function public.admin_registry_details(uuid,uuid,text,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.admin_registry_details(uuid,uuid,text,uuid,jsonb) to authenticated;
revoke all on function lc_private.admin_registry_link(uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_registry_link(uuid,uuid,uuid,text,uuid) to authenticated;
create function public.admin_registry_link(p_company uuid,p_source uuid,p_target uuid,p_kind text,p_id uuid) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_registry_link(p_company,p_source,p_target,p_kind,p_id) $$;
revoke all on function public.admin_registry_link(uuid,uuid,uuid,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.admin_registry_link(uuid,uuid,uuid,text,uuid) to authenticated;
revoke all on function lc_private.admin_registry_staff_service(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_registry_staff_service(uuid,uuid,uuid,uuid) to authenticated;
create function public.admin_registry_staff_service(p_company uuid,p_branch uuid,p_staff uuid,p_service uuid) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_registry_staff_service(p_company,p_branch,p_staff,p_service) $$;
revoke all on function public.admin_registry_staff_service(uuid,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.admin_registry_staff_service(uuid,uuid,uuid,uuid) to authenticated;
