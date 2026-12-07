-- Shared, restricted commercial intake; no operational activation.
create unique index platform_billing_cnpj_unique on public.platform_company_billing ((upper(regexp_replace(tax_id,'[./ -]','','g')))) where tax_id is not null and upper(regexp_replace(tax_id,'[./ -]','','g')) ~ '^[A-Z0-9]{12}[0-9]{2}$';
alter table public.platform_company_registry add column registration_origin text check(registration_origin in ('online','presential')), add column registered_by uuid references auth.users(id), add column responsible_name text, add column responsible_email text;
create index platform_registry_registered_by_idx on public.platform_company_registry(registered_by);
create function lc_private.company_intake(p_origin text,p_cnpj text,p_name text,p_responsible text,p_email text,p_contract_number text,p_start date,p_end date,p_amount bigint,p_modules text[],p_agreement_ref text) returns uuid
language plpgsql security definer set search_path='' as $$
declare cid uuid; contract_id uuid; tax text; i int; j int; total int; digit int; base text;
begin
 if not lc_private.is_platform_owner() then raise exception 'owner required' using errcode='42501'; end if;
 tax:=upper(regexp_replace(coalesce(p_cnpj,''),'[./ -]','','g'));
 if tax !~ '^[A-Z0-9]{12}[0-9]{2}$' or tax=repeat(left(tax,1),14) then raise exception 'invalid CNPJ' using errcode='23514'; end if;
 for j in 1..2 loop
  total:=0;
  for i in 1..(11+j) loop
   total:=total+(ascii(substr(tax,i,1))-48)*(((11+j-i) % 8)+2);
  end loop;
  digit:=case when total%11<2 then 0 else 11-total%11 end;
  if digit<>substr(tax,12+j,1)::int then raise exception 'invalid CNPJ checksum' using errcode='23514'; end if;
 end loop;
 if p_origin is null or p_origin not in ('online','presential') or coalesce(length(btrim(p_name)),0) not between 1 and 200 or coalesce(length(btrim(p_responsible)),0) not between 1 and 200 or coalesce(length(p_email),0) not between 3 and 254 or p_email !~ '^[^@[:space:]]+@[^@[:space:]]+[.][^@[:space:]]+$' or coalesce(length(btrim(p_contract_number)),0) not between 1 and 100 or coalesce(length(btrim(p_agreement_ref)),0) not between 1 and 500 or p_start is null or p_amount is null or p_amount<0 or coalesce(cardinality(p_modules),0)=0 or exists(select 1 from unnest(p_modules) m where m is null or not exists(select 1 from public.modules where code=m)) then raise exception 'invalid intake' using errcode='23514'; end if;
 insert into public.companies(name,active) values(btrim(p_name),false) returning id into cid;
 insert into public.platform_company_billing(company_id,legal_name,tax_id,billing_email) values(cid,btrim(p_name),tax,lower(btrim(p_email)));
 insert into public.platform_company_registry(company_id,lifecycle_status,registration_origin,registered_by,responsible_name,responsible_email) values(cid,'onboarding',p_origin,auth.uid(),btrim(p_responsible),lower(btrim(p_email)));
 insert into public.branches(company_id,name,active) values(cid,'Matriz',false);
 insert into public.company_contracts(company_id,contract_number,status,starts_on,ends_on,monthly_amount_cents) values(cid,btrim(p_contract_number),'draft',p_start,p_end,p_amount) returning id into contract_id;
 insert into public.contract_modules(company_id,contract_id,module_code) select distinct cid,contract_id,m from unnest(p_modules) m;
 insert into public.platform_events(actor_id,company_id,event_code) values(auth.uid(),cid,'company_intake_'||p_origin);
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id,commercial_details) values(cid,auth.uid(),'company_intake','company_contract',contract_id,jsonb_build_object('origin',p_origin,'agreement_ref',p_agreement_ref));
 return cid;
end; $$;
revoke all on function lc_private.company_intake(text,text,text,text,text,text,date,date,bigint,text[],text) from public,anon,authenticated;
grant execute on function lc_private.company_intake(text,text,text,text,text,text,date,date,bigint,text[],text) to authenticated;
create function public.company_intake(p_origin text,p_cnpj text,p_name text,p_responsible text,p_email text,p_contract_number text,p_start date,p_end date,p_amount bigint,p_modules text[],p_agreement_ref text) returns uuid language sql security invoker set search_path='' as $$ select lc_private.company_intake(p_origin,p_cnpj,p_name,p_responsible,p_email,p_contract_number,p_start,p_end,p_amount,p_modules,p_agreement_ref) $$;
revoke all on function public.company_intake(text,text,text,text,text,text,date,date,bigint,text[],text) from public,anon,authenticated;
grant execute on function public.company_intake(text,text,text,text,text,text,date,date,bigint,text[],text) to authenticated;
