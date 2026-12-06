-- Run after the 088 fixture preamble, in its transaction, on an empty disposable database.
\set ON_ERROR_STOP on
create function pg_temp.biopsy_demand(f jsonb,procedure_id uuid,biopsy uuid,quantity integer default 1)
returns uuid language sql as $$
 insert into lc_private.municipal_regulation_demand_items
 (company_id,request_id,item_key,demand_kind,procedure_id,quantity,clinical_detail,recorded_at,oncology_biopsy_event_id)
 values((f->>'company_id')::uuid,(f->>'designated_request')::uuid,gen_random_uuid(),
 'surgery',procedure_id,quantity,'Fictícia',clock_timestamp(),biopsy) returning id
$$;

do $$
declare
 a jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='A')));
 b jsonb:=pg_temp.queue_clinical_fixture(pg_temp.queue_fixture((select fixture from screening_fixtures where label='B')));
 co uuid:=(a->>'company_id')::uuid;
 unit_id uuid:=(a->>'sister')::uuid;
 patient uuid:=(a->>'patient_id')::uuid;
 member_id uuid:=(a->>'staff_id')::uuid;
 category uuid:=(a->>'category_id')::uuid;
 encounter uuid;
 context_id uuid;
 proc uuid;
 other_proc uuid;
 biopsy_order uuid;
 biopsy uuid;
 demand uuid;
 queue_id uuid;
 execution_id uuid;
 attempt_at timestamptz;
begin
 insert into lc_private.clinical_encounters(company_id,branch_id,patient_id,customer_id,kind,status,started_at,ended_at)
 select co,unit_id,patient,customer_id,'individual','completed',clock_timestamp()-interval '1 hour',clock_timestamp()-interval '30 min'
 from lc_private.clinical_patients where id=patient returning id into encounter;
 insert into lc_private.care_contexts(company_id,branch_id,patient_id,encounter_id)
 values(co,unit_id,patient,encounter) returning id into context_id;
 insert into lc_private.care_procedure_catalog(company_id,code,name,is_biopsy)
 values(co,'fixture-091','Fictício',true) returning id into proc;
 insert into lc_private.care_procedure_catalog(company_id,code,name,is_biopsy)
 values(co,'fixture-091-alt','Fictício',true) returning id into other_proc;
 insert into lc_private.care_orders(company_id,branch_id,patient_id,context_id,staff_id,category_id,procedure_id,instructions,ordered_at)
 values(co,unit_id,patient,context_id,member_id,category,proc,'Fictícia',clock_timestamp()) returning id into biopsy_order;
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,care_order_id)
 values(co,(a->>'oncology_case_id')::uuid,unit_id,patient,member_id,category,
  gen_random_uuid(),'biopsy_requested',clock_timestamp(),'Fictícia',biopsy_order) returning id into biopsy;

 begin
  perform pg_temp.biopsy_demand(a,proc,biopsy);
  raise exception 'biopsy accepted without case referral';
 exception when check_violation then
  if position('scoped oncology order and referral' in sqlerrm)=0 then raise; end if;
 end;
 perform pg_temp.queue_event(a,'diagnostic_referral',clock_timestamp(),jsonb_build_object('regulation_id',a->'designated_request'));
 begin
  perform pg_temp.biopsy_demand(a,proc,null);
  raise exception 'biopsy accepted without clinical order';
 exception when check_violation then
  if position('requires a biopsy order event' in sqlerrm)=0 then raise; end if;
 end;
 begin
  perform pg_temp.biopsy_demand(a,other_proc,biopsy);
  raise exception 'biopsy accepted with another procedure';
 exception when check_violation then
  if position('scoped oncology order and referral' in sqlerrm)=0 then raise; end if;
 end;
 insert into lc_private.care_procedure_catalog(company_id,code,name,is_biopsy)
 values((b->>'company_id')::uuid,'fixture-091','Fictício',true) returning id into other_proc;
 begin
  perform pg_temp.biopsy_demand(b,other_proc,biopsy);
  raise exception 'biopsy accepted in another company';
 exception when check_violation then
  if position('scoped oncology order and referral' in sqlerrm)=0 then raise; end if;
 end;

 demand:=pg_temp.biopsy_demand(a,proc,biopsy);
 begin
  perform pg_temp.biopsy_demand(a,proc,biopsy);
  raise exception 'duplicate link accepted';
 exception when unique_violation then
  if position('oncology_biopsy_demand_event_idx' in sqlerrm)=0 then raise; end if;
 end;
 perform pg_temp.reject_oncology_queue(a,demand,(b->>'suspicion')::uuid,'scoped clinical milestone');
 queue_id:=pg_temp.enroll_oncology(a,demand,(a->>'suspicion')::uuid);
 if not exists(select from lc_private.municipal_oncology_biopsy_queue v where v.entry_id=queue_id
  and v.order_id=biopsy_order and v.queue_status='waiting' and v.latest_documented_execution_id is null)
 then raise exception 'missing unexecuted biopsy'; end if;

 attempt_at:=clock_timestamp();
 insert into lc_private.care_executions(company_id,branch_id,patient_id,context_id,staff_id,category_id,order_id,performed_at,outcome,notes,recorded_at)
 values(co,unit_id,patient,context_id,member_id,category,biopsy_order,attempt_at,'partial','Fictícia',clock_timestamp())
 returning id into execution_id;
 insert into lc_private.municipal_oncology_case_events(company_id,case_id,branch_id,patient_id,staff_id,category_id,
  event_key,event_kind,event_at,notes,related_event_id,care_execution_id)
 values(co,(a->>'oncology_case_id')::uuid,unit_id,patient,member_id,category,
  gen_random_uuid(),'biopsy_execution_recorded',clock_timestamp(),'Fictícia',biopsy,execution_id);
 if not exists(select from lc_private.municipal_oncology_biopsy_queue v where v.entry_id=queue_id
  and v.latest_documented_execution_id=execution_id and v.latest_documented_outcome='partial')
 then raise exception 'missing partial execution'; end if;
end
$$;
set local role authenticated;
do $$
begin
 perform from lc_private.municipal_oncology_biopsy_queue;
 raise exception 'authenticated unexpectedly read biopsy queue';
exception when insufficient_privilege then null;
end
$$;
reset role;
rollback;
do $$
begin
 if exists(select from lc_private.municipal_oncology_biopsy_queue) then raise exception 'fixtures survived rollback'; end if;
end
$$;
