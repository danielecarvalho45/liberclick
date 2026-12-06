-- Load the 088 fixture preamble in the same transaction on an empty disposable database.
\set ON_ERROR_STOP on
create function pg_temp.local_offer(f jsonb,unit_id uuid,valid_days daterange)
returns uuid language plpgsql as $$
declare offer_id uuid;
begin
 insert into public.branch_services(company_id,branch_id,service_id)
 select company_id,unit_id,service_id from lc_private.municipal_regulation_requests
 where id=(f->>'designated_request')::uuid on conflict do nothing;
 insert into lc_private.municipal_health_services(company_id,branch_id,service_id)
 select company_id,unit_id,service_id from lc_private.municipal_regulation_requests
 where id=(f->>'designated_request')::uuid on conflict do nothing;
 insert into lc_private.municipal_regulation_offers(company_id,center_id,service_id,own_branch_id,
  period,capacity,unallocated,source_ref,recorded_at)
 select company_id,center_id,service_id,unit_id,valid_days,1,1,'Fictícia',clock_timestamp()
 from lc_private.municipal_regulation_requests where id=(f->>'designated_request')::uuid
 returning id into offer_id;
 return offer_id;
end
$$;

create function pg_temp.record_reference(f jsonb,queue_id uuid,offer_id uuid)
returns uuid language sql as $$
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,recorded_at,notes,regulation_reference_queue_id,regulation_reference_offer_id)
 values((f->>'company_id')::uuid,(f->>'oncology_case_id')::uuid,(f->>'sister')::uuid,(f->>'patient_id')::uuid,
  (f->>'staff_id')::uuid,(f->>'category_id')::uuid,gen_random_uuid(),'care_coordination',
  clock_timestamp(),clock_timestamp(),'Fictícia',queue_id,offer_id)
 returning id
$$;

create function pg_temp.reject_reference(f jsonb,queue_id uuid,offer_id uuid)
returns void language plpgsql as $$
begin
 perform pg_temp.record_reference(f,queue_id,offer_id);
 raise exception 'unexpected oncology reference acceptance';
exception when check_violation then
 if position('waiting case, assigned regulator and eligible local offer' in sqlerrm)=0 then raise; end if;
end
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 day_today date:=(clock_timestamp() at time zone 'America/Sao_Paulo')::date;
 qa uuid;
 qb uuid;
 local_offer_id uuid;
 other_offer uuid;
 expired_offer uuid;
 reference_id uuid;
begin
 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 perform pg_temp.queue_event(b,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',b->'designated_request'));
 qa:=pg_temp.enroll_oncology(a,(a->>'item')::uuid,(a->>'suspicion')::uuid);
 qb:=pg_temp.enroll_oncology(b,(b->>'item')::uuid,(b->>'suspicion')::uuid);
 local_offer_id:=pg_temp.local_offer(a,(a->>'sister')::uuid,daterange(day_today,day_today+2));
 other_offer:=pg_temp.local_offer(a,(a->>'branch_id')::uuid,daterange(day_today,day_today+2));
 expired_offer:=pg_temp.local_offer(a,(a->>'sister')::uuid,daterange(day_today-2,day_today));
 perform pg_temp.reject_reference(a,qb,local_offer_id);
 perform pg_temp.reject_reference(a,qa,other_offer);
 perform pg_temp.reject_reference(a,qa,expired_offer);
 reference_id:=pg_temp.record_reference(a,qa,local_offer_id);
 begin
  perform pg_temp.record_reference(a,qa,local_offer_id);
  raise exception 'duplicate reference accepted';
 exception when unique_violation then
  if position('oncology_reference_queue_idx' in sqlerrm)=0 then raise; end if;
 end;
 if not exists(select from lc_private.municipal_oncology_regulation_references v
  where v.entry_id=qa and v.reference_event_id=reference_id and v.destination_branch_id=(a->>'sister')::uuid
   and v.queue_status='waiting')
  or not exists(select from lc_private.municipal_regulation_offers where id=local_offer_id and unallocated=1)
 then raise exception 'reference missing or quota improperly consumed'; end if;
 insert into lc_private.municipal_regulation_queue_withdrawals(company_id,entry_id,withdrawn_at,actor_staff_id,reason_code,justification)
 values((a->>'company_id')::uuid,qa,clock_timestamp(),(a->>'staff_id')::uuid,'administrative_correction','Fictícia');
 perform pg_temp.reject_reference(a,qa,local_offer_id);
 if not exists(select from lc_private.municipal_oncology_regulation_references v
  where v.entry_id=qa and v.reference_event_id=reference_id and v.queue_status='withdrawn')
 then raise exception 'historical reference lost after withdrawal'; end if;
end
$$;
set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_regulation_references;
 raise exception 'authenticated unexpectedly read references';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_regulation_references) then raise exception 'fixtures survived rollback'; end if;
end
$$;
