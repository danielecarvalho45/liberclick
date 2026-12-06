-- 086: oncology navigation over the existing case history, without new tables.
alter table lc_private.municipal_oncology_case_events
 add column navigator_staff_id uuid,
 add column navigation_assignment_id uuid,
 add column navigation_task_id uuid,
 add column navigation_source_id uuid,
 add column navigation_task_label text,
 add column navigation_target_on date,
 add column navigation_contact_outcome text,
 drop constraint municipal_oncology_case_event_kind_check,
 add constraint municipal_oncology_case_event_kind_check check(event_kind in (
  'registration_review','navigation_contact','care_coordination','closure',
  'suspicion_recorded','diagnostic_evidence_added','diagnostic_exam_requested','diagnostic_report_recorded',
  'biopsy_requested','biopsy_execution_recorded','diagnostic_pending_opened','diagnostic_pending_resolved',
  'diagnostic_referral','diagnosis_confirmed','deadline_opened','deadline_completed','diagnostic_classification_recorded','clinical_stage_recorded',
  'navigation_assignment','navigation_release','navigation_task_opened','navigation_task_resolved','navigation_task_cancelled')),
 add constraint oncology_navigator_scope_fk foreign key(company_id,branch_id,navigator_staff_id)
  references public.staff_branches(company_id,branch_id,staff_id),
 add constraint oncology_navigation_assignment_fk foreign key(company_id,navigation_assignment_id)
  references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_navigation_task_fk foreign key(company_id,navigation_task_id)
  references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_navigation_source_fk foreign key(company_id,navigation_source_id)
  references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_navigation_fields_check check (
  (navigator_staff_id is not null)=(event_kind='navigation_assignment')
  and (navigation_contact_outcome is null or (event_kind='navigation_contact'
    and navigation_contact_outcome in ('reached','not_reached','declined')))
  and (event_kind<>'navigation_contact' or (navigation_contact_outcome is null)=(navigation_assignment_id is null))
  and (event_kind not in ('navigation_release','navigation_task_opened','navigation_task_resolved','navigation_task_cancelled')
    or navigation_assignment_id is not null)
  and (navigation_assignment_id is null or event_kind in ('navigation_assignment','navigation_release','navigation_contact',
    'navigation_task_opened','navigation_task_resolved','navigation_task_cancelled'))
  and (navigation_task_id is not null)=(event_kind in ('navigation_task_resolved','navigation_task_cancelled'))
  and (navigation_task_label is not null)=(event_kind='navigation_task_opened')
  and (navigation_task_label is null or length(btrim(navigation_task_label))>0)
  and (num_nonnulls(navigation_source_id,navigation_target_on)=0 or event_kind='navigation_task_opened')
 );

create unique index oncology_navigation_first_assignment_idx
 on lc_private.municipal_oncology_case_events(company_id,case_id)
 where event_kind='navigation_assignment' and navigation_assignment_id is null;
create unique index oncology_navigation_assignment_successor_idx
 on lc_private.municipal_oncology_case_events(company_id,navigation_assignment_id)
 where event_kind in ('navigation_assignment','navigation_release') and navigation_assignment_id is not null;
create unique index oncology_navigation_task_terminal_idx
 on lc_private.municipal_oncology_case_events(company_id,navigation_task_id) where navigation_task_id is not null;
create index oncology_navigation_assignee_idx
 on lc_private.municipal_oncology_case_events(company_id,branch_id,navigator_staff_id) where navigator_staff_id is not null;
create index oncology_navigation_assignment_idx
 on lc_private.municipal_oncology_case_events(company_id,navigation_assignment_id) where navigation_assignment_id is not null;
create index oncology_navigation_source_idx
 on lc_private.municipal_oncology_case_events(company_id,navigation_source_id) where navigation_source_id is not null;

create function lc_private.guard_oncology_navigation()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 latest lc_private.municipal_oncology_case_events%rowtype;
 task lc_private.municipal_oncology_case_events%rowtype;
 source lc_private.municipal_oncology_case_events%rowtype;
begin
 if new.event_kind not in ('navigation_assignment','navigation_release','navigation_contact',
   'navigation_task_opened','navigation_task_resolved','navigation_task_cancelled') then return new; end if;
 -- Preserve the historical contact events from 081 when no structured outcome was declared.
 if new.event_kind='navigation_contact' and new.navigation_assignment_id is null then return new; end if;
 new.recorded_at:=clock_timestamp();
 if new.event_at>new.recorded_at then
  raise exception 'oncology navigation event cannot be in the future' using errcode='23514';
 end if;

 -- The case is already locked by 081, and 083's event ordering protects stale snapshots.
 select * into latest from lc_private.municipal_oncology_case_events e
 where (e.company_id,e.case_id,e.branch_id,e.patient_id)=(new.company_id,new.case_id,new.branch_id,new.patient_id)
  and e.event_kind in ('navigation_assignment','navigation_release')
 order by e.event_no desc limit 1;
 if new.navigation_assignment_id is distinct from latest.id then
  raise exception 'navigation requires the latest assignment state for this case and unit' using errcode='23514';
 end if;

 if new.event_kind='navigation_assignment' then
  if not lc_private.clinical_documentation_actor_active(new.company_id,new.branch_id,new.navigator_staff_id) then
   raise exception 'active navigator in the same unit required' using errcode='23514';
  end if;
  return new;
 end if;

 if latest.event_kind is distinct from 'navigation_assignment' then
  raise exception 'navigation requires an active assignment' using errcode='23514';
 end if;
 if new.event_kind='navigation_release' then return new; end if;
 if new.staff_id is distinct from latest.navigator_staff_id then
  raise exception 'only the assigned navigator may record this action' using errcode='23514';
 end if;

 if new.event_kind='navigation_task_opened' then
  if new.navigation_target_on is not null and
   new.navigation_target_on<(new.event_at at time zone 'America/Sao_Paulo')::date then
   raise exception 'navigation target precedes task opening' using errcode='23514';
  end if;
  if new.navigation_source_id is not null then
   select * into source from lc_private.municipal_oncology_case_events e
   where (e.company_id,e.case_id,e.branch_id,e.patient_id,e.id)=
         (new.company_id,new.case_id,new.branch_id,new.patient_id,new.navigation_source_id)
     and e.event_kind in ('deadline_opened','diagnostic_pending_opened','diagnostic_referral')
     and e.event_at<=new.event_at;
   if source.id is null or (source.event_kind='deadline_opened' and new.navigation_target_on is not null) then
    raise exception 'invalid navigation source or duplicated deadline date' using errcode='23514';
   end if;
  end if;
 elsif new.event_kind in ('navigation_task_resolved','navigation_task_cancelled') then
  select * into task from lc_private.municipal_oncology_case_events e
  where (e.company_id,e.case_id,e.branch_id,e.patient_id,e.id)=
        (new.company_id,new.case_id,new.branch_id,new.patient_id,new.navigation_task_id)
    and e.event_kind='navigation_task_opened' and e.event_at<=new.event_at;
  if task.id is null then raise exception 'invalid navigation task for this case and unit' using errcode='23514'; end if;
 end if;
 return new;
end
$$;

create trigger zzzzzz_oncology_navigation_guard before insert
 on lc_private.municipal_oncology_case_events for each row execute function lc_private.guard_oncology_navigation();
revoke all on function lc_private.guard_oncology_navigation() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_navigation_tasks with
 (security_invoker=true,security_barrier=true) as
select task.company_id,task.branch_id,task.case_id,task.id,task.navigation_task_label,
 task.event_at as opened_at,coalesce(source.deadline_due_on,task.navigation_target_on) as target_on,
 task.navigation_source_id,
 case when terminal.event_kind='navigation_task_resolved' then 'resolved'
      when terminal.event_kind='navigation_task_cancelled' then 'cancelled'
      when closure.id is not null then 'case_closed_pending'
      else 'open' end as status,
 terminal.event_at as concluded_at,
 case when latest.event_kind='navigation_assignment' and closure.id is null
        and lc_private.clinical_documentation_actor_active(task.company_id,task.branch_id,latest.navigator_staff_id)
      then latest.navigator_staff_id end as current_navigator_staff_id
from lc_private.municipal_oncology_case_events task
left join lc_private.municipal_oncology_case_events source
 on (source.company_id,source.id)=(task.company_id,task.navigation_source_id)
left join lc_private.municipal_oncology_case_events terminal
 on (terminal.company_id,terminal.navigation_task_id)=(task.company_id,task.id)
left join lc_private.municipal_oncology_case_events closure
 on (closure.company_id,closure.case_id)=(task.company_id,task.case_id) and closure.event_kind='closure'
left join lateral (
 select e.event_kind,e.navigator_staff_id from lc_private.municipal_oncology_case_events e
 where (e.company_id,e.case_id)=(task.company_id,task.case_id)
  and e.event_kind in ('navigation_assignment','navigation_release')
 order by e.event_no desc limit 1
) latest on true
where task.event_kind='navigation_task_opened';
revoke all on lc_private.municipal_oncology_navigation_tasks from public,anon,authenticated,service_role;
