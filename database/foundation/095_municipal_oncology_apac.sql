-- 095: scope municipal APAC links to the documented oncology diagnosis and reuse SUS decisions.
alter table lc_private.municipal_sus_authorization_links
 add column oncology_diagnosis_assessment_id uuid,
 add constraint oncology_apac_diagnosis_fk foreign key(company_id,oncology_diagnosis_assessment_id)
 references lc_private.municipal_oncology_case_events(company_id,id),
 add constraint oncology_apac_diagnosis_kind_check check(oncology_diagnosis_assessment_id is null or kind='APAC');
create index oncology_apac_diagnosis_idx
 on lc_private.municipal_sus_authorization_links(company_id,oncology_diagnosis_assessment_id)
 where oncology_diagnosis_assessment_id is not null;

create function lc_private.guard_oncology_apac_link()
returns trigger language plpgsql security invoker set search_path='' as $$
declare
 request lc_private.municipal_regulation_requests%rowtype;
 clinical_case_id uuid;
begin
 select * into request from lc_private.municipal_regulation_requests r
 where (r.company_id,r.id)=(new.company_id,new.regulation_id);
 if new.kind<>'APAC' or request.oncology_designation_id is null then
  if new.oncology_diagnosis_assessment_id is not null then
   raise exception 'oncology APAC assessment requires a designated oncology APAC request' using errcode='23514';
  end if;
  return new;
 end if;

 if current_setting('transaction_isolation')<>'read committed' then
  raise exception 'oncology APAC linkage requires read committed' using errcode='25001';
 end if;

 select e.case_id into clinical_case_id from lc_private.municipal_oncology_case_events e
 join lc_private.municipal_oncology_cases c on (c.company_id,c.id,c.branch_id,c.patient_id)=
  (e.company_id,e.case_id,e.branch_id,e.patient_id)
 where (e.company_id,e.id,e.branch_id,e.patient_id,c.citizen_id)=
  (new.company_id,new.oncology_diagnosis_assessment_id,request.requesting_branch_id,new.patient_id,request.citizen_id)
  and e.event_kind='diagnostic_classification_recorded'
 for share of c;
 if clinical_case_id is null or new.branch_id<>request.requesting_branch_id
  or new.recorded_at>clock_timestamp()
  or not exists (
   select from lc_private.municipal_oncology_current_assessments d
   join lc_private.municipal_oncology_case_events source on (source.company_id,source.id)=(d.company_id,d.id)
   join lc_private.municipal_oncology_cases c on (c.company_id,c.id)=(d.company_id,d.case_id)
   join lc_private.sus_authorization_requests s on s.id=new.sus_request_id
   where (d.company_id,d.case_id,d.id)=(new.company_id,clinical_case_id,new.oncology_diagnosis_assessment_id)
    and (s.diagnosis_version,s.diagnosis_code)=(d.diagnosis_version,d.diagnosis_code)
    and d.event_at<=s.requested_at and source.recorded_at<=new.recorded_at
    and (c.regulation_id=request.id or exists (
     select from lc_private.municipal_oncology_case_events r
     where (r.company_id,r.case_id,r.regulation_id)=(new.company_id,c.id,request.id)
      and r.event_kind='diagnostic_referral' and greatest(r.event_at,r.recorded_at)<=new.recorded_at))
    and not exists (
     select from lc_private.municipal_oncology_case_events e
     where (e.company_id,e.case_id)=(new.company_id,c.id) and e.event_kind='closure')
  ) then
  raise exception 'oncology APAC requires a current matching diagnosis, open case and same-unit referral' using errcode='23514';
 end if;
 return new;
end
$$;
create trigger z_oncology_apac_link_guard before insert on lc_private.municipal_sus_authorization_links
 for each row execute function lc_private.guard_oncology_apac_link();
revoke all on function lc_private.guard_oncology_apac_link() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_apac_status
with (security_invoker=true,security_barrier=true) as
select q.company_id,q.branch_id,q.case_id,q.request_id,q.entry_id,q.demand_id,q.status as queue_status,
 l.id as authorization_link_id,l.sus_request_id,l.oncology_diagnosis_assessment_id,
 i.sus_item_id,i.id as item_link_id,i.predecessor_item_link_id,
 d.id as decision_id,d.decision,d.decided_at,d.valid_from,d.valid_until,
 authorized.authorized_quantity,
 case when diagnosis.id is null then 'diagnosis_review_required'
      when exists (select from lc_private.municipal_sus_authorization_item_links later
                   where (later.company_id,later.predecessor_item_link_id)=(i.company_id,i.id))
       then 'superseded'
      when d.id is null then 'awaiting_decision'
      when d.same_time_count>1 then 'ambiguous_decision'
      when d.decision in ('revoked','denied') then d.decision
      when (statement_timestamp() at time zone 'America/Sao_Paulo')::date<d.valid_from then 'future'
      when (statement_timestamp() at time zone 'America/Sao_Paulo')::date>d.valid_until then 'expired'
      when authorized.authorized_quantity is null then 'item_not_authorized'
      when authorized.authorized_quantity<requested.requested_quantity then 'partial_item_authorization_recorded'
      else 'item_authorization_recorded' end as authorization_status
from lc_private.municipal_oncology_regulation_queue q
join lc_private.municipal_sus_authorization_item_links i on
 (i.company_id,i.demand_id,i.regulation_id)=(q.company_id,q.demand_id,q.request_id)
join lc_private.municipal_sus_authorization_links l on
 (l.company_id,l.id,l.regulation_id,l.sus_request_id,l.branch_id)=(i.company_id,i.link_id,i.regulation_id,i.sus_request_id,q.branch_id)
join lc_private.municipal_oncology_case_events source on
 (source.company_id,source.id,source.case_id)=(l.company_id,l.oncology_diagnosis_assessment_id,q.case_id)
join lc_private.sus_authorization_items requested on requested.id=i.sus_item_id
left join lc_private.municipal_oncology_current_assessments diagnosis on
 (diagnosis.company_id,diagnosis.id)=(source.company_id,source.id)
left join lateral (
 select x.id,x.decision,x.decided_at,x.valid_from,x.valid_until,
        count(*) over (partition by x.decided_at) as same_time_count
 from lc_private.sus_authorization_decisions x
 where x.request_id=l.sus_request_id and x.decided_at<=statement_timestamp()
 order by x.decided_at desc,x.id limit 1
) d on true
left join lc_private.sus_authorized_items authorized on (authorized.decision_id,authorized.item_id)=(d.id,i.sus_item_id);
revoke all on lc_private.municipal_oncology_apac_status from public,anon,authenticated,service_role;
