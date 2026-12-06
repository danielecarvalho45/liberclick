-- Load the 088 fixture preamble and the 085 assessment helpers in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.treatment_diagnosis(f jsonb)
returns jsonb language plpgsql as $$
declare confirmation uuid; diagnosis uuid; note uuid;
begin
 confirmation:=pg_temp.queue_event(f,'diagnosis_confirmed',clock_timestamp(),
  jsonb_build_object('clinical_entry_id',f->'clinical_condition','related_event_id',f->'report'));
 f:=f||jsonb_build_object('t',clock_timestamp());
 note:=pg_temp.assessment_entry(f,'condition',0);
 diagnosis:=pg_temp.assessment_event(f,'diagnostic_classification_recorded',0,jsonb_build_object(
  'clinical_entry_id',note,'assessment_anchor_id',confirmation,'diagnosis_version','fixture-096','diagnosis_code','FICTICIO'));
 return f||jsonb_build_object('diagnosis',diagnosis);
end
$$;

create function pg_temp.record_treatment_start(f jsonb,execution_id uuid,diagnosis_id uuid,encounter_id uuid,note uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,recorded_at,notes,clinical_entry_id,encounter_id,care_execution_id,treatment_diagnosis_assessment_id,
  treatment_started_at)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'treatment_started',clock_timestamp(),clock_timestamp(),
  'Fictício',note,encounter_id,execution_id,diagnosis_id,clock_timestamp()-interval '100 days')
 returning id
$$;

create function pg_temp.reject_treatment_start(f jsonb,execution_id uuid,diagnosis_id uuid,encounter_id uuid,note uuid,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.record_treatment_start(f,execution_id,diagnosis_id,encounter_id,note);
 raise exception 'unexpected treatment start';
exception when check_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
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
 begin_at timestamptz;
 performed_at timestamptz;
 visit uuid;
 context_id uuid;
 proc uuid;
 order_id uuid;
 execution_id uuid;
 note uuid;
 recorded_start uuid;
 current_diagnosis uuid;
begin
 if not exists(select from lc_private.municipal_oncology_treatment_start_status
  where case_id=(a->>'oncology_case_id')::uuid and treatment_start_status='awaiting_confirmed_diagnosis')
 then raise exception 'suspected case unexpectedly has a treatment start'; end if;
 insert into lc_private.health_diagnosis_codes values('fixture-096','FICTICIO','Fictícia');
 a:=pg_temp.treatment_diagnosis(a);
 b:=pg_temp.treatment_diagnosis(b);
 current_diagnosis:=(a->>'diagnosis')::uuid;
 begin_at:=clock_timestamp();
 insert into lc_private.clinical_encounters(company_id,branch_id,patient_id,customer_id,kind,status,started_at)
 select co,unit_id,patient,customer_id,'individual','in_progress',begin_at
 from lc_private.clinical_patients where id=patient returning id into visit;
 insert into lc_private.clinical_encounter_staff(company_id,branch_id,patient_id,encounter_id,staff_id,category_id)
 values(co,unit_id,patient,visit,actor,category);
 insert into lc_private.care_contexts(company_id,branch_id,patient_id,encounter_id)
 values(co,unit_id,patient,visit) returning id into context_id;
 insert into lc_private.care_procedure_catalog(company_id,code,name)
 values(co,'fixture-096','Fictício') returning id into proc;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(co,unit_id,patient,context_id,actor,category,proc,'Fictícia',clock_timestamp()) returning id into order_id;
 performed_at:=clock_timestamp();
 insert into lc_private.care_executions(company_id,branch_id,patient_id,context_id,staff_id,category_id,order_id,performed_at,outcome,notes,recorded_at)
 values(co,unit_id,patient,context_id,actor,category,order_id,performed_at,'partial','Fictícia',clock_timestamp())
 returning id into execution_id;
 update lc_private.clinical_encounters set status='completed',ended_at=clock_timestamp() where id=visit;
 a:=a||jsonb_build_object('t',clock_timestamp());
 note:=pg_temp.assessment_entry(a,'progress',0);
 insert into lc_private.clinical_encounter_entries(entry_id,company_id,branch_id,patient_id,encounter_id,staff_id,category_id)
 values(note,co,unit_id,patient,visit,actor,category);
 perform pg_temp.reject_treatment_start(a,execution_id,current_diagnosis,visit,note,'performed therapeutic care');
 update lc_private.care_procedure_catalog set is_oncology_therapeutic=true where id=proc;
 perform pg_temp.reject_treatment_start(a,execution_id,current_diagnosis,visit,note,'performed therapeutic care');
 update lc_private.care_executions set outcome='performed' where id=execution_id;
 perform pg_temp.reject_treatment_start(a,execution_id,(b->>'diagnosis')::uuid,visit,note,'performed therapeutic care');
 perform pg_temp.reject_treatment_start(a||jsonb_build_object('sister',a->'branch_id'),
  execution_id,current_diagnosis,visit,note,'invalid oncology chronology');
 recorded_start:=pg_temp.record_treatment_start(a,execution_id,current_diagnosis,visit,note);
 begin
  perform pg_temp.record_treatment_start(a,execution_id,current_diagnosis,visit,note);
  raise exception 'duplicate start accepted';
 exception when unique_violation then null;
 end;
 if not exists(select from lc_private.municipal_oncology_treatment_start_status v
   where v.treatment_start_event_id=recorded_start and v.recorded_started_at=performed_at
    and v.treatment_start_status='start_documented')
  or not exists(select from lc_private.municipal_oncology_treatment_start_status v
   where v.case_id=(b->>'oncology_case_id')::uuid and v.treatment_start_status='awaiting_documented_start')
 then raise exception 'documented start or tenant scope incorrect'; end if;
 perform pg_temp.assessment_entry(a,'progress',0,note);
 if not exists(select from lc_private.municipal_oncology_treatment_start_status v
   where v.treatment_start_event_id=recorded_start and v.treatment_start_status='evidence_review_required')
 then raise exception 'clinical correction did not preserve and flag the milestone'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_treatment_start_status;
 raise exception 'authenticated unexpectedly read treatment milestones';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_treatment_start_status) then raise exception 'fixtures survived rollback'; end if;
end
$$;
