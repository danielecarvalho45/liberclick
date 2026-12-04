create table public.security_signal_catalog (
 code text primary key,
 name text not null,
 suggested_severity text not null check(suggested_severity in ('low','medium','high','critical')),
 active boolean not null default true
);
create table public.security_alerts (
 id uuid primary key default gen_random_uuid(),
 signal_code text not null references public.security_signal_catalog(code),
 access_event_id uuid not null references public.platform_access_events(id),
 incident_id uuid references public.security_incidents(id),
 status text not null default 'open' check(status in ('open','reviewing','dismissed','escalated')),
 detected_at timestamptz not null default now(),
 reviewed_at timestamptz,
 unique(signal_code,access_event_id),
 check(reviewed_at is null or reviewed_at>=detected_at),
 check(status<>'escalated' or incident_id is not null)
);
create index security_alerts_event_idx on public.security_alerts(access_event_id);
create index security_alerts_incident_idx on public.security_alerts(incident_id);
create index security_alerts_status_idx on public.security_alerts(status,detected_at);
create function lc_private.enforce_alert_scope() returns trigger language plpgsql set search_path='' as $$
begin
 if new.incident_id is not null and not exists (
 select 1 from public.platform_access_events e join public.security_incidents i on i.id=new.incident_id
 where e.id=new.access_event_id and e.company_id is not distinct from i.company_id and e.branch_id is not distinct from i.branch_id
 ) then raise exception 'Alert and incident scope mismatch' using errcode='23514'; end if;
 return new;
end;
$$;
revoke all on function lc_private.enforce_alert_scope() from public,anon,authenticated;
create trigger enforce_alert_scope before insert or update on public.security_alerts for each row execute function lc_private.enforce_alert_scope();
alter table public.security_signal_catalog enable row level security;
alter table public.security_alerts enable row level security;
revoke all on public.security_signal_catalog,public.security_alerts from public,anon,authenticated;
grant select on public.security_signal_catalog,public.security_alerts to authenticated;
create policy owner_read on public.security_signal_catalog for select to authenticated using((select lc_private.is_platform_owner()));
create policy owner_read on public.security_alerts for select to authenticated using((select lc_private.is_platform_owner()));
insert into public.security_signal_catalog(code,name,suggested_severity) values
 ('repeated_auth_denials','Tentativas de autenticação repetidas','medium'),
 ('revoked_session_attempt','Tentativa com sessão revogada','high'),
 ('revoked_device_attempt','Tentativa com dispositivo revogado','high'),
 ('privilege_violation','Tentativa de acesso privilegiado indevido','high'),
 ('tenant_boundary_violation','Tentativa de acesso entre empresas','high'),
 ('credential_abuse','Indício de abuso de credenciais','high');
insert into public.integrity_check_catalog(code,name) values
 ('session_enforcement','Imposição das regras de sessão'),
 ('privileged_mfa','Autenticação privilegiada'),
 ('trusted_devices','Segurança de dispositivos confiáveis'),
 ('challenge_rate_limits','Limitação de desafios de autenticação'),
 ('service_availability','Disponibilidade dos serviços'),
 ('access_audit','Auditoria de acessos');
