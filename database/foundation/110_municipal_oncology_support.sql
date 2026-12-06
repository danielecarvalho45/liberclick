-- 110: document oncology support needs through existing navigation tasks and municipal services.
alter table lc_private.municipal_oncology_case_events
 add column oncology_support_service_id uuid,
 add column oncology_support_need_entry_id uuid,
 add constraint oncology_support_service_fk foreign key(company_id,branch_id,oncology_support_service_id)
  references lc_private.municipal_health_services(company_id,branch_id,service_id),
 add constraint oncology_support_need_fk foreign key(oncology_support_need_entry_id)
  references lc_private.clinical_record_entries(id),
 add constraint oncology_support_fields_check check (
  (oncology_support_service_id is null)=(oncology_support_need_entry_id is null)
  and (oncology_support_service_id is null or event_kind='navigation_task_opened')
 );
create index oncology_support_service_idx
 on lc_private.municipal_oncology_case_events(company_id,branch_id,oncology_support_service_id)
 where oncology_support_service_id is not null;
create index oncology_support_need_idx
 on lc_private.municipal_oncology_case_events(oncology_support_need_entry_id,company_id,case_id,oncology_support_service_id)
 where oncology_support_need_entry_id is not null;

create function lc_private.guard_oncology_support_task()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.oncology_support_service_id is null then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology support needs read committed' using errcode='25001';
 end if;

 -- The case lock and assigned navigator check are already applied by 081 and 086.
 if not lc_private.clinical_documentation_actor_active(new.company_id,new.branch_id,new.staff_id)
  or not exists (
   select from lc_private.municipal_health_services m
   join public.branch_services b on (b.company_id,b.branch_id,b.service_id)=(m.company_id,m.branch_id,m.service_id)
   join public.services s on (s.company_id,s.id)=(m.company_id,m.service_id)
   where (m.company_id,m.branch_id,m.service_id)=(new.company_id,new.branch_id,new.oncology_support_service_id)
    and m.enabled and b.active and s.active
   for share of m,b,s
  ) then raise exception 'oncology support requires an active navigator and enabled same-unit service' using errcode='23514'; end if;
 if not exists (
  select from lc_private.clinical_record_entries note
  where (note.company_id,note.branch_id,note.patient_id,note.id)=
    (new.company_id,new.branch_id,new.patient_id,new.oncology_support_need_entry_id)
   and note.entry_type in ('progress','condition') and note.clinical_at<=new.event_at and note.recorded_at<=new.recorded_at
   and not exists(select from lc_private.clinical_record_entries revision where revision.previous_entry_id=note.id)
 ) then raise exception 'oncology support requires current same-unit clinical documentation' using errcode='23514'; end if;
 if exists (
  select from lc_private.municipal_oncology_case_events task
  where (task.company_id,task.case_id,task.oncology_support_service_id,task.oncology_support_need_entry_id)=
    (new.company_id,new.case_id,new.oncology_support_service_id,new.oncology_support_need_entry_id)
   and not exists (select from lc_private.municipal_oncology_case_events terminal
                    where (terminal.company_id,terminal.navigation_task_id)=(task.company_id,task.id))
 ) then raise exception 'oncology support already has an open task for this need and service' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zzzzzzz_oncology_support_task_guard before insert on lc_private.municipal_oncology_case_events
 for each row execute function lc_private.guard_oncology_support_task();
revoke all on function lc_private.guard_oncology_support_task() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_support_tasks
with (security_invoker=true,security_barrier=true) as
select t.company_id,t.branch_id,t.case_id,t.id as task_id,e.oncology_support_service_id as service_id,
       e.oncology_support_need_entry_id as need_entry_id,e.navigation_regulation_queue_id,
       t.current_navigator_staff_id,t.opened_at,t.target_on,t.status as task_status,t.concluded_at,
       (m.enabled and b.active and s.active and u.active) as service_currently_available,
       exists (select from lc_private.clinical_record_entries revision
               where revision.previous_entry_id=e.oncology_support_need_entry_id) as evidence_review_required
from lc_private.municipal_oncology_case_events e
join lc_private.municipal_oncology_navigation_tasks t on (t.company_id,t.branch_id,t.case_id,t.id)=
 (e.company_id,e.branch_id,e.case_id,e.id)
join lc_private.municipal_health_services m on (m.company_id,m.branch_id,m.service_id)=
 (e.company_id,e.branch_id,e.oncology_support_service_id)
join public.branch_services b on (b.company_id,b.branch_id,b.service_id)=(m.company_id,m.branch_id,m.service_id)
join public.services s on (s.company_id,s.id)=(m.company_id,m.service_id)
join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(m.company_id,m.branch_id);
revoke all on lc_private.municipal_oncology_support_tasks from public,anon,authenticated,service_role;
