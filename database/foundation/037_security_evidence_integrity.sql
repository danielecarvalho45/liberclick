create or replace function lc_private.check_detection_observation_scope() returns trigger language plpgsql security invoker set search_path='' as $$
declare e public.platform_access_events%rowtype;
begin
 select * into e from public.platform_access_events where id=new.access_event_id for share;
 if not found or e.company_id is distinct from new.company_id or e.branch_id is distinct from new.branch_id then raise exception 'access event scope mismatch' using errcode='23503'; end if;
 if new.observed_at<e.occurred_at then raise exception 'observation precedes event' using errcode='23514'; end if;
 if tg_op='UPDATE' then
 if (new.company_id,new.branch_id,new.access_event_id,new.subject_ref,new.observed_at,new.device_state) is distinct from (old.company_id,old.branch_id,old.access_event_id,old.subject_ref,old.observed_at,old.device_state) and (exists(select 1 from lc_private.security_detection_evaluations where observation_id=old.id) or exists(select 1 from lc_private.security_detection_evidence where observation_id=old.id)) then raise exception 'referenced observation locked' using errcode='23514'; end if;
 end if;
 return new;
end $$;
create function lc_private.protect_observed_access_event() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.company_id,new.branch_id,new.actor_id,new.event_code,new.outcome,new.occurred_at) is distinct from (old.company_id,old.branch_id,old.actor_id,old.event_code,old.outcome,old.occurred_at) and exists(select 1 from lc_private.security_access_observations where access_event_id=old.id) then raise exception 'observed event locked' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_observed_access_event before update on public.platform_access_events for each row execute function lc_private.protect_observed_access_event();
create function lc_private.check_detection_evaluation() returns trigger language plpgsql security invoker set search_path='' as $$
declare r lc_private.security_detection_rules%rowtype; o lc_private.security_access_observations%rowtype;
begin
 select * into strict r from lc_private.security_detection_rules where company_id=new.company_id and id=new.rule_id and signal_code=new.signal_code for share;
 select * into strict o from lc_private.security_access_observations where company_id=new.company_id and id=new.observation_id for share;
 if o.observed_at not between new.window_started_at and new.window_ended_at or new.window_ended_at-new.window_started_at>make_interval(secs=>r.window_seconds) or (new.result='simulated_match') is distinct from (new.observed_count>=r.threshold_count) then raise exception 'evaluation window or threshold mismatch' using errcode='23514'; end if;
 if tg_op='UPDATE' then
 if (new.company_id,new.rule_id,new.signal_code,new.observation_id,new.window_started_at,new.window_ended_at,new.observed_count,new.result,new.evaluated_at) is distinct from (old.company_id,old.rule_id,old.signal_code,old.observation_id,old.window_started_at,old.window_ended_at,old.observed_count,old.result,old.evaluated_at) and (exists(select 1 from lc_private.security_detection_evidence where evaluation_id=old.id) or exists(select 1 from lc_private.security_detection_actions where evaluation_id=old.id)) then raise exception 'referenced evaluation locked' using errcode='23514'; end if;
 end if;
 return new;
end $$;
create trigger check_detection_evaluation before insert or update on lc_private.security_detection_evaluations for each row execute function lc_private.check_detection_evaluation();
create function lc_private.protect_evaluated_rule() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.threshold_count,new.window_seconds) is distinct from (old.threshold_count,old.window_seconds) and exists(select 1 from lc_private.security_detection_evaluations where rule_id=old.id) then raise exception 'evaluated rule locked' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_evaluated_rule before update on lc_private.security_detection_rules for each row execute function lc_private.protect_evaluated_rule();
create function lc_private.check_detection_evidence() returns trigger language plpgsql security invoker set search_path='' as $$
declare v lc_private.security_detection_evaluations%rowtype; a lc_private.security_access_observations%rowtype; o lc_private.security_access_observations%rowtype;
begin
 select * into strict v from lc_private.security_detection_evaluations where company_id=new.company_id and id=new.evaluation_id for share;
 select * into strict a from lc_private.security_access_observations where company_id=new.company_id and id=v.observation_id for share;
 select * into strict o from lc_private.security_access_observations where company_id=new.company_id and id=new.observation_id for share;
 if a.branch_id is distinct from o.branch_id or a.subject_ref is distinct from o.subject_ref or (a.subject_ref is null and a.id<>o.id) or o.observed_at not between v.window_started_at and v.window_ended_at or new.recorded_at<v.evaluated_at then raise exception 'evidence scope or window mismatch' using errcode='23514'; end if;
 return new;
end $$;
create trigger check_detection_evidence before insert or update on lc_private.security_detection_evidence for each row execute function lc_private.check_detection_evidence();
revoke all on function lc_private.check_detection_observation_scope() from public,anon,authenticated,service_role;
revoke all on function lc_private.protect_observed_access_event() from public,anon,authenticated,service_role;
revoke all on function lc_private.check_detection_evaluation() from public,anon,authenticated,service_role;
revoke all on function lc_private.protect_evaluated_rule() from public,anon,authenticated,service_role;
revoke all on function lc_private.check_detection_evidence() from public,anon,authenticated,service_role;
