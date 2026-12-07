-- Cadastro complementar: reuse billing, branding, branches and the existing intake.
create function lc_private.company_intake_details(p_company uuid,p_data jsonb) returns uuid language plpgsql security definer set search_path='' as $fn$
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
 return p_company;
end;$fn$;
create function lc_private.company_intake_complete(p_origin text,p_cnpj text,p_name text,p_responsible text,p_email text,p_contract_number text,p_start date,p_end date,p_amount bigint,p_modules text[],p_agreement_ref text,p_details jsonb) returns uuid language plpgsql security invoker set search_path='' as $fn$
declare cid uuid;
begin
 cid:=lc_private.company_intake(p_origin,p_cnpj,p_name,p_responsible,p_email,p_contract_number,p_start,p_end,p_amount,p_modules,p_agreement_ref);
 return lc_private.company_intake_details(cid,p_details);
end;$fn$;
create function lc_private.company_intake_catalog() returns jsonb language plpgsql security definer set search_path='' as $fn$
begin
 if not lc_private.is_platform_owner() then raise exception 'owner required' using errcode='42501'; end if;
 return (select coalesce(jsonb_agg(jsonb_build_object('code',code,'name',name) order by name),'[]'::jsonb) from public.modules);
end;$fn$;
create function public.company_intake_complete(p_origin text,p_cnpj text,p_name text,p_responsible text,p_email text,p_contract_number text,p_start date,p_end date,p_amount bigint,p_modules text[],p_agreement_ref text,p_details jsonb) returns uuid language sql security invoker set search_path='' as $fn$ select lc_private.company_intake_complete(p_origin,p_cnpj,p_name,p_responsible,p_email,p_contract_number,p_start,p_end,p_amount,p_modules,p_agreement_ref,p_details) $fn$;
create function public.company_intake_catalog() returns jsonb language sql security invoker set search_path='' as $fn$ select lc_private.company_intake_catalog() $fn$;
revoke all on function lc_private.company_intake_details(uuid,jsonb),lc_private.company_intake_complete(text,text,text,text,text,text,date,date,bigint,text[],text,jsonb),lc_private.company_intake_catalog(),public.company_intake_complete(text,text,text,text,text,text,date,date,bigint,text[],text,jsonb),public.company_intake_catalog() from public,anon,authenticated;
grant execute on function lc_private.company_intake_details(uuid,jsonb),lc_private.company_intake_complete(text,text,text,text,text,text,date,date,bigint,text[],text,jsonb),lc_private.company_intake_catalog(),public.company_intake_complete(text,text,text,text,text,text,date,date,bigint,text[],text,jsonb),public.company_intake_catalog() to authenticated;
