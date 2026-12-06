-- Load the 088 helper preamble (through the line before its first "do $$")
-- in the same psql session before running these assertions.
\set ON_ERROR_STOP on
do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid;
 qa uuid;
 qb uuid;
 rule_id uuid;
 opened uuid;
 anchor_at timestamptz;
begin
 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 perform pg_temp.queue_event(b,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',b->'designated_request'));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,(a->>'suspicion')::uuid);
 qb:=pg_temp.enroll_oncology(b,(b->>'item')::uuid,(b->>'suspicion')::uuid);
 if not exists(select from lc_private.municipal_oncology_regulation_deadline_status v
  where v.entry_id=qa and v.diagnostic_status='not_registered' and v.diagnostic_due_on is null
    and v.first_treatment_status='awaiting_confirmed_diagnosis') then
  raise exception 'queue entry inferred an unregistered deadline';
 end if;

 select event_at into anchor_at from lc_private.municipal_oncology_case_events where id=(a->>'suspicion')::uuid;
 insert into lc_private.municipal_oncology_deadline_rules(company_id,milestone_kind,effective_from,
  calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
 values(co,'diagnostic_workup',anchor_at::date-5,30,'UTC','diagnostic_report_recorded','Fictícia','Fictícia')
 returning id into rule_id;
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,
  category_id,event_key,event_kind,event_at,notes,deadline_rule_id,deadline_anchor_id)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),
  'deadline_opened',clock_timestamp(),'Fictício',rule_id,id
 from lc_private.municipal_oncology_case_events where id=(a->>'suspicion')::uuid
 returning id into opened;
 if (select count(*) from lc_private.municipal_oncology_regulation_deadline_status where entry_id=qa)<>1
  or not exists(select from lc_private.municipal_oncology_regulation_deadline_status v
   join lc_private.municipal_oncology_deadline_status d on d.deadline_id=opened
   where v.entry_id=qa and v.diagnostic_deadline_id=opened
     and v.diagnostic_due_on=d.due_on and v.diagnostic_started_at=anchor_at and v.diagnostic_status=d.status)
  or not exists(select from lc_private.municipal_oncology_regulation_deadline_status v
   where v.entry_id=qb and v.diagnostic_deadline_id is null and v.diagnostic_status='not_registered') then
  raise exception 'queue did not preserve canonical deadline or company scope';
 end if;

 perform pg_temp.queue_event(a,'diagnosis_confirmed',clock_timestamp(),jsonb_build_object(
  'clinical_entry_id',a->'clinical_condition','related_event_id',a->'report'));
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,
  category_id,event_key,event_kind,event_at,notes,deadline_anchor_id,deadline_evidence_id)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),
  'deadline_completed',clock_timestamp(),'Fictício',opened,id
 from lc_private.municipal_oncology_case_events where id=(a->>'report')::uuid;
 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values(co,qa,clock_timestamp(),(a->>'staff_id')::uuid,'administrative_correction','Fictícia');
 if not exists(select from lc_private.municipal_oncology_regulation_deadline_status v
  where v.entry_id=qa and v.diagnostic_deadline_id=opened and v.diagnostic_status='completed_on_time'
   and v.diagnostic_completed_at is not null and v.confirmed_at is not null and v.queue_status='withdrawn'
   and v.first_treatment_status='awaiting_first_treatment_workflow') then
  raise exception 'confirmation or withdrawal changed a historical deadline or inferred first treatment';
 end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_deadline_status;
 raise exception 'authenticated unexpectedly read oncology deadlines';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_regulation_deadline_status) then
  raise exception 'fixtures survived rollback';
 end if;
end
$$;
