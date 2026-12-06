-- Admin 05d: série finita atômica e emissão segura de confirmação (sem endpoint externo).
create function lc_private.admin_series_create(p_company uuid,p_branch uuid,p_first uuid,p_weeks integer,p_count integer) returns uuid language plpgsql security definer set search_path='' as $$ declare a public.appointments%rowtype; cust uuid; tz text; sid uuid; i integer; v_id uuid; st timestamptz; en timestamptz; d date;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if p_weeks is null or p_weeks not in (1,2) or p_count is null or p_count not between 2 and 26 then raise exception 'Série inválida' using errcode='22023'; end if;
 select * into a from public.appointments where company_id=p_company and branch_id=p_branch and id=p_first for update;
 if not found then raise exception 'Agendamento indisponível' using errcode='42501'; end if;
 if a.appointment_type<>'individual' or a.status not in ('scheduled','confirmed') or a.series_id is not null or a.starts_at<=statement_timestamp() or exists(select 1 from public.appointment_resources where company_id=p_company and branch_id=p_branch and appointment_id=p_first) then raise exception 'Série não permitida' using errcode='23514'; end if;
 select customer_id into cust from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_first and status=a.status;
 if not found or (select count(*) from public.appointment_participants where company_id=p_company and branch_id=p_branch and appointment_id=p_first)<>1 then raise exception 'Participante inválido' using errcode='23514'; end if;
 select timezone into tz from public.calendars where company_id=p_company and branch_id=p_branch and id=a.calendar_id;
 d:=(a.starts_at at time zone tz)::date;
 insert into public.appointment_series(company_id,branch_id,calendar_id,customer_id,frequency,repeat_interval,starts_on,ends_on,preferred_local_time) values(p_company,p_branch,a.calendar_id,cust,'weekly',p_weeks,d,d+7*p_weeks*(p_count-1),(a.starts_at at time zone tz)::time) returning id into sid;
 update public.appointments set series_id=sid where id=p_first;
 for i in 1..p_count-1 loop
 st:=((a.starts_at at time zone tz)+make_interval(days=>7*p_weeks*i)) at time zone tz; en:=st+(a.ends_at-a.starts_at);
 v_id:=lc_private.admin_calendar_book(p_company,p_branch,gen_random_uuid(),a.calendar_id,a.service_id,cust,st,en);
 update public.appointments set series_id=sid where id=v_id;
 end loop;
 insert into public.appointment_events(company_id,branch_id,appointment_id,actor_id,event_code) values(p_company,p_branch,p_first,auth.uid(),'series_created');
 return sid;
end $$;
revoke all on function lc_private.admin_series_create(uuid,uuid,uuid,integer,integer) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_series_create(uuid,uuid,uuid,integer,integer) to authenticated;
create function public.admin_series_create(p_company uuid,p_branch uuid,p_first uuid,p_weeks integer,p_count integer) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_series_create(p_company,p_branch,p_first,p_weeks,p_count) $$;
revoke all on function public.admin_series_create(uuid,uuid,uuid,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.admin_series_create(uuid,uuid,uuid,integer,integer) to authenticated;
create function lc_private.admin_confirmation_issue(p_company uuid,p_branch uuid,p_id uuid,p_customer uuid,p_expires timestamptz) returns text language plpgsql security definer set search_path='' as $$ declare v_id uuid; token text; end_at timestamptz;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select a.starts_at into end_at from public.appointments a join public.appointment_participants b on (b.company_id,b.branch_id,b.appointment_id)=(a.company_id,a.branch_id,a.id) where a.company_id=p_company and a.branch_id=p_branch and a.id=p_id and b.customer_id=p_customer and a.status in ('scheduled','confirmed') and b.status in ('scheduled','confirmed');
 if not found then raise exception 'Agendamento indisponível' using errcode='42501'; end if;
 if p_expires is null or p_expires<=statement_timestamp() or p_expires>end_at or p_expires>statement_timestamp()+interval '30 days' then raise exception 'Validade inválida' using errcode='22023'; end if;
 update public.confirmation_links set revoked_at=statement_timestamp() where company_id=p_company and branch_id=p_branch and appointment_id=p_id and customer_id=p_customer and purpose='appointment_confirmation' and revoked_at is null and consumed_at is null;
 token:=encode(extensions.gen_random_bytes(32),'hex');
 insert into public.confirmation_links(company_id,branch_id,customer_id,appointment_id,purpose,expires_at) values(p_company,p_branch,p_customer,p_id,'appointment_confirmation',p_expires) returning id into v_id;
 insert into lc_private.confirmation_link_secrets(link_id,token_hash) values(v_id,extensions.digest(token,'sha256'));
 return token;
end $$;
revoke all on function lc_private.admin_confirmation_issue(uuid,uuid,uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_confirmation_issue(uuid,uuid,uuid,uuid,timestamptz) to authenticated;
create function public.admin_confirmation_issue(p_company uuid,p_branch uuid,p_id uuid,p_customer uuid,p_expires timestamptz) returns text language sql security invoker set search_path='' as $$ select lc_private.admin_confirmation_issue(p_company,p_branch,p_id,p_customer,p_expires) $$;
revoke all on function public.admin_confirmation_issue(uuid,uuid,uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.admin_confirmation_issue(uuid,uuid,uuid,uuid,timestamptz) to authenticated;