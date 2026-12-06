-- Load the 088 fixture and the 085 and 096 helper functions in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.radiotherapy_order(f jsonb,ord uuid,plan_id uuid,diagnosis_id uuid,fraction_no integer)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,care_order_id,radiotherapy_plan_id,radiotherapy_diagnosis_id,
  radiotherapy_fraction_no)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'radiotherapy_order_linked',clock_timestamp(),
  'Fictícia',ord,plan_id,diagnosis_id,fraction_no) returning id
$$;

create function pg_temp.radiotherapy_fraction(f jsonb,order_event uuid,visit uuid,note uuid,execution_id uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,related_event_id,encounter_id,clinical_entry_id,radiotherapy_execution_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'radiotherapy_fraction_recorded',clock_timestamp(),
  'Fictícia',order_event,visit,note,execution_id) returning id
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
 insert into lc_private.care_contexts(company_id,branch_id,patient_id,encounter_id)
 values(co,unit_id,patient,visit) returning id into context_id;
 insert into lc_private.clinical_therapy_plans(company_id,branch_id,patient_id,encounter_id,staff_id,category_id,goals,status,created_at)
 values(co,unit_id,patient,visit,actor,category,'Fictício','active',clock_timestamp()) returning id into plan_id;
 insert into lc_private.care_procedure_catalog(company_id,code,name,is_oncology_therapeutic)
 values(co,'fixture-104','Fictício',true) returning id into proc;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(co,unit_id,patient,context_id,actor,category,proc,'Fictícia',clock_timestamp()) returning id into ord;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(co,unit_id,patient,context_id,actor,category,proc,'Fictícia',clock_timestamp()) returning id into spare_order;
 begin
  perform pg_temp.radiotherapy_order(a,ord,plan_id,diagnosis,1);
  raise exception 'uncategorized procedure accepted';
 exception when check_violation then
  if position('categorized procedure' in sqlerrm)=0 then raise; end if;
 end;
 update lc_private.care_procedure_catalog set is_oncology_radiotherapy=true where id=proc;
 begin
  update lc_private.care_procedure_catalog set is_oncology_chemotherapy=true where id=proc;
  raise exception 'procedure accepted both treatment classifications';
 exception when check_violation then
  if position('oncology_radiotherapy_therapeutic_check' in sqlerrm)=0 then raise; end if;
 end;
 begin
  perform pg_temp.radiotherapy_order(a,ord,plan_id,(b->>'diagnosis')::uuid,1);
  raise exception 'cross-company diagnosis accepted';
 exception when check_violation then
  if position('current diagnosis' in sqlerrm)=0 then raise; end if;
 end;

 order_event:=pg_temp.radiotherapy_order(a,ord,plan_id,diagnosis,1);
 begin
  perform pg_temp.radiotherapy_order(a,spare_order,plan_id,diagnosis,1);
  raise exception 'duplicate fraction accepted';
 exception when unique_violation then
  if position('oncology_radiotherapy_fraction_idx' in sqlerrm)=0 then raise; end if;
 end;
 spare_event:=pg_temp.radiotherapy_order(a,spare_order,plan_id,diagnosis,2);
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
 insert into lc_private.clinical_encounter_entries(entry_id,company_id,branch_id,patient_id,encounter_id,staff_id,category_id)
 values(note,co,unit_id,patient,visit,actor,category);
 begin
  perform pg_temp.radiotherapy_fraction(a,spare_event,visit,note,partial_id);
  raise exception 'execution of another order accepted';
 exception when check_violation then
  if position('execution of the linked order' in sqlerrm)=0 then raise; end if;
 end;

 perform pg_temp.radiotherapy_fraction(a,order_event,visit,note,partial_id);
 if not exists(select from lc_private.municipal_oncology_radiotherapy_fractions where order_event_id=order_event
  and latest_outcome='partial' and latest_execution_id=partial_id)
 then raise exception 'partial session missing'; end if;
 perform pg_temp.radiotherapy_fraction(a,order_event,visit,note,performed_id);
 if not exists(select from lc_private.municipal_oncology_radiotherapy_fractions where order_event_id=order_event
  and latest_outcome='performed' and latest_performed_at=performed_time and documentation_status='fraction_documented')
  or exists(select from lc_private.municipal_oncology_case_events where event_kind='treatment_started')
 then raise exception 'session not projected or treatment start inferred'; end if;
 perform pg_temp.record_treatment_start(a,performed_id,diagnosis,visit,note);
 perform pg_temp.assessment_entry(a,'progress',0,note);
 if not exists(select from lc_private.municipal_oncology_radiotherapy_fractions where order_event_id=order_event
  and documentation_status='evidence_review_required')
 then raise exception 'clinical correction did not flag existing session'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_radiotherapy_fractions;
 raise exception 'authenticated unexpectedly read radiotherapy sessions';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_radiotherapy_fractions) then raise exception 'fixtures survived rollback'; end if;
end
$$;
