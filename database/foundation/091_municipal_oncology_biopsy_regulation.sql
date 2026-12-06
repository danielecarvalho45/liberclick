-- 091: link a regulated procedural demand to the canonical oncology biopsy order event.
alter table lc_private.municipal_regulation_demand_items
 add column oncology_biopsy_event_id uuid,
 add constraint oncology_biopsy_demand_event_fk foreign key(company_id,oncology_biopsy_event_id)
 references lc_private.municipal_oncology_case_events(company_id,id);
create unique index oncology_biopsy_demand_event_idx
 on lc_private.municipal_regulation_demand_items(company_id,oncology_biopsy_event_id)
 where oncology_biopsy_event_id is not null;

create function lc_private.guard_oncology_biopsy_demand()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 request lc_private.municipal_regulation_requests%rowtype;
 biopsy_catalogued boolean;
begin
 select * into request from lc_private.municipal_regulation_requests r
 where (r.company_id,r.id)=(new.company_id,new.request_id);
 if new.oncology_biopsy_event_id is null then
  if request.oncology_designation_id is not null and new.demand_kind='surgery' then
   select p.is_biopsy into biopsy_catalogued from lc_private.care_procedure_catalog p
   where (p.company_id,p.id)=(new.company_id,new.procedure_id) for share;
   if biopsy_catalogued then
    raise exception 'oncology biopsy demand requires a biopsy order event' using errcode='23514';
   end if;
  end if;
  return new;
 end if;

 if request.oncology_designation_id is null or new.demand_kind<>'surgery' or new.quantity<>1
  or not exists (
   select from lc_private.municipal_oncology_case_events e
   join lc_private.municipal_oncology_cases c
    on (c.company_id,c.id,c.branch_id,c.patient_id)=(e.company_id,e.case_id,e.branch_id,e.patient_id)
   join lc_private.care_orders o
    on (o.company_id,o.branch_id,o.patient_id,o.id)=(e.company_id,e.branch_id,e.patient_id,e.care_order_id)
   join lc_private.care_procedure_catalog p on (p.company_id,p.id)=(o.company_id,o.procedure_id)
   where (e.company_id,e.id,e.branch_id,c.citizen_id) =
         (new.company_id,new.oncology_biopsy_event_id,request.requesting_branch_id,request.citizen_id)
     and e.event_kind='biopsy_requested' and p.is_biopsy
     and o.procedure_id=new.procedure_id and o.status<>'cancelled'
     and e.event_at<=new.recorded_at and e.recorded_at<=new.recorded_at
     and (c.regulation_id=request.id or exists (
      select from lc_private.municipal_oncology_case_events r
      where (r.company_id,r.case_id,r.regulation_id)=(e.company_id,e.case_id,request.id)
        and r.event_kind='diagnostic_referral'
        and r.event_at<=new.recorded_at and r.recorded_at<=new.recorded_at))
   for share of o,p
  ) then
  raise exception 'biopsy demand requires a matching, scoped oncology order and referral' using errcode='23514';
 end if;
 return new;
end
$$;
create trigger z_oncology_biopsy_demand_guard before insert on lc_private.municipal_regulation_demand_items
 for each row execute function lc_private.guard_oncology_biopsy_demand();

create function lc_private.guard_oncology_biopsy_queue()
returns trigger language plpgsql security invoker set search_path='' as $$
declare biopsy_id uuid;
begin
 select d.oncology_biopsy_event_id into biopsy_id from lc_private.municipal_regulation_demand_items d
 where (d.company_id,d.id,d.request_id)=(new.company_id,new.demand_id,new.request_id);
 if biopsy_id is not null and not exists (
  select from lc_private.municipal_oncology_case_events b
  join lc_private.municipal_oncology_case_events m on (m.company_id,m.case_id,m.branch_id,m.patient_id)=
   (b.company_id,b.case_id,b.branch_id,b.patient_id)
  join lc_private.care_orders o on (o.company_id,o.id)=(b.company_id,b.care_order_id)
  where (b.company_id,b.id,m.id)=(new.company_id,biopsy_id,new.oncology_milestone_id)
    and o.status<>'cancelled'
  for share of o
 ) then raise exception 'biopsy queue requires the same case and an uncancelled order' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zzzz_oncology_biopsy_queue_guard before insert on lc_private.municipal_regulation_queue_entries
 for each row execute function lc_private.guard_oncology_biopsy_queue();
revoke all on function lc_private.guard_oncology_biopsy_demand(),lc_private.guard_oncology_biopsy_queue()
 from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_biopsy_queue
with (security_invoker=true,security_barrier=true) as
select q.company_id,q.branch_id,q.case_id,q.request_id,q.entry_id,q.status as queue_status,
       b.id as biopsy_event_id,o.id as order_id,o.procedure_id,o.status as order_status,
       x.id as latest_documented_execution_id,x.outcome as latest_documented_outcome,x.performed_at
from lc_private.municipal_oncology_regulation_queue q
join lc_private.municipal_regulation_demand_items d on (d.company_id,d.id,d.request_id)=
 (q.company_id,q.demand_id,q.request_id)
join lc_private.municipal_oncology_case_events b on (b.company_id,b.id,b.case_id)=
 (d.company_id,d.oncology_biopsy_event_id,q.case_id)
join lc_private.care_orders o on (o.company_id,o.id)=(b.company_id,b.care_order_id)
left join lateral (
 select execution.id,execution.outcome,execution.performed_at
 from lc_private.municipal_oncology_case_events e
 join lc_private.care_executions execution on (execution.company_id,execution.id)=(e.company_id,e.care_execution_id)
 where (e.company_id,e.case_id,e.related_event_id)=(b.company_id,b.case_id,b.id)
   and e.event_kind='biopsy_execution_recorded'
 order by execution.performed_at desc,e.event_no desc limit 1
) x on true;
revoke all on lc_private.municipal_oncology_biopsy_queue from public,anon,authenticated,service_role;
