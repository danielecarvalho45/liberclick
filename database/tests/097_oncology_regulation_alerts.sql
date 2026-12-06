-- Run with the 088 fixture preamble and 089 priority helpers in the same transaction.
\set ON_ERROR_STOP on
do $$
declare
 a jsonb:=pg_temp.priority_criteria(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A'))));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid;
 co_b uuid:=(b->>'company_id')::uuid;
 branch uuid:=(a->>'sister')::uuid;
 actor uuid:=(a->>'staff_id')::uuid;
 anchor uuid:=(a->>'suspicion')::uuid;
 req uuid:=(a->>'designated_request')::uuid;
 zone text:=case when extract(hour from clock_timestamp() at time zone 'UTC')>=23
                  then 'America/Sao_Paulo' else 'UTC' end;
 today date:=(clock_timestamp() at time zone zone)::date;
 qa uuid;
 qa_spare uuid;
 qb uuid;
 rule_id uuid;
 opened uuid;
begin
 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',req));
 perform pg_temp.queue_event(b,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',b->'designated_request'));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,anchor);
 qa_spare:=pg_temp.enroll_oncology(a,(a->>'spare')::uuid,anchor);
 qb:=pg_temp.enroll_oncology(b,(b->>'item')::uuid,(b->>'suspicion')::uuid);
 if (select count(*) from lc_private.municipal_oncology_regulation_alerts
  where company_id=co and branch_id=branch and subject_id=req and alert_code='priority_assessment_pending')<>1
  or (select count(*) from lc_private.municipal_oncology_regulation_alerts where company_id=co_b)<>1
 then raise exception 'priority deduplication or company scope failed'; end if;

 insert into lc_private.municipal_oncology_deadline_rules(company_id,milestone_kind,effective_from,
  calendar_days,time_zone,completion_kind,policy_reference,approval_reference)
 values(co,'diagnostic_workup',today-10,1,zone,'diagnostic_report_recorded','Fictícia','Fictícia')
 returning id into rule_id;
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,
  category_id,event_key,event_kind,event_at,notes,deadline_rule_id,deadline_anchor_id)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),
  'deadline_opened',clock_timestamp(),'Fictício',rule_id,id
 from lc_private.municipal_oncology_case_events where id=anchor returning id into opened;
 if (select count(*) from lc_private.municipal_oncology_regulation_alerts
  where company_id=co and subject_id=opened and alert_code='diagnostic_deadline_due_today' and due_on=today)<>1
  or (select count(*) from lc_private.municipal_oncology_regulation_alerts where company_id=co_b)<>1
 then raise exception 'deadline alert missing, duplicated or crossed tenants'; end if;

 perform pg_temp.record_priority(a,(a->>'priority_suspicion')::uuid,anchor,(a->>'classification')::uuid);
 if exists(select from lc_private.municipal_oncology_regulation_alerts
  where company_id=co and alert_code='priority_assessment_pending')
 then raise exception 'priority alert persisted after assessment'; end if;

 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,
  category_id,event_key,event_kind,event_at,notes,deadline_anchor_id,deadline_evidence_id)
 select company_id,case_id,branch_id,patient_id,staff_id,category_id,gen_random_uuid(),
  'deadline_completed',clock_timestamp(),'Fictício',opened,id
 from lc_private.municipal_oncology_case_events where id=(a->>'report')::uuid;
 if exists(select from lc_private.municipal_oncology_regulation_alerts where company_id=co and subject_id=opened)
 then raise exception 'deadline alert persisted after completion'; end if;

 update lc_private.municipal_oncology_center_designations set revoked_by_staff_id=actor,revocation_ref='Fictícia'
 where id=(a->>'designation')::uuid;
 if (select count(*) from lc_private.municipal_oncology_regulation_alerts
  where company_id=co and alert_code='central_unavailable')<>1
 then raise exception 'inoperative central did not yield one alert'; end if;
 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values(co,qa,clock_timestamp(),actor,'administrative_correction','Fictícia'),
       (co,qa_spare,clock_timestamp(),actor,'administrative_correction','Fictícia');
 if exists(select from lc_private.municipal_oncology_regulation_alerts where company_id=co)
  or not exists(select from lc_private.municipal_oncology_regulation_alerts where company_id=co_b and alert_code='priority_assessment_pending')
  or exists(select from public.notifications)
  or exists(select from public.communications)
 then raise exception 'withdrawal removed another scope, retained alerts, or created a delivery'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_alerts;
 raise exception 'authenticated unexpectedly read oncology alerts';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_regulation_alerts) then raise exception 'fixtures survived rollback'; end if;
end
$$;
