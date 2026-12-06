\set ON_ERROR_STOP on
begin;
\ir 082a_screening_fixture.sql

create function pg_temp.deadline_test_event(f jsonb,k text,at_time timestamptz,extra jsonb default '{}')
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,suspicion_origin,clinical_entry_id,related_event_id,imaging_item_id,
  imaging_validated_report_id,deadline_rule_id,deadline_anchor_id,deadline_evidence_id,deadline_due_on)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),k,at_time,'Fictício',
  suspicion_origin,clinical_entry_id,related_event_id,imaging_item_id,imaging_validated_report_id,
  deadline_rule_id,deadline_anchor_id,deadline_evidence_id,deadline_due_on
 from jsonb_populate_record(null::lc_private.municipal_oncology_case_events,
  jsonb_build_object('company_id',f->'company_id','case_id',f->'oncology_case_id','branch_id',f->'sister',
   'patient_id',f->'patient_id','staff_id',f->'staff_id','category_id',f->'category_id')||extra)
 returning id into result;
 return result;
end
$$;

create function pg_temp.reject_deadline(f jsonb,k text,at_time timestamptz,extra jsonb,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.deadline_test_event(f,k,at_time,extra);
 raise exception 'unexpected acceptance: %',k;
exception when check_violation or foreign_key_violation or unique_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=(select fixture from screening_fixtures where label='A');
 b jsonb:=(select fixture from screening_fixtures where label='B');
 co uuid:=(a->>'company_id')::uuid; branch uuid:=(a->>'sister')::uuid;
 patient uuid:=(a->>'patient_id')::uuid; staff uuid:=(a->>'staff_id')::uuid;
 category uuid:=(a->>'category_id')::uuid;
 t timestamptz:=(a->>'t')::timestamptz; anchor_at timestamptz:=t+interval '20 min';
 local_day date:=(anchor_at at time zone 'UTC')::date;
 prior_rule uuid; current_rule uuid; future_rule uuid; treatment_rule uuid; other_rule uuid;
 earlier_case uuid; clinical_entry uuid; entered uuid; late_source uuid;
 opened uuid; old_opened uuid; exam uuid; report_event uuid; late_exam uuid; late_report uuid;
 f jsonb; p jsonb;
begin
 insert into lc_private.municipal_oncology_deadline_rules
  (company_id,milestone_kind,effective_from,calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
 values(co,'diagnostic_workup',local_day-9,2,'UTC','diagnostic_report_recorded','Fictícia','Fictícia')
 returning id into prior_rule;
 insert into lc_private.municipal_oncology_deadline_rules
  (company_id,milestone_kind,effective_from,calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
 values(co,'diagnostic_workup',local_day,1,'UTC','diagnostic_report_recorded','Fictícia','Fictícia')
 returning id into current_rule;
 insert into lc_private.municipal_oncology_deadline_rules
  (company_id,milestone_kind,effective_from,calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
 values(co,'diagnostic_workup',local_day+2,3,'UTC','diagnosis_confirmed','Fictícia','Fictícia')
 returning id into future_rule;
 insert into lc_private.municipal_oncology_deadline_rules
  (company_id,milestone_kind,effective_from,calendar_days,time_zone,policy_reference,approval_reference)
 values(co,'first_treatment',local_day-10,4,'UTC','Fictícia','Fictícia')
 returning id into treatment_rule;
 insert into lc_private.municipal_oncology_deadline_rules
  (company_id,milestone_kind,effective_from,calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
 values((b->>'company_id')::uuid,'diagnostic_workup',local_day-10,3,'UTC','diagnostic_report_recorded','Fictícia','Fictícia')
 returning id into other_rule;

 insert into lc_private.clinical_record_entries(company_id,branch_id,patient_id,record_id,author_staff_id,category_id,
  entry_type,clinical_at,body)
 select co,branch,patient,id,staff,category,'progress',t-interval '8 days','Fictício'
 from lc_private.clinical_records where patient_id=patient returning id into clinical_entry;
 entered:=pg_temp.deadline_test_event(a,'suspicion_recorded',anchor_at,
   jsonb_build_object('suspicion_origin','clinical','clinical_entry_id',clinical_entry));
 p:=jsonb_build_object('deadline_anchor_id',entered);
 perform pg_temp.reject_deadline(a,'deadline_opened',anchor_at,p||jsonb_build_object('deadline_rule_id',other_rule),
  'milestone unavailable');
 perform pg_temp.reject_deadline(a,'deadline_opened',anchor_at,p||jsonb_build_object('branch_id',a->'branch_id','deadline_rule_id',current_rule),
  'invalid oncology chronology');
 perform pg_temp.reject_deadline(a,'deadline_opened',anchor_at,p||jsonb_build_object('deadline_rule_id',treatment_rule),
  'milestone unavailable');
 perform pg_temp.reject_deadline(a,'deadline_opened',anchor_at,p||jsonb_build_object('deadline_rule_id',prior_rule),
  'not effective');
 perform pg_temp.reject_deadline(a,'deadline_opened',anchor_at,p||jsonb_build_object('deadline_rule_id',future_rule),
  'not effective');
 opened:=pg_temp.deadline_test_event(a,'deadline_opened',anchor_at,
  p||jsonb_build_object('deadline_rule_id',current_rule,'deadline_due_on',local_day+99));
 if not exists(select from lc_private.municipal_oncology_deadline_status where deadline_id=opened and due_on=local_day+1
                and status in ('pending','due_today')) then raise exception 'wrong due date or state'; end if;
 perform pg_temp.reject_deadline(a,'deadline_opened',anchor_at,p||jsonb_build_object('deadline_rule_id',current_rule),
  'oncology_deadline_opened_idx');
 perform pg_temp.reject_deadline(a,'deadline_completed',anchor_at,jsonb_build_object(
  'deadline_anchor_id',opened,'deadline_evidence_id',entered),'qualifying completion milestone');

 exam:=pg_temp.deadline_test_event(a,'diagnostic_exam_requested',t+interval '23 min',
  jsonb_build_object('imaging_item_id',a->'imaging_item_id'));
 report_event:=pg_temp.deadline_test_event(a,'diagnostic_report_recorded',t+interval '26 min',
  jsonb_build_object('related_event_id',exam,'imaging_validated_report_id',a->'imaging_report_id'));
 perform pg_temp.deadline_test_event(a,'deadline_completed',t+interval '27 min',
  jsonb_build_object('deadline_anchor_id',opened,'deadline_evidence_id',report_event));
 perform pg_temp.reject_deadline(a,'deadline_completed',t+interval '28 min',jsonb_build_object(
  'deadline_anchor_id',opened,'deadline_evidence_id',report_event),'oncology_deadline_completed_idx');

 insert into lc_private.municipal_oncology_cases(company_id,citizen_id,patient_id,branch_id,staff_id,category_id,
  event_key,opened_at,reason)
 values(co,(a->>'citizen_id')::uuid,patient,branch,staff,category,gen_random_uuid(),t-interval '8 days','Fictício')
 returning id into earlier_case;
 f:=a||jsonb_build_object('oncology_case_id',earlier_case);
 late_source:=pg_temp.deadline_test_event(f,'suspicion_recorded',t-interval '6 days',
   jsonb_build_object('suspicion_origin','clinical','clinical_entry_id',clinical_entry));
 old_opened:=pg_temp.deadline_test_event(f,'deadline_opened',t-interval '5 days',
   jsonb_build_object('deadline_rule_id',prior_rule,'deadline_anchor_id',late_source));
 if (select status from lc_private.municipal_oncology_deadline_status where deadline_id=old_opened)
    is distinct from 'overdue' then raise exception 'past deadline was not overdue'; end if;
 perform pg_temp.reject_deadline(f,'deadline_completed',t+interval '27 min',jsonb_build_object(
  'deadline_anchor_id',old_opened,'deadline_evidence_id',report_event),'qualifying completion milestone');
 late_exam:=pg_temp.deadline_test_event(f,'diagnostic_exam_requested',t+interval '23 min',
  jsonb_build_object('imaging_item_id',a->'imaging_item_id'));
 late_report:=pg_temp.deadline_test_event(f,'diagnostic_report_recorded',t+interval '26 min',
  jsonb_build_object('related_event_id',late_exam,'imaging_validated_report_id',a->'imaging_report_id'));
 perform pg_temp.deadline_test_event(f,'deadline_completed',t+interval '27 min',
  jsonb_build_object('deadline_anchor_id',old_opened,'deadline_evidence_id',late_report));
 if (select status from lc_private.municipal_oncology_deadline_status where deadline_id=opened)
    is distinct from 'completed_on_time'
  or (select status from lc_private.municipal_oncology_deadline_status where deadline_id=old_opened)
    is distinct from 'completed_late'
 then raise exception 'wrong completion classifications'; end if;
 begin
  update lc_private.municipal_oncology_deadline_rules set calendar_days=99 where id=current_rule;
  raise exception 'published deadline rule mutated';
 exception when check_violation then
  if position('published oncology deadline rule is immutable' in sqlerrm)=0 then raise; end if;
 end;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_deadline_status;
 raise exception 'authenticated unexpectedly read deadline status';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
begin
 if exists(select from public.companies where name in ('Empresa ficticia A','Empresa ficticia B'))
 or exists(select from lc_private.municipal_oncology_deadline_rules) then raise exception 'fixtures survived rollback'; end if;
end
$$;
