-- 098: explicit navigation-task links to the existing oncology regulation queue.
alter table lc_private.municipal_oncology_case_events
 add column navigation_regulation_queue_id uuid,
 add constraint oncology_navigation_regulation_queue_fk foreign key(company_id,navigation_regulation_queue_id)
 references lc_private.municipal_regulation_queue_entries(company_id,id),
 add constraint oncology_navigation_regulation_fields_check check (
  navigation_regulation_queue_id is null or event_kind='navigation_task_opened'
 );
create index oncology_navigation_regulation_queue_idx
 on lc_private.municipal_oncology_case_events(company_id,navigation_regulation_queue_id)
 where navigation_regulation_queue_id is not null;

create function lc_private.guard_oncology_regulation_navigation()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.navigation_regulation_queue_id is null then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'regulated oncology navigation requires read committed' using errcode='25001';
 end if;

 -- 081 and 086 have already checked the case and navigator. 093 uses this row lock for withdrawals.
 perform 1 from lc_private.municipal_regulation_queue_entries q
 where (q.company_id,q.id)=(new.company_id,new.navigation_regulation_queue_id)
   and q.oncology_milestone_id is not null
 for update;
 if not found or not exists (
  select from lc_private.municipal_oncology_regulation_queue q
  join lc_private.municipal_oncology_case_events milestone on (milestone.company_id,milestone.id)=
   (q.company_id,q.enrollment_milestone_id)
  left join lc_private.municipal_oncology_case_events source on (source.company_id,source.id)=
   (q.company_id,new.navigation_source_id)
  where (q.company_id,q.entry_id,q.case_id,q.branch_id,milestone.patient_id)=
   (new.company_id,new.navigation_regulation_queue_id,new.case_id,new.branch_id,new.patient_id)
   and q.status in ('waiting','central_unavailable')
   and q.enrolled_at<=new.event_at
   and (source.event_kind is distinct from 'diagnostic_referral' or source.regulation_id=q.request_id)
 ) or not lc_private.clinical_documentation_actor_active(new.company_id,new.branch_id,new.staff_id) then
  raise exception 'regulated navigation requires an active navigator and a scoped, unwithdrawn queue entry' using errcode='23514';
 end if;
 return new;
end
$$;
create trigger zzzzzzz_oncology_regulation_navigation_guard before insert
 on lc_private.municipal_oncology_case_events for each row
 execute function lc_private.guard_oncology_regulation_navigation();
revoke all on function lc_private.guard_oncology_regulation_navigation() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_regulation_navigation_tasks
with (security_invoker=true,security_barrier=true) as
select q.company_id,q.branch_id,q.center_id,q.case_id,q.request_id,q.entry_id,
 q.current_phase,q.status as queue_status,t.id as navigation_task_id,t.opened_at,t.target_on,
 t.current_navigator_staff_id,t.status as navigation_task_status,t.concluded_at
from lc_private.municipal_oncology_case_events e
join lc_private.municipal_oncology_navigation_tasks t on (t.company_id,t.branch_id,t.case_id,t.id)=
 (e.company_id,e.branch_id,e.case_id,e.id)
join lc_private.municipal_oncology_regulation_queue q on (q.company_id,q.branch_id,q.case_id,q.entry_id)=
 (e.company_id,e.branch_id,e.case_id,e.navigation_regulation_queue_id);
revoke all on lc_private.municipal_oncology_regulation_navigation_tasks from public,anon,authenticated,service_role;
