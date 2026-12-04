create function lc_private.valid_auth_session(require_mfa boolean default false) returns boolean language sql stable security definer set search_path='' as $$
select exists(select 1 from auth.sessions s where s.user_id=(select auth.uid()) and s.id::text=(select auth.jwt()->>'session_id') and (s.not_after is null or s.not_after>now()) and coalesce((select auth.jwt()->>'is_anonymous'),'false')='false' and (not require_mfa or (s.aal::text='aal2' and (select auth.jwt()->>'aal')='aal2')))
$$;
create function lc_private.valid_company_session(cid uuid) returns boolean language sql stable security definer set search_path='' as $$
select exists(select 1 from lc_private.company_session_authorizations a join public.company_auth_policies p on p.company_id=a.company_id join public.memberships m on m.company_id=a.company_id and m.user_id=a.user_id
where a.company_id=cid and a.user_id=(select auth.uid()) and a.session_id::text=(select auth.jwt()->>'session_id') and a.revoked_at is null and a.authorized_at<=now() and a.expires_at>now() and a.policy_version=p.policy_version and p.preferred_method<>'passkey'
and lc_private.valid_auth_session(p.preferred_method='mfa' or exists(select 1 from public.role_permissions rp where rp.company_id=m.company_id and rp.role_id=m.role_id and (rp.permission_code like '%.manage' or rp.permission_code in ('audit.read','finance.read','hr.read'))))
and (a.device_id is null or exists(select 1 from lc_private.trusted_devices d where d.id=a.device_id and d.company_id=a.company_id and d.user_id=a.user_id and d.revoked_at is null and d.verified_at<=now() and d.expires_at>now() and d.policy_version=p.policy_version and p.trusted_device_days>0 and d.expires_at<=d.verified_at+make_interval(hours=>24*p.trusted_device_days))))
$$;
revoke all on function lc_private.valid_auth_session(boolean),lc_private.valid_company_session(uuid) from public,anon,authenticated;
grant execute on function lc_private.valid_auth_session(boolean),lc_private.valid_company_session(uuid) to authenticated;
create or replace function lc_private.member_company(cid uuid) returns boolean language sql stable security definer set search_path='' as $$
select lc_private.valid_company_session(cid) and exists(select 1 from public.memberships m join public.profiles p on p.user_id=m.user_id join public.companies c on c.id=m.company_id join public.roles r on r.company_id=m.company_id and r.id=m.role_id where m.company_id=cid and m.user_id=(select auth.uid()) and m.active and p.active and c.active and r.active)
$$;
create or replace function lc_private.is_platform_owner() returns boolean language sql stable security definer set search_path='' as $$
select lc_private.valid_auth_session(true) and exists(select 1 from public.platform_memberships m join public.profiles p on p.user_id=m.user_id where m.user_id=(select auth.uid()) and m.active and p.active and m.platform_role='owner')
$$;
create or replace function lc_private.active_profile() returns boolean language sql stable security definer set search_path='' as $$
select lc_private.valid_auth_session(false) and exists(select 1 from public.profiles p where p.user_id=(select auth.uid()) and p.active)
$$;
alter policy own_profile on public.profiles using (user_id=(select auth.uid()) and active and (select lc_private.valid_auth_session(false)));
