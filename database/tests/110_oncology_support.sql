-- Load the 088 fixture preamble and the 085 and 086 helpers in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.support_task(f jsonb,assignment_id uuid,service_id uuid,need_id uuid,queue_id uuid default null)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,navigation_assignment_id,navigation_task_label,
  oncology_support_service_id,oncology_support_need_entry_id,navigation_regulation_queue_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'navigation_task_opened',
  clock_timestamp(),'Fictício',assignment_id,'Fictícia',service_id,need_id,queue_id)
 returning id
$$;

create function pg_temp.reject_support(f jsonb,assignment_id uuid,service_id uuid,need_id uuid,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.support_task(f,assignment_id,service_id,need_id);
 raise exception 'unexpected support task';
exception when check_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture((select fixture from screening_fixtures where label='B'));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 service uuid;
 assignment_id uuid;
 need_id uuid;
 outside_need uuid;
 revision uuid;
 qa uuid;
 task uuid;
begin
 select service_id into service from lc_private.municipal_regulation_requests where id=(a->>'designated_request')::uuid;
 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,(a->>'suspicion')::uuid);
 a:=a||jsonb_build_object('t',clock_timestamp());
 b:=b||jsonb_build_object('t',clock_timestamp());
 assignment_id:=pg_temp.navigation_event(a,'navigation_assignment',0,jsonb_build_object('navigator_staff_id',a->'staff_id'));
 need_id:=pg_temp.assessment_entry(a,'progress',0);
 outside_need:=pg_temp.assessment_entry(b,'progress',0);
 insert into public.branch_services(company_id,branch_id,service_id) values(co,(a->>'branch_id')::uuid,service);
 insert into lc_private.municipal_health_services(company_id,branch_id,service_id)
 values(co,(a->>'branch_id')::uuid,service);
 perform pg_temp.reject_support(a,assignment_id,service,need_id,'enabled same-unit service');

 insert into public.branch_services(company_id,branch_id,service_id) values(co,unit_id,service);
 insert into lc_private.municipal_health_services(company_id,branch_id,service_id) values(co,unit_id,service);
 perform pg_temp.reject_support(a,assignment_id,service,outside_need,'current same-unit clinical documentation');
 task:=pg_temp.support_task(a,assignment_id,service,need_id,qa);
 perform pg_temp.reject_support(a,assignment_id,service,need_id,'already has an open task');
 if not exists(select from lc_private.municipal_oncology_support_tasks where task_id=task
   and navigation_regulation_queue_id=qa and task_status='open' and service_currently_available
   and not evidence_review_required)
 then raise exception 'support task not projected'; end if;

 revision:=pg_temp.assessment_entry(a,'progress',0,need_id);
 perform pg_temp.reject_support(a,assignment_id,service,need_id,'current same-unit clinical documentation');
 update lc_private.municipal_health_services set enabled=false where (company_id,branch_id,service_id)=(co,unit_id,service);
 perform pg_temp.reject_support(a,assignment_id,service,revision,'enabled same-unit service');
 perform pg_temp.navigation_event(a||jsonb_build_object('t',clock_timestamp()),'navigation_task_resolved',0,
  jsonb_build_object('navigation_task_id',task,'navigation_assignment_id',assignment_id));
 if not exists(select from lc_private.municipal_oncology_support_tasks where task_id=task
   and task_status='resolved' and not service_currently_available and evidence_review_required)
 then raise exception 'support status or history was lost after revision and disabling'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_support_tasks;
 raise exception 'authenticated unexpectedly read support tasks';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_support_tasks) then raise exception 'fixtures survived rollback'; end if;
end
$$;
