-- Transition limited to unactivated onboarding records. Active contract transitions require formal novation workflow.
create function lc_private.company_intake_convert(p_company uuid,p_cnpj text,p_legal_name text,p_proof_ref text,p_agreement_ref text) returns uuid language plpgsql security definer set search_path='' as $fn$
declare tax text:=upper(regexp_replace(coalesce(p_cnpj,''),'[./ -]','','g')); old_tax text; old_name text; i int; j int; total int; digit int;
begin
 if not lc_private.is_platform_owner() then raise exception 'owner required' using errcode='42501'; end if;
 if tax !~ '^[A-Z0-9]{12}[0-9]{2}$' or tax=repeat(left(tax,1),14) or coalesce(length(btrim(p_legal_name)),0) not between 1 and 200 or coalesce(length(btrim(p_proof_ref)),0) not between 1 and 500 or coalesce(length(btrim(p_agreement_ref)),0) not between 1 and 500 then raise exception 'invalid transition' using errcode='23514'; end if;
 for j in 1..2 loop
 total:=0;
 for i in 1..(11+j) loop
 total:=total+(ascii(substr(tax,i,1))-48)*(((11+j-i)%8)+2);
 end loop;
 digit:=case when total%11<2 then 0 else 11-total%11 end;
 if digit<>substr(tax,12+j,1)::int then raise exception 'invalid CNPJ checksum' using errcode='23514'; end if;
 end loop;
 perform 1 from public.companies where id=p_company and not active for update;
 if not found or not exists(select 1 from public.platform_company_registry where company_id=p_company and lifecycle_status='onboarding') or exists(select 1 from public.company_contracts where company_id=p_company and status<>'draft') then raise exception 'formal contract transition required' using errcode='23514'; end if;
 select tax_id,legal_name into old_tax,old_name from public.platform_company_billing where company_id=p_company and contracting_party_type='individual' for update;
 if not found then raise exception 'individual required' using errcode='23514'; end if;
 update public.platform_company_billing set tax_id=tax,legal_name=btrim(p_legal_name),contracting_party_type='legal_entity' where company_id=p_company;
 update public.companies set name=btrim(p_legal_name) where id=p_company;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id,commercial_details) values(p_company,auth.uid(),'company_intake_convert','company',p_company,jsonb_build_object('previous_document_suffix',right(old_tax,4),'previous_legal_name',old_name,'new_document_suffix',right(tax,4),'proof_ref',btrim(p_proof_ref),'agreement_ref',btrim(p_agreement_ref)));
 insert into public.platform_events(actor_id,company_id,event_code) values(auth.uid(),p_company,'company_intake_convert');
 return p_company;
end;$fn$;
create function public.company_intake_convert(p_company uuid,p_cnpj text,p_legal_name text,p_proof_ref text,p_agreement_ref text) returns uuid language sql security invoker set search_path='' as $fn$ select lc_private.company_intake_convert(p_company,p_cnpj,p_legal_name,p_proof_ref,p_agreement_ref) $fn$;
revoke all on function lc_private.company_intake_convert(uuid,text,text,text,text),public.company_intake_convert(uuid,text,text,text,text) from public,anon,authenticated;
grant execute on function lc_private.company_intake_convert(uuid,text,text,text,text),public.company_intake_convert(uuid,text,text,text,text) to authenticated;
