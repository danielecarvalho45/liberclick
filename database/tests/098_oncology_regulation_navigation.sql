-- Load the 088 fixture preamble and the 086 navigation helpers in the same transaction.
\set ON_ERROR_STOP on
create function pg_temp.regulated_navigation_task(f jsonb,assignment_id uuid,queue_id uuid,source_id uuid default null)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,recorded_at,notes,navigation_assignment_id,navigation_task_label,
  navigation_source_id,navigation_regulation_queue_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'navigation_task_opened',
  clock_timestamp(),clock_timestamp(),'Fictício',assignment_id,'Fictícia',source_id,queue_id)
 returning id
$$;

create function pg_temp.reject_regulated_navigation(f jsonb,assignment_id uuid,queue_id uuid,source_id uuid,expected text)
returns void language plpgsql as $$
begin
 perform pg_temp.regulated_navigation_task(f,assignment_id,queue_id,source_id);
 raise exception 'unexpected regulated navigation acceptance';
exception when check_violation then
 if position(expected in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 category uuid:=(a->>'category_id')::uuid;
 original_actor uuid:=(a->>'staff_id')::uuid;
 first_referral uuid;
 other_referral uuid;
 other_request uuid;
 qa uuid;
 qb uuid;
 assignment_id uuid;
 second_assignment uuid;
 second_actor uuid;
 task uuid;
begin
 first_referral:=pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 perform pg_temp.queue_event(b,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',b->'designated_request'));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,(a->>'suspicion')::uuid);
 qb:=pg_temp.enroll_oncology(b,(b->>'item')::uuid,(b->>'suspicion')::uuid);

 insert into lc_private.municipal_regulation_requests
  (company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,
   service_id,modality,request_key,requested_at,clinical_justification,oncology_designation_id)
 select company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,
  service_id,modality,gen_random_uuid(),clock_timestamp(),'Fictícia',oncology_designation_id
 from lc_private.municipal_regulation_requests where id=(a->>'designated_request')::uuid returning id into other_request;
 other_referral:=pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',other_request));

 assignment_id:=pg_temp.navigation_event(a||jsonb_build_object('t',clock_timestamp()),'navigation_assignment',0,
  jsonb_build_object('navigator_staff_id',original_actor));
 perform pg_temp.reject_regulated_navigation(a,assignment_id,qb,null,'scoped, unwithdrawn queue entry');
 perform pg_temp.reject_regulated_navigation(a,assignment_id,qa,other_referral,'scoped, unwithdrawn queue entry');
 perform pg_temp.reject_regulated_navigation(a||jsonb_build_object('sister',a->'branch_id'),assignment_id,qa,null,'invalid oncology chronology');
 task:=pg_temp.regulated_navigation_task(a,assignment_id,qa,first_referral);
 if not exists(select from lc_private.municipal_oncology_regulation_navigation_tasks v
  where v.navigation_task_id=task and v.entry_id=qa and v.current_navigator_staff_id=original_actor
   and v.queue_status='waiting' and v.navigation_task_status='open')
 then raise exception 'active regulated navigation task not projected'; end if;

 insert into public.staff(company_id,display_name) values(co,'Navegador fictício') returning id into second_actor;
 insert into public.staff_branches(company_id,branch_id,staff_id) values(co,unit_id,second_actor);
 insert into lc_private.health_staff_categories(company_id,staff_id,category_id) values(co,second_actor,category);
 second_assignment:=pg_temp.navigation_event(a||jsonb_build_object('t',clock_timestamp()),'navigation_assignment',0,
  jsonb_build_object('navigation_assignment_id',assignment_id,'navigator_staff_id',second_actor));
 perform pg_temp.reject_regulated_navigation(a,second_assignment,qa,null,'only the assigned navigator');
 if not exists(select from lc_private.municipal_oncology_regulation_navigation_tasks v
  where v.navigation_task_id=task and v.current_navigator_staff_id=second_actor and v.navigation_task_status='open')
 then raise exception 'reassignment lost open regulated task'; end if;

 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values(co,qa,clock_timestamp(),original_actor,'administrative_correction','Fictícia');
 a:=a||jsonb_build_object('staff_id',second_actor);
 perform pg_temp.reject_regulated_navigation(a,second_assignment,qa,null,'scoped, unwithdrawn queue entry');
 perform pg_temp.navigation_event(a||jsonb_build_object('t',clock_timestamp()),'navigation_task_resolved',0,
  jsonb_build_object('navigation_task_id',task,'navigation_assignment_id',second_assignment));
 if not exists(select from lc_private.municipal_oncology_regulation_navigation_tasks v
  where v.navigation_task_id=task and v.queue_status='withdrawn' and v.navigation_task_status='resolved')
 then raise exception 'task resolution after withdrawal did not preserve history'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_navigation_tasks;
 raise exception 'authenticated unexpectedly read regulated navigation';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_regulation_navigation_tasks) then raise exception 'fixtures survived rollback'; end if;
end
$$;
