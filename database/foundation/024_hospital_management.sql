create table lc_private.hospital_units (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, name text not null check(length(trim(name))>0), unit_type text not null check(length(trim(unit_type))>0), active boolean not null default true,
 unique(company_id,branch_id,id), unique(company_id,branch_id,name),
 foreign key(company_id,branch_id) references public.branches(company_id,id)
);
create table lc_private.hospital_rooms (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, unit_id uuid not null, name text not null check(length(trim(name))>0), active boolean not null default true,
 unique(company_id,branch_id,id), unique(company_id,branch_id,unit_id,name),
 foreign key(company_id,branch_id,unit_id) references lc_private.hospital_units(company_id,branch_id,id)
);
create table lc_private.hospital_beds (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, room_id uuid not null, code text not null check(length(trim(code))>0), active boolean not null default true,
 unique(company_id,branch_id,id), unique(company_id,branch_id,room_id,code),
 foreign key(company_id,branch_id,room_id) references lc_private.hospital_rooms(company_id,branch_id,id)
);
create table lc_private.hospital_admissions (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, admitting_staff_id uuid not null, category_id uuid not null, admitted_at timestamptz not null, ended_at timestamptz,
 unique(company_id,branch_id,patient_id,id),
 foreign key(company_id,branch_id,patient_id) references lc_private.clinical_patient_branches(company_id,branch_id,patient_id),
 foreign key(company_id,branch_id,admitting_staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,admitting_staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id),
 check(ended_at is null or ended_at>=admitted_at)
);
create unique index hospital_one_open_admission on lc_private.hospital_admissions(company_id,patient_id) where ended_at is null;
create table lc_private.hospital_bed_stays (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, admission_id uuid not null, bed_id uuid not null, started_at timestamptz not null, ended_at timestamptz,
 foreign key(company_id,branch_id,patient_id,admission_id) references lc_private.hospital_admissions(company_id,branch_id,patient_id,id),
 foreign key(company_id,branch_id,bed_id) references lc_private.hospital_beds(company_id,branch_id,id),
 check(ended_at is null or ended_at>started_at)
);
create unique index hospital_one_open_bed on lc_private.hospital_bed_stays(bed_id) where ended_at is null;
create unique index hospital_one_open_stay on lc_private.hospital_bed_stays(admission_id) where ended_at is null;
create index hospital_stays_admission_history on lc_private.hospital_bed_stays(admission_id,started_at);
create index hospital_stays_bed_history on lc_private.hospital_bed_stays(bed_id,started_at);
create table lc_private.hospital_discharges (
 admission_id uuid primary key, company_id uuid not null, branch_id uuid not null, patient_id uuid not null, staff_id uuid not null, category_id uuid not null, discharged_at timestamptz not null, reason text not null check(length(trim(reason))>0),
 foreign key(company_id,branch_id,patient_id,admission_id) references lc_private.hospital_admissions(company_id,branch_id,patient_id,id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id)
);
alter table lc_private.hospital_units enable row level security;
revoke all on lc_private.hospital_units from public,anon,authenticated,service_role;
alter table lc_private.hospital_rooms enable row level security;
revoke all on lc_private.hospital_rooms from public,anon,authenticated,service_role;
alter table lc_private.hospital_beds enable row level security;
revoke all on lc_private.hospital_beds from public,anon,authenticated,service_role;
alter table lc_private.hospital_admissions enable row level security;
revoke all on lc_private.hospital_admissions from public,anon,authenticated,service_role;
alter table lc_private.hospital_bed_stays enable row level security;
revoke all on lc_private.hospital_bed_stays from public,anon,authenticated,service_role;
alter table lc_private.hospital_discharges enable row level security;
revoke all on lc_private.hospital_discharges from public,anon,authenticated,service_role;
