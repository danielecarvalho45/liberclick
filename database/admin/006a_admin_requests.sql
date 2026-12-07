-- Admin 06a: solicitações internas e notificações administrativas.
create function lc_private.admin_request_recipient(p_company uuid,p_branch uuid,p_user uuid) returns boolean language sql stable security invoker set search_path='' as $$
select exists(select 1 from public.memberships m join public.roles r on (r.company_id,r.id)=(m.company_id,m.role_id) join public.profiles pr on pr.user_id=m.user_id
where m.company_id=p_company and m.user_id=p_user and m.active and r.active and pr.active and (m.all_branches or exists(select 1 from public.branch_memberships b where b.company_id=p_company and b.branch_id=p_branch and b.user_id=m.user_id))
and exists(select 1 from public.role_permissions rp where rp.company_id=p_company and rp.role_id=m.role_id and rp.permission_code='admin.read')
and exists(select 1 from public.role_permissions rp where rp.company_id=p_company and rp.role_id=m.role_id and rp.permission_code='scheduling.write')
and not exists(select 1 from public.platform_memberships pm where pm.user_id=m.user_id and pm.active));
$$;
revoke all on function lc_private.admin_request_recipient(uuid,uuid,uuid) from public,anon,authenticated,service_role;
create function lc_private.admin_queue_close(p_company uuid,p_branch uuid,p_queue uuid,p_reason text) returns void language plpgsql security definer set search_path='' as $$ begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if nullif(btrim(p_reason),'') is null then raise exception 'Justificativa obrigatória' using errcode='22023'; end if;
 if exists(select 1 from public.queue_entries where company_id=p_company and branch_id=p_branch and queue_id=p_queue and status in ('waiting','in_progress')) then raise exception 'Fila com entradas ativas' using errcode='23514'; end if;
 update public.service_queues set active=false where company_id=p_company and branch_id=p_branch and id=p_queue and active;
 if not found then raise exception 'Fila indisponível' using errcode='42501'; end if;
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.queue.closed','service_queue',p_queue);
end $$;
revoke all on function lc_private.admin_queue_close(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_queue_close(uuid,uuid,uuid,text) to authenticated;
create function public.admin_queue_close(p_company uuid,p_branch uuid,p_queue uuid,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_queue_close(p_company,p_branch,p_queue,p_reason) $$;
revoke all on function public.admin_queue_close(uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_queue_close(uuid,uuid,uuid,text) to authenticated;
create function lc_private.admin_queue_priority(p_company uuid,p_branch uuid,p_entry uuid,p_priority integer,p_due timestamptz,p_reason text) returns void language plpgsql security definer set search_path='' as $$ begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if p_priority is null or p_priority<0 or nullif(btrim(p_reason),'') is null or (p_due is not null and (not isfinite(p_due) or p_due<statement_timestamp())) then raise exception 'Dados inválidos' using errcode='22023'; end if;
 if exists(select 1 from public.service_offers where company_id=p_company and branch_id=p_branch and entry_id=p_entry and status='pending') then raise exception 'Oferta pendente determina prazo' using errcode='23514'; end if;
 update public.queue_entries set priority=p_priority,next_action_at=p_due where company_id=p_company and branch_id=p_branch and id=p_entry and status in ('waiting','in_progress');
 if not found then raise exception 'Entrada indisponível' using errcode='42501'; end if;
 insert into public.queue_events(company_id,branch_id,entry_id,actor_id,event_code,reason) values(p_company,p_branch,p_entry,auth.uid(),'priority_updated',btrim(p_reason));
end $$;
revoke all on function lc_private.admin_queue_priority(uuid,uuid,uuid,integer,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_queue_priority(uuid,uuid,uuid,integer,timestamptz,text) to authenticated;
create function public.admin_queue_priority(p_company uuid,p_branch uuid,p_entry uuid,p_priority integer,p_due timestamptz,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_queue_priority(p_company,p_branch,p_entry,p_priority,p_due,p_reason) $$;
revoke all on function public.admin_queue_priority(uuid,uuid,uuid,integer,timestamptz,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_queue_priority(uuid,uuid,uuid,integer,timestamptz,text) to authenticated;
create function lc_private.admin_request_open(p_company uuid,p_branch uuid,p_customer uuid,p_type text,p_subject text,p_assignee uuid) returns uuid language plpgsql security definer set search_path='' as $$ declare v_id uuid;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 if nullif(btrim(p_type),'') is null or nullif(btrim(p_subject),'') is null then raise exception 'Solicitação inválida' using errcode='22023'; end if;
 if p_customer is not null and not exists(select 1 from public.customer_branches b join public.customers c on (c.company_id,c.id)=(b.company_id,b.customer_id) where b.company_id=p_company and b.branch_id=p_branch and b.customer_id=p_customer and b.active and c.active) then raise exception 'Cliente indisponível' using errcode='42501'; end if;
 if p_assignee is not null and not lc_private.admin_request_recipient(p_company,p_branch,p_assignee) then raise exception 'Destinatário indisponível' using errcode='42501'; end if;
 insert into public.internal_requests(company_id,branch_id,customer_id,requested_by,assigned_to,request_type,subject) values(p_company,p_branch,p_customer,auth.uid(),p_assignee,'admin.'||btrim(p_type),btrim(p_subject)) returning id into v_id;
 insert into public.request_events(company_id,branch_id,request_id,actor_id,event_code) values(p_company,p_branch,v_id,auth.uid(),'opened');
 if p_assignee is not null then insert into public.notifications(company_id,branch_id,recipient_id,request_id,event_code,title,message) values(p_company,p_branch,p_assignee,v_id,'admin.request.opened','Nova solicitação','Uma solicitação administrativa aguarda sua análise.'); end if;
 return v_id;
end $$;
revoke all on function lc_private.admin_request_open(uuid,uuid,uuid,text,text,uuid) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_request_open(uuid,uuid,uuid,text,text,uuid) to authenticated;
create function public.admin_request_open(p_company uuid,p_branch uuid,p_customer uuid,p_type text,p_subject text,p_assignee uuid) returns uuid language sql security invoker set search_path='' as $$ select lc_private.admin_request_open(p_company,p_branch,p_customer,p_type,p_subject,p_assignee) $$;
revoke all on function public.admin_request_open(uuid,uuid,uuid,text,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.admin_request_open(uuid,uuid,uuid,text,text,uuid) to authenticated;
create function lc_private.admin_request_transition(p_company uuid,p_branch uuid,p_request uuid,p_expected text,p_next text,p_reason text) returns void language plpgsql security definer set search_path='' as $$ declare r public.internal_requests%rowtype;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select * into r from public.internal_requests where company_id=p_company and branch_id=p_branch and id=p_request and request_type like 'admin.%' and status=p_expected for update;
 if not found then raise exception 'Solicitação indisponível ou estado divergente' using errcode='23514'; end if;
 if p_next is null or nullif(btrim(p_reason),'') is null or not ((p_expected='open' and p_next in ('accepted','cancelled')) or (p_expected='accepted' and p_next in ('in_progress','resolved','cancelled')) or (p_expected='in_progress' and p_next in ('resolved','cancelled'))) then raise exception 'Transição inválida' using errcode='22023'; end if;
 if p_next<>'cancelled' and (r.assigned_to is distinct from auth.uid() or not lc_private.admin_request_recipient(p_company,p_branch,auth.uid())) then raise exception 'Somente destinatário autorizado' using errcode='42501'; end if;
 if p_next='cancelled' and auth.uid() is distinct from r.requested_by and auth.uid() is distinct from r.assigned_to then raise exception 'Cancelamento não autorizado' using errcode='42501'; end if;
 update public.internal_requests set status=p_next,resolved_at=case when p_next in ('resolved','cancelled') then statement_timestamp() else null end where id=p_request;
 insert into public.request_events(company_id,branch_id,request_id,actor_id,event_code,reason) values(p_company,p_branch,p_request,auth.uid(),p_next,btrim(p_reason));
 if p_next in ('resolved','cancelled') then update public.notifications set resolved_at=coalesce(resolved_at,statement_timestamp()) where company_id=p_company and branch_id=p_branch and request_id=p_request and event_code like 'admin.request.%'; end if;
 if r.requested_by<>auth.uid() and lc_private.admin_request_recipient(p_company,p_branch,r.requested_by) then insert into public.notifications(company_id,branch_id,recipient_id,request_id,event_code,title,message) values(p_company,p_branch,r.requested_by,p_request,'admin.request.'||p_next,'Atualização de solicitação','Uma solicitação administrativa foi atualizada.'); end if;
end $$;
revoke all on function lc_private.admin_request_transition(uuid,uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_request_transition(uuid,uuid,uuid,text,text,text) to authenticated;
create function public.admin_request_transition(p_company uuid,p_branch uuid,p_request uuid,p_expected text,p_next text,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_request_transition(p_company,p_branch,p_request,p_expected,p_next,p_reason) $$;
revoke all on function public.admin_request_transition(uuid,uuid,uuid,text,text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_request_transition(uuid,uuid,uuid,text,text,text) to authenticated;
create function lc_private.admin_request_assign(p_company uuid,p_branch uuid,p_request uuid,p_assignee uuid,p_reason text) returns void language plpgsql security definer set search_path='' as $$ declare r public.internal_requests%rowtype;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select * into r from public.internal_requests where company_id=p_company and branch_id=p_branch and id=p_request and request_type like 'admin.%' and status in ('open','accepted','in_progress') for update;
 if not found or (r.requested_by<>auth.uid() and r.assigned_to is distinct from auth.uid()) then raise exception 'Solicitação indisponível' using errcode='42501'; end if;
 if nullif(btrim(p_reason),'') is null or not lc_private.admin_request_recipient(p_company,p_branch,p_assignee) then raise exception 'Destinatário ou justificativa inválidos' using errcode='22023'; end if;
 if r.assigned_to is not distinct from p_assignee then return; end if;
 update public.internal_requests set assigned_to=p_assignee,status='open' where id=p_request;
 update public.notifications set resolved_at=coalesce(resolved_at,statement_timestamp()) where company_id=p_company and branch_id=p_branch and request_id=p_request and recipient_id=r.assigned_to and event_code like 'admin.request.%';
 insert into public.request_events(company_id,branch_id,request_id,actor_id,event_code,reason) values(p_company,p_branch,p_request,auth.uid(),'assigned',btrim(p_reason));
 insert into public.notifications(company_id,branch_id,recipient_id,request_id,event_code,title,message) values(p_company,p_branch,p_assignee,p_request,'admin.request.assigned','Solicitação encaminhada','Uma solicitação administrativa aguarda sua análise.');
end $$;
revoke all on function lc_private.admin_request_assign(uuid,uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_request_assign(uuid,uuid,uuid,uuid,text) to authenticated;
create function public.admin_request_assign(p_company uuid,p_branch uuid,p_request uuid,p_assignee uuid,p_reason text) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_request_assign(p_company,p_branch,p_request,p_assignee,p_reason) $$;
revoke all on function public.admin_request_assign(uuid,uuid,uuid,uuid,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_request_assign(uuid,uuid,uuid,uuid,text) to authenticated;
create function lc_private.admin_notification_read(p_company uuid,p_branch uuid,p_id uuid) returns void language plpgsql security definer set search_path='' as $$ begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 update public.notifications set read_at=coalesce(read_at,statement_timestamp()) where company_id=p_company and branch_id=p_branch and id=p_id and recipient_id=auth.uid() and event_code like 'admin.%';
 if not found then raise exception 'Notificação indisponível' using errcode='42501'; end if;
end $$;
revoke all on function lc_private.admin_notification_read(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_notification_read(uuid,uuid,uuid) to authenticated;
create function public.admin_notification_read(p_company uuid,p_branch uuid,p_id uuid) returns void language sql security invoker set search_path='' as $$ select lc_private.admin_notification_read(p_company,p_branch,p_id) $$;
revoke all on function public.admin_notification_read(uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.admin_notification_read(uuid,uuid,uuid) to authenticated;