-- 109: maintain the oncology case team in its existing append-only history.
alter table lc_private.municipal_oncology_case_events
 add column oncology_team_staff_id uuid,
 add column oncology_team_category_id uuid,
 add column oncology_team_specialty_id uuid,
 add column oncology_team_prior_event_id uuid,
 add column oncology_team_care_assignment_id uuid,
 drop constraint municipal_oncology_case_event_kind_check,
 add constraint municipal_oncology_case_event_kind_check check(event_kind in (
  'registration_review','navigation_contact','care_coordination','closure',
  'suspicion_recorded','diagnostic_evidence_added','diagnostic_exam_requested','diagnostic_report_recorded',
  'biopsy_requested','biopsy_execution_recorded','diagnostic_pending_opened','diagnostic_pending_resolved',
  'diagnostic_referral','diagnosis_confirmed','deadline_opened','deadline_completed','diagnostic_classification_recorded','clinical_stage_recorded',
  'navigation_assignment','navigation_release','navigation_task_opened','navigation_task_resolved','navigation_task_cancelled','treatment_started',
  'chemotherapy_order_linked','chemotherapy_session_recorded',
  'radiotherapy_order_linked','radiotherapy_fraction_recorded',
  'surgery_order_linked','surgery_execution_recorded',
  'systemic_order_linked','systemic_execution_recorded','systemic_followup_recorded','oncology_prescription_linked',
  'oncology_team_member_assigned','oncology_team_member_released')),
 add constraint oncology_team_member_branch_fk foreign key(company_id,branch_id,oncology_team_staff_id)
  references public.staff_branches(company_id,branch_id,staff_id),
 add constraint oncology_team_member_category_fk foreign key(company_id,oncology_team_staff_id,oncology_team_category_id)
  references lc_private.health_staff_categories(company_id,staff_id,category_id),
 add constraint oncology_team_member_specialty_fk foreign key(company_id,oncology_team_staff_id,oncology_team_category_id,oncology_team_specialty_id)
  references lc_private.health_staff_specialties(company_id,staff_id,category_id,specialty_id),
 add constraint oncology_team_prior_event_fk foreign key(company_id,oncology_team_prior_event_id)
  references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_team_care_assignment_fk foreign key(oncology_team_care_assignment_id)
  references lc_private.clinical_care_assignments(id),
 add constraint oncology_team_event_fields_check check (
  (oncology_team_staff_id is not null)=(event_kind='oncology_team_member_assigned')
  and (oncology_team_category_id is not null)=(event_kind='oncology_team_member_assigned')
  and (oncology_team_prior_event_id is not null)=(event_kind='oncology_team_member_released')
  and (event_kind='oncology_team_member_assigned' or
       num_nonnulls(oncology_team_specialty_id,oncology_team_care_assignment_id)=0)
 );
create index oncology_team_case_member_idx
 on lc_private.municipal_oncology_case_events(company_id,case_id,oncology_team_staff_id,oncology_team_category_id)
 where oncology_team_staff_id is not null;
create index oncology_team_member_branch_idx
 on lc_private.municipal_oncology_case_events(company_id,branch_id,oncology_team_staff_id)
 where oncology_team_staff_id is not null;
create index oncology_team_member_category_specialty_idx
 on lc_private.municipal_oncology_case_events(company_id,oncology_team_staff_id,oncology_team_category_id,oncology_team_specialty_id)
 where oncology_team_staff_id is not null;
create unique index oncology_team_release_idx
 on lc_private.municipal_oncology_case_events(company_id,oncology_team_prior_event_id)
 where oncology_team_prior_event_id is not null;
create index oncology_team_care_assignment_idx
 on lc_private.municipal_oncology_case_events(oncology_team_care_assignment_id)
 where oncology_team_care_assignment_id is not null;

create function lc_private.guard_oncology_case_team()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.event_kind not in ('oncology_team_member_assigned','oncology_team_member_released') then return new; end if;
 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology team documentation requires read committed' using errcode='25001';
 end if;

 -- The 081 case lock serializes assignment, release and case closure.
 if new.event_kind='oncology_team_member_assigned' then
  if not exists (
   select from lc_private.health_staff_categories category
   join lc_private.health_professional_categories type on (type.company_id,type.id)=(category.company_id,category.category_id)
   where (category.company_id,category.staff_id,category.category_id)=
    (new.company_id,new.oncology_team_staff_id,new.oncology_team_category_id)
    and category.active and type.active
    and lc_private.clinical_documentation_actor_active(new.company_id,new.branch_id,new.oncology_team_staff_id)
  ) then raise exception 'oncology team member requires an active category and same-unit affiliation' using errcode='23514'; end if;
  if new.oncology_team_specialty_id is not null and not exists (
   select from lc_private.health_staff_specialties s
   join lc_private.health_specialties specialty on (specialty.company_id,specialty.category_id,specialty.id)=
    (s.company_id,s.category_id,s.specialty_id)
   where (s.company_id,s.staff_id,s.category_id,s.specialty_id)=
    (new.company_id,new.oncology_team_staff_id,new.oncology_team_category_id,new.oncology_team_specialty_id)
    and specialty.active and s.verification_status='verified' and s.verified_at<=new.event_at
  ) then raise exception 'oncology team specialty requires a verified assignment' using errcode='23514'; end if;
  if new.oncology_team_care_assignment_id is not null and not exists (
   select from lc_private.clinical_care_assignments a
   where (a.company_id,a.branch_id,a.patient_id,a.staff_id,a.id)=
    (new.company_id,new.branch_id,new.patient_id,new.oncology_team_staff_id,new.oncology_team_care_assignment_id)
    and a.assigned_at<=new.event_at and (a.expires_at is null or a.expires_at>new.recorded_at)
    and (a.revoked_at is null or a.revoked_at>new.recorded_at)
   for share
  ) then raise exception 'oncology team care assignment is unavailable or outside scope' using errcode='23514'; end if;
  if exists (
   select from lc_private.municipal_oncology_case_events a
   where (a.company_id,a.case_id,a.oncology_team_staff_id,a.oncology_team_category_id)=
    (new.company_id,new.case_id,new.oncology_team_staff_id,new.oncology_team_category_id)
    and not exists(select from lc_private.municipal_oncology_case_events r
                   where (r.company_id,r.oncology_team_prior_event_id)=(a.company_id,a.id))
  ) then raise exception 'oncology team member already has an open assignment in this category' using errcode='23514'; end if;

 elsif not exists (
  select from lc_private.municipal_oncology_case_events a
  where (a.company_id,a.case_id,a.branch_id,a.patient_id,a.id)=
   (new.company_id,new.case_id,new.branch_id,new.patient_id,new.oncology_team_prior_event_id)
   and a.event_kind='oncology_team_member_assigned' and a.event_at<=new.event_at
 ) then raise exception 'oncology team release requires an assignment in the same case' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zzzzzzz_oncology_case_team_guard before insert on lc_private.municipal_oncology_case_events
 for each row execute function lc_private.guard_oncology_case_team();
revoke all on function lc_private.guard_oncology_case_team() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_case_team_status
with (security_invoker=true,security_barrier=true) as
select a.company_id,a.branch_id,a.case_id,a.id as assignment_event_id,a.oncology_team_staff_id as staff_id,
 a.oncology_team_category_id as category_id,a.oncology_team_specialty_id as specialty_id,
 a.event_at as assigned_at,r.event_at as released_at,a.oncology_team_care_assignment_id,
 case when r.id is not null then 'released'
      when closed.id is not null then 'case_closed'
      when type.active is distinct from true or category.active is distinct from true
        or not lc_private.clinical_documentation_actor_active(a.company_id,a.branch_id,a.oncology_team_staff_id)
        or (a.oncology_team_specialty_id is not null and
            (specialty.active is distinct from true or s.verification_status is distinct from 'verified'))
       then 'professional_review_required'
      else 'assigned' end as membership_status,
 case when a.oncology_team_care_assignment_id is null then 'not_linked'
      when care.id is null or care.assigned_at>statement_timestamp()
        or care.expires_at<=statement_timestamp() or care.revoked_at<=statement_timestamp() then 'unavailable'
      else 'linked_current' end as care_assignment_status
from lc_private.municipal_oncology_case_events a
left join lc_private.municipal_oncology_case_events r on (r.company_id,r.oncology_team_prior_event_id)=(a.company_id,a.id)
left join lc_private.municipal_oncology_case_events closed
 on (closed.company_id,closed.case_id)=(a.company_id,a.case_id) and closed.event_kind='closure'
join lc_private.health_staff_categories category on (category.company_id,category.staff_id,category.category_id)=
 (a.company_id,a.oncology_team_staff_id,a.oncology_team_category_id)
join lc_private.health_professional_categories type on (type.company_id,type.id)=(category.company_id,category.category_id)
left join lc_private.health_staff_specialties s on (s.company_id,s.staff_id,s.category_id,s.specialty_id)=
 (a.company_id,a.oncology_team_staff_id,a.oncology_team_category_id,a.oncology_team_specialty_id)
left join lc_private.health_specialties specialty on (specialty.company_id,specialty.category_id,specialty.id)=
 (s.company_id,s.category_id,s.specialty_id)
left join lc_private.clinical_care_assignments care on
 (care.company_id,care.branch_id,care.patient_id,care.staff_id,care.id)=
 (a.company_id,a.branch_id,a.patient_id,a.oncology_team_staff_id,a.oncology_team_care_assignment_id)
where a.event_kind='oncology_team_member_assigned';
revoke all on lc_private.municipal_oncology_case_team_status from public,anon,authenticated,service_role;
