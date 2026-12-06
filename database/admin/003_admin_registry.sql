-- Admin 03: cadastros compartilhados, operações explícitas e auditadas.
-- Sem concessão automática de permissões ou alterações em módulos municipais.
create function lc_private.admin_registry_save(p_company uuid,p_branch uuid,p_kind text,p_id uuid,p_name text,p_active boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid; v_table text; v_name_col text; v_link text; v_fk text;
begin
 if auth.uid() is null or p_company is null or p_branch is null
 or exists(select 1 from public.platform_memberships where user_id=auth.uid() and active)
 or not coalesce(lc_private.has_permission(p_company,'company.manage'),false)
 or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false)
 then raise exception 'Cadastro não autorizado' using errcode='42501'; end if;
 if current_setting('transaction_isolation') <> 'read committed' then
 raise exception 'Cadastro exige read committed' using errcode='25001'; end if;
 perform 1 from public.companies where id=p_company for share;
 if not coalesce(lc_private.has_permission(p_company,'company.manage'),false)
 or not coalesce(lc_private.has_permission(p_company,'admin.read',p_branch),false)
 then raise exception 'Cadastro não autorizado' using errcode='42501'; end if;
 if p_name is null or length(btrim(p_name)) not between 1 and 160 or p_active is null then
 raise exception 'Cadastro inválido' using errcode='22023'; end if;
 case p_kind
 when 'customer' then v_table:='customers'; v_name_col:='display_name'; v_link:='customer_branches'; v_fk:='customer_id';
 when 'staff' then v_table:='staff'; v_name_col:='display_name'; v_link:='staff_branches'; v_fk:='staff_id';
 when 'service' then v_table:='services'; v_name_col:='name'; v_link:='branch_services'; v_fk:='service_id';
 else raise exception 'Tipo inválido' using errcode='22023';
 end case;
 if p_id is null then
 if not p_active then raise exception 'Novo cadastro deve estar ativo' using errcode='22023'; end if;
 execute format('insert into public.%I(company_id,%I) values($1,$2) returning id',v_table,v_name_col) into v_id using p_company,btrim(p_name);
 execute format('insert into public.%I(company_id,branch_id,%I) values($1,$2,$3)',v_link,v_fk) using p_company,p_branch,v_id;
 else
 execute format('select t.id from public.%I t join public.%I b on b.company_id=t.company_id and b.%I=t.id where t.company_id=$1 and b.branch_id=$2 and t.id=$3 for update of t',v_table,v_link,v_fk)
 into v_id using p_company,p_branch,p_id;
 if v_id is null then raise exception 'Cadastro não disponível' using errcode='42501'; end if;
 -- Inativação operacional depende da análise de agenda/pendências; não alterar estado global neste fluxo.
 if not p_active then raise exception 'Inativação exige fluxo de dependências' using errcode='22023'; end if;
 execute format('update public.%I set %I=$1 where company_id=$2 and id=$3 and active',v_table,v_name_col)
 using btrim(p_name),p_company,v_id;
 if not exists(select 1 from public.branches where company_id=p_company and id=p_branch and active) then raise exception 'Unidade inativa' using errcode='42501'; end if;
 end if;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id)
 values(p_company,auth.uid(),case when p_id is null then 'admin.registry.created' else 'admin.registry.updated' end,v_table,v_id);
 return v_id;
end $$;
revoke all on function lc_private.admin_registry_save(uuid,uuid,text,uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_registry_save(uuid,uuid,text,uuid,text,boolean) to authenticated;
create function public.admin_registry_save(p_company uuid,p_branch uuid,p_kind text,p_id uuid,p_name text,p_active boolean)
returns uuid language sql security invoker set search_path='' as $$
select lc_private.admin_registry_save(p_company,p_branch,p_kind,p_id,p_name,p_active)
$$;
revoke all on function public.admin_registry_save(uuid,uuid,text,uuid,text,boolean) from public,anon,authenticated,service_role;
grant execute on function public.admin_registry_save(uuid,uuid,text,uuid,text,boolean) to authenticated;
