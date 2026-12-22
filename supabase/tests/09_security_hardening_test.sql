-- Security hardening: each test is an attack that used to succeed.

\set ON_ERROR_STOP on
\timing off
\pset pager off

begin;

insert into auth.users (id, phone) values
  ('99999999-0000-0000-0000-000000000001', '+639179990001'),  -- farmer
  ('99999999-0000-0000-0000-000000000002', '+639179990002'),  -- buyer, tier 1
  ('99999999-0000-0000-0000-000000000003', '+639179990003'),  -- another buyer
  ('99999999-0000-0000-0000-000000000004', '639179990004'),   -- newcomer, no profile yet
  ('99999999-0000-0000-0000-000000000005', '+639179990005'),  -- operator who also farms
  ('99999999-0000-0000-0000-000000000006', '+639179990006'),  -- provider
  ('99999999-0000-0000-0000-000000000007', '+639179990007');  -- suspended buyer

insert into public.user_roles (user_id, role, granted_by) values
  ('99999999-0000-0000-0000-000000000001', 'farmer', null),
  ('99999999-0000-0000-0000-000000000002', 'buyer',  null),
  ('99999999-0000-0000-0000-000000000003', 'buyer',  null),
  ('99999999-0000-0000-0000-000000000005', 'bagsakan_operator', null),
  ('99999999-0000-0000-0000-000000000005', 'farmer', null),
  ('99999999-0000-0000-0000-000000000007', 'buyer',  null);

insert into public.profiles (id, mobile_number, display_name, kyc_tier, status) values
  ('99999999-0000-0000-0000-000000000001', '+639179990001', 'Farmer',    'tier_2', 'active'),
  ('99999999-0000-0000-0000-000000000002', '+639179990002', 'Buyer',     'tier_1', 'active'),
  ('99999999-0000-0000-0000-000000000003', '+639179990003', 'Buyer Two', 'tier_2', 'active'),
  ('99999999-0000-0000-0000-000000000005', '+639179990005', 'Operator',  'tier_2', 'active'),
  ('99999999-0000-0000-0000-000000000006', '+639179990006', 'Provider',  'tier_1', 'active'),
  ('99999999-0000-0000-0000-000000000007', '+639179990007', 'Suspended', 'tier_2', 'suspended');

insert into public.farms (id, farmer_id, name, region_code, barangay, city_municipality, province) values
  ('99999999-1111-0000-0000-000000000001', '99999999-0000-0000-0000-000000000001',
   'Farm', 'PH-CAR', 'San Isidro', 'La Trinidad', 'Benguet');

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

create temp table t (k text primary key, v uuid) on commit drop;
grant all on t to authenticated;

create or replace function pg_temp.g(p_k text) returns uuid language sql as
  $$ select v from t where k = p_k $$;

create or replace function pg_temp.new_listing(
  p_farmer uuid, p_farm uuid, p_code text, p_qty numeric, p_price numeric,
  p_status public.listing_status default 'active')
returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into public.produce_listings
    (farmer_id, farm_id, commodity_id, quantity, unit_code, availability,
     asking_price, status)
  values (p_farmer, p_farm,
          (select id from public.commodities where code = p_code),
          p_qty, 'kg', 'available_now', p_price, p_status)
  returning id into v_id;
  return v_id;
end $$;

\echo ''
\echo '=== Functions: nothing is callable unless it was granted ==='

do $$
declare v_open text; n int;
begin
  select string_agg(p.proname, ', ') into v_open
  from pg_catalog.pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
    and (has_function_privilege('anon', p.oid, 'execute')
         or exists (select 1 from aclexplode(coalesce(p.proacl, acldefault('f', p.proowner))) a
                    where a.grantee = 0 and a.privilege_type = 'EXECUTE'));
  call pg_temp.ok(v_open is null,
    'no function in the public schema is open to signed-out callers or to everybody'
    || coalesce(' -- OPEN: ' || v_open, ''));

  select count(*) into n
  from pg_catalog.pg_proc p
  where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
    and has_function_privilege('authenticated', p.oid, 'execute')
    and (p.prorettype = 'pg_catalog.trigger'::regtype
         or p.proname in ('record_audit_event', 'log_job_event', 'refresh_order_status',
                          'custom_access_token_hook', 'kyc_ceiling_breach',
                          'transacted_last_30_days', 'group_ceiling_breach'));
  call pg_temp.ok(n = 0, 'no internal helper or trigger function is callable by a signed-in user');

  set local role anon;
  call pg_temp.denied(
    $q$select public.transacted_last_30_days('99999999-0000-0000-0000-000000000001')$q$,
    'a signed-out caller cannot read anybody''s trading volume');
  call pg_temp.denied(
    $q$select public.record_audit_event('write_offs.update', 'write_offs', 'x')$q$,
    'a signed-out caller cannot forge an audit entry');
  reset role;

  call pg_temp.become('99999999-0000-0000-0000-000000000002');
  call pg_temp.denied(
    $q$select public.log_job_event(gen_random_uuid(), 'delivered', now(), null)$q$,
    'a signed-in user cannot append to a delivery''s history');
  call pg_temp.denied(
    $q$select public.kyc_ceiling_breach('99999999-0000-0000-0000-000000000001', 1)$q$,
    'nor ask about somebody else''s verification tier and limits');
  call pg_temp.ok(public.has_role('buyer'), 'the helpers the policies depend on still work');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== Profiles: a newcomer cannot verify themselves or take a number ==='

do $$
declare v_tier public.kyc_tier;
begin
  call pg_temp.become('99999999-0000-0000-0000-000000000004');
  call pg_temp.denied(
    $q$insert into public.profiles (id, mobile_number, kyc_tier, status)
       values ('99999999-0000-0000-0000-000000000004', '+639179990004', 'tier_2', 'active')$q$,
    'a new profile cannot be created already verified');
  call pg_temp.denied(
    $q$insert into public.profiles (id, mobile_number, status)
       values ('99999999-0000-0000-0000-000000000004', '+639179990004', 'active')$q$,
    'nor already active');
  call pg_temp.denied(
    $q$insert into public.profiles (id, mobile_number)
       values ('99999999-0000-0000-0000-000000000004', '+639170000000')$q$,
    'nor with a mobile number other than the one that signed in');

  insert into public.profiles (id, mobile_number)
  values ('99999999-0000-0000-0000-000000000004', '+639179990004');
  select kyc_tier into v_tier from public.profiles
   where id = '99999999-0000-0000-0000-000000000004';
  call pg_temp.ok(v_tier = 'tier_0', 'an honest sign-up works and starts unverified');

  call pg_temp.denied(
    $q$update public.profiles set mobile_number = '+639179990001'
        where id = '99999999-0000-0000-0000-000000000004'$q$,
    'a profile cannot be changed to carry another person''s number');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== Orders: a buyer cancels, and cannot edit ==='

do $$
declare
  v_l1 uuid; v_l2 uuid; v_order uuid; v_total numeric;
  v_status public.order_status; v_ls public.listing_status;
begin
  v_l1 := pg_temp.new_listing('99999999-0000-0000-0000-000000000001',
                              '99999999-1111-0000-0000-000000000001', 'cabbage', 100, 30);

  call pg_temp.become('99999999-0000-0000-0000-000000000003');
  v_order := public.place_order(array[v_l1], current_date + 3, 'Poblacion', 'Baguio', 'Benguet');

  -- Matches no row now that there is no update policy, rather than raising.
  update public.orders
     set total_price = 0.01, status = 'confirmed',
         confirmation_deadline = now() + interval '10 years'
   where id = v_order;
  select total_price, status into v_total, v_status from public.orders where id = v_order;
  call pg_temp.ok(v_total = 3000 and v_status = 'pending',
    'a buyer cannot rewrite the total or confirm their own order');
  reset role;

  call pg_temp.become('99999999-0000-0000-0000-000000000002');
  call pg_temp.denied(format($q$select public.cancel_order(%L)$q$, v_order),
    'another buyer cannot cancel it');
  reset role;

  call pg_temp.become('99999999-0000-0000-0000-000000000003');
  perform public.cancel_order(v_order);
  select status into v_status from public.orders where id = v_order;
  call pg_temp.ok(v_status = 'cancelled', 'the buyer can cancel their own pending order');
  reset role;
  select status into v_ls from public.produce_listings where id = v_l1;
  call pg_temp.ok(v_ls = 'active', 'and the listing goes back on offer');

  call pg_temp.become('99999999-0000-0000-0000-000000000003');
  call pg_temp.denied(format($q$select public.cancel_order(%L)$q$, v_order),
    'an order that is no longer pending cannot be cancelled again');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== Ceilings: pending orders count, and suspension stops trade ==='

do $$
declare v_l uuid; i int;
begin
  -- Tier 1 here allows 10,000 a transaction and 50,000 in 30 days. Five orders
  -- of 9,000 reach 45,000 with none of them confirmed yet.
  call pg_temp.become('99999999-0000-0000-0000-000000000002');
  for i in 1..5 loop
    reset role;
    v_l := pg_temp.new_listing('99999999-0000-0000-0000-000000000001',
                               '99999999-1111-0000-0000-000000000001', 'cabbage', 300, 30);
    call pg_temp.become('99999999-0000-0000-0000-000000000002');
    perform public.place_order(array[v_l], current_date + 3, 'Poblacion', 'Baguio', 'Benguet');
  end loop;
  reset role;

  v_l := pg_temp.new_listing('99999999-0000-0000-0000-000000000001',
                             '99999999-1111-0000-0000-000000000001', 'cabbage', 300, 30);
  call pg_temp.become('99999999-0000-0000-0000-000000000002');
  call pg_temp.denied(
    format($q$select public.place_order(array[%L]::uuid[], current_date + 3,
                                        'Poblacion', 'Baguio', 'Benguet')$q$, v_l),
    'a sixth unanswered order that would pass the 30-day ceiling is refused');
  reset role;

  call pg_temp.become('99999999-0000-0000-0000-000000000007');
  call pg_temp.denied(
    format($q$select public.place_order(array[%L]::uuid[], current_date + 3,
                                        'Poblacion', 'Baguio', 'Benguet')$q$, v_l),
    'a suspended account cannot place an order');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== Write-offs: requests from one person are taken one at a time ==='

do $$
begin
  -- Two sessions cannot be run inside one test transaction, so this asserts the
  -- lock is taken; the race itself was reproduced and re-run by hand.
  perform pg_temp.okf(
    (select pg_get_functiondef(p.oid) like '%pg_advisory_xact_lock%'
       from pg_catalog.pg_proc p
      where p.pronamespace = 'public'::regnamespace and p.proname = 'request_write_off'),
    'request_write_off serialises on the requester before reading their 24-hour total');
end $$;

\echo ''
\echo '=== KYC evidence: fixed once it is submitted ==='

do $$
declare v_sub uuid; n int; v_path text;
begin
  call pg_temp.become('99999999-0000-0000-0000-000000000006');
  insert into public.kyc_submissions (subject_id, requested_tier)
  values ('99999999-0000-0000-0000-000000000006', 'tier_2') returning id into v_sub;
  v_path := '99999999-0000-0000-0000-000000000006/' || v_sub::text || '/gov_id_front';

  insert into storage.objects (bucket_id, name) values ('kyc-documents', v_path);
  call pg_temp.ok(true, 'a document can be uploaded while the submission is a draft');
  call pg_temp.denied(
    $q$insert into storage.objects (bucket_id, name)
       values ('kyc-documents', '99999999-0000-0000-0000-000000000006/loose-file')$q$,
    'but not outside a submission of their own');
  reset role;

  update public.kyc_submissions set status = 'submitted', submitted_at = now() where id = v_sub;

  call pg_temp.become('99999999-0000-0000-0000-000000000006');
  delete from storage.objects where bucket_id = 'kyc-documents' and name = v_path;
  call pg_temp.denied(
    format($q$insert into storage.objects (bucket_id, name) values ('kyc-documents', %L)$q$,
           v_path || '-2'),
    'once submitted, no document can be added');
  reset role;
  select count(*) into n from storage.objects where bucket_id = 'kyc-documents' and name = v_path;
  call pg_temp.ok(n = 1, 'nor withdrawn: what the reviewer sees stays what is stored');
end $$;
reset role;

\echo ''
\echo '=== Uploads: limits enforced by the server, and paths that stay in their folder ==='

do $$
declare n int;
begin
  select count(*) into n from storage.buckets
   where file_size_limit = 5242880
     and allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp'];
  call pg_temp.ok(n = 4, 'all four buckets accept only images of at most 5 MB');

  insert into storage.objects (bucket_id, name) values
    ('provider-documents', '99999999-0000-0000-0000-000000000001/licence.jpg');

  call pg_temp.become('99999999-0000-0000-0000-000000000006');
  insert into public.logistics_providers (id, vehicle_type_code, plate_number, capacity_kg)
  values ('99999999-0000-0000-0000-000000000006', 'van', 'SEC 001', 500);
  call pg_temp.denied(
    $q$insert into public.provider_documents (provider_id, document_type, storage_path, expires_on)
       values ('99999999-0000-0000-0000-000000000006', 'drivers_licence',
               '99999999-0000-0000-0000-000000000006/../99999999-0000-0000-0000-000000000001/licence.jpg',
               current_date + 365)$q$,
    'a document path cannot climb into another person''s folder');
  call pg_temp.denied(
    $q$insert into public.provider_documents (provider_id, document_type, storage_path, expires_on)
       values ('99999999-0000-0000-0000-000000000006', 'drivers_licence',
               '99999999-0000-0000-0000-000000000006/never-uploaded.jpg', current_date + 365)$q$,
    'nor name a file that was never uploaded');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== Intake: nobody weighs in their own produce ==='

do $$
declare v_def text;
begin
  select pg_get_constraintdef(c.oid) into v_def
  from pg_catalog.pg_constraint c
  where c.conrelid = 'public.intakes'::regclass
    and c.conname = 'intakes_operator_is_not_the_farmer';
  call pg_temp.ok(v_def like '%operator_id <> farmer_id%',
    'an intake whose operator is also its farmer is rejected by the table itself');
end $$;

rollback;

\echo ''
\echo 'All security hardening tests passed.'
