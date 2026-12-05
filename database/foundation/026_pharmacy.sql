create table lc_private.pharmacy_medications (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id), code text not null, name text not null, strength text not null, dosage_form text not null, stock_unit text not null, active boolean not null default true,
 unique(company_id,id), unique(company_id,code), check(length(trim(code))>0 and length(trim(name))>0 and length(trim(strength))>0 and length(trim(dosage_form))>0 and length(trim(stock_unit))>0)
);
create table lc_private.pharmacy_lots (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, medication_id uuid not null, lot_number text not null check(length(trim(lot_number))>0), expires_on date not null,
 unique(company_id,medication_id,id), unique(company_id,medication_id,lot_number), foreign key(company_id,medication_id) references lc_private.pharmacy_medications(company_id,id)
);
create table lc_private.pharmacy_stock (
 company_id uuid not null, branch_id uuid not null, medication_id uuid not null, lot_id uuid not null, quantity numeric not null default 0 check(quantity>=0 and quantity<'Infinity'::numeric),
 primary key(company_id,branch_id,medication_id,lot_id), foreign key(company_id,branch_id) references public.branches(company_id,id), foreign key(company_id,medication_id,lot_id) references lc_private.pharmacy_lots(company_id,medication_id,id)
);
create table lc_private.pharmacy_prescriptions (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, context_id uuid, staff_id uuid not null, category_id uuid not null, issued_at timestamptz not null default now(), valid_until timestamptz, status text not null default 'draft' check(status in ('draft','issued','cancelled')),
 unique(company_id,branch_id,patient_id,id), foreign key(company_id,branch_id,patient_id) references lc_private.clinical_patient_branches(company_id,branch_id,patient_id),
 foreign key(company_id,branch_id,patient_id,context_id) references lc_private.care_contexts(company_id,branch_id,patient_id,id),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id), foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id), check(valid_until is null or valid_until>=issued_at)
);
create table lc_private.pharmacy_prescription_items (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, prescription_id uuid not null, medication_id uuid not null, quantity numeric not null check(quantity>0 and quantity<'Infinity'::numeric), instructions text not null check(length(trim(instructions))>0),
 unique(company_id,branch_id,patient_id,prescription_id,medication_id,id), foreign key(company_id,branch_id,patient_id,prescription_id) references lc_private.pharmacy_prescriptions(company_id,branch_id,patient_id,id), foreign key(company_id,medication_id) references lc_private.pharmacy_medications(company_id,id)
);
create table lc_private.pharmacy_dispensations (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, prescription_id uuid not null, staff_id uuid not null, category_id uuid not null, dispensed_at timestamptz not null default now(),
 unique(company_id,branch_id,patient_id,prescription_id,id), foreign key(company_id,branch_id,patient_id,prescription_id) references lc_private.pharmacy_prescriptions(company_id,branch_id,patient_id,id), foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id), foreign key(company_id,staff_id,category_id) references lc_private.health_staff_categories(company_id,staff_id,category_id)
);
create table lc_private.pharmacy_dispensation_items (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, patient_id uuid not null, prescription_id uuid not null, dispensation_id uuid not null, prescription_item_id uuid not null, medication_id uuid not null, lot_id uuid not null, quantity numeric not null check(quantity>0 and quantity<'Infinity'::numeric),
 unique(dispensation_id,prescription_item_id,lot_id),
 foreign key(company_id,branch_id,patient_id,prescription_id,dispensation_id) references lc_private.pharmacy_dispensations(company_id,branch_id,patient_id,prescription_id,id),
 foreign key(company_id,branch_id,patient_id,prescription_id,medication_id,prescription_item_id) references lc_private.pharmacy_prescription_items(company_id,branch_id,patient_id,prescription_id,medication_id,id),
 foreign key(company_id,branch_id,medication_id,lot_id) references lc_private.pharmacy_stock(company_id,branch_id,medication_id,lot_id)
);
alter table lc_private.pharmacy_medications enable row level security;
revoke all on lc_private.pharmacy_medications from public,anon,authenticated,service_role;
alter table lc_private.pharmacy_lots enable row level security;
revoke all on lc_private.pharmacy_lots from public,anon,authenticated,service_role;
alter table lc_private.pharmacy_stock enable row level security;
revoke all on lc_private.pharmacy_stock from public,anon,authenticated,service_role;
alter table lc_private.pharmacy_prescriptions enable row level security;
revoke all on lc_private.pharmacy_prescriptions from public,anon,authenticated,service_role;
alter table lc_private.pharmacy_prescription_items enable row level security;
revoke all on lc_private.pharmacy_prescription_items from public,anon,authenticated,service_role;
alter table lc_private.pharmacy_dispensations enable row level security;
revoke all on lc_private.pharmacy_dispensations from public,anon,authenticated,service_role;
alter table lc_private.pharmacy_dispensation_items enable row level security;
revoke all on lc_private.pharmacy_dispensation_items from public,anon,authenticated,service_role;
create index pharmacy_prescriptions_patient_idx on lc_private.pharmacy_prescriptions(company_id,branch_id,patient_id);
create index pharmacy_dispensation_items_prescription_idx on lc_private.pharmacy_dispensation_items(company_id,branch_id,patient_id,prescription_id,medication_id,prescription_item_id);
create index pharmacy_dispensation_items_stock_idx on lc_private.pharmacy_dispensation_items(company_id,branch_id,medication_id,lot_id);
