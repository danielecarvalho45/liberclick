-- 063 Contingency reservation and protected link metadata; no mail or operational access.
create table lc_private.municipal_contingency_reservations(
 company_id uuid not null,id uuid not null default gen_random_uuid(),referral_id uuid not null,queue_entry_id uuid not null,offer_id uuid not null,branch_id uuid not null,
 reservation_key uuid not null,quantity integer not null check(quantity>0),reserved_at timestamptz not null default now(),expires_at timestamptz not null check(expires_at>reserved_at),
 actor_staff_id uuid not null,contingency_reason text not null check(length(btrim(contingency_reason))>0),
 primary key(company_id,id),unique(company_id,reservation_key),
 foreign key(company_id,referral_id) references lc_private.municipal_portal_referrals(company_id,id),
 foreign key(company_id,queue_entry_id) references lc_private.municipal_regulation_queue_entries(company_id,id),
 foreign key(company_id,offer_id,branch_id) references lc_private.municipal_regulation_quota_balances(company_id,offer_id,branch_id),
 foreign key(company_id,actor_staff_id) references public.staff(company_id,id)
);
create index municipal_cont_res_offer_idx on lc_private.municipal_contingency_reservations(company_id,offer_id,branch_id);
create index municipal_cont_res_queue_idx on lc_private.municipal_contingency_reservations(company_id,queue_entry_id);
create index municipal_cont_res_ref_idx on lc_private.municipal_contingency_reservations(company_id,referral_id);
create index municipal_cont_res_actor_idx on lc_private.municipal_contingency_reservations(company_id,actor_staff_id);
create table lc_private.municipal_contingency_releases(
 company_id uuid not null,reservation_id uuid not null,released_at timestamptz not null default now(),
 release_kind text not null check(release_kind in ('cancelled','expired')),actor_staff_id uuid not null,reason text not null check(length(btrim(reason))>0),
 primary key(company_id,reservation_id),
 foreign key(company_id,reservation_id) references lc_private.municipal_contingency_reservations(company_id,id),
 foreign key(company_id,actor_staff_id) references public.staff(company_id,id)
);
create index municipal_cont_release_actor_idx on lc_private.municipal_contingency_releases(company_id,actor_staff_id);
create function lc_private.guard_municipal_contingency_reservation() returns trigger language plpgsql security invoker set search_path='' as $$
declare o lc_private.municipal_regulation_offers%rowtype; r lc_private.municipal_portal_referrals%rowtype; q lc_private.municipal_regulation_requests%rowtype; needed integer; available integer; held bigint;
begin
 -- Lock queue then offer: same demand cannot be held twice, quota movements serialize on offer.
 perform 1 from lc_private.municipal_regulation_queue_entries where (company_id,id)=(new.company_id,new.queue_entry_id) for update;
 if not found then raise exception 'invalid queue entry' using errcode='23514';end if;
 select * into o from lc_private.municipal_regulation_offers where (company_id,id)=(new.company_id,new.offer_id) for update;
 select * into r from lc_private.municipal_portal_referrals where (company_id,id,queue_entry_id)=(new.company_id,new.referral_id,new.queue_entry_id);
 select req.* into q from lc_private.municipal_regulation_queue_entries e join lc_private.municipal_regulation_requests req on (req.company_id,req.id)=(e.company_id,e.request_id) where (e.company_id,e.id)=(new.company_id,new.queue_entry_id);
 select d.quantity into needed from lc_private.municipal_regulation_queue_entries e join lc_private.municipal_regulation_demand_items d on (d.company_id,d.id)=(e.company_id,e.demand_id) where (e.company_id,e.id)=(new.company_id,new.queue_entry_id);
 if o.id is null or r.id is null or q.id is null or o.credential_id is distinct from r.credential_id or o.service_id<>r.service_id or o.center_id<>q.center_id or new.branch_id<>q.requesting_branch_id or new.quantity<>needed or new.reserved_at<r.sent_at or new.reserved_at<o.recorded_at or new.expires_at>r.expires_at or not(o.period @> (new.reserved_at at time zone 'America/Sao_Paulo')::date) or not(o.period @> ((new.expires_at-interval '1 microsecond') at time zone 'America/Sao_Paulo')::date) then raise exception 'reservation scope or period invalid' using errcode='23514';end if;
 if not lc_private.portal_referral_valid(r.company_id,r.queue_entry_id,r.credential_id,r.service_id,r.branch_id,r.outbound_authorization_id,r.inbound_authorization_id,new.reserved_at,new.expires_at) or not exists(select 1 from public.staff_branches where (company_id,branch_id,staff_id)=(new.company_id,r.branch_id,new.actor_staff_id) and active) then raise exception 'reservation authorization invalid' using errcode='23514';end if;
 if exists(select 1 from lc_private.municipal_contingency_reservations x where (x.company_id,x.queue_entry_id)=(new.company_id,new.queue_entry_id) and not exists(select 1 from lc_private.municipal_contingency_releases y where (y.company_id,y.reservation_id)=(x.company_id,x.id))) then raise exception 'queue already reserved' using errcode='23514';end if;
 select quantity into available from lc_private.municipal_regulation_quota_balances where (company_id,offer_id,branch_id)=(new.company_id,new.offer_id,new.branch_id);
 select coalesce(sum(x.quantity),0) into held from lc_private.municipal_contingency_reservations x where (x.company_id,x.offer_id,x.branch_id)=(new.company_id,new.offer_id,new.branch_id) and not exists(select 1 from lc_private.municipal_contingency_releases y where (y.company_id,y.reservation_id)=(x.company_id,x.id));
 if available is null or available-held<new.quantity then raise exception 'reservation exceeds free quota' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_cont_res_guard before insert on lc_private.municipal_contingency_reservations for each row execute function lc_private.guard_municipal_contingency_reservation();
create function lc_private.guard_municipal_contingency_release() returns trigger language plpgsql security invoker set search_path='' as $$
declare r lc_private.municipal_contingency_reservations%rowtype;
begin
 select * into r from lc_private.municipal_contingency_reservations where (company_id,id)=(new.company_id,new.reservation_id);
 if r.id is null then raise exception 'invalid reservation' using errcode='23514';end if;
 perform 1 from lc_private.municipal_regulation_queue_entries where (company_id,id)=(r.company_id,r.queue_entry_id) for update;
 perform 1 from lc_private.municipal_regulation_offers where (company_id,id)=(r.company_id,r.offer_id) for update;
 if new.released_at<r.reserved_at or (new.release_kind='expired' and new.released_at<r.expires_at) or not exists(select 1 from lc_private.municipal_portal_referrals f join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(f.company_id,f.branch_id,new.actor_staff_id) where (f.company_id,f.id)=(r.company_id,r.referral_id) and b.active) then raise exception 'release invalid scope or chronology' using errcode='23514';end if;
 return new;
end $$;
create trigger municipal_cont_release_guard before insert on lc_private.municipal_contingency_releases for each row execute function lc_private.guard_municipal_contingency_release();
create table lc_private.municipal_contingency_links(
 company_id uuid not null,id uuid not null default gen_random_uuid(),reservation_id uuid not null,token_hash text not null unique check(token_hash ~ '^[0-9a-f]{64}$'),
 issued_at timestamptz not null default now(),expires_at timestamptz not null check(expires_at>issued_at),issuer_staff_id uuid not null,
 primary key(company_id,id),unique(company_id,reservation_id),
 foreign key(company_id,reservation_id) references lc_private.municipal_contingency_reservations(company_id,id),
 foreign key(company_id,issuer_staff_id) references public.staff(company_id,id)
);
create index municipal_cont_link_issuer_idx on lc_private.municipal_contingency_links(company_id,issuer_staff_id);
create function lc_private.guard_municipal_contingency_link() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.municipal_contingency_reservations r join lc_private.municipal_portal_referrals f on (f.company_id,f.id)=(r.company_id,r.referral_id) join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(f.company_id,f.branch_id,new.issuer_staff_id) where (r.company_id,r.id)=(new.company_id,new.reservation_id) and new.issued_at>=r.reserved_at and new.expires_at<=r.expires_at and b.active and not exists(select 1 from lc_private.municipal_contingency_releases x where (x.company_id,x.reservation_id)=(r.company_id,r.id)) and lc_private.portal_referral_valid(f.company_id,f.queue_entry_id,f.credential_id,f.service_id,f.branch_id,f.outbound_authorization_id,f.inbound_authorization_id,new.issued_at,new.expires_at)) then raise exception 'link invalid reservation or authorization' using errcode='23514';end if;return new;
end $$;
create trigger municipal_cont_link_guard before insert on lc_private.municipal_contingency_links for each row execute function lc_private.guard_municipal_contingency_link();
create table lc_private.municipal_contingency_link_revocations(
 company_id uuid not null,link_id uuid not null,actor_staff_id uuid not null,revoked_at timestamptz not null default now(),reason text not null check(length(btrim(reason))>0),
 primary key(company_id,link_id),
 foreign key(company_id,link_id) references lc_private.municipal_contingency_links(company_id,id),
 foreign key(company_id,actor_staff_id) references public.staff(company_id,id)
);
create index municipal_cont_revoke_actor_idx on lc_private.municipal_contingency_link_revocations(company_id,actor_staff_id);
create function lc_private.guard_municipal_contingency_link_revocation() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.municipal_contingency_links l join lc_private.municipal_contingency_reservations r on (r.company_id,r.id)=(l.company_id,l.reservation_id) join lc_private.municipal_portal_referrals f on (f.company_id,f.id)=(r.company_id,r.referral_id) join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(f.company_id,f.branch_id,new.actor_staff_id) where (l.company_id,l.id)=(new.company_id,new.link_id) and new.revoked_at>=l.issued_at and b.active) then raise exception 'link revocation invalid' using errcode='23514';end if;return new;
end $$;
create trigger municipal_cont_link_revoke_guard before insert on lc_private.municipal_contingency_link_revocations for each row execute function lc_private.guard_municipal_contingency_link_revocation();
create table lc_private.municipal_contingency_email_attempts(
 company_id uuid not null,id uuid not null default gen_random_uuid(),link_id uuid not null,attempt_key uuid not null,
 outcome text not null check(outcome in ('recorded','transport_ack','transport_failure')),failure_code text check(failure_code ~ '^[A-Z0-9_]{1,64}$'),
 recorded_at timestamptz not null default now(),actor_staff_id uuid not null,
 primary key(company_id,id),unique(company_id,attempt_key),
 check((outcome='transport_failure')=(failure_code is not null)),
 foreign key(company_id,link_id) references lc_private.municipal_contingency_links(company_id,id),
 foreign key(company_id,actor_staff_id) references public.staff(company_id,id)
);
create index municipal_cont_attempt_link_idx on lc_private.municipal_contingency_email_attempts(company_id,link_id);
create index municipal_cont_attempt_actor_idx on lc_private.municipal_contingency_email_attempts(company_id,actor_staff_id);
create function lc_private.guard_municipal_contingency_email_attempt() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if not exists(select 1 from lc_private.municipal_contingency_links l join lc_private.municipal_contingency_reservations r on (r.company_id,r.id)=(l.company_id,l.reservation_id) join lc_private.municipal_portal_referrals f on (f.company_id,f.id)=(r.company_id,r.referral_id) join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(f.company_id,f.branch_id,new.actor_staff_id) where (l.company_id,l.id)=(new.company_id,new.link_id) and new.recorded_at>=l.issued_at and new.recorded_at<l.expires_at and b.active and not exists(select 1 from lc_private.municipal_contingency_link_revocations v where (v.company_id,v.link_id)=(l.company_id,l.id)) and not exists(select 1 from lc_private.municipal_contingency_releases x where (x.company_id,x.reservation_id)=(r.company_id,r.id)) and lc_private.portal_referral_valid(f.company_id,f.queue_entry_id,f.credential_id,f.service_id,f.branch_id,f.outbound_authorization_id,f.inbound_authorization_id,new.recorded_at,l.expires_at)) then raise exception 'email attempt invalid or revoked' using errcode='23514';end if;return new;
end $$;
create trigger municipal_cont_attempt_guard before insert on lc_private.municipal_contingency_email_attempts for each row execute function lc_private.guard_municipal_contingency_email_attempt();
create or replace function lc_private.apply_municipal_quota_movement() returns trigger language plpgsql security invoker set search_path='' as $$
declare available integer; o lc_private.municipal_regulation_offers%rowtype;
begin
 select * into o from lc_private.municipal_regulation_offers where (company_id,id)=(new.company_id,new.offer_id) for update;
 if not found or new.recorded_at<o.recorded_at then raise exception 'invalid offer or chronology' using errcode='23514';end if;
 if not exists(select 1 from lc_private.municipal_regulation_centers c join public.staff_branches b on (b.company_id,b.branch_id,b.staff_id)=(c.company_id,c.branch_id,new.actor_staff_id) where (c.company_id,c.id)=(o.company_id,o.center_id) and c.active and b.active) then raise exception 'actor outside central' using errcode='23514';end if;
 if new.to_branch_id is not null and not exists(select 1 from lc_private.municipal_health_units where (company_id,branch_id)=(new.company_id,new.to_branch_id) and active) then raise exception 'inactive destination' using errcode='23514';end if;
 if new.from_branch_id is null then
 if o.unallocated<new.quantity then raise exception 'unallocated quota insufficient' using errcode='23514';end if;
 update lc_private.municipal_regulation_offers set unallocated=unallocated-new.quantity where (company_id,id)=(new.company_id,new.offer_id);
 else
 select quantity into available from lc_private.municipal_regulation_quota_balances where (company_id,offer_id,branch_id)=(new.company_id,new.offer_id,new.from_branch_id);
 if available is null or available-new.quantity < (select coalesce(sum(r.quantity),0) from lc_private.municipal_contingency_reservations r where (r.company_id,r.offer_id,r.branch_id)=(new.company_id,new.offer_id,new.from_branch_id) and not exists(select 1 from lc_private.municipal_contingency_releases x where (x.company_id,x.reservation_id)=(r.company_id,r.id))) then raise exception 'branch quota insufficient' using errcode='23514';end if;
 update lc_private.municipal_regulation_quota_balances set quantity=quantity-new.quantity where (company_id,offer_id,branch_id)=(new.company_id,new.offer_id,new.from_branch_id);
 end if;
 if new.to_branch_id is null then
 update lc_private.municipal_regulation_offers set unallocated=unallocated+new.quantity where (company_id,id)=(new.company_id,new.offer_id);
 else
 insert into lc_private.municipal_regulation_quota_balances(company_id,offer_id,branch_id,quantity) values(new.company_id,new.offer_id,new.to_branch_id,new.quantity) on conflict(company_id,offer_id,branch_id) do update set quantity=lc_private.municipal_regulation_quota_balances.quantity+excluded.quantity;
 end if;
 return new;
end $$;
create trigger municipal_contingency_reservations_immutable before update or delete on lc_private.municipal_contingency_reservations for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_contingency_reservations enable row level security;
revoke all on lc_private.municipal_contingency_reservations from public,anon,authenticated,service_role;
create trigger municipal_contingency_releases_immutable before update or delete on lc_private.municipal_contingency_releases for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_contingency_releases enable row level security;
revoke all on lc_private.municipal_contingency_releases from public,anon,authenticated,service_role;
create trigger municipal_contingency_links_immutable before update or delete on lc_private.municipal_contingency_links for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_contingency_links enable row level security;
revoke all on lc_private.municipal_contingency_links from public,anon,authenticated,service_role;
create trigger municipal_contingency_link_revocations_immutable before update or delete on lc_private.municipal_contingency_link_revocations for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_contingency_link_revocations enable row level security;
revoke all on lc_private.municipal_contingency_link_revocations from public,anon,authenticated,service_role;
create trigger municipal_contingency_email_attempts_immutable before update or delete on lc_private.municipal_contingency_email_attempts for each row execute function lc_private.prevent_municipal_reg_history_change();
alter table lc_private.municipal_contingency_email_attempts enable row level security;
revoke all on lc_private.municipal_contingency_email_attempts from public,anon,authenticated,service_role;
revoke all on function lc_private.guard_municipal_contingency_reservation(),lc_private.guard_municipal_contingency_release(),lc_private.guard_municipal_contingency_link(),lc_private.guard_municipal_contingency_link_revocation(),lc_private.guard_municipal_contingency_email_attempt(),lc_private.apply_municipal_quota_movement() from public,anon,authenticated,service_role;
CREATE OR REPLACE FUNCTION lc_private.run_integrity_checks()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare expected constant text[]:=string_to_array('lc_private.care_contexts,lc_private.care_execution_events,lc_private.care_executions,lc_private.care_orders,lc_private.care_procedure_catalog,lc_private.care_progress_entries,lc_private.care_vital_observations,lc_private.clinical_access_events,lc_private.clinical_access_purposes,lc_private.clinical_access_rules,lc_private.clinical_care_assignments,lc_private.clinical_care_closures,lc_private.clinical_consent_events,lc_private.clinical_encounter_entries,lc_private.clinical_encounter_staff,lc_private.clinical_encounters,lc_private.clinical_exception_requests,lc_private.clinical_followups,lc_private.clinical_patient_branches,lc_private.clinical_patients,lc_private.clinical_privacy_incident_events,lc_private.clinical_privacy_incidents,lc_private.clinical_processing_bases,lc_private.clinical_record_entries,lc_private.clinical_records,lc_private.clinical_retention_holds,lc_private.clinical_retention_rules,lc_private.clinical_therapy_plans,lc_private.company_session_authorizations,lc_private.confirmation_link_secrets,lc_private.email_auth_challenges,lc_private.email_auth_rate_limits,lc_private.health_bill_items,lc_private.health_bills,lc_private.health_clinical_capabilities,lc_private.health_diagnosis_codes,lc_private.health_payer_contracts,lc_private.health_payers,lc_private.health_professional_categories,lc_private.health_professional_registrations,lc_private.health_registration_authorities,lc_private.health_specialties,lc_private.health_staff_capabilities,lc_private.health_staff_categories,lc_private.health_staff_specialties,lc_private.hospital_admissions,lc_private.hospital_bed_stays,lc_private.hospital_beds,lc_private.hospital_discharges,lc_private.hospital_rooms,lc_private.hospital_units,lc_private.imaging_acquisitions,lc_private.imaging_equipment,lc_private.imaging_exams,lc_private.imaging_modalities,lc_private.imaging_report_validations,lc_private.imaging_reports,lc_private.imaging_request_items,lc_private.imaging_requests,lc_private.imaging_study_refs,lc_private.municipalities,lc_private.municipal_health_authorities,lc_private.municipal_health_units,lc_private.municipal_health_services,lc_private.municipal_institutional_links,lc_private.municipal_org_nodes,lc_private.municipal_org_unit_scopes,lc_private.municipal_org_department_scopes,lc_private.municipal_citizens,lc_private.municipal_citizen_duplicate_cases,lc_private.municipal_cadsus_requests,lc_private.municipal_cadsus_results,lc_private.municipal_cadsus_discrepancies,lc_private.municipal_death_reports,lc_private.municipal_death_decisions,lc_private.municipal_death_outbox,lc_private.municipal_cnes_checks,lc_private.municipal_cnes_discrepancies,lc_private.municipal_provider_credentials,lc_private.municipal_provider_services,lc_private.municipal_provider_events,lc_private.municipal_delegations,lc_private.municipal_delegation_revocations,lc_private.municipal_sharing_authorizations,lc_private.municipal_sharing_revocations,lc_private.municipal_unit_locations,lc_private.municipal_health_districts,lc_private.municipal_district_boundaries,lc_private.municipal_coverage_areas,lc_private.municipal_coverage_boundaries,lc_private.municipal_microareas,lc_private.municipal_microarea_boundaries,lc_private.municipal_properties,lc_private.municipal_dwellings,lc_private.municipal_families,lc_private.municipal_family_residences,lc_private.municipal_family_members,lc_private.municipal_territorial_teams,lc_private.municipal_acs_agents,lc_private.municipal_acs_assignments,lc_private.municipal_ace_agents,lc_private.municipal_ace_assignments,lc_private.municipal_field_routes,lc_private.municipal_field_visits,lc_private.municipal_visit_locations,lc_private.municipal_contingency_reservations,lc_private.municipal_contingency_releases,lc_private.municipal_contingency_links,lc_private.municipal_contingency_link_revocations,lc_private.municipal_contingency_email_attempts,lc_private.municipal_portal_delegations,lc_private.municipal_portal_revocations,lc_private.municipal_portal_referrals,lc_private.municipal_portal_responses,lc_private.municipal_exchange_contracts,lc_private.municipal_exchange_messages,lc_private.municipal_exchange_attempts,lc_private.municipal_regulation_offers,lc_private.municipal_regulation_quota_balances,lc_private.municipal_regulation_quota_movements,lc_private.municipal_regulation_demand_items,lc_private.municipal_regulation_queue_entries,lc_private.municipal_regulation_queue_withdrawals,lc_private.municipal_regulation_protocols,lc_private.municipal_regulation_protocol_versions,lc_private.municipal_regulation_priority_criteria,lc_private.municipal_regulation_classifications,lc_private.municipal_regulation_complement_requests,lc_private.municipal_regulation_complement_responses,lc_private.municipal_regulation_deadlines,lc_private.municipal_regulation_centers,lc_private.municipal_regulators,lc_private.municipal_regulation_requests,lc_private.municipal_regulation_assignments,lc_private.municipal_regulation_events,lc_private.municipal_offline_operations,lc_private.municipal_epidemiology_monthly,lc_private.lab_analytes,lc_private.lab_processing_events,lc_private.lab_report_validations,lc_private.lab_reports,lc_private.lab_request_items,lc_private.lab_requests,lc_private.lab_results,lc_private.lab_sample_items,lc_private.lab_samples,lc_private.lab_tests,lc_private.pharmacy_dispensation_items,lc_private.pharmacy_dispensations,lc_private.pharmacy_lots,lc_private.pharmacy_medications,lc_private.pharmacy_prescription_items,lc_private.pharmacy_prescriptions,lc_private.pharmacy_stock,lc_private.security_access_observations,lc_private.security_detection_actions,lc_private.security_detection_evaluations,lc_private.security_detection_evidence,lc_private.security_detection_rules,lc_private.sus_accreditation_events,lc_private.sus_authorization_decisions,lc_private.sus_authorization_items,lc_private.sus_authorization_requests,lc_private.sus_authorized_items,lc_private.sus_competences,lc_private.sus_connections,lc_private.sus_credential_refs,lc_private.sus_exchange_attempts,lc_private.sus_exchange_events,lc_private.sus_exchange_jobs,lc_private.sus_exchange_receipts,lc_private.sus_exchange_rejections,lc_private.sus_facilities,lc_private.sus_integration_catalog,lc_private.sus_integration_versions,lc_private.sus_patient_ids,lc_private.sus_procedures,lc_private.sus_production,lc_private.trusted_devices,lc_private.vaccine_administrations,lc_private.vaccine_cold_chain_equipment,lc_private.vaccine_followups,lc_private.vaccine_schedule_steps,lc_private.vaccine_schedules,lc_private.vaccine_temperature_readings,lc_private.vaccines,public.appointment_events,public.appointment_participants,public.appointment_resources,public.appointment_series,public.appointments,public.audit_change_fields,public.audit_events,public.branch_memberships,public.branch_services,public.branches,public.calendar_blocks,public.calendar_date_exceptions,public.calendar_weekly_availability,public.calendars,public.commercial_plan_modules,public.commercial_plans,public.communication_attempts,public.communication_channels,public.communications,public.companies,public.company_auth_policies,public.company_branding,public.company_contracts,public.company_modules,public.confirmation_links,public.confirmation_responses,public.contract_modules,public.customer_branches,public.customer_contact_preferences,public.customers,public.department_memberships,public.departments,public.finance_accounts,public.finance_categories,public.finance_entries,public.finance_settlements,public.hr_employment_events,public.hr_employment_records,public.integrity_check_catalog,public.integrity_check_results,public.internal_requests,public.inventory_balances,public.inventory_barcodes,public.inventory_movements,public.inventory_products,public.logistics_transfer_items,public.logistics_transfers,public.maintenance_authorizations,public.maintenance_diagnostics,public.maintenance_executions,public.maintenance_test_results,public.maintenance_validations,public.memberships,public.message_templates,public.modules,public.no_show_cases,public.notifications,public.operational_resources,public.permissions,public.platform_access_events,public.platform_company_billing,public.platform_company_registry,public.platform_events,public.platform_memberships,public.platform_metric_catalog,public.platform_metric_samples,public.platform_preferences,public.platform_service_checks,public.platform_services,public.pos_payments,public.pos_sale_items,public.pos_sales,public.pos_sessions,public.pos_terminals,public.profiles,public.queue_entries,public.queue_events,public.request_events,public.role_permissions,public.roles,public.security_alerts,public.security_incident_events,public.security_incidents,public.security_signal_catalog,public.service_offers,public.service_queues,public.service_referrals,public.services,public.staff,public.staff_branches,public.staff_services,public.subscription_invoices,public.subscription_payments,public.support_ticket_events,public.support_tickets',','); actual text[]; missing text[]; unexpected text[]; bad_service integer; bad_indexes integer; total_count integer; bad_rls integer; bad_anon integer; bad_write integer; bad_functions integer; bad_private integer; bad_pk integer; bad_constraints integer;
begin
 select coalesce(array_agg(n.nspname||'.'||c.relname order by n.nspname,c.relname),array[]::text[]) into actual from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and c.relkind in ('r','p');
 select array(select unnest(expected) except select unnest(actual)) into missing;
 select array(select unnest(actual) except select unnest(expected)) into unexpected;
 select count(*),count(*) filter(where not c.relrowsecurity),count(*) filter(where has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')),count(*) filter(where has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE,TRUNCATE,REFERENCES,TRIGGER')),count(*) filter(where n.nspname='lc_private' and has_table_privilege('authenticated',c.oid,'SELECT')),count(*) filter(where not exists(select 1 from pg_catalog.pg_constraint k where k.conrelid=c.oid and k.contype='p'))
 into total_count,bad_rls,bad_anon,bad_write,bad_private,bad_pk from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and c.relkind in ('r','p');
 select count(*) into bad_functions from pg_catalog.pg_proc p join pg_catalog.pg_namespace n on n.oid=p.pronamespace where n.nspname='lc_private' and has_function_privilege('anon',p.oid,'EXECUTE');
 select count(*) into bad_constraints from pg_catalog.pg_constraint k join pg_catalog.pg_class c on c.oid=k.conrelid join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and not k.convalidated;
 select count(*) into bad_service from pg_catalog.pg_class c join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname='lc_private' and c.relkind in ('r','p') and has_table_privilege('service_role',c.oid,'SELECT');
 select count(*) into bad_indexes from pg_catalog.pg_index i join pg_catalog.pg_class c on c.oid=i.indrelid join pg_catalog.pg_namespace n on n.oid=c.relnamespace where n.nspname in ('public','lc_private') and not i.indisvalid;
 insert into public.integrity_check_results(check_code,result,summary) values
 ('rls_coverage',case when cardinality(missing)+cardinality(unexpected)=0 and bad_rls=0 then 'passed' else 'failed' end,format('Tabelas: %s; sem RLS: %s; faltantes: %s; inesperadas: %s.',total_count,bad_rls,missing,unexpected)),
 ('access_privileges',case when cardinality(missing)+cardinality(unexpected)=0 and bad_anon+bad_write+bad_private+bad_functions+bad_service=0 then 'passed' else 'failed' end,format('Tabelas com acesso anônimo: %s; escrita direta authenticated: %s; leitura privada authenticated: %s; funções privadas executáveis por anon: %s; leitura privada service_role: %s.',bad_anon,bad_write,bad_private,bad_functions,bad_service)),
 ('referential_integrity',case when cardinality(missing)+cardinality(unexpected)=0 and bad_pk+bad_constraints+bad_indexes=0 then 'passed' else 'failed' end,format('Tabelas sem PK: %s; restrições não validadas: %s; índices inválidos: %s. Inspeção de catálogo, não teste funcional.',bad_pk,bad_constraints,bad_indexes));
end;
$function$
;
revoke all on function lc_private.run_integrity_checks() from public,anon,authenticated,service_role;
