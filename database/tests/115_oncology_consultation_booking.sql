-- Load the 088 preamble and the transactional body from 113 before this script.
\set ON_ERROR_STOP on
create function pg_temp.consultation_booking_login(p_company uuid,p_branch uuid,p_staff uuid,p_booking boolean)
returns text language plpgsql as $$
declare
 user_account uuid := gen_random_uuid();
 session_id uuid := gen_random_uuid();
 role_id uuid;
 contract_id uuid;
 revision_id uuid;
begin
 insert into auth.users(id) values(user_account);
 insert into auth.sessions(id,user_id,aal) values(session_id,user_account,'aal2');
 insert into public.profiles(user_id,display_name) values(user_account,'Operador fictício');
 insert into public.roles(company_id,name) values(p_company,'Agendamento fictício') returning id into role_id;
 insert into public.memberships(company_id,user_id,role_id,all_branches) values(p_company,user_account,role_id,false);
 insert into public.branch_memberships(company_id,user_id,branch_id) values(p_company,user_account,p_branch);
 insert into public.company_auth_policies(company_id,preferred_method) values(p_company,'password');
 insert into lc_private.company_session_authorizations(company_id,user_id,session_id,policy_version,authorized_at,expires_at)
 values(p_company,user_account,session_id,1,now()-interval '1 hour',now()+interval '1 hour');
 update public.staff set user_id=user_account where (company_id,id)=(p_company,p_staff);
 if p_booking then
  insert into public.role_permissions values(p_company,role_id,'municipal.regulation.booking');
  insert into public.company_contracts(company_id,contract_number,status,starts_on,monthly_amount_cents)
  values(p_company,'FICT-115','active',current_date-2,1) returning id into contract_id;
  insert into public.contract_modules values(p_company,contract_id,'health_municipal');
  insert into lc_private.contract_license_revisions(company_id,contract_id,revision_no,effective_on,agreement_ref)
  values(p_company,contract_id,1,current_date-2,'Fictício') returning id into revision_id;
  insert into lc_private.contract_license_scope(company_id,contract_id,revision_id,module_code)
  values(p_company,contract_id,revision_id,'health_municipal');
 end if;
 return jsonb_build_object('sub',user_account,'session_id',session_id,'aal','aal2')::text;
end
$$;

do $$
declare
 f consultation_release_fixture%rowtype;
 b jsonb := (select fixture from screening_fixtures where label='B');
 partner uuid := (b->>'company_id')::uuid;
 partner_unit uuid := (b->>'sister')::uuid;
 partner_actor uuid := (b->>'staff_id')::uuid;
 today date := (statement_timestamp() at time zone 'America/Sao_Paulo')::date;
 center uuid;
 service uuid;
 partner_service uuid;
 institutional_id uuid;
 credential uuid;
 offer uuid;
 auth_out uuid;
 auth_in uuid;
 delegation uuid;
 referral uuid := gen_random_uuid();
 reservation uuid := gen_random_uuid();
 response uuid := gen_random_uuid();
 evidence uuid := gen_random_uuid();
 confirmation uuid := gen_random_uuid();
 contact uuid := gen_random_uuid();
 expires timestamptz := clock_timestamp()+interval '30 minutes';
 scheduled_start timestamptz := clock_timestamp()+interval '30 hours';
 scheduled_end timestamptz := scheduled_start+interval '30 minutes';
 admin_claims text;
 partner_claims text;
begin
 select * into strict f from consultation_release_fixture;
 select center_id,service_id into center,service from lc_private.municipal_regulation_requests where id=f.request;
 select service_id into partner_service from lc_private.municipal_regulation_requests where id=(b->>'regulation_id')::uuid;
 admin_claims:=pg_temp.consultation_booking_login(f.company,f.branch,f.actor,true);
 partner_claims:=pg_temp.consultation_booking_login(partner,partner_unit,partner_actor,false);
 insert into lc_private.sus_facilities(company_id,branch_id,cnes) values(partner,partner_unit,'0000115');
 insert into public.branch_services(company_id,branch_id,service_id) values(partner,partner_unit,partner_service);
 insert into lc_private.municipal_institutional_links(company_id,partner_company_id,relationship_kind,status)
 values(f.company,partner,'provider','active') returning id into institutional_id;
 insert into lc_private.municipal_provider_credentials(
  company_id,link_id,partner_company_id,partner_branch_id,credential_ref,valid_from,valid_until)
 values(f.company,institutional_id,partner,partner_unit,'Fictício',today-1,today+4) returning id into credential;
 insert into lc_private.municipal_provider_services(company_id,credential_id,partner_company_id,partner_branch_id,service_id,partner_service_id)
 values(f.company,credential,partner,partner_unit,service,partner_service);
 insert into lc_private.municipal_provider_events(company_id,credential_id,branch_id,actor_staff_id,status,justification,evidence_ref)
 values(f.company,credential,f.branch,f.actor,'approved','Fictício',gen_random_uuid());
 insert into lc_private.municipal_regulation_offers(
  company_id,center_id,service_id,credential_id,specialty_category_id,specialty_id,period,
  capacity,unallocated,source_ref,recorded_at)
 values(f.company,center,service,credential,f.specialty_category,f.specialty,daterange(today,today+4),
  1,1,'Fictício',clock_timestamp()) returning id into offer;
 insert into lc_private.municipal_regulation_quota_movements(
  company_id,offer_id,movement_key,to_branch_id,quantity,actor_staff_id,justification,recorded_at)
 values(f.company,offer,gen_random_uuid(),f.branch,1,f.actor,'Fictício',clock_timestamp());
 insert into lc_private.municipal_sharing_authorizations(
  company_id,credential_id,service_id,branch_id,issuer_staff_id,purpose,direction,legal_basis_ref,
  evidence_ref,justification,valid_from,valid_until)
 values(f.company,credential,service,f.branch,f.actor,'booking','municipality_to_provider',
  'Fictício',gen_random_uuid(),'Fictício',now()-interval '1 hour',now()+interval '1 hour')
 returning id into auth_out;
 insert into lc_private.municipal_sharing_authorizations(
  company_id,credential_id,service_id,branch_id,issuer_staff_id,purpose,direction,legal_basis_ref,
  evidence_ref,justification,valid_from,valid_until)
 values(f.company,credential,service,f.branch,f.actor,'booking','provider_to_municipality',
  'Fictício',gen_random_uuid(),'Fictício',now()-interval '1 hour',now()+interval '1 hour')
 returning id into auth_in;
 insert into lc_private.municipal_portal_delegations(
  company_id,credential_id,service_id,partner_company_id,partner_branch_id,partner_staff_id,validity,designation_ref)
 values(f.company,credential,service,partner,partner_unit,partner_actor,
  tstzrange(now()-interval '1 hour',now()+interval '1 hour'),'Fictício') returning id into delegation;
 insert into public.communication_channels(company_id,branch_id,channel,enabled) values(f.company,f.branch,'email',true);

 perform set_config('request.jwt.claims',admin_claims,true);
 set local role authenticated;
 perform public.municipal_reserve_consultation(
  f.company,f.queue,offer,auth_out,auth_in,referral,reservation,expires,'Fictício');
 perform public.municipal_reserve_consultation(
  f.company,f.queue,offer,auth_out,auth_in,referral,reservation,expires,'Fictício');
 begin
  perform public.municipal_provider_consultation_response(
   f.company,referral,delegation,response,tstzrange(scheduled_start,scheduled_end),null);
  raise exception 'municipal operator impersonated provider';
 exception when insufficient_privilege then null;
 end;
 begin
  perform public.municipal_confirm_consultation(
   f.company,f.queue,reservation,evidence,confirmation,scheduled_start,scheduled_end,null,null,'Fictício');
  raise exception 'confirmed without external response';
 exception when check_violation then null;
 end;
 perform set_config('request.jwt.claims',partner_claims,true);
 perform public.municipal_provider_consultation_response(
  f.company,referral,delegation,response,tstzrange(scheduled_start,scheduled_end),null);

 perform set_config('request.jwt.claims',admin_claims,true);
 perform public.municipal_reconcile_consultation_response(f.company,f.queue,response,evidence,'Fictício',repeat('a',64));
 begin
  perform public.municipal_confirm_consultation(
   f.company,f.queue,reservation,evidence,confirmation,scheduled_start+interval '1 minute',scheduled_end,null,null,'Fictício');
  raise exception 'confirmed a time not supplied by the provider';
 exception when check_violation then null;
 end;
 perform public.municipal_confirm_consultation(
  f.company,f.queue,reservation,evidence,confirmation,scheduled_start,scheduled_end,null,null,'Fictício');
 perform public.municipal_record_consultation_contact(f.company,confirmation,contact,'email','delivered');
 perform public.municipal_record_consultation_contact(f.company,confirmation,contact,'email','delivered');
 reset role;
 if (select count(*) from public.communication_attempts where communication_id=contact)<>1
    or not exists (select from public.communications c where c.id=contact and c.regulation_confirmation_id=confirmation) then
  raise exception 'contact did not retain confirmation or retries duplicated it';
 end if;
end
$$;
rollback;
