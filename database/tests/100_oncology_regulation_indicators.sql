-- Load the 088 fixture preamble and the 086 and 098 helpers in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.expect_metric(co uuid,unit_id uuid,center_id uuid,code text,unit_name text,expected bigint)
returns void language plpgsql as $$
declare actual bigint;
begin
 select metric_count into strict actual
 from lc_private.municipal_oncology_regulation_indicators(co,unit_id,center_id)
 where metric_code=code and counted_unit=unit_name;
 if actual<>expected then raise exception 'metric % expected %, got %',code,expected,actual; end if;
end
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 other_unit uuid:=(a->>'branch_id')::uuid;
 co_b uuid:=(b->>'company_id')::uuid;
 unit_b uuid:=(b->>'sister')::uuid;
 center_id uuid;
 center_b uuid;
 qa uuid;
 assignment_id uuid;
 actor uuid:=(a->>'staff_id')::uuid;
begin
 select r.center_id into center_id from lc_private.municipal_regulation_requests r where r.id=(a->>'designated_request')::uuid;
 select r.center_id into center_b from lc_private.municipal_regulation_requests r where r.id=(b->>'designated_request')::uuid;
 if exists(select from lc_private.municipal_oncology_regulation_indicators(co,unit_b))
  or exists(select from lc_private.municipal_oncology_regulation_indicators(co,unit_id,center_b))
  or exists(select from lc_private.municipal_oncology_regulation_indicators(co,other_unit,center_id))
 then raise exception 'foreign scope returned indicators'; end if;
 if (select count(*) from lc_private.municipal_oncology_regulation_indicators(co,other_unit))<>19
  or exists(select from lc_private.municipal_oncology_regulation_indicators(co,other_unit) where metric_count<>0)
 then raise exception 'valid empty unit did not yield zero-valued metrics'; end if;

 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 perform pg_temp.queue_event(b,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',b->'designated_request'));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,(a->>'suspicion')::uuid);
 perform pg_temp.enroll_oncology(a,(a->>'spare')::uuid,(a->>'suspicion')::uuid);
 perform pg_temp.enroll_oncology(b,(b->>'item')::uuid,(b->>'suspicion')::uuid);
 perform pg_temp.expect_metric(co,unit_id,center_id,'requests_registered','request',1);
 perform pg_temp.expect_metric(co,unit_id,center_id,'queue_waiting_suspicion','queue_entry',2);
 perform pg_temp.expect_metric(co,unit_id,null,'active_queue_cases','case',1);
 perform pg_temp.expect_metric(co,unit_id,null,'priority_assessment_pending','request',1);
 perform pg_temp.expect_metric(co,unit_id,null,'active_operational_alerts','alert',1);
 perform pg_temp.expect_metric(co_b,unit_b,center_b,'queue_waiting_suspicion','queue_entry',1);

 assignment_id:=pg_temp.navigation_event(a||jsonb_build_object('t',clock_timestamp()),'navigation_assignment',0,
  jsonb_build_object('navigator_staff_id',actor));
 perform pg_temp.regulated_navigation_task(a,assignment_id,qa);
 perform pg_temp.expect_metric(co,unit_id,null,'active_queue_navigation_tasks_open','navigation_task',1);

 perform pg_temp.queue_event(a,'diagnosis_confirmed',clock_timestamp(),jsonb_build_object(
  'clinical_entry_id',a->'clinical_condition','related_event_id',a->'report'));
 perform pg_temp.expect_metric(co,unit_id,null,'queue_waiting_suspicion','queue_entry',0);
 perform pg_temp.expect_metric(co,unit_id,null,'queue_waiting_confirmed','queue_entry',2);
 perform pg_temp.expect_metric(co,unit_id,null,'active_cases_awaiting_treatment_start','case',1);

 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values(co,qa,clock_timestamp(),actor,'administrative_correction','Fictícia');
 perform pg_temp.expect_metric(co,unit_id,null,'queue_withdrawn','queue_entry',1);
 perform pg_temp.expect_metric(co,unit_id,null,'active_queue_navigation_tasks_open','navigation_task',0);
 perform pg_temp.expect_metric(co,unit_id,null,'active_queue_cases','case',1);

 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,
  category_id,event_key,event_kind,event_at,recorded_at,notes)
 values(co,(a->>'oncology_case_id')::uuid,unit_id,(a->>'patient_id')::uuid,actor,(a->>'category_id')::uuid,
  gen_random_uuid(),'closure',clock_timestamp(),clock_timestamp(),'Fictício');
 perform pg_temp.expect_metric(co,unit_id,null,'queue_case_closed','queue_entry',1);
 perform pg_temp.expect_metric(co,unit_id,null,'queue_entries_registered','queue_entry',2);
 perform pg_temp.expect_metric(co,unit_id,null,'active_queue_cases','case',0);
 perform pg_temp.expect_metric(co_b,unit_b,null,'active_queue_cases','case',1);
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_indicators(null,null,null);
 raise exception 'authenticated unexpectedly executed the indicators function';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from public.companies) then raise exception 'fixtures survived rollback'; end if;
end
$$;
