-- Load the 088 and 085 helpers in the same transaction on an empty disposable database.
\set ON_ERROR_STOP on
create function pg_temp.oncology_monitoring_exam(f jsonb,item uuid,diagnosis uuid,purpose text)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,lab_item_id,oncology_exam_purpose,oncology_exam_diagnosis_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'diagnostic_exam_requested',
  (f->>'t')::timestamptz+interval '31 min','Fictício',item,purpose,diagnosis)
 returning id
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture((select fixture from screening_fixtures where label='A'));
 b jsonb:=pg_temp.queue_clinical_fixture((select fixture from screening_fixtures where label='B'));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 patient uuid:=(a->>'patient_id')::uuid;
 actor uuid:=(a->>'staff_id')::uuid;
 category uuid:=(a->>'category_id')::uuid;
 t timestamptz:=(a->>'t')::timestamptz;
 exam_image uuid;
 confirmation uuid;
 d uuid;
 source_note uuid;
 req uuid;
 item uuid;
 sample uuid;
 report_id uuid;
 newer_image uuid;
 exam_lab uuid;
 pending uuid;
begin
 select related_event_id into exam_image from lc_private.municipal_oncology_case_events where id=(a->>'report')::uuid;
 if not exists(select from lc_private.municipal_oncology_exam_status where exam_event_id=exam_image
  and oncology_exam_purpose is null and current_reports_linked=1 and report_status='current_report_linked')
 then raise exception 'legacy imaging evidence not represented'; end if;

 confirmation:=pg_temp.assessment_event(a,'diagnosis_confirmed',28,jsonb_build_object(
  'clinical_entry_id',a->'clinical_condition','related_event_id',a->'report'));
 source_note:=pg_temp.assessment_entry(a,'condition',29);
 insert into lc_private.health_diagnosis_codes values('fixture-108','FICTICIO','Fictícia');
 d:=pg_temp.assessment_event(a,'diagnostic_classification_recorded',29,jsonb_build_object(
  'clinical_entry_id',source_note,'assessment_anchor_id',confirmation,
  'diagnosis_version','fixture-108','diagnosis_code','FICTICIO'));

 insert into lc_private.lab_requests(company_id,branch_id,patient_id,record_id,customer_id,staff_id,category_id,requested_at)
 select co,unit_id,patient,record_id,customer_id,actor,category,t+interval '30 min'
 from lc_private.lab_requests where id=(a->>'lab_request_id')::uuid returning id into req;
 insert into lc_private.lab_request_items(company_id,branch_id,patient_id,request_id,test_id)
 values(co,unit_id,patient,req,(a->>'test_id')::uuid) returning id into item;
 begin
  perform pg_temp.oncology_monitoring_exam(a,(b->>'lab_item_id')::uuid,d,'treatment_monitoring');
  raise exception 'cross-company test accepted';
 exception when check_violation then
  if position('invalid oncology diagnostic request' in sqlerrm)=0 then raise; end if;
 end;
 begin
  perform pg_temp.oncology_monitoring_exam(a,item,(a->>'suspicion')::uuid,'treatment_monitoring');
  raise exception 'suspected milestone accepted as current diagnosis';
 exception when check_violation then
  if position('current classification in the same case' in sqlerrm)=0 then raise; end if;
 end;
 exam_lab:=pg_temp.oncology_monitoring_exam(a,item,d,'treatment_monitoring');
 pending:=pg_temp.queue_event(a,'diagnostic_pending_opened',t+interval '32 min',jsonb_build_object('related_event_id',exam_lab));
 if not exists(select from lc_private.municipal_oncology_exam_status where exam_event_id=exam_lab
  and oncology_exam_purpose='treatment_monitoring' and report_status='awaiting_qualifying_report' and open_diagnostic_items=1)
 then raise exception 'missing monitoring exam state'; end if;

 insert into lc_private.lab_samples(company_id,branch_id,patient_id,request_id,staff_id,category_id,barcode,sample_type,collected_at)
 values(co,unit_id,patient,req,actor,category,'FICTICIO-108','Fictício',t+interval '32 min') returning id into sample;
 insert into lc_private.lab_sample_items(company_id,branch_id,patient_id,request_id,test_id,item_id,sample_id)
 values(co,unit_id,patient,req,(a->>'test_id')::uuid,item,sample);
 insert into lc_private.lab_reports(company_id,branch_id,patient_id,request_id,test_id,item_id,version,
  staff_id,category_id,created_at)
 values(co,unit_id,patient,req,(a->>'test_id')::uuid,item,1,actor,category,t+interval '34 min') returning id into report_id;
 insert into lc_private.lab_results(company_id,branch_id,patient_id,request_id,test_id,item_id,report_id,sample_id,analyte_id,result_text)
 select co,unit_id,patient,req,(a->>'test_id')::uuid,item,report_id,sample,id,'Fictício'
 from lc_private.lab_analytes where (company_id,test_id)=(co,(a->>'test_id')::uuid);
 insert into lc_private.lab_report_validations(company_id,branch_id,patient_id,request_id,test_id,item_id,report_id,staff_id,category_id,validated_at)
 select company_id,branch_id,patient_id,request_id,test_id,item_id,id,staff_id,category_id,t+interval '35 min'
 from lc_private.lab_reports where id=report_id;
 if not exists(select from lc_private.municipal_oncology_exam_status where exam_event_id=exam_lab
  and current_reports_unlinked=1 and report_status='validated_report_pending_link')
 then raise exception 'validated lab report not shown as pending link'; end if;

 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,related_event_id,lab_validated_report_id)
 values(co,(a->>'oncology_case_id')::uuid,unit_id,patient,actor,category,gen_random_uuid(),
  'diagnostic_report_recorded',t+interval '36 min','Fictício',exam_lab,report_id);
 perform pg_temp.queue_event(a,'diagnostic_pending_resolved',t+interval '37 min',jsonb_build_object('related_event_id',pending));
 if not exists(select from lc_private.municipal_oncology_exam_status where exam_event_id=exam_lab
  and current_reports_linked=1 and current_reports_unlinked=0 and open_diagnostic_items=0)
 then raise exception 'lab report link or pending-item resolution incorrect'; end if;

 insert into lc_private.imaging_reports(company_id,branch_id,patient_id,request_id,modality_id,exam_id,item_id,acquisition_id,
  version,staff_id,category_id,findings,conclusion,created_at)
 select company_id,branch_id,patient_id,request_id,modality_id,exam_id,item_id,acquisition_id,
  2,staff_id,category_id,'Fictício','Fictícia',t+interval '38 min'
 from lc_private.imaging_reports where id=(a->>'imaging_report_id')::uuid returning id into newer_image;
 insert into lc_private.imaging_report_validations(report_id,company_id,branch_id,patient_id,request_id,modality_id,exam_id,item_id,
  acquisition_id,staff_id,category_id,validated_at)
 select id,company_id,branch_id,patient_id,request_id,modality_id,exam_id,item_id,acquisition_id,staff_id,category_id,t+interval '39 min'
 from lc_private.imaging_reports where id=newer_image;
 perform pg_temp.assessment_entry(a,'condition',29,source_note);
 if not exists(select from lc_private.municipal_oncology_exam_status where exam_event_id=exam_image
   and current_reports_linked=0 and current_reports_unlinked=1 and report_status='validated_report_pending_link')
  or not exists(select from lc_private.municipal_oncology_exam_status where exam_event_id=exam_lab and diagnosis_review_required)
  or (select count(*) from lc_private.municipal_oncology_exam_status where company_id=(b->>'company_id')::uuid)<>1
 then raise exception 'report supersession, diagnostic correction or isolation failed'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_exam_status;
 raise exception 'authenticated unexpectedly read oncology exam status';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_exam_status) then raise exception 'fixtures survived rollback'; end if;
end
$$;
