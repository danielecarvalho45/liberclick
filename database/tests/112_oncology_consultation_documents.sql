\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

do $$
declare
 a jsonb := (select fixture from screening_fixtures where label='A');
 b jsonb := (select fixture from screening_fixtures where label='B');
 company uuid := (a->>'company_id')::uuid;
 request_id uuid := (a->>'regulation_id')::uuid;
 actor uuid := (a->>'staff_id')::uuid;
 protocol_id uuid;
 protocol_version uuid;
 requirement uuid;
 evidence uuid;
 object_id uuid := gen_random_uuid();
 object_name text;
 user_account uuid := gen_random_uuid();
 session_id uuid := gen_random_uuid();
 role_id uuid;
 contract_id uuid;
 revision_id uuid;
 unit_id uuid := (a->>'unit')::uuid;
 decision_key uuid := gen_random_uuid();
 decision_id uuid;
 request_key uuid := gen_random_uuid();
 new_customer uuid := gen_random_uuid();
 new_citizen uuid;
 new_request uuid;
 intake_center uuid;
 intake_service uuid;
begin
 select requesting_branch_id,center_id,service_id into unit_id,intake_center,intake_service
 from lc_private.municipal_regulation_requests where id=request_id;
 insert into auth.users(id) values(user_account);
 insert into auth.sessions(id,user_id,aal) values(session_id,user_account,'aal2');
 insert into public.profiles(user_id,display_name) values(user_account,'Administrativo fictício');
 insert into public.roles(company_id,name) values(company,'Documentação fictícia') returning id into role_id;
 insert into public.memberships(company_id,user_id,role_id,all_branches) values(company,user_account,role_id,false);
 insert into public.branch_memberships(company_id,user_id,branch_id) values(company,user_account,unit_id);
 insert into public.role_permissions values(company,role_id,'municipal.regulation.documents.write');
 insert into public.company_auth_policies(company_id,preferred_method) values(company,'password');
 insert into lc_private.company_session_authorizations(company_id,user_id,session_id,policy_version,authorized_at,expires_at)
 values(company,user_account,session_id,1,now()-interval '1 hour',now()+interval '1 hour');
 update public.staff set user_id=user_account where id=actor;
 insert into public.company_contracts(company_id,contract_number,status,starts_on,monthly_amount_cents)
 values(company,'FICT-112','active',current_date-2,1) returning id into contract_id;
 insert into public.contract_modules values(company,contract_id,'health_municipal');
 insert into lc_private.contract_license_revisions(company_id,contract_id,revision_no,effective_on,agreement_ref)
 values(company,contract_id,1,current_date-2,'Fictício') returning id into revision_id;
 insert into lc_private.contract_license_scope(company_id,contract_id,revision_id,module_code)
 values(company,contract_id,revision_id,'health_municipal');
 insert into lc_private.municipal_regulation_protocols(company_id,center_id,code,name,modality)
 select company,center_id,'TEST112','Fictício','oncology'
 from lc_private.municipal_regulation_requests where id=request_id returning id into protocol_id;
 insert into lc_private.municipal_regulation_protocol_versions(
   company_id,protocol_id,version_no,validity,source_ref,approval_ref,consultation_document_rules)
 values(company,protocol_id,1,daterange(current_date-7,current_date+7),'Fictício','Fictício','{"encaminhamento":"Fictício"}')
 returning id into protocol_version;
 insert into lc_private.municipal_sus_document_requirements(
   company_id,consultation_request_id,consultation_protocol_version_id,document_code,rule_ref,actor_staff_id)
 values(company,request_id,protocol_version,'encaminhamento','Fictício',actor)
 returning id into requirement;
 begin
  insert into lc_private.municipal_sus_document_evidence(
    company_id,consultation_request_id,requirement_id,version_no,document_hash,opaque_reference,
    actor_staff_id,signature_claim,external_issuer,external_issuer_registration)
  values(company,(b->>'regulation_id')::uuid,requirement,1,repeat('a',64),gen_random_uuid(),
    actor,'not_declared','Fictício','CRM-SP fictício');
  raise exception 'cross-company evidence accepted';
 exception when check_violation or foreign_key_violation then null;
 end;
 perform set_config('request.jwt.claims',jsonb_build_object(
   'sub',user_account,'session_id',session_id,'aal','aal2')::text,true);
 set local role authenticated;
 new_citizen:=public.municipal_register_consultation_citizen(
   company,unit_id,new_customer,'Cadastro municipal fictício');
 if (select count(*) from public.municipal_find_consultation_citizens(company,unit_id,'Cadastro municipal'))<>1 then
  raise exception 'new citizen missing from scoped search';
 end if;
 new_request:=public.municipal_open_consultation(
   company,unit_id,intake_center,new_citizen,intake_service,protocol_version,request_key,'Encaminhamento fictício');
 if new_request is distinct from public.municipal_open_consultation(
   company,unit_id,intake_center,new_citizen,intake_service,protocol_version,request_key,'Encaminhamento fictício')
   or not exists (
    select from public.municipal_consultation_inbox(company,unit_id)
    where municipal_consultation_inbox.request_id=new_request and stage='document_intake'
   ) then raise exception 'intake missing or duplicated'; end if;
 perform public.municipal_add_consultation_requirement(
   company,new_request,'encaminhamento','Fictício',true);
 object_name:=public.municipal_register_consultation_document(
   company,request_id,requirement,object_id,repeat('a',64),'Fictício','CRM-SP fictício');
 if not lc_private.consultation_document_object_access(object_name,true) then
  raise exception 'authorized upload denied';
 end if;
 begin
  perform public.municipal_register_consultation_document(
   company,(a->>'other_regulation')::uuid,requirement,gen_random_uuid(),repeat('b',64),'Fictício','CRM-SP fictício');
  raise exception 'cross-unit upload accepted';
 exception when insufficient_privilege then null;
 end;
 reset role;
 select id into strict evidence from lc_private.municipal_sus_document_evidence where opaque_reference=object_id;
 begin
  insert into lc_private.municipal_sus_document_events(
   company_id,consultation_request_id,requirement_id,evidence_id,event_key,event_kind,reason,actor_staff_id,verification_method)
  values(company,request_id,requirement,evidence,gen_random_uuid(),'accepted','Conferido',actor,'Confirmação com a origem');
  raise exception 'missing upload accepted';
 exception when check_violation then null;
 end;
 object_name:=lc_private.consultation_document_name(company,request_id,object_id);
 -- The insert simulates the Storage API's metadata row. It carries no real file content.
 insert into storage.objects(bucket_id,name) values('municipal-consultation-documents',object_name);
 set local role authenticated;
 decision_id:=public.municipal_review_consultation_document(
   company,request_id,object_id,decision_key,'accepted','Conferido','Confirmação com a origem');
 if decision_id is distinct from public.municipal_review_consultation_document(
   company,request_id,object_id,decision_key,'accepted','Conferido','Confirmação com a origem')
   or lc_private.consultation_document_object_access(object_name,true)
   or not lc_private.consultation_document_object_access(object_name,false) then
  raise exception 'invalid access or retry after decision';
 end if;
 reset role;
 perform set_config('request.jwt.claims','{}',true);
 begin
  delete from lc_private.municipal_sus_document_events where evidence_id=evidence;
  raise exception 'decision deletion accepted';
 exception when check_violation then null;
 end;
 if lc_private.consultation_document_object_access(object_name,false) then
  raise exception 'document accessible without session';
 end if;
 if has_function_privilege('anon','public.municipal_review_consultation_document(uuid,uuid,uuid,uuid,text,text,text,uuid)','EXECUTE')
    or (select public from storage.buckets where id='municipal-consultation-documents') then
  raise exception 'anonymous document access';
 end if;
end
$$;
rollback;
