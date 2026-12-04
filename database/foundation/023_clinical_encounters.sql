create table lc_private.clinical_encounters (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, customer_id uuid not null, appointment_id uuid,
 kind text not null check(kind in ('individual','multidisciplinary')), status text not null default 'planned' check(status in ('planned','in_progress','completed','cancelled')),
 started_at timestamptz, ended_at timestamptz,
 unique(company_id,branch_id,patient_id,id), unique(company_id,branch_id,appointment_id,patient_id),
 foreign key(company_id,branch_id,patient_id) references lc_private.clinical_patient_branches(company_id,branch_id,patient_id),
 foreign key(company_id,patient_id,customer_id) references lc_private.clinical_patients(company_id,id,customer_id),
 foreign key(company_id,branch_id,appointment_id,customer_id) references public.appointment_participants(company_id,branch_id,appointment_id,customer_id),
 check(ended_at is null or (started_at is not null and ended_at>=started_at)),
 check(status<>'completed' or ended_at is not null)
);
create table lc_private.clinical_encounter_staff (
 company_id uuid not null, branch_id uuid not null, patient_id uuid not null, encounter_id uuid not null, staff_id uuid not null, category_id uuid not null,
 primary key(company_id,branch_id,patient_id,encounter_id,staff_id,category_id),
 foreign key(company_id,branch_id,patient_id,encounter_id) references lc_private.clinical_encounters(company_id,branch_id,patient_id,id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id)
);
alter table lc_private.clinical_record_entries add constraint clinical_entry_encounter_identity unique(company_id,branch_id,patient_id,author_staff_id,category_id,id);
create table lc_private.clinical_encounter_entries (
 entry_id uuid primary key, company_id uuid not null, branch_id uuid not null, patient_id uuid not null, encounter_id uuid not null, staff_id uuid not null, category_id uuid not null,
 foreign key(company_id,branch_id,patient_id,encounter_id,staff_id,category_id) references lc_private.clinical_encounter_staff(company_id,branch_id,patient_id,encounter_id,staff_id,category_id),
 foreign key(company_id,branch_id,patient_id,staff_id,category_id,entry_id) references lc_private.clinical_record_entries(company_id,branch_id,patient_id,author_staff_id,category_id,id)
);
create table lc_private.clinical_therapy_plans (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, encounter_id uuid not null, staff_id uuid not null, category_id uuid not null,
 goals text not null check(length(trim(goals))>0), status text not null default 'draft' check(status in ('draft','active','completed','cancelled')), created_at timestamptz not null default now(),
 foreign key(company_id,branch_id,patient_id,encounter_id,staff_id,category_id) references lc_private.clinical_encounter_staff(company_id,branch_id,patient_id,encounter_id,staff_id,category_id)
);
create table lc_private.clinical_followups (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, encounter_id uuid not null, staff_id uuid not null, category_id uuid not null,
 target_date date not null, next_encounter_id uuid, status text not null default 'requested' check(status in ('requested','scheduled','completed','cancelled')),
 foreign key(company_id,branch_id,patient_id,encounter_id,staff_id,category_id) references lc_private.clinical_encounter_staff(company_id,branch_id,patient_id,encounter_id,staff_id,category_id),
 foreign key(company_id,branch_id,patient_id,next_encounter_id) references lc_private.clinical_encounters(company_id,branch_id,patient_id,id),
 check(next_encounter_id is null or next_encounter_id<>encounter_id), check(status not in ('scheduled','completed') or next_encounter_id is not null)
);
create table lc_private.clinical_care_closures (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, encounter_id uuid not null, staff_id uuid not null, category_id uuid not null,
 reason text not null check(length(trim(reason))>0), closed_at timestamptz not null default now(),
 unique(company_id,branch_id,patient_id,encounter_id,staff_id,category_id),
 foreign key(company_id,branch_id,patient_id,encounter_id,staff_id,category_id) references lc_private.clinical_encounter_staff(company_id,branch_id,patient_id,encounter_id,staff_id,category_id)
);
alter table lc_private.clinical_encounters enable row level security;
revoke all on lc_private.clinical_encounters from public,anon,authenticated,service_role;
alter table lc_private.clinical_encounter_staff enable row level security;
revoke all on lc_private.clinical_encounter_staff from public,anon,authenticated,service_role;
alter table lc_private.clinical_encounter_entries enable row level security;
revoke all on lc_private.clinical_encounter_entries from public,anon,authenticated,service_role;
alter table lc_private.clinical_therapy_plans enable row level security;
revoke all on lc_private.clinical_therapy_plans from public,anon,authenticated,service_role;
alter table lc_private.clinical_followups enable row level security;
revoke all on lc_private.clinical_followups from public,anon,authenticated,service_role;
alter table lc_private.clinical_care_closures enable row level security;
revoke all on lc_private.clinical_care_closures from public,anon,authenticated,service_role;
