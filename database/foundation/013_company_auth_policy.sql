create table public.company_auth_policies (
 company_id uuid primary key references public.companies(id),
 preferred_method text not null default 'email_code' check(preferred_method in ('password','email_code','passkey','mfa')),
 trusted_device_days integer not null default 0 check(trusted_device_days in (0,7,15,30)),
 passkeys_allowed boolean not null default false,
 policy_version bigint not null default 1 check(policy_version>0),
 updated_at timestamptz not null default now(),
 check(preferred_method <> 'passkey' or passkeys_allowed)
);
alter table public.company_auth_policies enable row level security;
revoke all on public.company_auth_policies from public,anon,authenticated;
grant select on public.company_auth_policies to authenticated;
create policy authorized_company_read on public.company_auth_policies for select to authenticated
using (lc_private.has_permission(company_id,'users.manage'));
