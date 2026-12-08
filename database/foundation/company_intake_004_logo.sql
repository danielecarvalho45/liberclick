-- Bounded raster logo, stored atomically with existing branding; no new table.
alter table public.company_branding add column logo_png text;
alter table public.company_branding add constraint company_branding_logo_png_check check (logo_png is null or (length(logo_png) between 40 and 174764 and logo_png ~ '^iVBORw0KGgo[A-Za-z0-9+/]*={0,2}$' and length(logo_png)%4=0));
create function lc_private.set_company_logo(p_company uuid,p_logo text) returns void language plpgsql security definer set search_path='' as $fn$
begin
 if not (lc_private.is_platform_owner() or (lc_private.valid_company_session(p_company) and lc_private.has_permission(p_company,'branding.manage'))) then raise exception 'branding permission required' using errcode='42501'; end if;
 if p_logo is not null and (length(p_logo) not between 40 and 174764 or p_logo !~ '^iVBORw0KGgo[A-Za-z0-9+/]*={0,2}$' or length(p_logo)%4<>0) then raise exception 'invalid logo' using errcode='23514'; end if;
 update public.company_branding set logo_png=p_logo where company_id=p_company;
 if not found then raise exception 'branding not found'; end if;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'company_logo_updated','company',p_company);
end;$fn$;
create function public.set_company_logo(p_company uuid,p_logo text) returns void language sql security invoker set search_path='' as $fn$ select lc_private.set_company_logo(p_company,p_logo) $fn$;
revoke all on function lc_private.set_company_logo(uuid,text),public.set_company_logo(uuid,text) from public,anon,authenticated;
grant execute on function lc_private.set_company_logo(uuid,text),public.set_company_logo(uuid,text) to authenticated;
-- Cadastro complementar: reuse billing, branding, branches and the existing intake.
create or replace function lc_private.company_intake_details(p_company uuid,p_data jsonb) returns uuid language plpgsql security definer set search_path='' as $fn$
declare nm text:=nullif(btrim(p_data->>'display_name'),''); ph text:=nullif(btrim(p_data->>'phone'),''); pc text:=nullif(p_data->>'primary_color',''); sc text:=nullif(p_data->>'secondary_color',''); ac text:=nullif(p_data->>'accent_color',''); bn text; legal text;
begin
 if not lc_private.is_platform_owner() then raise exception 'owner required' using errcode='42501'; end if;
 perform 1 from public.companies where id=p_company and not active for update;
 if not found or not exists(select 1 from public.platform_company_registry where company_id=p_company and lifecycle_status='onboarding') then raise exception 'onboarding required'; end if;
 select legal_name into strict legal from public.platform_company_billing where company_id=p_company;
 if coalesce(length(nm),0)>200 or (ph is not null and ph !~ '^[+0-9() .-]{7,30}$') or (pc is not null and pc !~ '^#[0-9A-Fa-f]{6}$') or (sc is not null and sc !~ '^#[0-9A-Fa-f]{6}$') or (ac is not null and ac !~ '^#[0-9A-Fa-f]{6}$') then raise exception 'invalid details' using errcode='23514'; end if;
 update public.platform_company_billing set billing_phone=ph where company_id=p_company;
 insert into public.company_branding(company_id,display_name,primary_color,secondary_color,accent_color) values(p_company,coalesce(nm,legal),pc,sc,ac)
 on conflict(company_id) do update set display_name=excluded.display_name,primary_color=excluded.primary_color,secondary_color=excluded.secondary_color,accent_color=excluded.accent_color;
 if jsonb_typeof(coalesce(p_data->'branches','[]'::jsonb))<>'array' or jsonb_array_length(coalesce(p_data->'branches','[]'::jsonb))>100 then raise exception 'invalid branches'; end if;
 for bn in select distinct btrim(value) from jsonb_array_elements_text(coalesce(p_data->'branches','[]'::jsonb)) loop
 if bn is null or length(bn) not between 1 and 200 then raise exception 'invalid branch'; end if;
 if not exists(select 1 from public.branches where company_id=p_company and lower(name)=lower(bn)) then insert into public.branches(company_id,name,active) values(p_company,bn,false); end if;
 end loop;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'company_intake_details','company',p_company);
 if p_data ? 'logo_png' then perform lc_private.set_company_logo(p_company,p_data->>'logo_png'); end if;
 return p_company;
end;$fn$;
