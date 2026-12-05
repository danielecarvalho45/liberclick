-- Declarative constraints preserve authorization integrity on both sides.
alter table lc_private.sus_authorization_decisions add constraint sus_decision_state_identity unique(company_id,branch_id,patient_id,kind,request_id,id,decision);
alter table lc_private.sus_authorized_items add column required_decision text generated always as ('approved'::text) stored;
alter table lc_private.sus_authorized_items add constraint sus_item_approved_decision_fk foreign key(company_id,branch_id,patient_id,kind,request_id,decision_id,required_decision) references lc_private.sus_authorization_decisions(company_id,branch_id,patient_id,kind,request_id,id,decision);
alter table lc_private.sus_authorization_items add constraint sus_item_quantity_identity unique(company_id,branch_id,patient_id,kind,request_id,competence,procedure_code,id,requested_quantity);
alter table lc_private.sus_authorized_items add column requested_quantity_snapshot integer not null;
alter table lc_private.sus_authorized_items add constraint sus_item_requested_quantity_fk foreign key(company_id,branch_id,patient_id,kind,request_id,competence,procedure_code,item_id,requested_quantity_snapshot) references lc_private.sus_authorization_items(company_id,branch_id,patient_id,kind,request_id,competence,procedure_code,id,requested_quantity);
alter table lc_private.sus_authorized_items add constraint sus_item_quantity_limit check(authorized_quantity<=requested_quantity_snapshot);
create function lc_private.check_bill_production_identity() returns trigger language plpgsql security invoker set search_path='' as $$
declare p_patient uuid; p_comp date; b_comp date;
begin
 if new.production_id is null then return new; end if;
 select patient_id,competence into strict p_patient,p_comp from lc_private.sus_production where company_id=new.company_id and branch_id=new.branch_id and id=new.production_id for share;
 select competence into strict b_comp from lc_private.health_bills where company_id=new.company_id and branch_id=new.branch_id and id=new.bill_id for share;
 if new.patient_id is distinct from p_patient or b_comp<>p_comp then raise exception 'bill production identity mismatch' using errcode='23514'; end if;
 return new;
end $$;
revoke all on function lc_private.check_bill_production_identity() from public,anon,authenticated,service_role;
create trigger check_bill_production_identity before insert or update on lc_private.health_bill_items for each row execute function lc_private.check_bill_production_identity();
create function lc_private.protect_billed_production_identity() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.patient_id is distinct from old.patient_id or new.competence is distinct from old.competence) and exists(select 1 from lc_private.health_bill_items i where i.company_id=old.company_id and i.branch_id=old.branch_id and i.production_id=old.id) then raise exception 'billed production identity locked' using errcode='23514'; end if;
 return new;
end $$;
revoke all on function lc_private.protect_billed_production_identity() from public,anon,authenticated,service_role;
create trigger protect_billed_production_identity before update of patient_id,competence on lc_private.sus_production for each row execute function lc_private.protect_billed_production_identity();
create function lc_private.protect_bill_competence() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if new.competence is distinct from old.competence and exists(select 1 from lc_private.health_bill_items i where i.company_id=old.company_id and i.branch_id=old.branch_id and i.bill_id=old.id and i.production_id is not null) then raise exception 'bill competence locked' using errcode='23514'; end if;
 return new;
end $$;
revoke all on function lc_private.protect_bill_competence() from public,anon,authenticated,service_role;
create trigger protect_bill_competence before update of competence on lc_private.health_bills for each row execute function lc_private.protect_bill_competence();
