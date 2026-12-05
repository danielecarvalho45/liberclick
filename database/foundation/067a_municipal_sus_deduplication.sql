-- 067A: prevent independent duplicate requests for the same municipal demand.
-- A successor must follow the existing chain and have an explicit renewal record.
alter table lc_private.municipal_sus_authorization_item_links add column predecessor_item_link_id uuid;
alter table lc_private.municipal_sus_authorization_item_links add constraint municipal_sus_predecessor_fk foreign key(company_id,predecessor_item_link_id) references lc_private.municipal_sus_authorization_item_links(company_id,id);
create unique index municipal_sus_demand_root_uidx on lc_private.municipal_sus_authorization_item_links(company_id,demand_id) where predecessor_item_link_id is null;
create unique index municipal_sus_demand_successor_uidx on lc_private.municipal_sus_authorization_item_links(company_id,predecessor_item_link_id) where predecessor_item_link_id is not null;
create or replace function lc_private.guard_municipal_sus_item_link() returns trigger language plpgsql security invoker set search_path='' as $$
declare d lc_private.municipal_regulation_demand_items%rowtype; s lc_private.sus_authorization_items%rowtype; l lc_private.municipal_sus_authorization_links%rowtype; prior_link lc_private.municipal_sus_authorization_item_links%rowtype; req lc_private.sus_authorization_requests%rowtype;
begin
 select * into d from lc_private.municipal_regulation_demand_items where (company_id,id)=(new.company_id,new.demand_id) for update;
 select * into s from lc_private.sus_authorization_items where id=new.sus_item_id;
 select * into l from lc_private.municipal_sus_authorization_links where (company_id,id)=(new.company_id,new.link_id);
 if d.id is null or s.id is null or l.id is null or s.company_id<>new.company_id or s.request_id<>new.sus_request_id or d.sus_competence is distinct from s.competence or d.sus_procedure_code is distinct from s.procedure_code or s.requested_quantity>d.quantity or new.recorded_at<greatest(d.recorded_at,l.recorded_at) then raise exception 'incompatible SUS procedure or quantity' using errcode='23514'; end if;
 select * into req from lc_private.sus_authorization_requests where id=new.sus_request_id;
 if new.predecessor_item_link_id is not null then
  select * into prior_link from lc_private.municipal_sus_authorization_item_links where (company_id,id)=(new.company_id,new.predecessor_item_link_id);
  if prior_link.id is null or prior_link.demand_id<>new.demand_id or prior_link.regulation_id<>new.regulation_id or req.prior_request_id is distinct from prior_link.sus_request_id or new.recorded_at<prior_link.recorded_at or not exists(select 1 from lc_private.municipal_sus_authorization_reviews rv where rv.company_id=new.company_id and rv.link_id=prior_link.link_id and rv.successor_request_id=new.sus_request_id and rv.review_kind='renewal_requested' and rv.recorded_at<=new.recorded_at) then raise exception 'invalid municipal SUS renewal chain' using errcode='23514'; end if;
 elsif exists(select 1 from lc_private.municipal_sus_authorization_item_links x where (x.company_id,x.demand_id)=(new.company_id,new.demand_id)) then
  raise exception 'municipal SUS demand already linked; explicit renewal required' using errcode='23505';
 end if;
 return new;
end $$;
revoke all on function lc_private.guard_municipal_sus_item_link() from public,anon,authenticated,service_role;