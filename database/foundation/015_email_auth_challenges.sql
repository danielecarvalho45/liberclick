create table lc_private.email_auth_challenges (
 id uuid primary key default gen_random_uuid(),
 company_id uuid not null,
 user_id uuid not null,
 session_id uuid not null,
 code_mac bytea not null check(octet_length(code_mac)=32),
 issued_at timestamptz not null default now(),
 expires_at timestamptz not null,
 attempts integer not null default 0 check(attempts between 0 and 5),
 consumed_at timestamptz,
 invalidated_at timestamptz,
 foreign key(company_id,user_id) references public.memberships(company_id,user_id) on delete cascade,
 check(expires_at>issued_at and expires_at<=issued_at+interval '15 minutes'),
 check(consumed_at is null or (consumed_at>=issued_at and consumed_at<expires_at and attempts<5)),
 check(invalidated_at is null or invalidated_at>=issued_at),
 check(consumed_at is null or invalidated_at is null)
);
create unique index email_auth_challenges_pending_idx on lc_private.email_auth_challenges(company_id,user_id,session_id) where consumed_at is null and invalidated_at is null;
create index email_auth_challenges_member_idx on lc_private.email_auth_challenges(company_id,user_id);
create index email_auth_challenges_expiry_idx on lc_private.email_auth_challenges(expires_at);
create table lc_private.email_auth_rate_limits (
 user_id uuid primary key references public.profiles(user_id) on delete cascade,
 window_started_at timestamptz not null,
 issue_count integer not null default 0 check(issue_count>=0),
 verify_count integer not null default 0 check(verify_count>=0),
 blocked_until timestamptz,
 check(blocked_until is null or blocked_until>=window_started_at)
);
alter table lc_private.email_auth_challenges enable row level security;
alter table lc_private.email_auth_rate_limits enable row level security;
revoke all on lc_private.email_auth_challenges,lc_private.email_auth_rate_limits from public,anon,authenticated;
