-- Admin 05f: consumo por backend confiável, sem acesso anônimo direto.
create function public.admin_confirmation_receive(p_token text,p_response text) returns boolean
language plpgsql security invoker set search_path='' as $$
begin
 return lc_private.admin_confirmation_receive(p_token,p_response);
end $$;
revoke all on function public.admin_confirmation_receive(text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_confirmation_receive(text,text) to service_role;
create function lc_private.admin_confirmation_receive(p_token text,p_response text) returns boolean
language plpgsql security definer set search_path='' as $$
declare l public.confirmation_links%rowtype; a public.appointments%rowtype; cid uuid; lid uuid;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 if p_token is null or p_token !~ '^[0-9a-f]{64}$' or p_response is null or p_response not in ('confirm','reschedule','decline') then return false; end if;
 select x.company_id,x.id into cid,lid from public.confirmation_links x join lc_private.confirmation_link_secrets h on h.link_id=x.id where h.token_hash=extensions.digest(p_token,'sha256') and x.purpose='appointment_confirmation';
 if not found then return false; end if;
 perform 1 from public.companies where id=cid for update;
 select * into l from public.confirmation_links where id=lid for update;
 if not found or l.revoked_at is not null or l.consumed_at is not null or l.expires_at<=clock_timestamp() then return false; end if;
 if not coalesce(lc_private.module_is_entitled(l.company_id,l.branch_id,'admin'),false) or not coalesce(lc_private.module_is_entitled(l.company_id,l.branch_id,'scheduling'),false) then return false; end if;
 select * into a from public.appointments where company_id=l.company_id and branch_id=l.branch_id and id=l.appointment_id for update;
 if not found or a.status not in ('scheduled','confirmed') or a.starts_at<=clock_timestamp() then return false; end if;
 if not exists(select 1 from public.appointment_participants where company_id=l.company_id and branch_id=l.branch_id and appointment_id=l.appointment_id and customer_id=l.customer_id and status in ('scheduled','confirmed')) then return false; end if;
 update public.confirmation_links set consumed_at=clock_timestamp() where id=l.id and expires_at>clock_timestamp() and consumed_at is null and revoked_at is null;
 if not found then return false; end if;
 insert into public.confirmation_responses(company_id,branch_id,link_id,response) values(l.company_id,l.branch_id,l.id,p_response);
 if p_response='confirm' then
 update public.appointment_participants set status='confirmed' where company_id=l.company_id and branch_id=l.branch_id and appointment_id=l.appointment_id and customer_id=l.customer_id;
 if a.appointment_type='individual' then update public.appointments set status='confirmed' where id=a.id; end if;
 end if;
 -- A negativa é registrada para decisão administrativa, sem cancelar automaticamente.
 insert into public.appointment_events(company_id,branch_id,appointment_id,event_code) values(l.company_id,l.branch_id,l.appointment_id,'customer_'||p_response);
 if p_response in ('reschedule','decline') then
 insert into public.notifications(company_id,branch_id,recipient_id,event_code,title,message)
 select distinct l.company_id,l.branch_id,m.user_id,'admin.confirmation_response','Resposta de agendamento','Há uma resposta de cliente aguardando análise.'
 from public.memberships m join public.roles r on (r.company_id,r.id)=(m.company_id,m.role_id) join public.profiles pr on pr.user_id=m.user_id
 where m.company_id=l.company_id and m.active and r.active and pr.active
 and (m.all_branches or exists(select 1 from public.branch_memberships b where b.company_id=m.company_id and b.branch_id=l.branch_id and b.user_id=m.user_id))
 and exists(select 1 from public.role_permissions rp where rp.company_id=m.company_id and rp.role_id=m.role_id and rp.permission_code='admin.read')
 and exists(select 1 from public.role_permissions rp where rp.company_id=m.company_id and rp.role_id=m.role_id and rp.permission_code='scheduling.write')
 and not exists(select 1 from public.platform_memberships pm where pm.user_id=m.user_id and pm.active);
 end if;
 return true;
end $$;
revoke all on function lc_private.admin_confirmation_receive(text,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_confirmation_receive(text,text) to service_role;
