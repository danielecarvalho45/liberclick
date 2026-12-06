-- Load the 088 fixture preamble in the same transaction.
\set ON_ERROR_STOP on
create temporary table consultation_release_fixture (company uuid, branch uuid, actor uuid, request uuid, queue uuid, specialty_category uuid, specialty uuid);
do $$
declare
 f jsonb := pg_temp.queue_fixture((select fixture from screening_fixtures where label='A'));
 company uuid := (f->>'company_id')::uuid;
 actor uuid := (f->>'staff_id')::uuid;
 category uuid := (f->>'category_id')::uuid;
 unit_id uuid := (f->>'sister')::uuid;
 version_id uuid;
 protocol_id uuid;
 criterion uuid;
 revised_criterion uuid;
 complement uuid;
 center uuid;
 regulator uuid;
 request_id uuid;
 assignment uuid;
 classification uuid;
 specialty uuid;
 alternate_specialty uuid;
 requirement uuid;
 evidence uuid;
 object_id uuid := gen_random_uuid();
 demand uuid;
 queue_id uuid;
 alternate_demand uuid;
 alternate_queue uuid;
begin
 select c.version_id,c.criterion_id,a.center_id,a.regulator_id into version_id,criterion,center,regulator
 from lc_private.municipal_regulation_classifications c
 join lc_private.municipal_regulation_assignments a on (a.company_id,a.id)=(c.company_id,c.assignment_id)
 where (c.company_id,c.id)=(company,(f->>'classification')::uuid);
 insert into lc_private.municipal_regulation_protocols(company_id,center_id,code,name,modality)
 values(company,center,'fixture-113','Fictício','oncology') returning id into protocol_id;
 insert into lc_private.municipal_regulation_protocol_versions(
   company_id,protocol_id,version_no,validity,source_ref,approval_ref,consultation_document_rules)
 values(company,protocol_id,1,daterange(current_date-2,current_date+2),'Fictícia','Fictícia','{"encaminhamento":"Fictício"}')
 returning id into version_id;
 insert into lc_private.municipal_regulation_priority_criteria(company_id,version_id,code,label,priority_rank,criterion_text)
 values(company,version_id,'FICTICIO','Fictícia',1,'Fictícia') returning id into criterion;
 insert into lc_private.municipal_regulation_priority_criteria(company_id,version_id,code,label,priority_rank,criterion_text)
 values(company,version_id,'REVISED','Fictícia',2,'Fictícia') returning id into revised_criterion;
 insert into lc_private.municipal_regulation_requests(
  company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,
  service_id,modality,request_key,requested_at,clinical_justification,consultation_protocol_version_id)
 select company,center,r.citizen_id,unit_id,actor,r.service_id,
   'oncology',gen_random_uuid(),clock_timestamp(),'Documento externo fictício',version_id
 from lc_private.municipal_regulation_requests r where r.id=(f->>'designated_request')::uuid
 returning id into request_id;
 insert into lc_private.municipal_regulation_assignments(
  company_id,request_id,center_id,regulator_id,assigned_by,assignment_window,reason)
 values(company,request_id,center,regulator,actor,tstzrange(clock_timestamp(),now()+interval '30 minutes'),'Fictício')
 returning id into assignment;
 insert into lc_private.health_specialties(company_id,category_id,name)
 values(company,category,'Oncologia fictícia') returning id into specialty;
 insert into lc_private.health_specialties(company_id,category_id,name)
 values(company,category,'Especialidade alternativa fictícia') returning id into alternate_specialty;
 begin
  insert into lc_private.municipal_regulation_classifications(
   company_id,request_id,assignment_id,version_id,criterion_id,classified_at,justification,
   consultation_specialty_category_id,consultation_specialty_id)
  values(company,request_id,assignment,version_id,criterion,clock_timestamp(),'Fictícia',category,specialty);
  raise exception 'released without accepted clinical referral';
 exception when check_violation then null;
 end;
 insert into lc_private.municipal_sus_document_requirements(
  company_id,consultation_request_id,consultation_protocol_version_id,document_code,rule_ref,actor_staff_id,recorded_at)
 values(company,request_id,version_id,'encaminhamento','Fictício',actor,clock_timestamp()) returning id into requirement;
 insert into lc_private.municipal_sus_document_evidence(
  company_id,consultation_request_id,requirement_id,version_no,document_hash,opaque_reference,
  actor_staff_id,signature_claim,external_issuer,external_issuer_registration,recorded_at)
 values(company,request_id,requirement,1,repeat('a',64),object_id,actor,'not_declared',
  'Fictício','CRM-SP fictício',clock_timestamp()) returning id into evidence;
 insert into storage.objects(bucket_id,name)
 values('municipal-consultation-documents',lc_private.consultation_document_name(company,request_id,object_id));
 insert into lc_private.municipal_sus_document_events(
  company_id,consultation_request_id,requirement_id,evidence_id,event_key,event_kind,reason,actor_staff_id,
  verification_method,recorded_at)
 values(company,request_id,requirement,evidence,gen_random_uuid(),'accepted','Conferido',actor,'Origem',clock_timestamp());
 insert into lc_private.municipal_regulation_classifications(
  company_id,request_id,assignment_id,version_id,criterion_id,classified_at,justification,
  consultation_specialty_category_id,consultation_specialty_id)
 values(company,request_id,assignment,version_id,criterion,clock_timestamp(),'Fictícia',category,specialty)
 returning id into classification;
 insert into lc_private.municipal_regulation_demand_items(
  company_id,request_id,item_key,demand_kind,specialty_category_id,specialty_id,quantity,clinical_detail,recorded_at)
 values(company,request_id,gen_random_uuid(),'consultation',category,specialty,1,'Fictícia',clock_timestamp())
 returning id into demand;
 insert into lc_private.municipal_regulation_queue_entries(
  company_id,request_id,demand_id,classification_id,enrolled_at,enrolled_by)
 values(company,request_id,demand,classification,clock_timestamp(),actor) returning id into queue_id;
 if not lc_private.municipal_consultation_queue_released(company,request_id,demand) then
  raise exception 'valid release blocked';
 end if;
 insert into lc_private.municipal_regulation_complement_requests(
  company_id,request_id,assignment_id,requested_at,information_required)
 values(company,request_id,assignment,clock_timestamp(),'Confirmação documental fictícia') returning id into complement;
 begin
  insert into lc_private.municipal_portal_referrals(company_id,queue_entry_id)
  values(company,queue_id);
  raise exception 'booking started with pending medical request';
 exception when check_violation then
  if position('current medical release' in sqlerrm)=0 then raise; end if;
 end;
 insert into lc_private.municipal_regulation_complement_responses(
  company_id,complement_id,actor_staff_id,responded_at,response_text)
 values(company,complement,actor,clock_timestamp(),'Complementação fictícia');
 insert into lc_private.municipal_regulation_classifications(
  company_id,request_id,assignment_id,version_id,criterion_id,classified_at,justification,
  consultation_specialty_category_id,consultation_specialty_id,supersedes_id)
 values(company,request_id,assignment,version_id,revised_criterion,clock_timestamp(),'Prioridade revista',
  category,specialty,classification)
 returning id into classification;
 if not lc_private.municipal_consultation_queue_released(company,request_id,demand) then
  raise exception 'priority revision after complement failed';
 end if;
 insert into lc_private.municipal_regulation_classifications(
  company_id,request_id,assignment_id,version_id,criterion_id,classified_at,justification,
  consultation_specialty_category_id,consultation_specialty_id,supersedes_id)
 values(company,request_id,assignment,version_id,criterion,clock_timestamp(),'Redirecionamento fictício',
  category,alternate_specialty,classification)
 returning id into classification;
 if lc_private.municipal_consultation_queue_released(company,request_id,demand) then
  raise exception 'old specialty remains released';
 end if;
 insert into lc_private.municipal_regulation_demand_items(
  company_id,request_id,item_key,demand_kind,specialty_category_id,specialty_id,quantity,clinical_detail,recorded_at)
 values(company,request_id,gen_random_uuid(),'consultation',category,alternate_specialty,1,'Fictícia',clock_timestamp())
 returning id into alternate_demand;
 begin
  insert into lc_private.municipal_regulation_queue_entries(
   company_id,request_id,demand_id,classification_id,enrolled_at,enrolled_by)
  values(company,request_id,alternate_demand,classification,clock_timestamp(),actor);
  raise exception 'second active queue enrollment';
 exception when check_violation then null;
 end;
 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values(company,queue_id,clock_timestamp(),actor,'transferred','Redirecionamento fictício');
 insert into lc_private.municipal_regulation_queue_entries(
  company_id,request_id,demand_id,classification_id,enrolled_at,enrolled_by)
 values(company,request_id,alternate_demand,classification,clock_timestamp(),actor) returning id into alternate_queue;
 if not lc_private.municipal_consultation_queue_released(company,request_id,alternate_demand) then
  raise exception 'redirected specialty not released';
 end if;
 insert into consultation_release_fixture values(company,unit_id,actor,request_id,alternate_queue,category,alternate_specialty);
end
$$;
rollback;
