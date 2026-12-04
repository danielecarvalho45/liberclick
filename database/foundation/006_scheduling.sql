
create table public.calendars (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, staff_id uuid not null,
 name text not null check(length(trim(name))>0), timezone text not null default 'America/Sao_Paulo',
 active boolean not null default true, created_at timestamptz not null default now(),
 foreign key(company_id,branch_id,staff_id) references public.staff_branches(company_id,branch_id,staff_id),
 unique(company_id,branch_id,id), unique(company_id,branch_id,id,staff_id)
);
create index calendars_staff_idx on public.calendars(company_id,branch_id,staff_id);
create table public.calendar_weekly_availability (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, calendar_id uuid not null,
 weekday smallint not null check(weekday between 1 and 7), starts_at time not null, ends_at time not null check(ends_at>starts_at),
 valid_from date not null, valid_until date check(valid_until>=valid_from),
 slot_minutes integer check(slot_minutes>0), interval_type text not null default 'available' check(interval_type in ('available','break')),
 foreign key(company_id,branch_id,calendar_id) references public.calendars(company_id,branch_id,id)
);
create index calendar_weekly_idx on public.calendar_weekly_availability(company_id,branch_id,calendar_id,weekday,valid_from);
create table public.calendar_date_exceptions (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, calendar_id uuid not null,
 local_date date not null, starts_at time not null, ends_at time not null check(ends_at>starts_at),
 interval_type text not null check(interval_type in ('available','unavailable','break')),
 reason text, created_at timestamptz not null default now(),
 foreign key(company_id,branch_id,calendar_id) references public.calendars(company_id,branch_id,id)
);
create index calendar_exceptions_idx on public.calendar_date_exceptions(company_id,branch_id,calendar_id,local_date);
create table public.calendar_blocks (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, calendar_id uuid,
 starts_at timestamptz not null, ends_at timestamptz not null check(ends_at>starts_at),
 reason text, active boolean not null default true, created_at timestamptz not null default now(),
 foreign key(company_id,branch_id) references public.branches(company_id,id),
 foreign key(company_id,branch_id,calendar_id) references public.calendars(company_id,branch_id,id)
);
create index calendar_blocks_idx on public.calendar_blocks(company_id,branch_id,calendar_id,starts_at);
create table public.appointment_series (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, calendar_id uuid not null,
 customer_id uuid not null, frequency text not null check(frequency in ('daily','weekly','monthly','custom')),
 repeat_interval integer not null default 1 check(repeat_interval>0), starts_on date not null, ends_on date check(ends_on>=starts_on),
 preferred_local_time time, active boolean not null default true, created_at timestamptz not null default now(),
 foreign key(company_id,branch_id,calendar_id) references public.calendars(company_id,branch_id,id),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id),
 unique(company_id,branch_id,id), unique(company_id,branch_id,calendar_id,id)
);
create index appointment_series_customer_idx on public.appointment_series(company_id,branch_id,customer_id);
create table public.appointments (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, calendar_id uuid not null, staff_id uuid not null,
 service_id uuid not null, series_id uuid, previous_appointment_id uuid,
 starts_at timestamptz not null, ends_at timestamptz not null check(ends_at>starts_at),
 status text not null default 'scheduled' check(status in ('scheduled','confirmed','attended','no_show','cancelled','rescheduled')),
 appointment_type text not null default 'individual' check(appointment_type in ('individual','group')),
 capacity integer not null default 1 check(capacity>0),
 created_at timestamptz not null default now(),
 foreign key(company_id,branch_id,calendar_id,staff_id) references public.calendars(company_id,branch_id,id,staff_id),
 foreign key(company_id,branch_id,staff_id,service_id) references public.staff_services(company_id,branch_id,staff_id,service_id),
 foreign key(company_id,branch_id,calendar_id,series_id) references public.appointment_series(company_id,branch_id,calendar_id,id),
 unique(company_id,branch_id,id),
 foreign key(company_id,branch_id,previous_appointment_id) references public.appointments(company_id,branch_id,id),
 check(previous_appointment_id is distinct from id)
);
create index appointments_calendar_idx on public.appointments(company_id,branch_id,calendar_id,starts_at);
create index appointments_staff_idx on public.appointments(company_id,branch_id,staff_id,service_id);
create index appointments_series_idx on public.appointments(company_id,branch_id,calendar_id,series_id);
create index appointments_previous_idx on public.appointments(company_id,branch_id,previous_appointment_id);
create table public.appointment_participants (
 company_id uuid not null, branch_id uuid not null, appointment_id uuid not null, customer_id uuid not null,
 status text not null default 'scheduled' check(status in ('scheduled','confirmed','attended','no_show','cancelled','rescheduled')),
 primary key(company_id,branch_id,appointment_id,customer_id),
 foreign key(company_id,branch_id,appointment_id) references public.appointments(company_id,branch_id,id),
 foreign key(company_id,branch_id,customer_id) references public.customer_branches(company_id,branch_id,customer_id)
);
create index appointment_participants_customer_idx on public.appointment_participants(company_id,branch_id,customer_id);
create table public.appointment_resources (
 company_id uuid not null, branch_id uuid not null, appointment_id uuid not null, resource_id uuid not null,
 primary key(company_id,branch_id,appointment_id,resource_id),
 foreign key(company_id,branch_id,appointment_id) references public.appointments(company_id,branch_id,id),
 foreign key(company_id,branch_id,resource_id) references public.operational_resources(company_id,branch_id,id)
);
create index appointment_resources_resource_idx on public.appointment_resources(company_id,branch_id,resource_id);
create table public.appointment_events (
 id uuid primary key default gen_random_uuid(), company_id uuid not null, branch_id uuid not null, appointment_id uuid not null,
 actor_id uuid, event_code text not null, occurred_at timestamptz not null default now(), reason text,
 foreign key(company_id,branch_id,appointment_id) references public.appointments(company_id,branch_id,id),
 foreign key(company_id,actor_id) references public.memberships(company_id,user_id)
);
create index appointment_events_appointment_idx on public.appointment_events(company_id,branch_id,appointment_id,occurred_at);
create index appointment_events_actor_idx on public.appointment_events(company_id,actor_id);
alter table public.calendars enable row level security;
revoke all on public.calendars from public,anon,authenticated;
grant select on public.calendars to authenticated;
create policy admin_branch_read on public.calendars for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.calendar_weekly_availability enable row level security;
revoke all on public.calendar_weekly_availability from public,anon,authenticated;
grant select on public.calendar_weekly_availability to authenticated;
create policy admin_branch_read on public.calendar_weekly_availability for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.calendar_date_exceptions enable row level security;
revoke all on public.calendar_date_exceptions from public,anon,authenticated;
grant select on public.calendar_date_exceptions to authenticated;
create policy admin_branch_read on public.calendar_date_exceptions for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.calendar_blocks enable row level security;
revoke all on public.calendar_blocks from public,anon,authenticated;
grant select on public.calendar_blocks to authenticated;
create policy admin_branch_read on public.calendar_blocks for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.appointment_series enable row level security;
revoke all on public.appointment_series from public,anon,authenticated;
grant select on public.appointment_series to authenticated;
create policy admin_branch_read on public.appointment_series for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.appointments enable row level security;
revoke all on public.appointments from public,anon,authenticated;
grant select on public.appointments to authenticated;
create policy admin_branch_read on public.appointments for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.appointment_participants enable row level security;
revoke all on public.appointment_participants from public,anon,authenticated;
grant select on public.appointment_participants to authenticated;
create policy admin_branch_read on public.appointment_participants for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.appointment_resources enable row level security;
revoke all on public.appointment_resources from public,anon,authenticated;
grant select on public.appointment_resources to authenticated;
create policy admin_branch_read on public.appointment_resources for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
alter table public.appointment_events enable row level security;
revoke all on public.appointment_events from public,anon,authenticated;
grant select on public.appointment_events to authenticated;
create policy admin_branch_read on public.appointment_events for select to authenticated using(lc_private.has_permission(company_id,'admin.read',branch_id));
