-- M3: bagsakan sites, intake, grading, inventory and write-offs (FR-13 to FR-16).

\set ON_ERROR_STOP on
\timing off
\pset pager off

begin;

insert into auth.users (id, phone) values
  ('cccccccc-0000-0000-0000-000000000001', '+639175550001'),  -- farmer A
  ('cccccccc-0000-0000-0000-000000000002', '+639175550002'),  -- farmer B
  ('cccccccc-0000-0000-0000-000000000003', '+639175550003'),  -- operator, site 1
  ('cccccccc-0000-0000-0000-000000000004', '+639175550004'),  -- operator, site 2
  ('cccccccc-0000-0000-0000-000000000005', '+639175550005'),  -- operator role, NO site
  ('cccccccc-0000-0000-0000-000000000006', '+639175550006'),  -- trading desk
  ('cccccccc-0000-0000-0000-000000000007', '+639175550007'),  -- admin
  ('cccccccc-0000-0000-0000-000000000008', '+639175550008'),  -- buyer
  ('cccccccc-0000-0000-0000-000000000009', '+639175550009'),  -- another buyer
  ('cccccccc-0000-0000-0000-00000000000a', '+639175550010'),  -- second operator, site 1
  ('cccccccc-0000-0000-0000-00000000000b', '+639175550011');  -- second trading desk

insert into public.user_roles (user_id, role, granted_by) values
  ('cccccccc-0000-0000-0000-000000000001', 'farmer',            null),
  ('cccccccc-0000-0000-0000-000000000002', 'farmer',            null),
  ('cccccccc-0000-0000-0000-000000000003', 'bagsakan_operator', null),
  ('cccccccc-0000-0000-0000-000000000004', 'bagsakan_operator', null),
  ('cccccccc-0000-0000-0000-000000000005', 'bagsakan_operator', null),
  ('cccccccc-0000-0000-0000-000000000006', 'trading_desk',      null),
  ('cccccccc-0000-0000-0000-000000000007', 'admin',             null),
  ('cccccccc-0000-0000-0000-000000000008', 'buyer',             null),
  ('cccccccc-0000-0000-0000-000000000009', 'buyer',             null),
  ('cccccccc-0000-0000-0000-00000000000a', 'bagsakan_operator', null),
  ('cccccccc-0000-0000-0000-00000000000b', 'trading_desk',      null);

insert into public.profiles (id, mobile_number, display_name, kyc_tier) values
  ('cccccccc-0000-0000-0000-000000000001', '+639175550001', 'Farmer A',   'tier_2'),
  ('cccccccc-0000-0000-0000-000000000002', '+639175550002', 'Farmer B',   'tier_2'),
  ('cccccccc-0000-0000-0000-000000000003', '+639175550003', 'Operator 1', 'tier_2'),
  ('cccccccc-0000-0000-0000-000000000004', '+639175550004', 'Operator 2', 'tier_2'),
  ('cccccccc-0000-0000-0000-000000000005', '+639175550005', 'Unassigned', 'tier_2'),
  ('cccccccc-0000-0000-0000-000000000006', '+639175550006', 'Desk',       'tier_2'),
  ('cccccccc-0000-0000-0000-000000000007', '+639175550007', 'Admin',      'tier_2'),
  ('cccccccc-0000-0000-0000-000000000008', '+639175550008', 'Buyer',      'tier_2'),
  ('cccccccc-0000-0000-0000-000000000009', '+639175550009', 'Buyer Two',  'tier_2'),
  ('cccccccc-0000-0000-0000-00000000000a', '+639175550010', 'Operator 1b','tier_2'),
  ('cccccccc-0000-0000-0000-00000000000b', '+639175550011', 'Desk Two',   'tier_2');

insert into public.farms (id, farmer_id, name, region_code, barangay, city_municipality, province)
values ('33333333-0000-0000-0000-000000000001', 'cccccccc-0000-0000-0000-000000000001',
        'Farm A', 'PH-CAR', 'Betag', 'La Trinidad', 'Benguet'),
       ('33333333-0000-0000-0000-000000000002', 'cccccccc-0000-0000-0000-000000000002',
        'Farm B', 'PH-CAR', 'Puguis', 'La Trinidad', 'Benguet');

create or replace function pg_temp.claims_for(p_user uuid)
returns text language sql as $$
  select jsonb_build_object(
    'sub', p_user::text, 'role', 'authenticated',
    'app_metadata', jsonb_build_object(
      'roles', coalesce((select jsonb_agg(to_jsonb(ur.role::text))
                           from public.user_roles ur
                          where ur.user_id = p_user and ur.revoked_at is null),
                        '[]'::jsonb))
  )::text;
$$;

create or replace procedure pg_temp.become(p_user uuid)
language plpgsql as $$
declare v_claims text;
begin
  v_claims := pg_temp.claims_for(p_user);
  execute 'set local role authenticated';
  execute format('set local request.jwt.claims = %L', v_claims);
end $$;

create or replace procedure pg_temp.ok(c boolean, label text)
language plpgsql as $$
begin
  if c then raise notice '  PASS  %', label;
  else raise exception 'FAIL  %', label; end if;
end $$;

-- CALL cannot take a subquery argument; PERFORM can.
create or replace function pg_temp.okf(c boolean, label text)
returns void language plpgsql as $$
begin
  if c then raise notice '  PASS  %', label;
  else raise exception 'FAIL  %', label; end if;
end $$;

create or replace procedure pg_temp.denied(p_sql text, label text)
language plpgsql as $$
begin
  begin execute p_sql;
  exception when others then
    raise notice '  PASS  % (refused: %)', label, replace(sqlerrm, E'\n', ' ');
    return;
  end;
  raise exception 'FAIL  % -- the statement was ALLOWED and should not have been', label;
end $$;

-- Fixed ids the blocks below share.
create temp table t (k text primary key, v uuid) on commit drop;
grant all on t to authenticated;

create or replace function pg_temp.g(p_k text) returns uuid language sql as
  $$ select v from t where k = p_k $$;

-- Shorthand: operator records a cabbage intake.
create or replace function pg_temp.intake(
  p_site uuid, p_farmer uuid, p_kind public.intake_match_kind,
  p_listing uuid, p_line uuid, p_gross numeric, p_ref uuid
) returns jsonb language sql as $$
  select public.record_intake(
    p_site, p_farmer, (select id from public.commodities where code = 'cabbage'),
    p_kind, p_listing, p_line, p_gross, 2, pg_temp.g('standard'), 'Class A',
    now() - interval '1 hour', p_ref);
$$;

\echo ''
\echo '=== Sites, staff and reference data ==='

do $$
declare n int;
begin
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    $q$insert into public.bagsakan_sites (name, region_code, barangay, city_municipality, province)
       values ('Rogue Post','PH-CAR','X','Y','Z')$q$,
    'an operator cannot create a site');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000007');
  insert into public.bagsakan_sites (id, name, region_code, barangay, city_municipality, province)
  values ('44444444-0000-0000-0000-000000000001', 'La Trinidad Trading Post', 'PH-CAR',
          'Poblacion', 'La Trinidad', 'Benguet'),
         ('44444444-0000-0000-0000-000000000002', 'Baguio Hangar', 'PH-CAR',
          'Hangar', 'Baguio', 'Benguet');

  call pg_temp.denied(
    $q$insert into public.site_staff (site_id, user_id, assigned_by)
       values ('44444444-0000-0000-0000-000000000001',
               'cccccccc-0000-0000-0000-000000000007',
               'cccccccc-0000-0000-0000-000000000007')$q$,
    'an administrator cannot assign themselves to a site');

  insert into public.site_staff (site_id, user_id, assigned_by) values
    ('44444444-0000-0000-0000-000000000001', 'cccccccc-0000-0000-0000-000000000003',
     'cccccccc-0000-0000-0000-000000000007'),
    ('44444444-0000-0000-0000-000000000001', 'cccccccc-0000-0000-0000-00000000000a',
     'cccccccc-0000-0000-0000-000000000007'),
    ('44444444-0000-0000-0000-000000000002', 'cccccccc-0000-0000-0000-000000000004',
     'cccccccc-0000-0000-0000-000000000007');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    $q$insert into public.site_staff (site_id, user_id, assigned_by)
       values ('44444444-0000-0000-0000-000000000002',
               'cccccccc-0000-0000-0000-000000000003',
               'cccccccc-0000-0000-0000-000000000003')$q$,
    'an operator cannot assign themselves to another site');
  select count(*) into n from public.site_staff;
  call pg_temp.ok(n = 1, 'an operator sees only their own assignment (got ' || n || ')');
  call pg_temp.denied(
    $q$insert into public.grading_standards (commodity_id, name, grades, created_by)
       values ((select id from public.commodities where code = 'cabbage'),
               'Easy', array['Best'], 'cccccccc-0000-0000-0000-000000000003')$q$,
    'an operator cannot write a grading standard');
  reset role;

  select count(*) into n from public.grading_standards;
  call pg_temp.ok(n = 0, 'no grading standard is seeded: PRD Q11 is unanswered');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000006');
  insert into public.grading_standards (id, commodity_id, name, grades, created_by)
  values ('55555555-0000-0000-0000-000000000001',
          (select id from public.commodities where code = 'cabbage'),
          'Test standard', array['Class A', 'Class B'],
          'cccccccc-0000-0000-0000-000000000006');
  call pg_temp.denied(
    $q$update public.grading_standards set grades = array['Class A']
        where id = '55555555-0000-0000-0000-000000000001'$q$,
    'a grading standard cannot be reworded once written');
  reset role;

  insert into t values
    ('site1', '44444444-0000-0000-0000-000000000001'),
    ('site2', '44444444-0000-0000-0000-000000000002'),
    ('standard', '55555555-0000-0000-0000-000000000001');
end $$;
reset role;

\echo ''
\echo '=== FR-13: identifying the farmer without opening profiles ==='

do $$
declare n int; v_name text; v_before bigint; v_after bigint;
begin
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  select count(*) into n from public.profiles
   where id = 'cccccccc-0000-0000-0000-000000000001';
  call pg_temp.ok(n = 0, 'an operator still cannot read a farmer''s profile row');

  select display_name into v_name from public.find_farmer_by_mobile('+639175550001');
  call pg_temp.ok(v_name = 'Farmer A', 'an operator can find a farmer by exact mobile number');

  select count(*) into n from public.find_farmer_by_mobile('+639175550008');
  call pg_temp.ok(n = 0, 'the lookup does not return people who are not farmers');
  reset role;

  select count(*) into n from public.audit_log where action = 'profiles.lookup_by_mobile';
  call pg_temp.ok(n = 2, 'every lookup is written to the audit trail (got ' || n || ')');
  select count(*) into n from public.audit_log
   where action = 'profiles.lookup_by_mobile' and (context::text like '%63917555%');
  call pg_temp.ok(n = 0, 'the audit trail does not store the number that was typed');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000005');
  call pg_temp.denied($q$select * from public.find_farmer_by_mobile('+639175550001')$q$,
    'an operator with no site cannot look farmers up');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000008');
  call pg_temp.denied($q$select * from public.find_farmer_by_mobile('+639175550001')$q$,
    'a buyer cannot look farmers up');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== FR-13: recording an intake ==='

do $$
declare
  v_cabbage uuid := (select id from public.commodities where code = 'cabbage');
  v_carrot  uuid := (select id from public.commodities where code = 'carrot');
  v_listing uuid; v_listing2 uuid; v_listing_b uuid; v_order uuid; v_line uuid;
  r jsonb; n int; v_op uuid; v_intake uuid;
begin
  insert into public.produce_listings
    (farmer_id, farm_id, commodity_id, quantity, unit_code, availability, asking_price, status)
  values ('cccccccc-0000-0000-0000-000000000001', '33333333-0000-0000-0000-000000000001',
          v_cabbage, 100, 'kg', 'available_now', 30, 'active')
  returning id into v_listing;
  insert into public.produce_listings
    (farmer_id, farm_id, commodity_id, quantity, unit_code, availability, asking_price, status)
  values ('cccccccc-0000-0000-0000-000000000001', '33333333-0000-0000-0000-000000000001',
          v_cabbage, 80, 'kg', 'available_now', 30, 'active')
  returning id into v_listing2;
  insert into public.produce_listings
    (farmer_id, farm_id, commodity_id, quantity, unit_code, availability, asking_price, status)
  values ('cccccccc-0000-0000-0000-000000000002', '33333333-0000-0000-0000-000000000002',
          v_cabbage, 60, 'kg', 'available_now', 30, 'active')
  returning id into v_listing_b;
  insert into t values ('listing', v_listing), ('listing2', v_listing2), ('listing_b', v_listing_b);

  -- A buyer orders the second listing and the farmer confirms.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000008');
  v_order := public.place_order(array[v_listing2], current_date + 3, 'Poblacion', 'Baguio', 'Benguet');
  reset role;
  select id into v_line from public.order_lines where order_id = v_order;
  insert into t values ('line', v_line);

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              'order_line', null, %L, 82, gen_random_uuid())$q$, pg_temp.g('site1'), v_line),
    'an order the farmer has not confirmed cannot be received against');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  perform public.respond_to_order_line(v_line, true);
  reset role;

  -- Who may record, and where.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              'walk_in', null, null, 50, gen_random_uuid())$q$, pg_temp.g('site1')),
    'a farmer cannot record their own intake');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              'walk_in', null, null, 50, gen_random_uuid())$q$, pg_temp.g('site2')),
    'an operator cannot record an intake at a site they are not assigned to');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000005');
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              'walk_in', null, null, 50, gen_random_uuid())$q$, pg_temp.g('site1')),
    'the operator role without a site assignment records nothing');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    $q$insert into public.intakes (site_id, farmer_id, operator_id, commodity_id, match_kind,
          gross_weight_kg, grading_standard_id, grading_standard_name, grade, arrived_at,
          client_reference)
       values ('44444444-0000-0000-0000-000000000001',
               'cccccccc-0000-0000-0000-000000000001',
               'cccccccc-0000-0000-0000-000000000003',
               (select id from public.commodities where code = 'cabbage'), 'walk_in', 999,
               '55555555-0000-0000-0000-000000000001', 'Test standard', 'Class A', now(),
               gen_random_uuid())$q$,
    'an intake cannot be inserted directly, around the function');

  -- What may be recorded.
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000008',
              'walk_in', null, null, 50, gen_random_uuid())$q$, pg_temp.g('site1')),
    'an intake cannot name somebody who is not a farmer');
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              'listing', %L, null, 50, gen_random_uuid())$q$,
           pg_temp.g('site1'), v_listing_b),
    'an intake cannot be matched to another farmer''s listing');
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              'walk_in', null, null, 2, gen_random_uuid())$q$, pg_temp.g('site1')),
    'a net weight of zero is refused');
  call pg_temp.denied(
    format($q$select public.record_intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              %L, 'walk_in', null, null, 50, 2, %L, 'Class Z', now(), gen_random_uuid())$q$,
           pg_temp.g('site1'), v_cabbage, pg_temp.g('standard')),
    'a grade that is not part of the standard is refused');
  call pg_temp.denied(
    format($q$select public.record_intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              %L, 'walk_in', null, null, 50, 2, %L, 'Class A', now(), gen_random_uuid())$q$,
           pg_temp.g('site1'), v_carrot, pg_temp.g('standard')),
    'a standard written for one commodity cannot grade another');
  call pg_temp.denied(
    format($q$select public.record_intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              %L, 'walk_in', null, null, 50, 2, %L, 'Class A', now() + interval '2 days',
              gen_random_uuid())$q$,
           pg_temp.g('site1'), v_cabbage, pg_temp.g('standard')),
    'an arrival time in the future is refused');

  -- The real one, against the listing.
  insert into t values ('ref1', gen_random_uuid());
  r := pg_temp.intake(pg_temp.g('site1'), 'cccccccc-0000-0000-0000-000000000001',
                      'listing', v_listing, null, 102, pg_temp.g('ref1'));
  call pg_temp.ok(r ->> 'outcome' = 'recorded', 'an assigned operator records an intake');
  v_intake := (r ->> 'intake_id')::uuid;
  insert into t values ('intake1', v_intake);
  reset role;

  select operator_id into v_op from public.intakes where id = v_intake;
  call pg_temp.ok(v_op = 'cccccccc-0000-0000-0000-000000000003',
                  'the operator is taken from the session, not from an argument');
  perform pg_temp.okf((select net_weight_kg = 100 and grading_standard_name = 'Test standard'
                     from public.intakes where id = v_intake),
                  'net weight is gross less tare, and the standard applied is recorded');
end $$;
reset role;

\echo ''
\echo '=== FR-13: offline sync — retries are harmless, conflicts are surfaced ==='

do $$
declare r jsonb; n int; v_conflict uuid; v_new uuid;
begin
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');

  -- An honest retry carries exactly what was sent the first time.
  r := public.record_intake(i.site_id, i.farmer_id, i.commodity_id, i.match_kind,
         i.listing_id, i.order_line_id, i.gross_weight_kg, i.tare_weight_kg,
         i.grading_standard_id, i.grade, i.arrived_at, i.client_reference)
       from public.intakes i where i.id = pg_temp.g('intake1');
  call pg_temp.ok(r ->> 'outcome' = 'duplicate'
                  and (r ->> 'intake_id')::uuid = pg_temp.g('intake1'),
                  'the same record syncing twice is recognised and changes nothing');
  reset role;

  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 1, 'no second intake was created by the retries (got ' || n || ')');

  -- The same reference, but now claiming a different weight.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  r := pg_temp.intake(pg_temp.g('site1'), 'cccccccc-0000-0000-0000-000000000001',
                      'listing', pg_temp.g('listing'), null, 140, pg_temp.g('ref1'));
  call pg_temp.ok(r ->> 'outcome' = 'conflict' and r ->> 'kind' = 'reference_reused',
                  'the same device reference with different contents is not accepted');
  reset role;
  perform pg_temp.okf((select gross_weight_kg from public.intakes
                    where id = pg_temp.g('intake1')) = 102,
                  'and does not overwrite what was first recorded');
  select count(*) into n from public.intake_sync_conflicts
   where kind = 'reference_reused' and resolution is null;
  call pg_temp.ok(n = 1,
    'it is held as a conflict for a person to resolve, not merged');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  r := pg_temp.intake(pg_temp.g('site1'), 'cccccccc-0000-0000-0000-000000000001',
                      'listing', pg_temp.g('listing'), null, 140, pg_temp.g('ref1'));
  reset role;
  select count(*) into n from public.intake_sync_conflicts where kind = 'reference_reused';
  call pg_temp.ok(n = 1, 'a device retrying a conflicting record does not pile up conflicts');

  -- A second operator, also offline, receives "the" lot for the same listing.
  call pg_temp.become('cccccccc-0000-0000-0000-00000000000a');
  r := pg_temp.intake(pg_temp.g('site1'), 'cccccccc-0000-0000-0000-000000000001',
                      'listing', pg_temp.g('listing'), null, 47, gen_random_uuid());
  call pg_temp.ok(r ->> 'outcome' = 'conflict' and r ->> 'kind' = 'already_received',
                  'a second intake for one listing is surfaced as a conflict');
  v_conflict := (r ->> 'conflict_id')::uuid;
  reset role;

  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 1, 'the conflicting submission was not silently applied');
  perform pg_temp.okf((select (submitted ->> 'gross_weight_kg')::numeric = 47
                     from public.intake_sync_conflicts where id = v_conflict),
                  'and not silently dropped: what the device sent is kept whole');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000004');
  select count(*) into n from public.intake_sync_conflicts;
  call pg_temp.ok(n = 0, 'another site''s operator cannot see this site''s conflicts');
  call pg_temp.denied(
    format($q$select public.resolve_intake_conflict(%L, 'discarded', 'not mine')$q$, v_conflict),
    'nor resolve them');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select public.resolve_intake_conflict(%L, 'discarded', '  ')$q$, v_conflict),
    'a conflict cannot be resolved without saying what was decided');
  v_new := public.resolve_intake_conflict(v_conflict, 'recorded_separately',
                                          'Second load from the same farm, weighed separately.');
  call pg_temp.denied(
    format($q$select public.resolve_intake_conflict(%L, 'discarded', 'again')$q$, v_conflict),
    'a conflict is resolved once');
  reset role;

  perform pg_temp.okf((select match_kind = 'walk_in' and net_weight_kg = 45
                          and operator_id = 'cccccccc-0000-0000-0000-00000000000a'
                     from public.intakes where id = v_new),
    'resolving as a separate lot records it as a walk-in, credited to who weighed it');
  insert into t values ('intake_walkin', v_new);

  update public.intake_sync_conflicts
     set resolution = 'discarded', resolved_by = 'cccccccc-0000-0000-0000-000000000003',
         resolved_at = now(), resolution_note = 'test tidy-up'
   where resolution is null;
end $$;
reset role;

\echo ''
\echo '=== FR-14: the farmer answers, and the record then stands ==='

do $$
declare n int; v_receipt text; r jsonb; v_disputed uuid; v_path text;
begin
  -- Who can see it.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 2, 'a farmer sees their own intakes (got ' || n || ')');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000002');
  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 0, 'another farmer sees none of them');
  call pg_temp.denied(
    format($q$select public.respond_to_intake(%L, true)$q$, pg_temp.g('intake1')),
    'a farmer cannot answer somebody else''s intake');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000004');
  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 0, 'an operator at another site sees none of them');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select public.respond_to_intake(%L, true)$q$, pg_temp.g('intake1')),
    'the operator cannot agree on the farmer''s behalf');
  reset role;

  -- The photograph.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  call pg_temp.denied(
    format($q$select public.respond_to_intake(%L, true)$q$, pg_temp.g('intake1')),
    'an intake with no photograph of the lot cannot be agreed');
  reset role;

  v_path := pg_temp.g('site1')::text || '/' || pg_temp.g('intake1')::text || '/lot.jpg';
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select public.attach_intake_photo(%L, %L)$q$, pg_temp.g('intake1'),
           pg_temp.g('site1')::text || '/' || pg_temp.g('intake_walkin')::text || '/x.jpg'),
    'an intake cannot be pointed at another intake''s photograph');
  call pg_temp.denied(
    format($q$select public.attach_intake_photo(%L, %L)$q$, pg_temp.g('intake1'), v_path),
    'nor at a photograph that was never uploaded');
  insert into storage.objects (bucket_id, name) values ('intake-photos', v_path);
  call pg_temp.ok(true, 'an operator can upload into their own site''s folder');
  perform public.attach_intake_photo(pg_temp.g('intake1'), v_path);
  -- No update policy exists, so this matches no rows rather than raising.
  update public.intakes set gross_weight_kg = 500 where id = pg_temp.g('intake1');
  reset role;
  perform pg_temp.okf((select gross_weight_kg = 102 from public.intakes
                        where id = pg_temp.g('intake1')),
                      'an operator''s direct edit of the weight changes nothing');

  -- Even the table owner cannot restate an assessment.
  call pg_temp.denied(
    format($q$update public.intakes set gross_weight_kg = 500 where id = %L$q$,
           pg_temp.g('intake1')),
    'the assessment cannot be edited by any path while the intake is open');

  -- Disagreement, on the walk-in.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  perform public.respond_to_intake(pg_temp.g('intake_walkin'), false, 'Scale read low.');
  reset role;
  perform pg_temp.okf((select status = 'disputed' and farmer_note = 'Scale read low.'
                          and receipt_no is null
                     from public.intakes where id = pg_temp.g('intake_walkin')),
                  'a farmer can disagree without a photograph, and the disagreement is recorded');
  select count(*) into n from public.inventory_lots;
  call pg_temp.ok(n = 0, 'disputed produce is not taken into stock');

  -- Agreement.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  v_receipt := public.respond_to_intake(pg_temp.g('intake1'), true);
  call pg_temp.ok(v_receipt like 'FL-%', 'agreeing returns a receipt number (' || v_receipt || ')');
  call pg_temp.denied(
    format($q$select public.respond_to_intake(%L, false, 'changed my mind')$q$,
           pg_temp.g('intake1')),
    'an intake is answered once');
  call pg_temp.denied(
    format($q$update public.produce_listings set status = 'active' where id = %L$q$,
           pg_temp.g('listing')),
    'a delivered listing cannot be reopened and sold again');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000002');
  call pg_temp.denied(
    format($q$update public.produce_listings set status = 'delivered' where id = %L$q$,
           pg_temp.g('listing_b')),
    'a farmer cannot mark their own listing delivered without an agreed intake');
  reset role;

  perform pg_temp.okf((select status = 'delivered' from public.produce_listings
                    where id = pg_temp.g('listing')),
                  'the listing it was matched to is marked delivered');

  call pg_temp.denied(
    format($q$update public.intakes set farmer_note = 'edited' where id = %L$q$,
           pg_temp.g('intake1')),
    'an agreed intake cannot be changed by anyone');
  call pg_temp.denied(
    format($q$delete from public.intakes where id = %L$q$, pg_temp.g('intake_walkin')),
    'an intake cannot be deleted');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select public.void_intake(%L, 'oops')$q$, pg_temp.g('intake1')),
    'an agreed intake cannot be voided');
  call pg_temp.denied(
    format($q$select public.void_intake(%L, ' ')$q$, pg_temp.g('intake_walkin')),
    'voiding needs a reason');
  perform public.void_intake(pg_temp.g('intake_walkin'), 'Re-weighed; recorded again.');
  reset role;
  perform pg_temp.okf((select status = 'voided' and voided_by = 'cccccccc-0000-0000-0000-000000000003'
                     from public.intakes where id = pg_temp.g('intake_walkin')),
                  'a disputed intake can be voided, attributed and with a reason');

  -- The order-line intake, for the buyer's view.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  r := pg_temp.intake(pg_temp.g('site1'), 'cccccccc-0000-0000-0000-000000000001',
                      'order_line', null, pg_temp.g('line'), 82, gen_random_uuid());
  insert into t values ('intake_line', (r ->> 'intake_id')::uuid);
  insert into storage.objects (bucket_id, name) values ('intake-photos',
    pg_temp.g('site1')::text || '/' || pg_temp.g('intake_line')::text || '/lot.jpg');
  perform public.attach_intake_photo(pg_temp.g('intake_line'),
    pg_temp.g('site1')::text || '/' || pg_temp.g('intake_line')::text || '/lot.jpg');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  perform public.respond_to_intake(pg_temp.g('intake_line'), true);
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000008');
  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 1, 'a buyer sees the intake against their own order, and only that (got ' || n || ')');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000009');
  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 0, 'another buyer sees no intakes');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== FR-14: photographs of the lot are private ==='

do $$
declare n int; v_path text;
begin
  v_path := pg_temp.g('site1')::text || '/' || pg_temp.g('intake1')::text || '/lot.jpg';

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$insert into storage.objects (bucket_id, name)
              values ('intake-photos', %L)$q$,
           pg_temp.g('site2')::text || '/' || gen_random_uuid()::text || '/x.jpg'),
    'an operator cannot upload into another site''s folder');
  call pg_temp.denied(
    $q$insert into storage.objects (bucket_id, name)
       values ('intake-photos', 'not-a-uuid/whatever/x.jpg')$q$,
    'a malformed path is refused rather than crashing the policy');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  select count(*) into n from storage.objects where bucket_id = 'intake-photos';
  call pg_temp.ok(n = 2, 'the farmer can see the photographs of their own two lots');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000002');
  select count(*) into n from storage.objects where bucket_id = 'intake-photos';
  call pg_temp.ok(n = 0, 'another farmer cannot');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000004');
  select count(*) into n from storage.objects where bucket_id = 'intake-photos';
  call pg_temp.ok(n = 0, 'an operator at another site cannot');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== FR-15: stock is the sum of its movements ==='

do $$
declare n int; v_lot uuid; v_lot_line uuid; v_qty numeric; v_transfer uuid; v_new_lot uuid;
begin
  select id, quantity_kg into v_lot, v_qty from public.inventory_lots
   where intake_id = pg_temp.g('intake1');
  call pg_temp.ok(v_qty = 100, 'agreeing an intake takes its net weight into stock (got ' || v_qty || ')');
  insert into t values ('lot', v_lot);

  select id into v_lot_line from public.inventory_lots where intake_id = pg_temp.g('intake_line');
  perform pg_temp.okf((select order_line_id = pg_temp.g('line') from public.inventory_lots
                    where id = v_lot_line),
                  'a lot received against an order is held for that order');

  perform pg_temp.okf((select moved_by = 'cccccccc-0000-0000-0000-000000000003'
                          and movement_type = 'in'
                     from public.inventory_movements where lot_id = v_lot),
                  'the inbound movement is attributed to the operator who received it');

  -- No path around the ledger, even for the table owner.
  call pg_temp.denied(
    format($q$update public.inventory_lots set quantity_kg = 5000 where id = %L$q$, v_lot),
    'a lot''s quantity cannot be set without a movement');
  call pg_temp.denied(
    format($q$delete from public.inventory_lots where id = %L$q$, v_lot),
    'a lot cannot be deleted');
  call pg_temp.denied(
    format($q$update public.inventory_movements set quantity_kg = 1 where lot_id = %L$q$, v_lot),
    'a movement cannot be edited');
  call pg_temp.denied(
    format($q$delete from public.inventory_movements where lot_id = %L$q$, v_lot),
    'a movement cannot be deleted');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$insert into public.inventory_movements (lot_id, movement_type, quantity_kg, reason)
              values (%L, 'in', 1000, 'found some')$q$, v_lot),
    'an operator cannot insert a movement directly');
  call pg_temp.denied(
    format($q$select public.dispatch_lot(%L, 10, '')$q$, v_lot),
    'a movement needs a reason');
  call pg_temp.denied(
    format($q$select public.dispatch_lot(%L, 1000, 'too much')$q$, v_lot),
    'more than is on hand cannot be dispatched');
  perform public.dispatch_lot(v_lot, 30, 'Loaded for Baguio delivery');
  reset role;

  perform pg_temp.okf((select quantity_kg = 70 from public.inventory_lots where id = v_lot),
                  'a dispatch reduces the lot by exactly what moved');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000004');
  select count(*) into n from public.inventory_lots;
  call pg_temp.ok(n = 0, 'an operator sees no stock at another site');
  call pg_temp.denied(
    format($q$select public.dispatch_lot(%L, 1, 'not mine')$q$, v_lot),
    'and cannot move it');
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  select count(*) into n from public.inventory_lots;
  call pg_temp.ok(n = 0, 'a farmer does not read platform stock');
  reset role;

  -- Transfer: leaves one site, arrives at the other only when received.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select public.transfer_lot(%L, %L, 10, 'same place')$q$, v_lot, pg_temp.g('site1')),
    'a lot cannot be transferred to the site it is already at');
  v_transfer := public.transfer_lot(v_lot, pg_temp.g('site2'), 20, 'Rebalancing to Baguio');
  call pg_temp.denied(
    format($q$select public.receive_transfer(%L)$q$, v_transfer),
    'the sending site cannot mark its own transfer received');
  reset role;

  perform pg_temp.okf((select quantity_kg = 50 from public.inventory_lots where id = v_lot),
                  'a transfer leaves the sending site at once');
  select count(*) into n from public.inventory_lots where site_id = pg_temp.g('site2');
  call pg_temp.ok(n = 0, 'and is not counted at the destination while in transit');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000004');
  v_new_lot := public.receive_transfer(v_transfer);
  call pg_temp.denied(
    format($q$select public.receive_transfer(%L)$q$, v_transfer),
    'a transfer is received once');
  reset role;

  perform pg_temp.okf((select l.quantity_kg = 20 and l.received_at = s.received_at
                     from public.inventory_lots l, public.inventory_lots s
                    where l.id = v_new_lot and s.id = v_lot),
                  'the received lot keeps its original arrival time: transfer does not reset age');

  perform pg_temp.okf((select bool_and(l.quantity_kg = coalesce(m.s, 0))
                     from public.inventory_lots l
                     left join lateral (
                       select sum(public.movement_delta(movement_type, quantity_kg)) s
                       from public.inventory_movements where lot_id = l.id) m on true),
                  'every lot''s quantity equals the sum of its movements');

  -- Age threshold.
  perform pg_temp.okf(public.hold_limit_hours((select id from public.commodities where code = 'cabbage')) = 72,
                  'the ageing limit falls back to the platform setting');
  call pg_temp.become('cccccccc-0000-0000-0000-000000000006');
  insert into public.commodity_hold_limits (commodity_id, max_hours, updated_by)
  values ((select id from public.commodities where code = 'cabbage'), 24,
          'cccccccc-0000-0000-0000-000000000006');
  reset role;
  perform pg_temp.okf(public.hold_limit_hours((select id from public.commodities where code = 'cabbage')) = 24,
                  'and a commodity can carry its own');

  -- Assignment.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  perform public.assign_lot_to_order(v_lot, pg_temp.g('line'));
  reset role;
  perform pg_temp.okf((select order_line_id = pg_temp.g('line') from public.inventory_lots where id = v_lot),
                  'a lot can be assigned to a confirmed order');
end $$;
reset role;

\echo ''
\echo '=== FR-16: write-offs and the second person ==='

do $$
declare
  v_cabbage uuid := (select id from public.commodities where code = 'cabbage');
  v_lot uuid := pg_temp.g('lot'); r jsonb; v_small uuid; v_big uuid; v_big2 uuid; n int;
  v_rate numeric; v_recv numeric; v_lost numeric;
begin
  -- No price published yet: the value is unknown.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select public.request_write_off(%L, 5, '', 'storage')$q$, v_lot),
    'a write-off needs a reason');
  call pg_temp.denied(
    format($q$select public.request_write_off(%L, 500, 'rot', 'storage')$q$, v_lot),
    'more than is on hand cannot be written off');
  r := public.request_write_off(v_lot, 1, 'Crushed in handling', 'intake');
  call pg_temp.ok(r ->> 'status' = 'pending_approval',
                  'with no published price the value is unknown, so it waits for a second person');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000006');
  perform public.decide_write_off((r ->> 'write_off_id')::uuid, false, 'Re-check and resubmit.');
  insert into public.platform_prices (commodity_id, region_code, price_per_kg, created_by)
  values (v_cabbage, 'PH-CAR', 110, 'cccccccc-0000-0000-0000-000000000006');
  reset role;
  perform pg_temp.okf((select quantity_kg = 50 from public.inventory_lots where id = v_lot),
                  'a rejected write-off moves no stock');

  -- Under the threshold (5 kg x 110 = 550 of 5000).
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  r := public.request_write_off(v_lot, 5, 'Outer leaves spoiled', 'storage');
  call pg_temp.ok(r ->> 'status' = 'approved', 'a small write-off takes effect at once');
  v_small := (r ->> 'write_off_id')::uuid;
  reset role;
  perform pg_temp.okf((select quantity_kg = 45 from public.inventory_lots where id = v_lot),
                  'and reduces the lot');
  perform pg_temp.okf((select estimated_value = 550 and responsible_stage = 'storage'
                     from public.write_offs where id = v_small),
                  'quantity, value and responsible stage are recorded');

  -- Splitting a large loss into small requests does not avoid review:
  -- 550 already + 40 x 110 = 4950 is within it; one more kilo is not.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  r := public.request_write_off(v_lot, 40, 'More spoilage', 'storage');
  call pg_temp.ok(r ->> 'status' = 'approved', 'up to the limit, in total, is still one person''s call');
  r := public.request_write_off(v_lot, 1, 'And a little more', 'storage');
  call pg_temp.ok(r ->> 'status' = 'pending_approval',
    'one person cannot exceed the threshold by splitting a loss into small write-offs');
  v_big := (r ->> 'write_off_id')::uuid;
  reset role;
  perform pg_temp.okf((select quantity_kg = 5 from public.inventory_lots where id = v_lot),
                  'a pending write-off has not moved any stock');

  -- Who may decide.
  call pg_temp.become('cccccccc-0000-0000-0000-00000000000a');
  call pg_temp.denied(
    format($q$select public.decide_write_off(%L, true)$q$, v_big),
    'a fellow operator cannot approve a write-off');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  call pg_temp.denied(
    format($q$select public.decide_write_off(%L, true)$q$, v_big),
    'the person who asked cannot approve it');
  update public.write_offs set status = 'approved' where id = v_big;
  reset role;
  perform pg_temp.okf((select status = 'pending_approval' from public.write_offs where id = v_big),
                      'nor flip it by writing to the table: that changes nothing');

  -- The trading desk asks for one itself: still needs somebody else.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000006');
  call pg_temp.denied(
    format($q$select public.decide_write_off(%L, false, '')$q$, v_big),
    'a rejection must say why');
  perform public.decide_write_off(v_big, true, 'Confirmed with photos.');
  reset role;
  perform pg_temp.okf((select quantity_kg = 4 from public.inventory_lots where id = v_lot),
                  'an approved write-off moves the stock');
  perform pg_temp.okf((select moved_by = 'cccccccc-0000-0000-0000-000000000003'
                     from public.inventory_movements where write_off_id = v_big),
                  'the movement is attributed to who reported the loss, the decision to who approved');
end $$;
reset role;

do $$
declare r jsonb; v_w uuid; v_lot uuid; n int; v_recv numeric; v_lost numeric; v_rate numeric;
begin
  update public.platform_settings set value = '100' where key = 'write_off_approval_threshold_php';
  select id into v_lot from public.inventory_lots where intake_id = pg_temp.g('intake_line');

  call pg_temp.become('cccccccc-0000-0000-0000-000000000006');
  r := public.request_write_off(v_lot, 10, 'Rejected by buyer on inspection', 'dispatch');
  v_w := (r ->> 'write_off_id')::uuid;
  call pg_temp.ok(r ->> 'status' = 'pending_approval', 'above the threshold, a write-off waits');
  call pg_temp.denied(
    format($q$select public.decide_write_off(%L, true)$q$, v_w),
    'even the trading desk cannot approve its own write-off');
  reset role;

  -- The constraint holds without the function, too.
  call pg_temp.denied(
    format($q$update public.write_offs set status = 'approved',
                decided_by = requested_by, decided_at = now() where id = %L$q$, v_w),
    'the second-person rule is a table constraint, not only a function check');

  call pg_temp.become('cccccccc-0000-0000-0000-00000000000b');
  perform public.decide_write_off(v_w, true);
  call pg_temp.denied(
    format($q$select public.decide_write_off(%L, false, 'undo')$q$, v_w),
    'a write-off is decided once');
  reset role;

  call pg_temp.denied(
    format($q$update public.write_offs set quantity_kg = 1 where id = %L$q$, v_w),
    'a decided write-off cannot be changed');
  call pg_temp.denied(
    format($q$delete from public.write_offs where id = %L$q$, v_w),
    'a write-off cannot be deleted');

  -- Visibility.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000004');
  select count(*) into n from public.write_offs;
  call pg_temp.ok(n = 0, 'an operator sees no write-offs at another site');
  call pg_temp.denied(
    format($q$select * from public.site_loss_report(%L, now() - interval '1 day', now() + interval '1 day')$q$,
           pg_temp.g('site1')),
    'nor that site''s loss report');
  reset role;
  call pg_temp.become('cccccccc-0000-0000-0000-000000000001');
  select count(*) into n from public.write_offs;
  call pg_temp.ok(n = 0, 'a farmer sees no write-offs');
  reset role;

  -- G2: received 100 + 80 = 180 kg; written off 5 + 40 + 1 + 10 = 56 kg.
  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  select received_kg, written_off_kg, loss_rate into v_recv, v_lost, v_rate
  from public.site_loss_report(pg_temp.g('site1'), now() - interval '1 day', now() + interval '1 day');
  reset role;
  call pg_temp.ok(v_recv = 180 and v_lost = 56 and v_rate = 0.3111,
    format('loss is reportable against G2 (received %s, lost %s, rate %s)', v_recv, v_lost, v_rate));

  call pg_temp.become('cccccccc-0000-0000-0000-000000000004');
  select loss_rate into v_rate
  from public.site_loss_report(pg_temp.g('site2'), now() - interval '1 day', now() + interval '1 day');
  reset role;
  call pg_temp.ok(v_rate is null, 'a site that received nothing reports no rate, not a rate of zero');
end $$;
reset role;

\echo ''
\echo '=== Staff removal takes effect immediately ==='

do $$
declare n int;
begin
  call pg_temp.become('cccccccc-0000-0000-0000-000000000007');
  update public.site_staff
     set removed_at = now(), removed_by = 'cccccccc-0000-0000-0000-000000000007'
   where user_id = 'cccccccc-0000-0000-0000-000000000003';
  reset role;

  call pg_temp.become('cccccccc-0000-0000-0000-000000000003');
  select count(*) into n from public.intakes;
  call pg_temp.ok(n = 0, 'a removed operator no longer sees the site''s intakes');
  call pg_temp.denied(
    format($q$select pg_temp.intake(%L, 'cccccccc-0000-0000-0000-000000000001',
              'walk_in', null, null, 50, gen_random_uuid())$q$, pg_temp.g('site1')),
    'and can no longer record at it');
  reset role;

  select count(*) into n from public.audit_log
   where entity_table in ('intakes', 'inventory_movements', 'write_offs', 'site_staff');
  call pg_temp.ok(n > 10, 'intake, stock and write-off changes are all in the audit trail (' || n || ' rows)');
end $$;
reset role;

rollback;

\echo ''
\echo 'All bagsakan tests passed.'
