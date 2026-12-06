-- Load the 088 fixture preamble and the 086 and 098 helper functions in the same transaction.
\set ON_ERROR_STOP on
do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid;
 branch uuid:=(a->>'sister')::uuid;
 req uuid:=(a->>'designated_request')::uuid;
 co_b uuid:=(b->>'company_id')::uuid;
 req_b uuid:=(b->>'designated_request')::uuid;
 branch_b uuid:=(b->>'sister')::uuid;
 actor uuid:=(a->>'staff_id')::uuid;
 milestone uuid:=(a->>'suspicion')::uuid;
 referral_a uuid;
 referral_other uuid;
 other_request uuid;
 qa uuid;
 assignment_id uuid;
 task uuid;
 completed uuid;
 before_referral timestamptz:=clock_timestamp();
 before_withdrawal timestamptz;
 horizon timestamptz;
begin
 referral_a:=pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',req));
 perform pg_temp.queue_event(b,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',req_b));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,milestone);
 perform pg_temp.enroll_oncology(a,(a->>'spare')::uuid,milestone);
 perform pg_temp.enroll_oncology(b,(b->>'item')::uuid,(b->>'suspicion')::uuid);

 insert into lc_private.municipal_regulation_requests
  (company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,
   service_id,modality,request_key,requested_at,clinical_justification,oncology_designation_id)
 select company_id,center_id,citizen_id,requesting_branch_id,requesting_staff_id,requesting_category_id,
  service_id,modality,gen_random_uuid(),clock_timestamp(),'Fictícia',oncology_designation_id
 from lc_private.municipal_regulation_requests where id=req returning id into other_request;
 referral_other:=pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',other_request));
 assignment_id:=pg_temp.navigation_event(a||jsonb_build_object('t',clock_timestamp()),'navigation_assignment',0,
  jsonb_build_object('navigator_staff_id',actor));
 task:=pg_temp.regulated_navigation_task(a,assignment_id,qa,referral_a);
 before_withdrawal:=clock_timestamp();
 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values(co,qa,clock_timestamp(),actor,'administrative_correction','Fictícia');
 completed:=pg_temp.navigation_event(a||jsonb_build_object('t',clock_timestamp()),'navigation_task_resolved',0,
  jsonb_build_object('navigation_task_id',task,'navigation_assignment_id',assignment_id));
 update lc_private.municipal_oncology_center_designations
 set revoked_by_staff_id=actor,revocation_ref='Fictícia' where id=(a->>'designation')::uuid;
 horizon:=clock_timestamp();

 if exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co_b,branch_b,req,horizon))
  or exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,(a->>'branch_id')::uuid,req,horizon))
  or exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,(a->>'other_regulation')::uuid,horizon))
  or not exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co_b,branch_b,req_b,horizon)
   where source_kind='queue' and event_kind='enrolled')
 then raise exception 'audit failed tenant, unit or legacy scope'; end if;
 if exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,before_referral)
            where event_scope in ('case_context','queue_entry'))
  or exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,before_withdrawal)
            where event_kind in ('withdrawn','navigation_task_resolved','revoked'))
 then raise exception 'audit included events beyond the cutoff'; end if;

 if (select count(*) from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,horizon)
     where source_id=milestone and event_scope='case_context')<>1
  or (select count(*) from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,horizon)
      where source_kind='queue' and event_kind='enrolled')<>2
  or not exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,horizon)
     where source_id=referral_a and event_scope='request')
  or not exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,horizon)
     where source_id=completed and queue_entry_id=qa and event_kind='navigation_task_resolved')
  or not exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,horizon)
     where source_id=qa and event_kind='withdrawn' and actor_staff_id=actor)
  or not exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,horizon)
     where source_kind='oncology_central' and event_kind='revoked')
  or exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,req,horizon)
     where source_id=referral_other)
  or exists(select from lc_private.municipal_oncology_regulation_audit_timeline(co,branch,other_request,horizon)
     where source_id in (referral_a,task,completed))
 then raise exception 'audit chronology, duplicate context or exact request linkage failed'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_audit_timeline(null,null,null,statement_timestamp());
 raise exception 'authenticated unexpectedly executed oncology audit';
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
