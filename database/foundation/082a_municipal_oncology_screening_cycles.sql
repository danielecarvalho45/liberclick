-- Corrective extension to 082. The investigation module remains separate.
alter table lc_private.municipal_oncology_screening_cases
  add column screening_kind text,
  add column previous_case_id uuid;
alter table lc_private.municipal_oncology_screening_events
  add column event_no bigint,
  add column cycle_id uuid,
  add column review_id uuid,
  add column revised_eligibility text,
  add column lab_item_id uuid references lc_private.lab_request_items(id),
  add column lab_sample_id uuid references lc_private.lab_samples(id),
  add column imaging_item_id uuid references lc_private.imaging_request_items(id),
  add column imaging_acquisition_id uuid references lc_private.imaging_acquisitions(id),
  add column imaging_report_id uuid references lc_private.imaging_reports(id),
  add column encounter_id uuid references lc_private.clinical_encounters(id),
  add column external_exam_ref uuid,
  add column external_report_ref uuid;

-- Reconcile historical cycles explicitly if the deployment target has records.
-- ALTER TABLE above holds the write locks until the migration ends.
do $$
begin
  if exists (select from lc_private.municipal_oncology_screening_cases)
     or exists (select from lc_private.municipal_oncology_screening_events) then
    raise exception 'reconcile existing screening episodes before enabling cycle constraints';
  end if;
end
$$;

alter table lc_private.municipal_oncology_screening_cases
  alter column screening_kind set not null,
  add constraint municipal_screening_episode_key
    unique nulls not distinct (company_id,citizen_id,screening_kind,previous_case_id),
  add constraint municipal_screening_previous_case_fk
    foreign key (company_id,previous_case_id)
    references lc_private.municipal_oncology_screening_cases(company_id,id);
create index municipal_screening_previous_case_idx
  on lc_private.municipal_oncology_screening_cases(company_id,previous_case_id)
  where previous_case_id is not null;

alter table lc_private.municipal_oncology_screening_events
  alter column event_no set not null,
  drop constraint municipal_oncology_screening_events_event_kind_check,
  add constraint municipal_screening_event_kind_check check (event_kind in
    ('eligibility_reassessed','outreach','invited','accepted','declined','exam_requested',
     'exam_completed','exam_cancelled','result_reviewed','investigation_referred','closed')),
  add constraint municipal_screening_event_order unique(company_id,case_id,event_no),
  add constraint municipal_screening_event_case_identity unique(company_id,case_id,id),
  add constraint municipal_screening_cycle_fk
    foreign key (company_id,case_id,cycle_id)
    references lc_private.municipal_oncology_screening_events(company_id,case_id,id),
  add constraint municipal_screening_review_fk
    foreign key (company_id,case_id,review_id)
    references lc_private.municipal_oncology_screening_events(company_id,case_id,id),
  add constraint municipal_screening_validated_lab_report_fk
    foreign key (lab_report_id) references lc_private.lab_report_validations(report_id),
  add constraint municipal_screening_validated_imaging_report_fk
    foreign key (imaging_report_id) references lc_private.imaging_report_validations(report_id),
  add constraint municipal_screening_cycle_stage_check check (
    (cycle_id is not null) = (event_kind in
      ('exam_requested','exam_completed','exam_cancelled','result_reviewed','investigation_referred'))
    and (event_kind <> 'exam_requested' or cycle_id = id)
    and (review_id is not null) = (event_kind = 'investigation_referred')
    and (revised_eligibility is not null) = (event_kind = 'eligibility_reassessed')
    and (revised_eligibility is null or revised_eligibility in ('eligible','not_eligible','needs_review'))
    and (event_kind = 'exam_requested' or
      num_nonnulls(lab_request_id,lab_item_id,imaging_item_id,external_exam_ref) = 0)
    and (event_kind = 'exam_completed' or num_nonnulls(lab_sample_id,imaging_acquisition_id) = 0)
    and (event_kind = 'result_reviewed' or
      num_nonnulls(lab_report_id,imaging_report_id,external_report_ref) = 0)
    and (encounter_id is null or event_kind in ('exam_completed','result_reviewed'))
    and (event_kind = 'investigation_referred' or num_nonnulls(regulation_id,oncology_case_id) = 0)
  );

create index municipal_screening_cycle_idx
  on lc_private.municipal_oncology_screening_events(company_id,case_id,cycle_id,event_no desc)
  where cycle_id is not null;
create index municipal_screening_review_idx
  on lc_private.municipal_oncology_screening_events(company_id,case_id,review_id)
  where review_id is not null;
create unique index municipal_screening_lab_item_cycle_idx
  on lc_private.municipal_oncology_screening_events(lab_item_id) where lab_item_id is not null;
create unique index municipal_screening_imaging_item_cycle_idx
  on lc_private.municipal_oncology_screening_events(imaging_item_id) where imaging_item_id is not null;
create unique index municipal_screening_external_cycle_idx
  on lc_private.municipal_oncology_screening_events(company_id,external_exam_ref)
  where external_exam_ref is not null;
create unique index municipal_screening_external_report_idx
  on lc_private.municipal_oncology_screening_events(company_id,external_report_ref)
  where external_report_ref is not null;
create index municipal_screening_lab_sample_idx
  on lc_private.municipal_oncology_screening_events(lab_sample_id) where lab_sample_id is not null;
create index municipal_screening_img_acquisition_idx
  on lc_private.municipal_oncology_screening_events(imaging_acquisition_id) where imaging_acquisition_id is not null;
create index municipal_screening_img_report_idx
  on lc_private.municipal_oncology_screening_events(imaging_report_id) where imaging_report_id is not null;
create index municipal_screening_encounter_idx
  on lc_private.municipal_oncology_screening_events(encounter_id) where encounter_id is not null;

create function lc_private.screening_report_is_current(
  p_company uuid, p_branch uuid, p_patient uuid, p_item uuid, p_completion uuid,
  p_report uuid, p_event_at timestamptz, p_completed_at timestamptz, p_is_lab boolean
) returns boolean language sql stable security invoker set search_path='' as $$
  select case when p_is_lab then exists (
    select 1 from lc_private.lab_reports r
    join lc_private.lab_report_validations v on v.report_id=r.id
    where (r.company_id,r.branch_id,r.patient_id,r.item_id,r.id)=
          (p_company,p_branch,p_patient,p_item,p_report)
      and p_completed_at<=r.created_at and r.created_at<=v.validated_at and v.validated_at<=p_event_at
      and exists (select 1 from lc_private.lab_results x where x.report_id=r.id and x.sample_id=p_completion)
      and not exists (
        select 1 from lc_private.lab_reports newer
        join lc_private.lab_report_validations nv on nv.report_id=newer.id
        where newer.item_id=r.item_id and newer.version>r.version
          and nv.validated_at<=p_event_at
      )
  ) else exists (
    select 1 from lc_private.imaging_reports r
    join lc_private.imaging_report_validations v on v.report_id=r.id
    where (r.company_id,r.branch_id,r.patient_id,r.item_id,r.acquisition_id,r.id)=
          (p_company,p_branch,p_patient,p_item,p_completion,p_report)
      and p_completed_at<=r.created_at and r.created_at<=v.validated_at and v.validated_at<=p_event_at
      and not exists (
        select 1 from lc_private.imaging_reports newer
        join lc_private.imaging_report_validations nv on nv.report_id=newer.id
        where newer.acquisition_id=r.acquisition_id and newer.version>r.version
          and nv.validated_at<=p_event_at
      )
  ) end
$$;
revoke all on function lc_private.screening_report_is_current(
  uuid,uuid,uuid,uuid,uuid,uuid,timestamptz,timestamptz,boolean
) from public,anon,authenticated,service_role;

create or replace function lc_private.guard_municipal_oncology_screening() returns trigger language plpgsql security invoker set search_path='' as $$
declare
  c lc_private.municipal_oncology_screening_cases%rowtype;
  last_event lc_private.municipal_oncology_screening_events%rowtype;
  last_cycle lc_private.municipal_oncology_screening_events%rowtype;
  root lc_private.municipal_oncology_screening_events%rowtype;
  completion lc_private.municipal_oncology_screening_events%rowtype;
  review lc_private.municipal_oncology_screening_events%rowtype;
  consent text;
  current_eligibility text;
  day date;
begin
if TG_OP<>'INSERT' then raise exception 'immutable screening history' using errcode='23514';end if;
if TG_TABLE_NAME='municipal_oncology_screening_protocols' then return new;end if;
if not exists(select 1 from lc_private.municipal_health_units u join public.staff_branches b on (b.company_id,b.branch_id)=(u.company_id,u.branch_id) join public.staff s on (s.company_id,s.id)=(b.company_id,b.staff_id) join lc_private.health_staff_categories k on (k.company_id,k.staff_id)=(b.company_id,b.staff_id) join lc_private.health_professional_categories pc on (pc.company_id,pc.id)=(k.company_id,k.category_id) where (u.company_id,u.branch_id,b.staff_id,k.category_id)=(new.company_id,new.branch_id,new.staff_id,new.category_id) and u.active and b.active and s.active and k.active and pc.active) then raise exception 'invalid screening professional scope' using errcode='23514';end if;
if TG_TABLE_NAME='municipal_oncology_screening_campaigns' then
if not exists(select 1 from lc_private.municipal_oncology_screening_protocols p where (p.company_id,p.id)=(new.company_id,new.protocol_id) and p.validity @> new.validity) then raise exception 'campaign outside protocol validity' using errcode='23514';end if;
elsif TG_TABLE_NAME='municipal_oncology_screening_cases' then
day:=(new.assessed_at at time zone 'America/Sao_Paulo')::date;
if not exists(select 1 from lc_private.municipal_citizens x where (x.company_id,x.id,x.patient_id)=(new.company_id,new.citizen_id,new.patient_id)) then raise exception 'invalid screening citizen' using errcode='23514';end if;
if not exists(select 1 from lc_private.municipal_oncology_screening_protocols p where (p.company_id,p.id)=(new.company_id,new.protocol_id) and p.validity @> day) then raise exception 'invalid screening protocol validity' using errcode='23514';end if;
if new.campaign_id is not null and not exists(select 1 from lc_private.municipal_oncology_screening_campaigns x where (x.company_id,x.id,x.protocol_id,x.branch_id)=(new.company_id,new.campaign_id,new.protocol_id,new.branch_id) and x.validity @> day) then raise exception 'invalid screening campaign scope' using errcode='23514';end if;
if new.aps_link_id is not null and not exists(select 1 from lc_private.municipal_aps_citizen_links a join lc_private.municipal_aps_teams t on (t.company_id,t.id)=(a.company_id,a.team_id) where (a.company_id,a.id,a.citizen_id,t.branch_id)=(new.company_id,new.aps_link_id,new.citizen_id,new.branch_id) and a.validity @> day) then raise exception 'invalid screening APS scope' using errcode='23514';end if;
  select p.screening_kind into new.screening_kind
  from lc_private.municipal_oncology_screening_protocols p
  where (p.company_id,p.id)=(new.company_id,new.protocol_id);
  if new.previous_case_id is not null and not exists (
    select 1 from lc_private.municipal_oncology_screening_cases prior
    join lc_private.municipal_oncology_screening_events e
      on (e.company_id,e.case_id)=(prior.company_id,prior.id)
    where (prior.company_id,prior.id,prior.citizen_id,prior.screening_kind)=
          (new.company_id,new.previous_case_id,new.citizen_id,new.screening_kind)
      and e.event_kind='closed' and e.event_at<=new.assessed_at and e.recorded_at<=new.recorded_at
  ) then
    raise exception 'screening successor requires a closed episode of the same citizen and kind'
      using errcode='23514';
  end if;
else
  select * into c from lc_private.municipal_oncology_screening_cases
  where (company_id,id,branch_id,patient_id)=(new.company_id,new.case_id,new.branch_id,new.patient_id)
  for update;
  select * into last_event from lc_private.municipal_oncology_screening_events e
  where (e.company_id,e.case_id)=(new.company_id,new.case_id)
  order by e.event_no desc limit 1;
  if c.id is null or new.event_at<coalesce(last_event.event_at,c.assessed_at)
    or new.recorded_at<coalesce(last_event.recorded_at,c.recorded_at)
    or last_event.event_kind='closed' then
    raise exception 'invalid screening chronology' using errcode='23514';
  end if;
  -- The unique sequence also rejects a stale concurrent snapshot.
  new.event_no:=coalesce(last_event.event_no,0)+1;

  select coalesce((
    select e.revised_eligibility from lc_private.municipal_oncology_screening_events e
    where (e.company_id,e.case_id)=(c.company_id,c.id) and e.event_kind='eligibility_reassessed'
    order by e.event_no desc limit 1
  ),c.eligibility) into current_eligibility;
  select e.event_kind into consent
  from lc_private.municipal_oncology_screening_events e
  where (e.company_id,e.case_id)=(c.company_id,c.id)
    and e.event_kind in ('invited','accepted','declined','eligibility_reassessed')
  order by e.event_no desc limit 1;
  select * into last_cycle from lc_private.municipal_oncology_screening_events e
  where (e.company_id,e.case_id)=(c.company_id,c.id) and e.cycle_id is not null
  order by e.event_no desc limit 1;

  if new.event_kind not in ('outreach','closed','eligibility_reassessed','exam_cancelled')
     and current_eligibility<>'eligible' then
    raise exception 'screening eligibility not confirmed' using errcode='23514';
  end if;
  if new.event_kind in ('accepted','declined') and
     not coalesce(consent='invited' or (new.event_kind='declined' and consent='accepted'),false) then
    raise exception 'screening invitation required' using errcode='23514';
  end if;
  if new.event_kind in ('closed','eligibility_reassessed','invited','declined','exam_requested')
    and last_cycle.event_kind in ('exam_requested','exam_completed') then
    raise exception 'complete or cancel the current screening exam first' using errcode='23514';
  end if;

  if new.event_kind='exam_requested' then
    if consent is distinct from 'accepted' then
      raise exception 'current screening acceptance required' using errcode='23514';
    end if;
    new.cycle_id:=new.id;
    if num_nonnulls(new.lab_item_id,new.imaging_item_id,new.external_exam_ref)<>1
       or (new.lab_request_id is not null and new.lab_item_id is null) then
      raise exception 'one screening exam source is required' using errcode='23514';
    end if;
    if new.lab_item_id is not null then
      select i.request_id into new.lab_request_id
      from lc_private.lab_request_items i join lc_private.lab_requests r on r.id=i.request_id
      where (i.company_id,i.branch_id,i.patient_id,i.id)=(c.company_id,c.branch_id,c.patient_id,new.lab_item_id)
        and r.requested_at<=new.event_at
        and (new.lab_request_id is null or new.lab_request_id=i.request_id);
      if new.lab_request_id is null then
        raise exception 'invalid screening laboratory item' using errcode='23514';
      end if;
    elsif new.imaging_item_id is not null and not exists (
      select 1 from lc_private.imaging_request_items i join lc_private.imaging_requests r on r.id=i.request_id
      where (i.company_id,i.branch_id,i.patient_id,i.id)=(c.company_id,c.branch_id,c.patient_id,new.imaging_item_id)
        and r.requested_at<=new.event_at
    ) then
      raise exception 'invalid screening imaging item' using errcode='23514';
    end if;
  elsif new.event_kind in ('exam_completed','exam_cancelled','result_reviewed','investigation_referred') then
    select * into root from lc_private.municipal_oncology_screening_events e
    where (e.company_id,e.case_id,e.id)=(c.company_id,c.id,new.cycle_id)
      and e.event_kind='exam_requested';
    if root.id is null or last_cycle.cycle_id is distinct from root.id then
      raise exception 'screening stage must reference the current exam cycle' using errcode='23514';
    end if;
    if not (
      (new.event_kind='exam_completed' and last_cycle.event_kind='exam_requested')
      or (new.event_kind='exam_cancelled' and last_cycle.event_kind in ('exam_requested','exam_completed'))
      or (new.event_kind='result_reviewed' and last_cycle.event_kind in ('exam_completed','result_reviewed'))
      or (new.event_kind='investigation_referred' and last_cycle.event_kind='result_reviewed')
    ) then
      raise exception 'invalid screening cycle transition' using errcode='23514';
    end if;

    if new.encounter_id is not null and not exists (
      select 1 from lc_private.clinical_encounters e
      where (e.company_id,e.branch_id,e.patient_id,e.id)=(c.company_id,c.branch_id,c.patient_id,new.encounter_id)
        and e.status='completed' and e.ended_at between root.event_at and new.event_at
    ) then
      raise exception 'invalid screening evidence encounter' using errcode='23514';
    end if;

    if new.event_kind='exam_completed' then
      if num_nonnulls(new.lab_sample_id,new.imaging_acquisition_id,new.encounter_id)<>1
        or (root.lab_item_id is not null and not exists (
          select 1 from lc_private.lab_sample_items i join lc_private.lab_samples s on s.id=i.sample_id
          where (i.company_id,i.branch_id,i.patient_id,i.item_id,i.sample_id)=
                (c.company_id,c.branch_id,c.patient_id,root.lab_item_id,new.lab_sample_id)
            and s.collected_at between root.event_at and new.event_at
        ))
        or (root.imaging_item_id is not null and not exists (
          select 1 from lc_private.imaging_acquisitions a
          where (a.company_id,a.branch_id,a.patient_id,a.item_id,a.id)=
                (c.company_id,c.branch_id,c.patient_id,root.imaging_item_id,new.imaging_acquisition_id)
            and a.performed_at between root.event_at and new.event_at
        ))
        or (root.external_exam_ref is not null and new.encounter_id is null) then
        raise exception 'completion evidence does not match the screening exam' using errcode='23514';
      end if;
    end if;

    if new.event_kind in ('result_reviewed','investigation_referred') then
      select * into completion from lc_private.municipal_oncology_screening_events e
      where (e.company_id,e.case_id,e.cycle_id)=(c.company_id,c.id,root.id)
        and e.event_kind='exam_completed';
      review:=new;
      if new.event_kind='investigation_referred' then
        review:=last_cycle;
        if new.review_id is distinct from review.id or
           review.result_class not in ('abnormal','inconclusive','unsatisfactory') then
          raise exception 'referral requires the current review with a screening concern' using errcode='23514';
        end if;
      end if;
      if num_nonnulls(review.lab_report_id,review.imaging_report_id,review.external_report_ref)<>1
        or (root.lab_item_id is not null and not lc_private.screening_report_is_current(
          c.company_id,c.branch_id,c.patient_id,root.lab_item_id,completion.lab_sample_id,
          review.lab_report_id,new.event_at,completion.event_at,true))
        or (root.imaging_item_id is not null and not lc_private.screening_report_is_current(
          c.company_id,c.branch_id,c.patient_id,root.imaging_item_id,completion.imaging_acquisition_id,
          review.imaging_report_id,new.event_at,completion.event_at,false))
        or (root.external_exam_ref is not null and (
          review.external_report_ref is null or review.encounter_id is null
          or not exists (
            select 1 from lc_private.clinical_encounters e where e.id=review.encounter_id
              and e.ended_at>=completion.event_at
          )))
        or (root.external_exam_ref is null and review.encounter_id is not null) then
        raise exception 'screening review requires current validated evidence from the same exam'
          using errcode='23514';
      end if;
    end if;

    if new.event_kind='investigation_referred' then
      if new.regulation_id is not null and not exists (
        select 1 from lc_private.municipal_regulation_requests r
        where (r.company_id,r.id,r.citizen_id,r.requesting_branch_id)=
              (c.company_id,new.regulation_id,c.citizen_id,c.branch_id)
          and r.modality='oncology' and r.requested_at<=new.event_at
      ) then
        raise exception 'invalid screening oncology regulation' using errcode='23514';
      end if;
      if new.oncology_case_id is not null and not exists (
        select 1 from lc_private.municipal_oncology_cases o
        where (o.company_id,o.id,o.citizen_id,o.patient_id)=(c.company_id,new.oncology_case_id,c.citizen_id,c.patient_id)
          and o.opened_at<=new.event_at
          and (o.branch_id=c.branch_id or (new.regulation_id is not null and o.regulation_id=new.regulation_id))
          and (new.regulation_id is null or o.regulation_id is null or o.regulation_id=new.regulation_id)
      ) then
        raise exception 'invalid screening oncology case or inter-unit authorization' using errcode='23514';
      end if;
    end if;
  end if;
end if;
return new;
end
$$;
