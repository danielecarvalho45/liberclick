-- Run through 089_oncology_regulation_priority.py to load the 088 fixture and transaction.
\set ON_ERROR_STOP on

create function pg_temp.priority_criteria(f jsonb) returns jsonb language plpgsql as $$
declare co uuid:=(f->>'company_id')::uuid; version_id uuid; suspected uuid; confirmed uuid;
begin
 select c.version_id into version_id from lc_private.municipal_regulation_classifications c
 where c.id=(f->>'classification')::uuid;
 insert into lc_private.municipal_regulation_priority_criteria(company_id,version_id,code,label,priority_rank,criterion_text,oncology_phase)
 values(co,version_id,'FICTICIO-088-S','Fictícia',2,'Fictícia','suspicion') returning id into suspected;
 insert into lc_private.municipal_regulation_priority_criteria(company_id,version_id,code,label,priority_rank,criterion_text,oncology_phase)
 values(co,version_id,'FICTICIO-088-D','Fictícia',1,'Fictícia','confirmed_diagnosis') returning id into confirmed;
 return f||jsonb_build_object('priority_suspicion',suspected,'priority_confirmation',confirmed);
end
$$;

create function pg_temp.record_priority(f jsonb,criterion uuid,milestone uuid,prior uuid)
returns uuid language plpgsql as $$
declare result uuid;
begin
 insert into lc_private.municipal_regulation_classifications(company_id,request_id,assignment_id,version_id,criterion_id,
  classified_at,justification,supersedes_id,oncology_milestone_id)
 select company_id,request_id,assignment_id,version_id,criterion,clock_timestamp(),'Fictícia',prior,milestone
 from lc_private.municipal_regulation_classifications where id=(f->>'classification')::uuid
 returning id into result;
 return result;
end
$$;

create function pg_temp.reject_priority(f jsonb,c uuid,m uuid,p uuid,expectation text)
returns void language plpgsql as $$
begin
 perform pg_temp.record_priority(f,c,m,p);
 raise exception 'unexpected oncology priority acceptance';
exception when check_violation or unique_violation then
 if position(expectation in sqlerrm)=0 then raise; end if;
end
$$;

do $$
<<probe>>
declare
 a jsonb:=pg_temp.priority_criteria(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A'))));
 b jsonb:=pg_temp.priority_criteria(pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B'))));
 co uuid:=(a->>'company_id')::uuid; staff uuid:=(a->>'staff_id')::uuid;
 c_s uuid:=(a->>'priority_suspicion')::uuid; c_d uuid:=(a->>'priority_confirmation')::uuid;
 suspect uuid:=(a->>'suspicion')::uuid; generic uuid:=(a->>'classification')::uuid;
 q_entry uuid; first_priority uuid; diagnosis uuid; last_priority uuid;
 center uuid; nononc_protocol uuid; nononc_version uuid; revoked uuid; legacy_criterion uuid;
begin
 select r.center_id into center from lc_private.municipal_regulation_requests r where r.id=(a->>'designated_request')::uuid;
 insert into lc_private.municipal_regulation_protocols(company_id,center_id,code,name,modality)
 values(co,center,'fixture-089','Fictício','ambulatory') returning id into nononc_protocol;
 insert into lc_private.municipal_regulation_protocol_versions(company_id,protocol_id,version_no,validity,source_ref,approval_ref)
 values(co,nononc_protocol,1,daterange(current_date-5,current_date+5),'Fictícia','Fictícia') returning id into nononc_version;
 begin
  insert into lc_private.municipal_regulation_priority_criteria(company_id,version_id,code,label,priority_rank,criterion_text,oncology_phase)
  values(co,nononc_version,'FICTICIO','Fictícia',1,'Fictícia','suspicion');
  raise exception 'oncology criterion unexpectedly accepted in another modality';
 exception when check_violation then
  if position('requires an oncology protocol' in sqlerrm)=0 then raise; end if;
 end;

 perform pg_temp.reject_priority(a,c_s,null,generic,'requires a phased criterion');
 perform pg_temp.reject_priority(a,c_s,suspect,generic,'request linked to the case');
 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 q_entry:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,suspect);
 if not exists(select from lc_private.municipal_oncology_prioritized_queue where entry_id=q_entry
  and priority_status='pending_human_classification' and priority_rank is null) then
  raise exception 'legacy criterion ranked an oncology case';
 end if;
 perform pg_temp.reject_priority(a,c_d,suspect,generic,'does not match the phase');
 perform pg_temp.reject_priority(a,c_s,(b->>'suspicion')::uuid,generic,'does not match the phase');
 perform pg_temp.reject_priority(a,c_s,(a->>'report')::uuid,generic,'does not match the phase');

 first_priority:=pg_temp.record_priority(a,c_s,suspect,generic);
 if not exists(select from lc_private.municipal_oncology_prioritized_queue where entry_id=q_entry
  and priority_status='classified' and priority_rank=2 and latest_classification_id=first_priority) then
  raise exception 'incorrect declared oncology rank';
 end if;
 select criterion_id into legacy_criterion from lc_private.municipal_regulation_classifications where id=generic;
 perform pg_temp.reject_priority(a,legacy_criterion,null,first_priority,'requires a phased criterion');

 diagnosis:=pg_temp.queue_event(a,'diagnosis_confirmed',clock_timestamp(),jsonb_build_object(
  'clinical_entry_id',a->'clinical_condition','related_event_id',a->'report'));
 if not exists(select from lc_private.municipal_oncology_prioritized_queue where entry_id=q_entry
  and current_phase='confirmed_diagnosis' and priority_status='pending_human_classification' and priority_rank is null)
 then raise exception 'clinical confirmation reused priority without a new assessment'; end if;
 perform pg_temp.reject_priority(a,c_s,suspect,first_priority,'current phase of an open case');
 update public.staff set active=false where id=probe.staff;
 perform pg_temp.reject_priority(a,c_d,diagnosis,first_priority,'active regulator in the same unit');
 update public.staff set active=true where id=probe.staff;
 last_priority:=pg_temp.record_priority(a,c_d,diagnosis,first_priority);
 if not exists(select from lc_private.municipal_oncology_prioritized_queue where entry_id=q_entry
  and priority_status='classified' and priority_rank=1 and latest_classification_id=last_priority)
 or not exists(select from lc_private.municipal_regulation_classifications where id=first_priority and oncology_milestone_id=suspect)
 then raise exception 'priority revision failed to preserve original history'; end if;
 perform pg_temp.enroll_oncology(a||jsonb_build_object('classification',last_priority),(a->>'spare')::uuid,diagnosis);

 revoked:=(a->>'designation')::uuid;
 update lc_private.municipal_oncology_center_designations set revoked_by_staff_id=staff,revocation_ref='Fictícia' where id=revoked;
 perform pg_temp.reject_priority(a,c_d,diagnosis,last_priority,'effective designation');
 if not exists(select from lc_private.municipal_oncology_prioritized_queue where entry_id=q_entry
  and priority_status='unavailable' and priority_rank is null)
 then raise exception 'revoked designation remained ranked'; end if;
end
$$;

set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_prioritized_queue;
 raise exception 'authenticated unexpectedly read oncology priority';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;

do $$
<<probe>>
begin
 if exists(select from public.companies where name in ('Empresa fictícia A','Empresa fictícia B'))
 or exists(select from lc_private.municipal_oncology_prioritized_queue) then raise exception 'fixtures survived rollback'; end if;
end
$$;
