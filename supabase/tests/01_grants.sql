-- TEST SUPPORT ONLY.
--
-- Only table grants are mirrored here. Function privileges are NOT: the migrations
-- set those themselves (see 20261223000100_security_hardening.sql), and granting
-- them again here would hide a function the migrations left closed.
-- Applied after the migrations to mirror the table-level grants
-- Supabase issues automatically. RLS, not the absence of grants, is what protects
-- the data -- so the tests must run with the grants present.

grant select, insert, update, delete on public.profiles   to authenticated;
grant select, insert, update, delete on public.user_roles to authenticated;
grant select, insert                 on public.audit_log  to authenticated;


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


-- M2 slice 2.
grant select, insert, update, delete on public.platform_settings to authenticated;
grant select, insert, update, delete on public.platform_prices   to authenticated;
grant select, insert, update, delete on public.orders            to authenticated;
grant select, insert, update, delete on public.order_lines       to authenticated;


revoke update, delete on public.platform_prices from anon, authenticated;

-- M2 slice 3.
grant select, insert, update, delete on public.kyc_tier_requirements to authenticated;
grant select, insert, update, delete on public.kyc_submissions       to authenticated;
grant select, insert, update, delete on public.kyc_documents         to authenticated;


-- M2 slice 4.
grant select, insert, update, delete on public.cooperatives            to authenticated;
grant select, insert, update, delete on public.cooperative_memberships to authenticated;
grant select, insert, update, delete on public.listing_contributions   to authenticated;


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


revoke update, delete on public.delivery_job_events from anon, authenticated;
