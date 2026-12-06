\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.queue_fixture(f jsonb) returns jsonb language plpgsql as $$
declare
 co uuid:=(f->>'company_id')::uuid; unit_id uuid:=(f->>'sister')::uuid;
 actor uuid:=(f->>'staff_id')::uuid; category uuid:=(f->>'category_id')::uuid;
 center uuid; d uuid; req uuid; authority uuid; registration uuid; regulator uuid; assgn uuid;
 protocol uuid; version_id uuid; criterion uuid; cls uuid; item uuid; spare uuid;
begin
 insert into lc_private.municipal_regulation_centers(company_id,branch_id,code,name)
 values(co,unit_id,'fixture-088','Central fictícia') returning id into center;
 insert into lc_private.municipal_oncology_center_designations
  (company_id,center_id,branch_id,designated_by_staff_id,validity,approval_ref)
 values(co,center,unit_id,actor,tstzrange(now()-interval '1 hour',now()+interval '4 hours'),'Fictícia')
 returning id into d;
 insert into lc_private.municipal_regulation_requests
  (company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,
   service_id,modality,request_key,requested_at,clinical_justification,oncology_designation_id)
 select co,center,citizen_id,unit_id,actor,category,service_id,'oncology',gen_random_uuid(),clock_timestamp(),'Fictícia',d
 from lc_private.municipal_regulation_requests where id=(f->>'regulation_id')::uuid returning id into req;
 insert into lc_private.health_registration_authorities(company_id,code,name,jurisdiction)
 values(co,'CRM','Autoridade fictícia','SP') returning id into authority;
 insert into lc_private.health_professional_registrations(company_id,staff_id,category_id,authority_id,
  registration_number,verification_status,verified_at)
 values(co,actor,category,authority,'FICTICIO','verified',now()-interval '1 day') returning id into registration;
 insert into lc_private.municipal_regulators(company_id,center_id,branch_id,staff_id,category_id,registration_id,validity,appointment_ref)
 values(co,center,unit_id,actor,category,registration,daterange(current_date-2,current_date+2),'Fictícia')
 returning id into regulator;
 insert into lc_private.municipal_regulation_assignments
  (company_id,request_id,center_id,regulator_id,assigned_by,assignment_window,reason)
 values(co,req,center,regulator,actor,tstzrange(clock_timestamp(),now()+interval '1 hour'),'Fictícia')
 returning id into assgn;
 insert into lc_private.municipal_regulation_protocols(company_id,center_id,code,name,modality)
 values(co,center,'fixture-088','Fictício','oncology') returning id into protocol;
 insert into lc_private.municipal_regulation_protocol_versions(company_id,protocol_id,version_no,validity,source_ref,approval_ref)
 values(co,protocol,1,daterange(current_date-2,current_date+2),'Fictícia','Fictícia') returning id into version_id;
 insert into lc_private.municipal_regulation_priority_criteria(company_id,version_id,code,label,priority_rank,criterion_text)
 values(co,version_id,'FICTICIO','Fictícia',1,'Fictícia') returning id into criterion;
 insert into lc_private.municipal_regulation_classifications(company_id,request_id,assignment_id,version_id,criterion_id,classified_at,justification)
 values(co,req,assgn,version_id,criterion,clock_timestamp(),'Fictícia') returning id into cls;
 insert into lc_private.municipal_regulation_demand_items(company_id,request_id,item_key,demand_kind,lab_test_id,quantity,clinical_detail,recorded_at)
 values(co,req,gen_random_uuid(),'laboratory',(f->>'test_id')::uuid,1,'Fictícia',clock_timestamp()) returning id into item;
 insert into lc_private.municipal_regulation_demand_items(company_id,request_id,item_key,demand_kind,lab_test_id,quantity,clinical_detail,recorded_at)
 values(co,req,gen_random_uuid(),'laboratory',(f->>'test_id')::uuid,1,'Fictícia',clock_timestamp()) returning id into spare;
 return f||jsonb_build_object('designation',d,'designated_request',req,'classification',cls,'item',item,'spare',spare);
end
$$;

create function pg_temp.queue_event(f jsonb,k text,when_at timestamptz,p jsonb default '{}')
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.municipal_oncology_case_events
  (company_id,case_id,branch_id,patient_id,staff_id,category_id,event_key,event_kind,event_at,notes,
   suspicion_origin,clinical_entry_id,imaging_item_id,imaging_validated_report_id,related_event_id,regulation_id)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),k,when_at,'Fictício',
  suspicion_origin,clinical_entry_id,imaging_item_id,imaging_validated_report_id,related_event_id,regulation_id
 from jsonb_populate_record(null::lc_private.municipal_oncology_case_events,
  jsonb_build_object('company_id',f->'company_id','case_id',f->'oncology_case_id','branch_id',f->'sister',
   'patient_id',f->'patient_id','staff_id',f->'staff_id','category_id',f->'category_id')||p)
 returning id into result;
 return result;
end
$$;

create function pg_temp.queue_clinical_fixture(f jsonb) returns jsonb language plpgsql as $$
declare
 note uuid; condition_note uuid; suspicion uuid; exam uuid; report uuid;
 t timestamptz:=(f->>'t')::timestamptz;
begin
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,
  category_id,entry_type,clinical_at,body)
 select r.company_id,(f->>'sister')::uuid,r.patient_id,r.id,(f->>'staff_id')::uuid,(f->>'category_id')::uuid,
  'progress',t,'Fictício'
 from lc_private.clinical_records r where r.patient_id=(f->>'patient_id')::uuid
 returning id into note;
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,
  category_id,entry_type,clinical_at,body)
 select r.company_id,(f->>'sister')::uuid,r.patient_id,r.id,(f->>'staff_id')::uuid,(f->>'category_id')::uuid,
  'condition',t+interval '27 min','Fictício'
 from lc_private.clinical_records r where r.patient_id=(f->>'patient_id')::uuid
 returning id into condition_note;
 suspicion:=pg_temp.queue_event(f,'suspicion_recorded',t+interval '20 min',jsonb_build_object(
  'suspicion_origin','clinical','clinical_entry_id',note));
 exam:=pg_temp.queue_event(f,'diagnostic_exam_requested',t+interval '23 min',jsonb_build_object('imaging_item_id',f->'imaging_item_id'));
 report:=pg_temp.queue_event(f,'diagnostic_report_recorded',t+interval '26 min',jsonb_build_object(
  'related_event_id',exam,'imaging_validated_report_id',f->'imaging_report_id'));
 return f||jsonb_build_object('suspicion',suspicion,'clinical_condition',condition_note,'report',report);
end
$$;

create function pg_temp.enroll_oncology(f jsonb,item uuid,milestone uuid)
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.municipal_regulation_queue_entries
  (company_id,demand_id,request_id,classification_id,enrolled_at,enrolled_by,oncology_milestone_id)
 values((f->>'company_id')::uuid,item,(f->>'designated_request')::uuid,(f->>'classification')::uuid,
  clock_timestamp(),(f->>'staff_id')::uuid,milestone)
 returning id into result;
 return result;
end
$$;

create function pg_temp.reject_oncology_queue(f jsonb,item uuid,milestone uuid,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.enroll_oncology(f,item,milestone);
 raise exception 'unexpected oncology queue acceptance';
exception when check_violation or unique_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid; actor uuid:=(a->>'staff_id')::uuid;
 item uuid:=(a->>'item')::uuid; spare uuid:=(a->>'spare')::uuid;
 suspect uuid:=(a->>'suspicion')::uuid; q_suspect uuid; q_confirmed uuid; diagnosis uuid;
 patient uuid:=(a->>'patient_id')::uuid; alternate_case uuid; alternate_note uuid; alternate_suspect uuid;
 alternate jsonb;
begin
 perform pg_temp.reject_oncology_queue(a,item,null,'scoped clinical milestone');
 perform pg_temp.reject_oncology_queue(a,item,(a->>'report')::uuid,'scoped clinical milestone');
 perform pg_temp.reject_oncology_queue(a,item,suspect,'request is not linked');
 perform pg_temp.reject_oncology_queue(b,(b->>'item')::uuid,suspect,'scoped clinical milestone');
 insert into lc_private.municipal_oncology_cases(company_id,citizen_id,patient_id,branch_id,staff_id,category_id,
  event_key,opened_at,reason)
 values(co,(a->>'citizen_id')::uuid,patient,(a->>'branch_id')::uuid,actor,(a->>'category_id')::uuid,
  gen_random_uuid(),(a->>'t')::timestamptz,'Fictício') returning id into alternate_case;
 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,
  category_id,entry_type,clinical_at,body)
 select co,(a->>'branch_id')::uuid,patient,r.id,actor,(a->>'category_id')::uuid,'progress',(a->>'t')::timestamptz,'Fictícia'
 from lc_private.clinical_records r where r.patient_id=patient returning id into alternate_note;
 alternate:=a||jsonb_build_object('sister',a->'branch_id','oncology_case_id',alternate_case);
 alternate_suspect:=pg_temp.queue_event(alternate,'suspicion_recorded',clock_timestamp(),jsonb_build_object(
  'suspicion_origin','clinical','clinical_entry_id',alternate_note));
 perform pg_temp.reject_oncology_queue(a,item,alternate_suspect,'scoped clinical milestone');

 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 q_suspect:=pg_temp.enroll_oncology(a,item,suspect);
 perform pg_temp.reject_oncology_queue(a,item,suspect,'municipal_regulation_queue_entries_company_id_demand_id_key');
 if not exists(select from lc_private.municipal_oncology_regulation_queue where entry_id=q_suspect and
   enrolled_phase='suspicion' and current_phase='suspicion' and status='waiting') then raise exception 'wrong suspected queue phase'; end if;

 diagnosis:=pg_temp.queue_event(a,'diagnosis_confirmed',clock_timestamp(),jsonb_build_object(
  'clinical_entry_id',a->'clinical_condition','related_event_id',a->'report'));
 if not exists(select from lc_private.municipal_oncology_regulation_queue where entry_id=q_suspect and
   enrolled_phase='suspicion' and current_phase='confirmed_diagnosis') then raise exception 'phase transition rewrote the enrollment'; end if;
 perform pg_temp.reject_oncology_queue(a,spare,suspect,'milestone is obsolete');
 q_confirmed:=pg_temp.enroll_oncology(a,spare,diagnosis);
 begin
  insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
  values(co,q_suspect,clock_timestamp(),actor,'transferred','Fictícia');
  raise exception 'transfer unexpectedly accepted';
 exception when check_violation then
  if position('same-unit administrative action' in sqlerrm)=0 then raise; end if;
 end;
 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values(co,q_suspect,clock_timestamp(),actor,'administrative_correction','Fictícia');
 update lc_private.municipal_oncology_center_designations set revoked_by_staff_id=actor,revocation_ref='Fictícia'
  where id=(a->>'designation')::uuid;
 if not exists(select from lc_private.municipal_oncology_regulation_queue where entry_id=q_confirmed and
   enrolled_phase='confirmed_diagnosis' and status='central_unavailable')
 or not exists(select from lc_private.municipal_oncology_regulation_queue where entry_id=q_suspect and status='withdrawn') then
  raise exception 'revocation or withdrawal did not preserve history';
 end if;
 perform pg_temp.reject_oncology_queue(a,spare,diagnosis,'effective central and active actor');
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_queue;
 raise exception 'authenticated unexpectedly read oncology queue';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
begin
 if exists(select from public.companies where name in ('Empresa fictícia A','Empresa fictícia B'))
 or exists(select from lc_private.municipal_oncology_regulation_queue) then raise exception 'fixtures survived rollback'; end if;
end
$$;
