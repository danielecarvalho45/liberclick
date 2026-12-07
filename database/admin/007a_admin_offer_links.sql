-- Admin 07a: links de oferta, consumo exclusivo pelo backend.
create function lc_private.admin_offer_link_issue(p_company uuid,p_branch uuid,p_offer uuid,p_expires timestamptz) returns text language plpgsql security definer set search_path='' as $$
declare o public.service_offers%rowtype; lid uuid; token text;
begin
 perform lc_private.admin_appointment_require(p_company,p_branch);
 select * into o from public.service_offers where company_id=p_company and branch_id=p_branch and id=p_offer and status='pending' and expires_at>clock_timestamp();
 if not found or not exists(select 1 from public.queue_events where company_id=p_company and branch_id=p_branch and entry_id=o.entry_id and event_code='offer_created' and reason=o.id::text) then raise exception 'Oferta indisponível' using errcode='42501'; end if;
 if p_expires is null or not isfinite(p_expires) or p_expires<=clock_timestamp() or p_expires>o.expires_at or p_expires>clock_timestamp()+interval '30 days' then raise exception 'Validade inválida' using errcode='22023'; end if;
 update public.confirmation_links set revoked_at=clock_timestamp() where company_id=p_company and branch_id=p_branch and offer_id=p_offer and purpose='offer_response' and revoked_at is null and consumed_at is null;
 token:=encode(extensions.gen_random_bytes(32),'hex');
 insert into public.confirmation_links(company_id,branch_id,customer_id,offer_id,purpose,expires_at) values(p_company,p_branch,o.customer_id,p_offer,'offer_response',p_expires) returning id into lid;
 insert into lc_private.confirmation_link_secrets(link_id,token_hash) values(lid,extensions.digest(token,'sha256'));
 insert into public.audit_events(company_id,actor_id,action,entity_type,entity_id) values(p_company,auth.uid(),'admin.offer.link_issued','service_offer',p_offer);
 return token;
end $$;
revoke all on function lc_private.admin_offer_link_issue(uuid,uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_offer_link_issue(uuid,uuid,uuid,timestamptz) to authenticated;
create function public.admin_offer_link_issue(p_company uuid,p_branch uuid,p_offer uuid,p_expires timestamptz) returns text language sql security invoker set search_path='' as $$ select lc_private.admin_offer_link_issue(p_company,p_branch,p_offer,p_expires) $$;
revoke all on function public.admin_offer_link_issue(uuid,uuid,uuid,timestamptz) from public,anon,authenticated,service_role;
grant execute on function public.admin_offer_link_issue(uuid,uuid,uuid,timestamptz) to authenticated;
create function lc_private.admin_offer_link_receive(p_token text,p_response text) returns boolean language plpgsql security definer set search_path='' as $$
declare l public.confirmation_links%rowtype; o public.service_offers%rowtype; cid uuid; lid uuid;
begin
 if current_setting('transaction_isolation')<>'read committed' then raise exception 'Exige read committed' using errcode='25001'; end if;
 if p_token is null or p_token !~ '^[0-9a-f]{64}$' or p_response is null or p_response not in ('accept','decline') then return false; end if;
 select x.company_id,x.id into cid,lid from public.confirmation_links x join lc_private.confirmation_link_secrets h on h.link_id=x.id where h.token_hash=extensions.digest(p_token,'sha256') and x.purpose='offer_response';
 if not found then return false; end if;
 perform 1 from public.companies where id=cid for update;
 select * into l from public.confirmation_links where id=lid for update;
 if not found or l.revoked_at is not null or l.consumed_at is not null or l.expires_at<=clock_timestamp() then return false; end if;
 if not coalesce(lc_private.module_is_entitled(l.company_id,l.branch_id,'admin'),false) or not coalesce(lc_private.module_is_entitled(l.company_id,l.branch_id,'scheduling'),false) then return false; end if;
 select * into o from public.service_offers where company_id=l.company_id and branch_id=l.branch_id and id=l.offer_id and customer_id=l.customer_id and status='pending' and expires_at>clock_timestamp() for update;
 if not found or not exists(select 1 from public.queue_events where company_id=l.company_id and branch_id=l.branch_id and entry_id=o.entry_id and event_code='offer_created' and reason=o.id::text) or not exists(select 1 from public.queue_entries where company_id=l.company_id and branch_id=l.branch_id and id=o.entry_id and status in ('waiting','in_progress')) then return false; end if;
 if not exists(select 1 from public.customer_branches b join public.customers c on (c.company_id,c.id)=(b.company_id,b.customer_id) where b.company_id=l.company_id and b.branch_id=l.branch_id and b.customer_id=l.customer_id and b.active and c.active) or not exists(select 1 from public.branch_services b join public.services s on (s.company_id,s.id)=(b.company_id,b.service_id) where b.company_id=l.company_id and b.branch_id=l.branch_id and b.service_id=o.service_id and b.active and s.active) then return false; end if;
 update public.confirmation_links set consumed_at=clock_timestamp() where id=l.id and expires_at>clock_timestamp() and consumed_at is null and revoked_at is null;
 if not found then return false; end if;
 insert into public.confirmation_responses(company_id,branch_id,link_id,response) values(l.company_id,l.branch_id,l.id,p_response);
 update public.service_offers set status=case when p_response='accept' then 'accepted' else 'declined' end,responded_at=clock_timestamp() where id=o.id;
 update public.queue_entries set next_action_at=null where company_id=l.company_id and branch_id=l.branch_id and id=o.entry_id;
 insert into public.queue_events(company_id,branch_id,entry_id,event_code,reason) values(l.company_id,l.branch_id,o.entry_id,'offer_customer_'||p_response,o.id::text);
 insert into public.notifications(company_id,branch_id,recipient_id,event_code,title,message)
 select l.company_id,l.branch_id,m.user_id,'admin.offer.response','Resposta de oferta','Uma oferta recebeu resposta do cliente.' from public.memberships m where m.company_id=l.company_id and lc_private.admin_request_recipient(l.company_id,l.branch_id,m.user_id);
 return true;
end $$;
revoke all on function lc_private.admin_offer_link_receive(text,text) from public,anon,authenticated,service_role;
grant execute on function lc_private.admin_offer_link_receive(text,text) to service_role;
create function public.admin_offer_link_receive(p_token text,p_response text) returns boolean language sql security invoker set search_path='' as $$ select lc_private.admin_offer_link_receive(p_token,p_response) $$;
revoke all on function public.admin_offer_link_receive(text,text) from public,anon,authenticated,service_role;
grant execute on function public.admin_offer_link_receive(text,text) to service_role;
