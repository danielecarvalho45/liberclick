
create table public.platform_company_billing (
 company_id uuid primary key references public.companies(id),
 legal_name text not null check(length(trim(legal_name))>0),
 tax_id text, billing_email text, billing_phone text,
 created_at timestamptz not null default now()
);
create table public.commercial_plans (
 id uuid primary key default gen_random_uuid(), code text not null unique, name text not null,
 monthly_amount_cents bigint not null check(monthly_amount_cents>=0),
 currency text not null default 'BRL' check(currency='BRL'),
 active boolean not null default true, created_at timestamptz not null default now()
);
create table public.commercial_plan_modules (
 plan_id uuid not null references public.commercial_plans(id),
 module_code text not null references public.modules(code),
 primary key(plan_id,module_code)
);
create index commercial_plan_modules_module_idx on public.commercial_plan_modules(module_code);
create table public.company_contracts (
 id uuid primary key default gen_random_uuid(), company_id uuid not null references public.companies(id),
 plan_id uuid references public.commercial_plans(id), contract_number text not null unique,
 status text not null default 'draft' check(status in ('draft','active','suspended','terminated','expired')),
 starts_on date not null, ends_on date check(ends_on>=starts_on),
 monthly_amount_cents bigint not null check(monthly_amount_cents>=0),
 currency text not null default 'BRL' check(currency='BRL'),
 billing_day smallint check(billing_day between 1 and 31),
 created_at timestamptz not null default now(), unique(company_id,id)
);
create index company_contracts_company_idx on public.company_contracts(company_id);
create index company_contracts_plan_idx on public.company_contracts(plan_id);
create table public.contract_modules (
 company_id uuid not null, contract_id uuid not null, module_code text not null references public.modules(code),
 primary key(company_id,contract_id,module_code),
 foreign key(company_id,contract_id) references public.company_contracts(company_id,id)
);
create index contract_modules_module_idx on public.contract_modules(module_code);
create table public.subscription_invoices (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, contract_id uuid not null,
 reference_month date not null check(extract(day from reference_month)=1), due_on date not null,
 amount_cents bigint not null check(amount_cents>=0),
 currency text not null default 'BRL' check(currency='BRL'),
 status text not null default 'draft' check(status in ('draft','open','paid','void')),
 created_at timestamptz not null default now(),
 foreign key(company_id,contract_id) references public.company_contracts(company_id,id),
 unique(company_id,id), unique(company_id,contract_id,reference_month)
);
create table public.subscription_payments (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, invoice_id uuid not null,
 amount_cents bigint not null check(amount_cents>0),
 currency text not null default 'BRL' check(currency='BRL'),
 received_at timestamptz not null, method text, reference text,
 created_at timestamptz not null default now(),
 foreign key(company_id,invoice_id) references public.subscription_invoices(company_id,id)
);
create index subscription_payments_invoice_idx on public.subscription_payments(company_id,invoice_id);
alter table public.platform_company_billing enable row level security;
revoke all on public.platform_company_billing from public,anon,authenticated;
grant select on public.platform_company_billing to authenticated;
create policy owner_read on public.platform_company_billing for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.commercial_plans enable row level security;
revoke all on public.commercial_plans from public,anon,authenticated;
grant select on public.commercial_plans to authenticated;
create policy owner_read on public.commercial_plans for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.commercial_plan_modules enable row level security;
revoke all on public.commercial_plan_modules from public,anon,authenticated;
grant select on public.commercial_plan_modules to authenticated;
create policy owner_read on public.commercial_plan_modules for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.company_contracts enable row level security;
revoke all on public.company_contracts from public,anon,authenticated;
grant select on public.company_contracts to authenticated;
create policy owner_read on public.company_contracts for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.contract_modules enable row level security;
revoke all on public.contract_modules from public,anon,authenticated;
grant select on public.contract_modules to authenticated;
create policy owner_read on public.contract_modules for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.subscription_invoices enable row level security;
revoke all on public.subscription_invoices from public,anon,authenticated;
grant select on public.subscription_invoices to authenticated;
create policy owner_read on public.subscription_invoices for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.subscription_payments enable row level security;
revoke all on public.subscription_payments from public,anon,authenticated;
grant select on public.subscription_payments to authenticated;
create policy owner_read on public.subscription_payments for select to authenticated using ((select lc_private.is_platform_owner()));
