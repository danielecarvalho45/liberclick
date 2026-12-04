
create function lc_private.is_platform_owner() returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.platform_memberships m join public.profiles p on p.user_id=m.user_id where m.user_id=(select auth.uid()) and m.active and p.active and m.platform_role='owner')
$$;
revoke all on function lc_private.is_platform_owner() from public,anon,authenticated;
grant execute on function lc_private.is_platform_owner() to authenticated;
create table public.platform_company_registry (
 company_id uuid primary key references public.companies(id),
 lifecycle_status text not null default 'prospect' check(lifecycle_status in ('prospect','onboarding','active','suspended','closed')),
 onboarded_at timestamptz, created_at timestamptz not null default now()
);
create table public.platform_preferences (
 user_id uuid primary key references public.platform_memberships(user_id),
 locale text not null default 'pt-BR', timezone text not null default 'America/Sao_Paulo',
 theme text not null default 'system' check(theme in ('system','light','dark'))
);
create table public.platform_services (
 code text primary key, name text not null, active boolean not null default true
);
create table public.platform_service_checks (
 id uuid primary key default gen_random_uuid(), service_code text not null references public.platform_services(code),
 status text not null check(status in ('unknown','operational','degraded','unavailable','maintenance')),
 checked_at timestamptz not null default now(), latency_ms integer check(latency_ms>=0)
);
create index platform_service_checks_idx on public.platform_service_checks(service_code,checked_at desc);
create table public.platform_metric_catalog (
 code text primary key, name text not null, unit text not null
);
create table public.platform_metric_samples (
 id uuid primary key default gen_random_uuid(), metric_code text not null references public.platform_metric_catalog(code),
 value numeric not null, measured_at timestamptz not null default now(), unique(metric_code,measured_at)
);
create table public.platform_events (
 id uuid primary key default gen_random_uuid(), actor_id uuid references auth.users(id) on delete set null,
 company_id uuid references public.companies(id), event_code text not null, occurred_at timestamptz not null default now()
);
create index platform_events_actor_idx on public.platform_events(actor_id);
create index platform_events_company_idx on public.platform_events(company_id,occurred_at desc);
alter table public.platform_company_registry enable row level security;
revoke all on public.platform_company_registry from public,anon,authenticated;
grant select on public.platform_company_registry to authenticated;
create policy owner_read on public.platform_company_registry for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.platform_preferences enable row level security;
revoke all on public.platform_preferences from public,anon,authenticated;
grant select on public.platform_preferences to authenticated;
create policy owner_read on public.platform_preferences for select to authenticated using ((select lc_private.is_platform_owner()) and user_id=(select auth.uid()));
alter table public.platform_services enable row level security;
revoke all on public.platform_services from public,anon,authenticated;
grant select on public.platform_services to authenticated;
create policy owner_read on public.platform_services for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.platform_service_checks enable row level security;
revoke all on public.platform_service_checks from public,anon,authenticated;
grant select on public.platform_service_checks to authenticated;
create policy owner_read on public.platform_service_checks for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.platform_metric_catalog enable row level security;
revoke all on public.platform_metric_catalog from public,anon,authenticated;
grant select on public.platform_metric_catalog to authenticated;
create policy owner_read on public.platform_metric_catalog for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.platform_metric_samples enable row level security;
revoke all on public.platform_metric_samples from public,anon,authenticated;
grant select on public.platform_metric_samples to authenticated;
create policy owner_read on public.platform_metric_samples for select to authenticated using ((select lc_private.is_platform_owner()));
alter table public.platform_events enable row level security;
revoke all on public.platform_events from public,anon,authenticated;
grant select on public.platform_events to authenticated;
create policy owner_read on public.platform_events for select to authenticated using ((select lc_private.is_platform_owner()));
insert into public.platform_services(code,name) values ('database','Banco de dados'),('repository','Repositório'),('frontend','Aplicação web');
insert into public.platform_metric_catalog(code,name,unit) values ('companies_active','Empresas ativas','count'),('branches_active','Filiais ativas','count'),('users_active','Usuários ativos','count');
