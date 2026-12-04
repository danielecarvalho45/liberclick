create table lc_private.trusted_devices (
 id uuid primary key default gen_random_uuid(),
 company_id uuid not null,
 user_id uuid not null,
 credential_hash bytea not null unique check(octet_length(credential_hash)=32),
 device_label text not null check(length(device_label) between 1 and 120),
 policy_version bigint not null check(policy_version>0),
 verified_at timestamptz not null,
 expires_at timestamptz not null,
 revoked_at timestamptz,
 unique(company_id,user_id,id),
 foreign key(company_id,user_id) references public.memberships(company_id,user_id) on delete cascade,
 check(expires_at>verified_at and expires_at<=verified_at+interval '720 hours'),
 check(revoked_at is null or revoked_at>=verified_at)
);
create table lc_private.company_session_authorizations (
 company_id uuid not null,
 user_id uuid not null,
 session_id uuid not null,
 device_id uuid,
 policy_version bigint not null check(policy_version>0),
 authorized_at timestamptz not null,
 expires_at timestamptz not null,
 revoked_at timestamptz,
 primary key(company_id,user_id,session_id),
 foreign key(company_id,user_id) references public.memberships(company_id,user_id) on delete cascade,
 foreign key(company_id,user_id,device_id) references lc_private.trusted_devices(company_id,user_id,id) on delete cascade,
 check(expires_at>authorized_at),
 check(revoked_at is null or revoked_at>=authorized_at)
);
create index company_session_authorizations_device_idx on lc_private.company_session_authorizations(company_id,user_id,device_id);
create index company_session_authorizations_session_idx on lc_private.company_session_authorizations(session_id);
alter table lc_private.trusted_devices enable row level security;
alter table lc_private.company_session_authorizations enable row level security;
revoke all on lc_private.trusted_devices,lc_private.company_session_authorizations from public,anon,authenticated;
