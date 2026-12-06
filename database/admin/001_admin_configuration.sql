-- LIBERCLICK Admin: configuração operacional da identidade e do executor.
alter table public.company_branding
 add column admin_execution_mode text check (admin_execution_mode in ('human','virtual')),
 add column secondary_color text check (secondary_color ~ '^#[0-9A-Fa-f]{6}$'),
 add column accent_color text check (accent_color ~ '^#[0-9A-Fa-f]{6}$'),
 add column avatar_option smallint check (avatar_option between 1 and 4);
create function lc_private.admin_configure(p_company uuid,p_display_name text,p_primary_color text,p_secondary_color text,p_accent_color text,p_mode text,p_avatar smallint)
returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or exists(select 1 from public.platform_memberships where user_id=auth.uid() and active)
 or not coalesce(lc_private.has_permission(p_company,'company.manage'),false)
 or not coalesce(lc_private.has_permission(p_company,'branding.manage'),false)
 or not coalesce(lc_private.module_is_entitled(p_company,null,'admin'),false) then
 raise exception 'Acesso administrativo não autorizado' using errcode='42501';
 end if;
 if p_display_name is null or length(btrim(p_display_name)) not between 1 and 160
 or p_mode is null or p_mode not in ('human','virtual')
 or (p_mode='virtual' and p_avatar is null) then
 raise exception 'Configuração inválida' using errcode='22023';
 end if;
 insert into public.company_branding(company_id,display_name,primary_color,secondary_color,accent_color,admin_execution_mode,avatar_option)
 values(p_company,btrim(p_display_name),p_primary_color,p_secondary_color,p_accent_color,p_mode,p_avatar)
 on conflict(company_id) do update set display_name=excluded.display_name,primary_color=excluded.primary_color,secondary_color=excluded.secondary_color,accent_color=excluded.accent_color,admin_execution_mode=excluded.admin_execution_mode,avatar_option=excluded.avatar_option;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id)
 values(p_company,auth.uid(),'admin.configuration.updated','company_branding',p_company);
end $$;
revoke all on function lc_private.admin_configure(uuid,text,text,text,text,text,smallint) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_configure(uuid,text,text,text,text,text,smallint) to authenticated;
create function public.admin_configure(p_company uuid,p_display_name text,p_primary_color text,p_secondary_color text,p_accent_color text,p_mode text,p_avatar smallint)
returns void language sql security invoker set search_path='' as $$
select lc_private.admin_configure(p_company,p_display_name,p_primary_color,p_secondary_color,p_accent_color,p_mode,p_avatar)
$$;
revoke all on function public.admin_configure(uuid,text,text,text,text,text,smallint) from public,anon,authenticated,service_role;
grant execute on function public.admin_configure(uuid,text,text,text,text,text,smallint) to authenticated;
