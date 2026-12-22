-- TEST SUPPORT ONLY. Applied after the migrations to mirror the table-level grants
-- Supabase issues automatically. RLS, not the absence of grants, is what protects
-- the data -- so the tests must run with the grants present.

grant select, insert, update, delete on public.profiles   to authenticated;
grant select, insert, update, delete on public.user_roles to authenticated;
grant select, insert                 on public.audit_log  to authenticated;

grant execute on function public.record_audit_event(text, text, text, public.audit_operation, jsonb, jsonb, jsonb) to authenticated;
grant execute on function public.current_roles()  to authenticated;
grant execute on function public.has_role(public.user_role) to authenticated;
grant execute on function public.has_any_role(public.user_role[]) to authenticated;

-- The immutability guarantee from FR-28 must hold even though the grant above is
-- deliberately generous. Re-assert the revoke the migration performs.
revoke update, delete, truncate on public.audit_log from anon, authenticated;

-- M2 tables. Same posture: a broad grant, narrowed by policy.
grant select, insert, update, delete on public.regions            to authenticated;
grant select, insert, update, delete on public.commodities        to authenticated;
grant select, insert, update, delete on public.region_commodities to authenticated;
grant select, insert, update, delete on public.trade_units        to authenticated;
grant select, insert, update, delete on public.commodity_units    to authenticated;
grant select, insert, update, delete on public.farms              to authenticated;
grant select, insert, update, delete on public.farm_crops         to authenticated;
grant select, insert, update, delete on public.produce_listings   to authenticated;

grant execute on function public.commodity_unit_to_kg(uuid, text, text) to authenticated;

-- M2 slice 2.
grant select, insert, update, delete on public.platform_settings to authenticated;
grant select, insert, update, delete on public.platform_prices   to authenticated;
grant select, insert, update, delete on public.orders            to authenticated;
grant select, insert, update, delete on public.order_lines       to authenticated;

grant execute on function public.setting_int(text, int) to authenticated;
grant execute on function public.current_platform_price(uuid, text, timestamptz) to authenticated;
grant execute on function public.place_order(uuid[], date, text, text, text) to authenticated;
grant execute on function public.respond_to_order_line(uuid, boolean) to authenticated;
grant execute on function public.refresh_order_status(uuid) to authenticated;
grant execute on function public.expire_lapsed_reservations() to authenticated;

revoke update, delete on public.platform_prices from anon, authenticated;

-- M2 slice 3.
grant select, insert, update, delete on public.kyc_tier_requirements to authenticated;
grant select, insert, update, delete on public.kyc_submissions       to authenticated;
grant select, insert, update, delete on public.kyc_documents         to authenticated;

grant execute on function public.kyc_ceiling_breach(uuid, numeric) to authenticated;
grant execute on function public.transacted_last_30_days(uuid) to authenticated;
grant execute on function public.submit_kyc(uuid) to authenticated;
grant execute on function public.review_kyc(uuid, boolean, text) to authenticated;

-- M2 slice 4.
grant select, insert, update, delete on public.cooperatives            to authenticated;
grant select, insert, update, delete on public.cooperative_memberships to authenticated;
grant select, insert, update, delete on public.listing_contributions   to authenticated;

grant execute on function public.is_cooperative_member(uuid, uuid) to authenticated;
grant execute on function public.is_cooperative_officer(uuid, uuid) to authenticated;
grant execute on function public.respond_to_invitation(uuid, boolean) to authenticated;
grant execute on function public.leave_cooperative(uuid) to authenticated;
grant execute on function public.group_ceiling_breach(uuid, numeric) to authenticated;

-- M3.
grant select, insert, update, delete on public.bagsakan_sites        to authenticated;
grant select, insert, update, delete on public.site_staff            to authenticated;
grant select, insert, update, delete on public.grading_standards     to authenticated;
grant select, insert, update, delete on public.commodity_hold_limits to authenticated;
grant select, insert, update, delete on public.intakes               to authenticated;
grant select, insert, update, delete on public.intake_sync_conflicts to authenticated;
grant select, insert, update, delete on public.inventory_lots        to authenticated;
grant select, insert, update, delete on public.inventory_movements   to authenticated;
grant select, insert, update, delete on public.inventory_transfers   to authenticated;
grant select, insert, update, delete on public.write_offs            to authenticated;

grant execute on function public.is_site_staff(uuid) to authenticated;
grant execute on function public.is_any_site_staff() to authenticated;
grant execute on function public.try_uuid(text) to authenticated;
grant execute on function public.hold_limit_hours(uuid) to authenticated;
grant execute on function public.find_farmer_by_mobile(text) to authenticated;
grant execute on function public.intake_candidates(uuid) to authenticated;
grant execute on function public.record_intake(uuid, uuid, uuid, public.intake_match_kind, uuid, uuid, numeric, numeric, uuid, text, timestamptz, uuid) to authenticated;
grant execute on function public.attach_intake_photo(uuid, text) to authenticated;
grant execute on function public.respond_to_intake(uuid, boolean, text) to authenticated;
grant execute on function public.void_intake(uuid, text) to authenticated;
grant execute on function public.resolve_intake_conflict(uuid, public.intake_conflict_resolution, text) to authenticated;
grant execute on function public.dispatch_lot(uuid, numeric, text) to authenticated;
grant execute on function public.assign_lot_to_order(uuid, uuid) to authenticated;
grant execute on function public.transfer_lot(uuid, uuid, numeric, text) to authenticated;
grant execute on function public.receive_transfer(uuid) to authenticated;
grant execute on function public.request_write_off(uuid, numeric, text, public.write_off_stage) to authenticated;
grant execute on function public.decide_write_off(uuid, boolean, text) to authenticated;
grant execute on function public.site_loss_report(uuid, timestamptz, timestamptz) to authenticated;

revoke update, delete on public.inventory_movements from anon, authenticated;

-- M5.
grant select, insert, update, delete on public.vehicle_types                 to authenticated;
grant select, insert, update, delete on public.vehicle_document_requirements to authenticated;
grant select, insert, update, delete on public.logistics_providers           to authenticated;
grant select, insert, update, delete on public.provider_service_areas        to authenticated;
grant select, insert, update, delete on public.provider_documents            to authenticated;
grant select, insert, update, delete on public.delivery_jobs                 to authenticated;
grant select, insert, update, delete on public.delivery_job_declines         to authenticated;
grant select, insert, update, delete on public.delivery_job_events           to authenticated;
grant select, insert, update, delete on public.delivery_job_locations        to authenticated;
grant select, insert, update, delete on public.delivery_proofs               to authenticated;
grant usage on all sequences in schema public to authenticated;

grant execute on function public.provider_missing_documents(uuid) to authenticated;
grant execute on function public.provider_is_eligible(uuid) to authenticated;
grant execute on function public.review_provider_document(uuid, boolean, text) to authenticated;
grant execute on function public.set_provider_status(uuid, public.provider_status, text) to authenticated;
grant execute on function public.setting_text(text, text) to authenticated;
grant execute on function public.provider_fits_job(uuid, uuid) to authenticated;
grant execute on function public.job_on_offer_to_me(uuid) to authenticated;
grant execute on function public.create_delivery_job(uuid, uuid, text, text, text, uuid, numeric, text, boolean, timestamptz, timestamptz, numeric) to authenticated;
grant execute on function public.offer_job(uuid, uuid) to authenticated;
grant execute on function public.cancel_job(uuid, text) to authenticated;
grant execute on function public.providers_for_job(uuid) to authenticated;
grant execute on function public.accept_job(uuid) to authenticated;
grant execute on function public.decline_job(uuid) to authenticated;
grant execute on function public.advance_job(uuid, public.delivery_job_status, timestamptz, text) to authenticated;
grant execute on function public.record_job_location(uuid, numeric, numeric) to authenticated;
grant execute on function public.submit_delivery_proof(uuid, text, public.proof_evidence_kind, text, timestamptz, uuid) to authenticated;
grant execute on function public.confirm_delivery(uuid) to authenticated;

revoke update, delete on public.delivery_job_events from anon, authenticated;
