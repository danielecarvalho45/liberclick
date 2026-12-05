create table lc_private.vaccines (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, medication_id uuid not null, name text not null check(length(trim(name))>0), active boolean not null default true,
 unique(company_id,id), unique(company_id,id,medication_id), unique(company_id,medication_id),
 foreign key(company_id,medication_id) references lc_private.pharmacy_medications(company_id,id)
);
create table lc_private.vaccine_schedules (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, vaccine_id uuid not null, name text not null check(length(trim(name))>0), version integer not null check(version>0), active boolean not null default false,
 unique(company_id,vaccine_id,id), unique(company_id,vaccine_id,name,version),
 foreign key(company_id,vaccine_id) references lc_private.vaccines(company_id,id)
);
create table lc_private.vaccine_schedule_steps (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, vaccine_id uuid not null, schedule_id uuid not null, dose_number integer not null check(dose_number>0), label text not null check(length(trim(label))>0), interval_days integer check(interval_days>=0),
 unique(company_id,vaccine_id,id), unique(company_id,vaccine_id,schedule_id,dose_number),
 foreign key(company_id,vaccine_id,schedule_id) references lc_private.vaccine_schedules(company_id,vaccine_id,id)
);
create table lc_private.vaccine_administrations (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, record_id uuid not null, context_id uuid, staff_id uuid not null, category_id uuid not null, vaccine_id uuid not null, medication_id uuid not null, lot_id uuid not null, step_id uuid, administered_at timestamptz not null, recorded_at timestamptz not null default now(), quantity numeric not null check(quantity>0 and quantity<'Infinity'::numeric), route text not null check(length(trim(route))>0), site text,
 unique(company_id,branch_id,patient_id,vaccine_id,id),
 foreign key(company_id,branch_id,patient_id) references lc_private.clinical_patient_branches(company_id,branch_id,patient_id),
 foreign key(company_id,patient_id,record_id) references lc_private.clinical_records(company_id,patient_id,id),
 foreign key(company_id,branch_id,patient_id,context_id) references lc_private.care_contexts(company_id,branch_id,patient_id,id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 foreign key(company_id,vaccine_id,medication_id) references lc_private.vaccines(company_id,id,medication_id),
 foreign key(company_id,branch_id,medication_id,lot_id) references lc_private.pharmacy_stock(company_id,branch_id,medication_id,lot_id),
 foreign key(company_id,vaccine_id,step_id) references lc_private.vaccine_schedule_steps(company_id,vaccine_id,id),
 check(administered_at<=recorded_at)
);
create table lc_private.vaccine_followups (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, vaccine_id uuid not null, prior_administration_id uuid, step_id uuid not null, due_on date not null, status text not null default 'planned' check(status in ('planned','completed','cancelled')), completed_administration_id uuid,
 foreign key(company_id,branch_id,patient_id) references lc_private.clinical_patient_branches(company_id,branch_id,patient_id),
 foreign key(company_id,vaccine_id,step_id) references lc_private.vaccine_schedule_steps(company_id,vaccine_id,id),
 foreign key(company_id,branch_id,patient_id,vaccine_id,prior_administration_id) references lc_private.vaccine_administrations(company_id,branch_id,patient_id,vaccine_id,id),
 foreign key(company_id,branch_id,patient_id,vaccine_id,completed_administration_id) references lc_private.vaccine_administrations(company_id,branch_id,patient_id,vaccine_id,id),
 check(status<>'completed' or completed_administration_id is not null), check(prior_administration_id is null or completed_administration_id is null or prior_administration_id<>completed_administration_id)
);
create table lc_private.vaccine_cold_chain_equipment (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, code text not null check(length(trim(code))>0), name text not null check(length(trim(name))>0), active boolean not null default true,
 unique(company_id,branch_id,id), unique(company_id,branch_id,code), foreign key(company_id,branch_id) references public.branches(company_id,id)
);
create table lc_private.vaccine_temperature_readings (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, equipment_id uuid not null, staff_id uuid not null, measured_at timestamptz not null, recorded_at timestamptz not null default now(), temperature_c numeric not null check(temperature_c not in ('NaN'::numeric,'Infinity'::numeric,'-Infinity'::numeric)), notes text,
 foreign key(company_id,branch_id,equipment_id) references lc_private.vaccine_cold_chain_equipment(company_id,branch_id,id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 check(measured_at<=recorded_at)
);
alter table lc_private.vaccines enable row level security;
revoke all on lc_private.vaccines from public,anon,authenticated,service_role;
alter table lc_private.vaccine_schedules enable row level security;
revoke all on lc_private.vaccine_schedules from public,anon,authenticated,service_role;
alter table lc_private.vaccine_schedule_steps enable row level security;
revoke all on lc_private.vaccine_schedule_steps from public,anon,authenticated,service_role;
alter table lc_private.vaccine_administrations enable row level security;
revoke all on lc_private.vaccine_administrations from public,anon,authenticated,service_role;
alter table lc_private.vaccine_followups enable row level security;
revoke all on lc_private.vaccine_followups from public,anon,authenticated,service_role;
alter table lc_private.vaccine_cold_chain_equipment enable row level security;
revoke all on lc_private.vaccine_cold_chain_equipment from public,anon,authenticated,service_role;
alter table lc_private.vaccine_temperature_readings enable row level security;
revoke all on lc_private.vaccine_temperature_readings from public,anon,authenticated,service_role;
create index vaccine_admin_patient_idx on lc_private.vaccine_administrations(company_id,branch_id,patient_id,administered_at);
create index vaccine_admin_stock_idx on lc_private.vaccine_administrations(company_id,branch_id,medication_id,lot_id);
create index vaccine_followups_due_idx on lc_private.vaccine_followups(company_id,branch_id,due_on);
create index vaccine_temperature_equipment_idx on lc_private.vaccine_temperature_readings(company_id,branch_id,equipment_id,measured_at);
