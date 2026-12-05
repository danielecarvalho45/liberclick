-- No automatic stock movement. Local expiry date uses Brazil/Sao Paulo provisionally.
create function lc_private.check_pharmacy_dispensation() returns trigger language plpgsql security invoker set search_path='' as $$
declare p lc_private.pharmacy_prescriptions%rowtype;
begin
 select * into strict p from lc_private.pharmacy_prescriptions where company_id=new.company_id and branch_id=new.branch_id and patient_id=new.patient_id and id=new.prescription_id for share;
 if p.status<>'issued' or new.dispensed_at<p.issued_at or (p.valid_until is not null and new.dispensed_at>p.valid_until) then raise exception 'prescription not valid for dispensation' using errcode='23514'; end if;
 if tg_op='UPDATE' then
 if (new.company_id,new.branch_id,new.patient_id,new.prescription_id,new.dispensed_at) is distinct from (old.company_id,old.branch_id,old.patient_id,old.prescription_id,old.dispensed_at) and exists(select 1 from lc_private.pharmacy_dispensation_items where dispensation_id=old.id) then raise exception 'referenced dispensation locked' using errcode='23514'; end if;
 end if;
 return new;
end $$;
create trigger check_pharmacy_dispensation before insert or update on lc_private.pharmacy_dispensations for each row execute function lc_private.check_pharmacy_dispensation();
create function lc_private.check_pharmacy_dispensation_item() returns trigger language plpgsql security invoker set search_path='' as $$
declare d lc_private.pharmacy_dispensations%rowtype; p lc_private.pharmacy_prescriptions%rowtype; i lc_private.pharmacy_prescription_items%rowtype; l lc_private.pharmacy_lots%rowtype; st lc_private.pharmacy_stock%rowtype; total numeric;
begin
 select * into strict d from lc_private.pharmacy_dispensations where company_id=new.company_id and branch_id=new.branch_id and patient_id=new.patient_id and prescription_id=new.prescription_id and id=new.dispensation_id for share;
 select * into strict p from lc_private.pharmacy_prescriptions where company_id=new.company_id and branch_id=new.branch_id and patient_id=new.patient_id and id=new.prescription_id for share;
 if p.status<>'issued' or d.dispensed_at<p.issued_at or (p.valid_until is not null and d.dispensed_at>p.valid_until) then raise exception 'prescription not valid for dispensation' using errcode='23514'; end if;
 -- Serialize consumption of one prescription item with a real row update.
 -- No stock change is performed.
 update lc_private.pharmacy_prescription_items set quantity=quantity where company_id=new.company_id and branch_id=new.branch_id and patient_id=new.patient_id and prescription_id=new.prescription_id and medication_id=new.medication_id and id=new.prescription_item_id returning * into strict i;
 select * into strict l from lc_private.pharmacy_lots where company_id=new.company_id and medication_id=new.medication_id and id=new.lot_id for share;
 select * into strict st from lc_private.pharmacy_stock where company_id=new.company_id and branch_id=new.branch_id and medication_id=new.medication_id and lot_id=new.lot_id for share;
 if (d.dispensed_at at time zone 'America/Sao_Paulo')::date>l.expires_on or new.quantity>st.quantity then raise exception 'expired lot or insufficient recorded stock' using errcode='23514'; end if;
 select coalesce(sum(quantity),0) into total from lc_private.pharmacy_dispensation_items where prescription_item_id=i.id and id<>new.id;
 if total+new.quantity>i.quantity then raise exception 'dispensed quantity exceeds prescription' using errcode='23514'; end if;
 return new;
end $$;
create trigger check_pharmacy_dispensation_item before insert or update on lc_private.pharmacy_dispensation_items for each row execute function lc_private.check_pharmacy_dispensation_item();
create function lc_private.protect_pharmacy_prescription() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.issued_at,new.valid_until) is distinct from (old.issued_at,old.valid_until) and exists(select 1 from lc_private.pharmacy_dispensations where prescription_id=old.id) then raise exception 'referenced prescription dates locked' using errcode='23514'; end if;
 if old.status='issued' and new.status='draft' and exists(select 1 from lc_private.pharmacy_dispensations where prescription_id=old.id) then raise exception 'referenced prescription cannot return to draft' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_pharmacy_prescription before update on lc_private.pharmacy_prescriptions for each row execute function lc_private.protect_pharmacy_prescription();
create function lc_private.protect_pharmacy_prescription_item() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.quantity,new.instructions) is distinct from (old.quantity,old.instructions) and exists(select 1 from lc_private.pharmacy_dispensation_items where prescription_item_id=old.id) then raise exception 'dispensed prescription item locked' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_pharmacy_prescription_item before update on lc_private.pharmacy_prescription_items for each row execute function lc_private.protect_pharmacy_prescription_item();
create function lc_private.protect_pharmacy_lot() returns trigger language plpgsql security invoker set search_path='' as $$
begin
 if (new.expires_on,new.lot_number) is distinct from (old.expires_on,old.lot_number) and exists(select 1 from lc_private.pharmacy_dispensation_items where lot_id=old.id) then raise exception 'dispensed lot identity locked' using errcode='23514'; end if;
 return new;
end $$;
create trigger protect_pharmacy_lot before update on lc_private.pharmacy_lots for each row execute function lc_private.protect_pharmacy_lot();
revoke all on function lc_private.check_pharmacy_dispensation() from public,anon,authenticated,service_role;
revoke all on function lc_private.check_pharmacy_dispensation_item() from public,anon,authenticated,service_role;
revoke all on function lc_private.protect_pharmacy_prescription() from public,anon,authenticated,service_role;
revoke all on function lc_private.protect_pharmacy_prescription_item() from public,anon,authenticated,service_role;
revoke all on function lc_private.protect_pharmacy_lot() from public,anon,authenticated,service_role;
