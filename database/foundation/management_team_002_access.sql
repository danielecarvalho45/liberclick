-- Grant access to an existing, verified Auth identity only after explicit owner approval.
create function lc_private.management_bind(p_person uuid) returns uuid language plpgsql security definer set search_path='' as $fn$
declare m lc_private.management_people%rowtype; u uuid;
begin
 if not lc_private.is_platform_owner() then raise exception 'owner required' using errcode='42501'; end if;
 select * into m from lc_private.management_people where id=p_person and active for update;
 if not found or m.user_id is not null then raise exception 'invalid person'; end if;
 select id into strict u from auth.users where lower(email)=m.email and email_confirmed_at is not null and not coalesce(is_anonymous,false);
 if exists(select 1 from public.platform_memberships where user_id=u) or exists(select 1 from public.memberships where user_id=u) then raise exception 'conflicting identity'; end if;
 insert into public.profiles(user_id,display_name) values(u,m.name) on conflict(user_id) do nothing;
 if not exists(select 1 from public.profiles where user_id=u and active) then raise exception 'inactive profile'; end if;
 update lc_private.management_people set user_id=u where id=m.id;
 insert into lc_private.management_events(entity_id,action,actor_id) values(m.id,'bind',auth.uid());
 return u;
end;$fn$;
create function lc_private.management_portal(p_action text,p_data jsonb) returns jsonb language plpgsql security definer set search_path='' as $fn$
declare m lc_private.management_people%rowtype; rid uuid;
begin
 if not lc_private.valid_auth_session(true) then raise exception 'session required' using errcode='42501'; end if;
 select p.* into m from lc_private.management_people p join public.profiles q on q.user_id=p.user_id and q.active join auth.users u on u.id=p.user_id and lower(u.email)=p.email and u.email_confirmed_at is not null where p.user_id=auth.uid() and p.active for share of p;
 if not found or exists(select 1 from public.platform_memberships where user_id=auth.uid()) or exists(select 1 from public.memberships where user_id=auth.uid()) then raise exception 'professional required' using errcode='42501'; end if;
 if p_action='list' then
 insert into public.platform_access_events(actor_id,event_code,outcome) values(auth.uid(),'management_portal_'||m.area,'allowed');
 return jsonb_build_object('name',m.name,'area',m.area,'tasks',(select coalesce(jsonb_agg(jsonb_build_object('id',t.id,'subject',t.subject,'description',t.description,'due_on',t.due_on,'status',t.status) order by t.created_at desc),'[]') from lc_private.management_tasks t where t.assigned_to=m.id and t.area=m.area));
 elsif p_action='status' then
 update lc_private.management_tasks set status=p_data->>'status' where id=(p_data->>'id')::uuid and assigned_to=m.id and area=m.area returning id into rid;
 if rid is null then raise exception 'task denied' using errcode='42501'; end if;
 insert into lc_private.management_events(entity_id,action,actor_id) values(rid,'professional_status',auth.uid());
 return jsonb_build_object('id',rid);
 else raise exception 'invalid action';
 end if;
end;$fn$;
create function public.management_bind(p_person uuid) returns uuid language sql security invoker set search_path='' as $fn$ select lc_private.management_bind(p_person) $fn$;
create function public.management_portal(p_action text,p_data jsonb) returns jsonb language sql security invoker set search_path='' as $fn$ select lc_private.management_portal(p_action,p_data) $fn$;
revoke all on function lc_private.management_bind(uuid),lc_private.management_portal(text,jsonb),public.management_bind(uuid),public.management_portal(text,jsonb) from public,anon,authenticated;
grant execute on function lc_private.management_bind(uuid),lc_private.management_portal(text,jsonb),public.management_bind(uuid),public.management_portal(text,jsonb) to authenticated;
