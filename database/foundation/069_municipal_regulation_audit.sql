-- 069: consolidated private regulatory audit, without duplicating clinical records.
-- Explicit tenant filter, invoker privileges, no direct client access.
create function lc_private.municipal_regulation_audit_summary(p_company uuid,p_as_of timestamptz)
returns table(request_id uuid,center_id uuid,modality text,requested_at timestamptz,demand_count bigint,classification_count bigint,deadline_count bigint,elapsed_deadline_count bigint,queue_count bigint,referral_count bigint,confirmation_count bigint,attendance_count bigint,counterreference_count bigint,sus_link_count bigint,document_required_count bigint,document_pending_count bigint,complement_pending_count bigint)
language sql stable security invoker set search_path='' as $$
select r.id,r.center_id,r.modality,r.requested_at,
(select count(*) from lc_private.municipal_regulation_demand_items d where (d.company_id,d.request_id)=(r.company_id,r.id) and d.recorded_at<=p_as_of),
(select count(*) from lc_private.municipal_regulation_classifications c where (c.company_id,c.request_id)=(r.company_id,r.id) and c.classified_at<=p_as_of),
(select count(*) from lc_private.municipal_regulation_deadlines d where (d.company_id,d.request_id)=(r.company_id,r.id) and d.recorded_at<=p_as_of),
(select count(*) from lc_private.municipal_regulation_deadlines d where (d.company_id,d.request_id)=(r.company_id,r.id) and d.recorded_at<=p_as_of and d.due_at<p_as_of),
(select count(*) from lc_private.municipal_regulation_queue_entries q where (q.company_id,q.request_id)=(r.company_id,r.id) and q.enrolled_at<=p_as_of),
(select count(*) from lc_private.municipal_portal_referrals f join lc_private.municipal_regulation_queue_entries q on (q.company_id,q.id)=(f.company_id,f.queue_entry_id) where (q.company_id,q.request_id)=(r.company_id,r.id) and f.sent_at<=p_as_of),
(select count(*) from lc_private.municipal_booking_confirmations b join lc_private.municipal_regulation_queue_entries q on (q.company_id,q.id)=(b.company_id,b.queue_entry_id) where (q.company_id,q.request_id)=(r.company_id,r.id) and b.confirmed_at<=p_as_of),
(select count(*) from lc_private.municipal_attendance_returns a join lc_private.municipal_booking_confirmations b on (b.company_id,b.id)=(a.company_id,a.confirmation_id) join lc_private.municipal_regulation_queue_entries q on (q.company_id,q.id)=(b.company_id,b.queue_entry_id) where (q.company_id,q.request_id)=(r.company_id,r.id) and a.received_at<=p_as_of),
(select count(*) from lc_private.municipal_counterreferences c join lc_private.municipal_attendance_returns a on (a.company_id,a.id)=(c.company_id,c.attendance_return_id) join lc_private.municipal_booking_confirmations b on (b.company_id,b.id)=(a.company_id,a.confirmation_id) join lc_private.municipal_regulation_queue_entries q on (q.company_id,q.id)=(b.company_id,b.queue_entry_id) where (q.company_id,q.request_id)=(r.company_id,r.id) and c.received_at<=p_as_of),
(select count(*) from lc_private.municipal_sus_authorization_links l where (l.company_id,l.regulation_id)=(r.company_id,r.id) and l.recorded_at<=p_as_of),
(select count(*) from lc_private.municipal_sus_document_requirements d join lc_private.municipal_sus_authorization_links l on (l.company_id,l.id)=(d.company_id,d.link_id) where (l.company_id,l.regulation_id)=(r.company_id,r.id) and d.required and d.recorded_at<=p_as_of),
(select count(*) from lc_private.municipal_sus_document_requirements d join lc_private.municipal_sus_authorization_links l on (l.company_id,l.id)=(d.company_id,d.link_id) where (l.company_id,l.regulation_id)=(r.company_id,r.id) and d.required and d.recorded_at<=p_as_of and not exists(select 1 from lc_private.municipal_sus_document_evidence e join lc_private.municipal_sus_document_events v on (v.company_id,v.evidence_id)=(e.company_id,e.id) where (e.company_id,e.requirement_id)=(d.company_id,d.id) and e.recorded_at<=p_as_of and v.recorded_at<=p_as_of and v.event_kind='accepted' and not exists(select 1 from lc_private.municipal_sus_document_evidence newer where (newer.company_id,newer.requirement_id)=(e.company_id,e.requirement_id) and newer.version_no>e.version_no and newer.recorded_at<=p_as_of))),
(select count(*) from lc_private.municipal_regulation_complement_requests c where (c.company_id,c.request_id)=(r.company_id,r.id) and c.requested_at<=p_as_of and not exists(select 1 from lc_private.municipal_regulation_complement_responses s where (s.company_id,s.complement_id)=(c.company_id,c.id) and s.responded_at<=p_as_of))
from lc_private.municipal_regulation_requests r where r.company_id=p_company and r.requested_at<=p_as_of;
$$;
create function lc_private.municipal_regulation_audit_timeline(p_company uuid,p_request uuid,p_as_of timestamptz)
returns table(source_kind text,source_id uuid,event_kind text,actor_staff_id uuid,event_at timestamptz)
language sql stable security invoker set search_path='' as $$
with target as (select * from lc_private.municipal_regulation_requests r where (r.company_id,r.id)=(p_company,p_request)),
links as (select l.* from lc_private.municipal_sus_authorization_links l join target r on (l.company_id,l.regulation_id)=(r.company_id,r.id)),
queues as (select q.* from lc_private.municipal_regulation_queue_entries q join target r on (q.company_id,q.request_id)=(r.company_id,r.id)),
referrals as (select f.* from lc_private.municipal_portal_referrals f join queues q on (f.company_id,f.queue_entry_id)=(q.company_id,q.id)),
bookings as (select b.* from lc_private.municipal_booking_confirmations b join queues q on (b.company_id,b.queue_entry_id)=(q.company_id,q.id)),
attendance as (select a.* from lc_private.municipal_attendance_returns a join bookings b on (a.company_id,a.confirmation_id)=(b.company_id,b.id))
select * from (
select 'request'::text,r.id,'requested'::text,r.requesting_staff_id,r.requested_at from target r
union all select 'regulation_event',e.id,e.event_kind,e.actor_staff_id,e.event_at from lc_private.municipal_regulation_events e join target r on (e.company_id,e.request_id)=(r.company_id,r.id)
union all select 'classification',c.id,'classified',null::uuid,c.classified_at from lc_private.municipal_regulation_classifications c join target r on (c.company_id,c.request_id)=(r.company_id,r.id)
union all select 'deadline',d.id,d.deadline_kind,null::uuid,d.recorded_at from lc_private.municipal_regulation_deadlines d join target r on (d.company_id,d.request_id)=(r.company_id,r.id)
union all select 'complement_request',c.id,'requested',null::uuid,c.requested_at from lc_private.municipal_regulation_complement_requests c join target r on (c.company_id,c.request_id)=(r.company_id,r.id)
union all select 'complement_response',s.id,'responded',s.actor_staff_id,s.responded_at from lc_private.municipal_regulation_complement_responses s join lc_private.municipal_regulation_complement_requests c on (s.company_id,s.complement_id)=(c.company_id,c.id) join target r on (c.company_id,c.request_id)=(r.company_id,r.id)
union all select 'queue',q.id,'enrolled',q.enrolled_by,q.enrolled_at from queues q
union all select 'referral',f.id,'sent',f.actor_staff_id,f.sent_at from referrals f
union all select 'booking',b.id,'confirmed',b.actor_staff_id,b.confirmed_at from bookings b
union all select 'booking_evidence',e.id,e.decision,e.actor_staff_id,e.recorded_at from lc_private.municipal_booking_evidence e join referrals f on (e.company_id,e.referral_id)=(f.company_id,f.id)
union all select 'booking_discrepancy',e.id,e.discrepancy_code,e.actor_staff_id,e.recorded_at from lc_private.municipal_booking_discrepancies e join referrals f on (e.company_id,e.referral_id)=(f.company_id,f.id)
union all select 'reservation',e.id,'reserved',e.actor_staff_id,e.reserved_at from lc_private.municipal_contingency_reservations e join referrals f on (e.company_id,e.referral_id)=(f.company_id,f.id)
union all select 'attendance',a.id,a.attendance_status,a.actor_staff_id,a.received_at from attendance a
union all select 'counterreference',c.id,'received',c.actor_staff_id,c.received_at from lc_private.municipal_counterreferences c join attendance a on (c.company_id,c.attendance_return_id)=(a.company_id,a.id)
union all select 'execution_settlement',e.id,e.disposition,e.actor_staff_id,e.recorded_at from lc_private.municipal_execution_settlements e join attendance a on (e.company_id,e.attendance_return_id)=(a.company_id,a.id)
union all select 'sus_link',l.id,l.kind,l.actor_staff_id,l.recorded_at from links l
union all select 'sus_decision',d.id,d.decision,null::uuid,d.decided_at from lc_private.sus_authorization_decisions d join links l on (d.company_id,d.request_id)=(l.company_id,l.sus_request_id)
union all select 'sus_review',v.id,v.review_kind,v.actor_staff_id,v.recorded_at from lc_private.municipal_sus_authorization_reviews v join links l on (v.company_id,v.link_id)=(l.company_id,l.id)
union all select 'document_requirement',d.id,'registered',d.actor_staff_id,d.recorded_at from lc_private.municipal_sus_document_requirements d join links l on (d.company_id,d.link_id)=(l.company_id,l.id)
union all select 'document_evidence',d.id,'submitted',d.actor_staff_id,d.recorded_at from lc_private.municipal_sus_document_evidence d join links l on (d.company_id,d.link_id)=(l.company_id,l.id)
union all select 'document_event',d.id,d.event_kind,d.actor_staff_id,d.recorded_at from lc_private.municipal_sus_document_events d join links l on (d.company_id,d.link_id)=(l.company_id,l.id)
) as t(source_kind,source_id,event_kind,actor_staff_id,event_at) where t.event_at<=p_as_of order by t.event_at,t.source_kind,t.source_id;
$$;
create function lc_private.municipal_regulation_audit_quota(p_company uuid)
returns table(offer_id uuid,center_id uuid,capacity integer,unallocated integer,allocated bigint,unreconciled bigint)
language sql stable security invoker set search_path='' as $$
select o.id,o.center_id,o.capacity,o.unallocated,coalesce(sum(b.quantity),0),o.capacity::bigint-o.unallocated-coalesce(sum(b.quantity),0)
from lc_private.municipal_regulation_offers o left join lc_private.municipal_regulation_quota_balances b on (b.company_id,b.offer_id)=(o.company_id,o.id)
where o.company_id=p_company group by o.company_id,o.id,o.center_id,o.capacity,o.unallocated;
$$;
revoke all on function lc_private.municipal_regulation_audit_summary(uuid,timestamptz),lc_private.municipal_regulation_audit_timeline(uuid,uuid,timestamptz),lc_private.municipal_regulation_audit_quota(uuid) from public,anon,authenticated,service_role;
comment on function lc_private.municipal_regulation_audit_summary(uuid,timestamptz) is 'Internal indicators only. Elapsed deadlines are not proven violations; counts reflect stored event timestamps, not historical database snapshots.';
comment on function lc_private.municipal_regulation_audit_timeline(uuid,uuid,timestamptz) is 'Internal metadata timeline; actor null when no explicit staff attribution. No clinical text or token disclosure.';
comment on function lc_private.municipal_regulation_audit_quota(uuid) is 'Current quota snapshot; unreconciled balance is a review indicator, not an automatic finding.';
