-- 102: consolidate oncology APAC evidence using the existing authorization and document chains.
alter table lc_private.municipal_sus_authorization_links
 add column oncology_facility_designation_id uuid,
 add constraint oncology_apac_facility_designation_fk foreign key(company_id,oncology_facility_designation_id)
  references lc_private.municipal_oncology_facility_designations(company_id,id),
 add constraint oncology_apac_facility_designation_scope_check check (
  oncology_facility_designation_id is null or (kind='APAC' and oncology_diagnosis_assessment_id is not null)
 );
create index oncology_apac_facility_designation_idx
 on lc_private.municipal_sus_authorization_links(company_id,oncology_facility_designation_id)
 where oncology_facility_designation_id is not null;

create function lc_private.guard_oncology_apac_facility_designation()
returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.oncology_facility_designation_id is null then return new; end if;
 if new.kind<>'APAC' or new.oncology_diagnosis_assessment_id is null or not exists (
  select from lc_private.municipal_oncology_facility_designations d
  join lc_private.municipal_health_units u on (u.company_id,u.branch_id)=(d.facility_company_id,d.facility_branch_id)
  join lc_private.sus_authorization_requests s on (s.company_id,s.branch_id,s.id)=(u.company_id,u.branch_id,new.sus_request_id)
  where (d.company_id,d.id,d.facility_company_id,d.facility_branch_id)=
        (new.company_id,new.oncology_facility_designation_id,new.company_id,new.branch_id)
   and d.provider_credential_id is null and u.active and d.recorded_at<=new.recorded_at
   and d.effective_validity @> (s.requested_at at time zone 'America/Sao_Paulo')::date
   and d.effective_validity @> (new.recorded_at at time zone 'America/Sao_Paulo')::date
   and d.effective_validity @> (clock_timestamp() at time zone 'America/Sao_Paulo')::date
  for share of d,u
 ) then raise exception 'oncology APAC requires effective designation of the same local facility' using errcode='23514'; end if;
 return new;
end
$$;
create trigger zz_oncology_apac_facility_designation_guard before insert
 on lc_private.municipal_sus_authorization_links for each row
 execute function lc_private.guard_oncology_apac_facility_designation();
revoke all on function lc_private.guard_oncology_apac_facility_designation() from public,anon,authenticated,service_role;

create view lc_private.municipal_oncology_apac_dossier
with (security_invoker=true,security_barrier=true) as
select l.company_id,l.branch_id,e.case_id,l.regulation_id,l.id as authorization_link_id,l.sus_request_id,
 l.oncology_facility_designation_id,f.designation_kind,
 case when l.oncology_facility_designation_id is null then 'not_linked'
      when f.document_status='effective' and f.network_status='local_unit_active' then 'documented'
      else 'review_required' end as facility_evidence_status,
 case when diagnosis.id is null then 'review_required' else 'current' end as diagnosis_evidence_status,
 items.linked_items,
 docs.required_documents,docs.accepted_documents,
 case when docs.required_documents=0 then 'no_requirements_registered'
      when docs.accepted_documents<docs.required_documents then 'requirements_pending'
      else 'registered_requirements_accepted' end as document_status
from lc_private.municipal_sus_authorization_links l
join lc_private.municipal_oncology_case_events e on (e.company_id,e.branch_id,e.id)=
 (l.company_id,l.branch_id,l.oncology_diagnosis_assessment_id)
left join lc_private.municipal_oncology_facility_designation_status f on (f.company_id,f.id)=
 (l.company_id,l.oncology_facility_designation_id)
left join lc_private.municipal_oncology_current_assessments diagnosis on (diagnosis.company_id,diagnosis.id)=(e.company_id,e.id)
cross join lateral (
 select count(*) as linked_items from lc_private.municipal_sus_authorization_item_links i
 where (i.company_id,i.link_id)=(l.company_id,l.id)
) items
cross join lateral (
 select count(*) as required_documents,count(*) filter(where review.event_kind='accepted') as accepted_documents
 from lc_private.municipal_sus_document_requirements r
 left join lateral (
  select v.id from lc_private.municipal_sus_document_evidence v
  where (v.company_id,v.link_id,v.requirement_id)=(r.company_id,r.link_id,r.id)
  order by v.version_no desc limit 1
 ) latest on true
 left join lc_private.municipal_sus_document_events review on (review.company_id,review.evidence_id)=(r.company_id,latest.id)
 where (r.company_id,r.link_id)=(l.company_id,l.id) and r.required
) docs
where l.kind='APAC';
comment on view lc_private.municipal_oncology_apac_dossier is
 'Internal document tracking for oncology APAC links. Registered requirements do not determine official readiness or eligibility.';
revoke all on lc_private.municipal_oncology_apac_dossier from public,anon,authenticated,service_role;
