\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.oncology_event(f jsonb,k text,minute_offset int,extra jsonb default '{}')
returns uuid language plpgsql as $$
declare eid uuid;
begin
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,suspicion_origin,clinical_entry_id,screening_referral_id,related_event_id,
  lab_item_id,imaging_item_id,lab_validated_report_id,imaging_validated_report_id,care_order_id,care_execution_id,regulation_id)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),k,
  (f->>'t')::timestamptz+make_interval(mins=>minute_offset),'Fictício',suspicion_origin,clinical_entry_id,
  screening_referral_id,related_event_id,lab_item_id,imaging_item_id,lab_validated_report_id,imaging_validated_report_id,
  care_order_id,care_execution_id,regulation_id
 from jsonb_populate_record(null::lc_private.municipal_oncology_case_events,
  jsonb_build_object('company_id',f->'company_id','case_id',f->'oncology_case_id','branch_id',f->'branch_id',
   'patient_id',f->'patient_id','staff_id',f->'staff_id','category_id',f->'category_id')||extra)
 returning id into eid;
 return eid;
end
$$;

create function pg_temp.reject_oncology(f jsonb,k text,m int,extra jsonb,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.oncology_event(f,k,m,extra);
 raise exception 'unexpected acceptance: %',k;
exception when check_violation or foreign_key_violation or unique_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=(select fixture from screening_fixtures where label='A');
 b jsonb:=(select fixture from screening_fixtures where label='B');
 company uuid:=(a->>'company_id')::uuid; branch uuid:=(a->>'branch_id')::uuid;
 sister uuid:=(a->>'sister')::uuid; patient uuid:=(a->>'patient_id')::uuid;
 staff uuid:=(a->>'staff_id')::uuid; category uuid:=(a->>'category_id')::uuid;
 t timestamptz:=(a->>'t')::timestamptz;
 primary_case uuid; clinical_record uuid; note_id uuid; amended uuid; sister_note uuid; condition_id uuid;
 cycle uuid; review_id uuid; referral uuid; diagnostic_order uuid; report_id uuid; report_event uuid;
 pendency uuid; procedure_id uuid; context_id uuid; encounter uuid; order_id uuid; execution_id uuid; biopsy_event uuid;
 image_order uuid; image_case jsonb; root_payload jsonb;
begin
 select id into clinical_record from lc_private.clinical_records where patient_id=patient;
 insert into lc_private.municipal_oncology_cases(company_id,citizen_id,patient_id,branch_id,staff_id,category_id,
  regulation_id,event_key,opened_at,reason)
 values(company,(a->>'citizen_id')::uuid,patient,branch,staff,category,
  (a->>'regulation_id')::uuid,gen_random_uuid(),t+interval '9 min','Fictício') returning id into primary_case;
 image_case:=a||jsonb_build_object('branch_id',sister);
 perform pg_temp.screening_event(a,'invited',1);
 perform pg_temp.screening_event(a,'accepted',2);
 cycle:=pg_temp.screening_event(a,'exam_requested',3,jsonb_build_object('lab_item_id',a->'lab_item_id'));
 perform pg_temp.screening_event(a,'exam_completed',4,jsonb_build_object('cycle_id',cycle,'lab_sample_id',a->'lab_sample_id'));
 insert into lc_private.lab_report_validations(company_id,branch_id,patient_id,request_id,test_id,item_id,
   report_id,staff_id,category_id,validated_at)
 select company_id,branch_id,patient_id,request_id,test_id,item_id,id,staff_id,category_id,t+interval '6 min'
 from lc_private.lab_reports where id=(a->>'lab_report_id')::uuid;
 review_id:=pg_temp.screening_event(a,'result_reviewed',7,jsonb_build_object('cycle_id',cycle,
  'lab_report_id',a->'lab_report_id','result_class','abnormal'));
 referral:=pg_temp.screening_event(a,'investigation_referred',12,jsonb_build_object('cycle_id',cycle,
  'review_id',review_id,'oncology_case_id',primary_case,'regulation_id',a->'regulation_id'));
 a:=a||jsonb_build_object('oncology_case_id',primary_case);

 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,category_id,
  entry_type,clinical_at,body,late_entry_reason)
 values(company,branch,patient,clinical_record,staff,category,'progress',t,'Fictício','Fictícia') returning id into note_id;
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,category_id,
  entry_type,clinical_at,body,previous_entry_id,correction_reason)
 values(company,branch,patient,clinical_record,staff,category,'progress',t,'Fictício corrigido',note_id,'Fictícia')
 returning id into amended;
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,category_id,
  entry_type,clinical_at,body)
 values(company,sister,patient,clinical_record,staff,category,'progress',t,'Fictício') returning id into sister_note;
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,category_id,
  entry_type,clinical_at,body)
 values(company,branch,patient,clinical_record,staff,category,'condition',t+interval '20 min','Conclusão fictícia')
 returning id into condition_id;

 perform pg_temp.reject_oncology(a,'diagnostic_pending_opened',13,'{}','record the oncology suspicion');
 perform pg_temp.reject_oncology(a,'suspicion_recorded',13,jsonb_build_object(
  'suspicion_origin','clinical','clinical_entry_id',note_id),'superseded oncology clinical evidence');
 perform pg_temp.reject_oncology(a,'suspicion_recorded',13,jsonb_build_object(
  'suspicion_origin','clinical','clinical_entry_id',sister_note),'invalid or superseded');
 perform pg_temp.reject_oncology(a,'suspicion_recorded',13,jsonb_build_object(
  'suspicion_origin','screening','clinical_entry_id',amended,'screening_referral_id',review_id),'invalid screening origin');
 perform pg_temp.reject_oncology(image_case,'suspicion_recorded',13,jsonb_build_object(
  'suspicion_origin','screening','clinical_entry_id',sister_note,'screening_referral_id',referral),'invalid screening origin');
 root_payload:=jsonb_build_object('suspicion_origin','screening','clinical_entry_id',amended,'screening_referral_id',referral);
 perform pg_temp.oncology_event(a,'suspicion_recorded',13,root_payload);
 perform pg_temp.reject_oncology(a,'suspicion_recorded',13,root_payload,'municipal_oncology_suspicion_idx');
 perform pg_temp.oncology_event(image_case,'suspicion_recorded',20,jsonb_build_object(
  'suspicion_origin','clinical','clinical_entry_id',sister_note));
 perform pg_temp.reject_oncology(a,'diagnostic_exam_requested',14,jsonb_build_object(
  'lab_item_id',b->'lab_item_id'),'invalid oncology diagnostic request');
 perform pg_temp.reject_oncology(a,'diagnostic_exam_requested',14,jsonb_build_object(
  'imaging_item_id',a->'imaging_item_id'),'invalid oncology diagnostic request');

 diagnostic_order:=pg_temp.oncology_event(a,'diagnostic_exam_requested',14,jsonb_build_object('lab_item_id',a->'other_item'));
 insert into lc_private.lab_reports(company_id,branch_id,patient_id,request_id,test_id,item_id,version,
  staff_id,category_id,created_at)
 values(company,branch,patient,(a->>'lab_request_id')::uuid,(a->>'test_id')::uuid,(a->>'other_item')::uuid,1,
  staff,category,t+interval '16 min') returning id into report_id;
 perform pg_temp.reject_oncology(a,'diagnostic_report_recorded',18,jsonb_build_object(
  'related_event_id',diagnostic_order,'lab_validated_report_id',report_id),'validated oncology report');
 perform pg_temp.reject_oncology(a,'diagnostic_report_recorded',18,jsonb_build_object(
  'related_event_id',diagnostic_order,'lab_validated_report_id',a->'lab_report_id'),'validated oncology report');
 insert into lc_private.lab_report_validations(company_id,branch_id,patient_id,request_id,test_id,item_id,
  report_id,staff_id,category_id,validated_at)
 select company_id,branch_id,patient_id,request_id,test_id,item_id,id,staff_id,category_id,t+interval '17 min'
 from lc_private.lab_reports where id=report_id;
 report_event:=pg_temp.oncology_event(a,'diagnostic_report_recorded',18,jsonb_build_object(
  'related_event_id',diagnostic_order,'lab_validated_report_id',report_id));

 image_order:=pg_temp.oncology_event(image_case,'diagnostic_exam_requested',23,jsonb_build_object('imaging_item_id',a->'imaging_item_id'));
 perform pg_temp.oncology_event(image_case,'diagnostic_report_recorded',26,jsonb_build_object(
  'related_event_id',image_order,'imaging_validated_report_id',a->'imaging_report_id'));

 insert into lc_private.clinical_encounters(company_id,branch_id,patient_id,customer_id,kind,status,started_at,ended_at)
 select company,branch,patient,customer_id,'individual','completed',t,t+interval '10 min'
 from lc_private.clinical_patients where id=patient returning id into encounter;
 insert into lc_private.care_contexts(company_id,branch_id,patient_id,encounter_id)
 values(company,branch,patient,encounter) returning id into context_id;
 insert into lc_private.care_procedure_catalog(company_id,code,name) values(company,'fixture','Fictício') returning id into procedure_id;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(company,branch,patient,context_id,staff,category,procedure_id,'Fictício',t+interval '18 min') returning id into order_id;
 perform pg_temp.reject_oncology(a,'biopsy_requested',19,jsonb_build_object('care_order_id',order_id),'unclassified biopsy');
 update lc_private.care_procedure_catalog set is_biopsy=true where id=procedure_id;
 biopsy_event:=pg_temp.oncology_event(a,'biopsy_requested',19,jsonb_build_object('care_order_id',order_id));
 insert into lc_private.care_executions(company_id,branch_id,patient_id,context_id,staff_id,category_id,order_id,performed_at,outcome,notes)
 values(company,branch,patient,context_id,staff,category,order_id,t+interval '20 min','partial','Fictícia')
 returning id into execution_id;
 perform pg_temp.reject_oncology(a,'biopsy_execution_recorded',19,jsonb_build_object(
  'related_event_id',biopsy_event,'care_execution_id',execution_id),'biopsy execution does not match');
 perform pg_temp.oncology_event(a,'biopsy_execution_recorded',20,jsonb_build_object(
  'related_event_id',biopsy_event,'care_execution_id',execution_id));
 pendency:=pg_temp.oncology_event(a,'diagnostic_pending_opened',21,jsonb_build_object('related_event_id',biopsy_event));
 perform pg_temp.oncology_event(a,'diagnostic_pending_resolved',22,jsonb_build_object('related_event_id',pendency));
 perform pg_temp.reject_oncology(a,'diagnostic_pending_resolved',22,jsonb_build_object(
  'related_event_id',pendency),'municipal_oncology_pending_resolution_idx');
 perform pg_temp.reject_oncology(a,'diagnostic_referral',22,jsonb_build_object(
  'regulation_id',a->'other_regulation'),'invalid or inter-unit oncology referral');
 perform pg_temp.oncology_event(a,'diagnostic_referral',22,jsonb_build_object('regulation_id',a->'regulation_id'));
 if exists(select from lc_private.municipal_oncology_case_events where case_id=primary_case and event_kind='diagnosis_confirmed') then
  raise exception 'unexpected automatic confirmation';
 end if;
 perform pg_temp.reject_oncology(a,'diagnosis_confirmed',23,jsonb_build_object(
  'related_event_id',report_event,'clinical_entry_id',amended),'confirmation requires');
 perform pg_temp.oncology_event(a,'diagnosis_confirmed',23,jsonb_build_object(
  'related_event_id',report_event,'clinical_entry_id',condition_id));
 if (select count(*) from lc_private.municipal_oncology_case_events where case_id=primary_case and event_kind='diagnosis_confirmed')<>1 then
  raise exception 'expected one explicit confirmation';
 end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_case_events;
 raise exception 'authenticated unexpectedly read clinical events';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
begin
 if exists(select from public.companies where name in ('Empresa ficticia A','Empresa ficticia B')) then
  raise exception 'fictitious records survived rollback';
 end if;
end
$$;
