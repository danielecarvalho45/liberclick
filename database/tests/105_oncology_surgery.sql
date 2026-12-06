-- Load the 088 fixture and the 085 and 096 helper functions in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.surgery_order(f jsonb,ord uuid,plan_id uuid,diagnosis_id uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,care_order_id,surgery_plan_id,surgery_diagnosis_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'surgery_order_linked',clock_timestamp(),
  'Fictícia',ord,plan_id,diagnosis_id) returning id
$$;

create function pg_temp.surgery_execution(f jsonb,order_event uuid,visit uuid,note uuid,execution_id uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,related_event_id,encounter_id,clinical_entry_id,surgery_execution_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'surgery_execution_recorded',clock_timestamp(),
  'Fictícia',order_event,null,note,execution_id) returning id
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
 diagnosis uuid;
 visit uuid;
 admission uuid;
 context_id uuid;
 plan_id uuid;
 proc uuid;
 ord uuid;
 spare_order uuid;
 order_event uuid;
 spare_event uuid;
 partial_id uuid;
 performed_id uuid;
 performed_time timestamptz;
 note uuid;
begin
 insert into lc_private.health_diagnosis_codes values('fixture-096','FICTICIO','Fictícia');
 a:=pg_temp.treatment_diagnosis(a);
 b:=pg_temp.treatment_diagnosis(b);
 diagnosis:=(a->>'diagnosis')::uuid;
 insert into lc_private.clinical_encounters(company_id,branch_id,patient_id,customer_id,kind,status,started_at)
 select co,unit_id,patient,customer_id,'individual','in_progress',clock_timestamp()
 from lc_private.clinical_patients where id=patient returning id into visit;
 insert into lc_private.clinical_encounter_staff(company_id,branch_id,patient_id,encounter_id,staff_id,category_id)
 values(co,unit_id,patient,visit,actor,category);
 insert into lc_private.hospital_admissions(company_id,branch_id,patient_id,admitting_staff_id,category_id,admitted_at)
 values(co,unit_id,patient,actor,category,clock_timestamp()) returning id into admission;
 insert into lc_private.care_contexts(company_id,branch_id,patient_id,admission_id)
 values(co,unit_id,patient,admission) returning id into context_id;
 insert into lc_private.clinical_therapy_plans(company_id,branch_id,patient_id,encounter_id,staff_id,category_id,goals,status,created_at)
 values(co,unit_id,patient,visit,actor,category,'Fictício','active',clock_timestamp()) returning id into plan_id;
 insert into lc_private.care_procedure_catalog(company_id,code,name,is_oncology_therapeutic)
 values(co,'fixture-105','Fictício',true) returning id into proc;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(co,unit_id,patient,context_id,actor,category,proc,'Fictícia',clock_timestamp()) returning id into ord;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(co,unit_id,patient,context_id,actor,category,proc,'Fictícia',clock_timestamp()) returning id into spare_order;
 begin
  perform pg_temp.surgery_order(a,ord,plan_id,diagnosis);
  raise exception 'uncategorized procedure accepted';
 exception when check_violation then
  if position('categorized procedure' in sqlerrm)=0 then raise; end if;
 end;
 update lc_private.care_procedure_catalog set is_oncology_surgery=true where id=proc;
 begin
  update lc_private.care_procedure_catalog set is_oncology_chemotherapy=true where id=proc;
  raise exception 'procedure accepted both treatment classifications';
 exception when check_violation then
  if position('oncology_surgery_therapeutic_check' in sqlerrm)=0 then raise; end if;
 end;
 begin
  perform pg_temp.surgery_order(a,ord,plan_id,(b->>'diagnosis')::uuid);
  raise exception 'cross-company diagnosis accepted';
 exception when check_violation then
  if position('current diagnosis' in sqlerrm)=0 then raise; end if;
 end;

 order_event:=pg_temp.surgery_order(a,ord,plan_id,diagnosis);
 begin
  perform pg_temp.surgery_order(a,ord,plan_id,diagnosis);
  raise exception 'duplicate surgery order accepted';
 exception when unique_violation then null;
 end;
 spare_event:=pg_temp.surgery_order(a,spare_order,plan_id,diagnosis);
 insert into lc_private.care_executions(company_id,branch_id,patient_id,context_id,staff_id,category_id,order_id,performed_at,outcome,notes,recorded_at)
 values(co,unit_id,patient,context_id,actor,category,ord,clock_timestamp(),'partial','Fictícia',clock_timestamp())
 returning id into partial_id;
 performed_time:=clock_timestamp();
 insert into lc_private.care_executions(company_id,branch_id,patient_id,context_id,staff_id,category_id,order_id,performed_at,outcome,recorded_at)
 values(co,unit_id,patient,context_id,actor,category,ord,performed_time,'performed',clock_timestamp())
 returning id into performed_id;
 update lc_private.clinical_encounters set status='completed',ended_at=clock_timestamp() where id=visit;

 a:=a||jsonb_build_object('t',clock_timestamp());
 note:=pg_temp.assessment_entry(a,'progress',0);
 begin
  perform pg_temp.surgery_execution(a,order_event,null,note,partial_id);
  raise exception 'inpatient execution accepted without context note';
 exception when check_violation then
  if position('matching clinical evidence' in sqlerrm)=0 then raise; end if;
 end;
 insert into lc_private.care_progress_entries(entry_id,company_id,branch_id,patient_id,context_id,staff_id,category_id)
 values(note,co,unit_id,patient,context_id,actor,category);
 begin
  perform pg_temp.surgery_execution(a,spare_event,null,note,partial_id);
  raise exception 'execution of another order accepted';
 exception when check_violation then
  if position('execution of the linked order' in sqlerrm)=0 then raise; end if;
 end;

 perform pg_temp.surgery_execution(a,order_event,null,note,partial_id);
 if not exists(select from lc_private.municipal_oncology_surgical_care where order_event_id=order_event
  and latest_outcome='partial' and latest_execution_id=partial_id)
 then raise exception 'partial session missing'; end if;
 perform pg_temp.surgery_execution(a,order_event,null,note,performed_id);
 if not exists(select from lc_private.municipal_oncology_surgical_care where order_event_id=order_event
  and latest_outcome='performed' and latest_performed_at=performed_time and documentation_status='execution_documented' and admission_id=admission)
  or exists(select from lc_private.municipal_oncology_case_events where event_kind='treatment_started')
 then raise exception 'surgery not projected or treatment start inferred'; end if;
 perform pg_temp.assessment_entry(a,'progress',0,note);
 if not exists(select from lc_private.municipal_oncology_surgical_care where order_event_id=order_event
  and documentation_status='evidence_review_required')
 then raise exception 'clinical correction did not flag existing session'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_surgical_care;
 raise exception 'authenticated unexpectedly read surgery sessions';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_surgical_care) then raise exception 'fixtures survived rollback'; end if;
end
$$;
