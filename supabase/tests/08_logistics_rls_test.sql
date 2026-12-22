-- M5: delivery providers, jobs, tracking and proof of delivery (FR-17 to FR-20).

\set ON_ERROR_STOP on
\timing off
\pset pager off

begin;

insert into auth.users (id, phone) values
  ('dddddddd-0000-0000-0000-000000000001', '+639176660001'),  -- provider A: van, CAR
  ('dddddddd-0000-0000-0000-000000000002', '+639176660002'),  -- provider B: van, CAR
  ('dddddddd-0000-0000-0000-000000000003', '+639176660003'),  -- provider C: motorcycle
  ('dddddddd-0000-0000-0000-000000000004', '+639176660004'),  -- compliance
  ('dddddddd-0000-0000-0000-000000000005', '+639176660005'),  -- trading desk
  ('dddddddd-0000-0000-0000-000000000006', '+639176660006'),  -- buyer
  ('dddddddd-0000-0000-0000-000000000007', '+639176660007'),  -- another buyer
  ('dddddddd-0000-0000-0000-000000000008', '+639176660008'),  -- farmer
  ('dddddddd-0000-0000-0000-000000000009', '+639176660009'),  -- site operator
  ('dddddddd-0000-0000-0000-00000000000a', '+639176660010');  -- admin

insert into public.user_roles (user_id, role, granted_by) values
  ('dddddddd-0000-0000-0000-000000000004', 'compliance',        null),
  ('dddddddd-0000-0000-0000-000000000005', 'trading_desk',      null),
  ('dddddddd-0000-0000-0000-000000000006', 'buyer',             null),
  ('dddddddd-0000-0000-0000-000000000007', 'buyer',             null),
  ('dddddddd-0000-0000-0000-000000000008', 'farmer',            null),
  ('dddddddd-0000-0000-0000-000000000009', 'bagsakan_operator', null),
  ('dddddddd-0000-0000-0000-00000000000a', 'admin',             null);

insert into public.profiles (id, mobile_number, display_name, kyc_tier)
select id, phone, 'Person ' || right(id::text, 1), 'tier_2' from auth.users
 where id::text like 'dddddddd-%';

-- The files the providers' documents will point at. A document can only be
-- recorded for a file that is in storage.
insert into storage.objects (bucket_id, name)
select 'provider-documents', 'dddddddd-0000-0000-0000-00000000000' || n || '/' || f
from generate_series(1, 9) n, unnest(array['licence.jpg', 'or-cr.jpg', 'insurance.jpg']) f;

insert into public.farms (id, farmer_id, name, region_code, barangay, city_municipality, province)
values ('66666666-0000-0000-0000-000000000001', 'dddddddd-0000-0000-0000-000000000008',
        'Farm', 'PH-CAR', 'Betag', 'La Trinidad', 'Benguet');

insert into public.bagsakan_sites (id, name, region_code, barangay, city_municipality, province)
values ('77777777-0000-0000-0000-000000000001', 'M5 Test Post', 'PH-CAR', 'Poblacion',
        'La Trinidad', 'Benguet');

insert into public.site_staff (site_id, user_id, assigned_by)
values ('77777777-0000-0000-0000-000000000001', 'dddddddd-0000-0000-0000-000000000009',
        'dddddddd-0000-0000-0000-00000000000a');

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

-- A cabbage job from the test site, 200 kg, van, window tomorrow, PHP 1,500.
create or replace function pg_temp.new_job(p_line uuid default null, p_weight numeric default 200,
                                           p_vehicle text default 'van', p_cold boolean default false)
returns uuid language sql as $$
  select public.create_delivery_job(
    '77777777-0000-0000-0000-000000000001', p_line, 'Hangar', 'Baguio', 'Benguet',
    (select id from public.commodities where code = 'cabbage'), p_weight, p_vehicle, p_cold,
    now() + interval '1 day', now() + interval '1 day 4 hours', 1500);
$$;

\echo ''
\echo '=== FR-17: registration ==='

do $$
declare n int;
begin
  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  call pg_temp.denied(
    $q$insert into public.logistics_providers (id, vehicle_type_code, plate_number, capacity_kg, status)
       values ('dddddddd-0000-0000-0000-000000000001', 'van', 'ABC 1234', 800, 'verified')$q$,
    'a provider cannot register themselves as already verified');
  call pg_temp.denied(
    $q$insert into public.logistics_providers (id, vehicle_type_code, plate_number, capacity_kg)
       values ('dddddddd-0000-0000-0000-000000000002', 'van', 'ABC 1234', 800)$q$,
    'a provider cannot register somebody else');
  call pg_temp.denied(
    $q$insert into public.logistics_providers (id, vehicle_type_code, plate_number, capacity_kg)
       values ('dddddddd-0000-0000-0000-000000000001', 'van', 'ABC 1234', 0)$q$,
    'capacity must be more than zero');

  insert into public.logistics_providers (id, vehicle_type_code, plate_number, capacity_kg)
  values ('dddddddd-0000-0000-0000-000000000001', 'van', 'ABC 1234', 800);
  insert into public.provider_service_areas (provider_id, region_code)
  values ('dddddddd-0000-0000-0000-000000000001', 'PH-CAR');
  call pg_temp.ok(true, 'anybody signed in can register as a provider, pending');

  call pg_temp.denied(
    $q$update public.logistics_providers set status = 'verified'
        where id = 'dddddddd-0000-0000-0000-000000000001'$q$,
    'a provider cannot verify themselves by editing their record');

  call pg_temp.denied(
    $q$insert into public.provider_documents (provider_id, document_type, storage_path, expires_on, status, reviewed_by, reviewed_at)
       values ('dddddddd-0000-0000-0000-000000000001', 'drivers_licence',
               'dddddddd-0000-0000-0000-000000000001/licence.jpg', current_date + 365,
               'verified', 'dddddddd-0000-0000-0000-000000000001', now())$q$,
    'a provider cannot file a document as already verified');
  call pg_temp.denied(
    $q$insert into public.provider_documents (provider_id, document_type, storage_path, expires_on)
       values ('dddddddd-0000-0000-0000-000000000001', 'drivers_licence',
               'dddddddd-0000-0000-0000-000000000002/licence.jpg', current_date + 365)$q$,
    'a document cannot point at a file in somebody else''s folder');

  insert into public.provider_documents (id, provider_id, document_type, storage_path, expires_on) values
    ('88888888-0000-0000-0000-000000000001', 'dddddddd-0000-0000-0000-000000000001',
     'drivers_licence', 'dddddddd-0000-0000-0000-000000000001/licence.jpg', current_date + 365),
    ('88888888-0000-0000-0000-000000000002', 'dddddddd-0000-0000-0000-000000000001',
     'vehicle_registration', 'dddddddd-0000-0000-0000-000000000001/or-cr.jpg', current_date + 30);

  update public.provider_documents set expires_on = current_date + 9999
   where provider_id = 'dddddddd-0000-0000-0000-000000000001';
  reset role;
  perform pg_temp.okf((select count(*) = 0 from public.provider_documents
                        where expires_on = current_date + 9999),
                      'a provider cannot push back the expiry date on a filed document');

  -- B and C register too.
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  insert into public.logistics_providers (id, vehicle_type_code, plate_number, capacity_kg)
  values ('dddddddd-0000-0000-0000-000000000002', 'van', 'XYZ 5678', 1000);
  insert into public.provider_service_areas values ('dddddddd-0000-0000-0000-000000000002', 'PH-CAR');
  insert into public.provider_documents (provider_id, document_type, storage_path, expires_on) values
    ('dddddddd-0000-0000-0000-000000000002', 'drivers_licence',
     'dddddddd-0000-0000-0000-000000000002/licence.jpg', current_date + 365),
    ('dddddddd-0000-0000-0000-000000000002', 'vehicle_registration',
     'dddddddd-0000-0000-0000-000000000002/or-cr.jpg', current_date + 365);
  select count(*) into n from public.logistics_providers;
  call pg_temp.ok(n = 1, 'a provider sees only their own registration (got ' || n || ')');
  select count(*) into n from public.provider_documents;
  call pg_temp.ok(n = 2, 'and only their own documents (got ' || n || ')');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000003');
  insert into public.logistics_providers (id, vehicle_type_code, plate_number, capacity_kg)
  values ('dddddddd-0000-0000-0000-000000000003', 'motorcycle', 'MC 111', 60);
  insert into public.provider_service_areas values ('dddddddd-0000-0000-0000-000000000003', 'PH-CAR');
  insert into public.provider_documents (provider_id, document_type, storage_path, expires_on) values
    ('dddddddd-0000-0000-0000-000000000003', 'drivers_licence',
     'dddddddd-0000-0000-0000-000000000003/licence.jpg', current_date + 365),
    ('dddddddd-0000-0000-0000-000000000003', 'vehicle_registration',
     'dddddddd-0000-0000-0000-000000000003/or-cr.jpg', current_date + 365);
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000005');
  select count(*) into n from public.provider_documents;
  call pg_temp.ok(n = 0, 'the trading desk sees providers but not their documents');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== FR-17: documents are verified before the first job ==='

do $$
declare n int;
begin
  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  call pg_temp.denied(
    $q$select public.review_provider_document('88888888-0000-0000-0000-000000000001', true)$q$,
    'a provider cannot review a document');
  call pg_temp.denied(
    $q$select public.set_provider_status('dddddddd-0000-0000-0000-000000000001', 'verified')$q$,
    'a provider cannot verify a provider');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000004');
  call pg_temp.denied(
    $q$select public.set_provider_status('dddddddd-0000-0000-0000-000000000001', 'verified')$q$,
    'a provider cannot be verified while a required document is unverified');
  perform public.review_provider_document('88888888-0000-0000-0000-000000000001', true);
  call pg_temp.denied(
    $q$select public.review_provider_document('88888888-0000-0000-0000-000000000002', false, ' ')$q$,
    'rejecting a document must say why');
  perform public.review_provider_document('88888888-0000-0000-0000-000000000002', true);
  call pg_temp.denied(
    $q$select public.review_provider_document('88888888-0000-0000-0000-000000000002', false, 'changed my mind')$q$,
    'a document is reviewed once');
  perform public.set_provider_status('dddddddd-0000-0000-0000-000000000001', 'verified');

  -- B and C: approve everything.
  perform public.review_provider_document(d.id, true)
     from public.provider_documents d where d.status = 'submitted';
  perform public.set_provider_status('dddddddd-0000-0000-0000-000000000002', 'verified');
  perform public.set_provider_status('dddddddd-0000-0000-0000-000000000003', 'verified');
  reset role;

  call pg_temp.ok(public.provider_is_eligible('dddddddd-0000-0000-0000-000000000001'),
                  'a verified provider with verified, in-date documents is eligible');
  perform pg_temp.okf((select count(*) = 1 from public.user_roles
                        where user_id = 'dddddddd-0000-0000-0000-000000000001'
                          and role = 'logistics_provider' and revoked_at is null
                          and granted_by = 'dddddddd-0000-0000-0000-000000000004'),
                      'verification grants the provider role, attributed to the reviewer');

  -- Changing the vehicle sends a verified provider back to the queue.
  call pg_temp.become('dddddddd-0000-0000-0000-000000000003');
  update public.logistics_providers set capacity_kg = 5000
   where id = 'dddddddd-0000-0000-0000-000000000003';
  reset role;
  perform pg_temp.okf((select status = 'pending' from public.logistics_providers
                        where id = 'dddddddd-0000-0000-0000-000000000003'),
                      'changing the vehicle returns a verified provider to pending');
  call pg_temp.ok(not public.provider_is_eligible('dddddddd-0000-0000-0000-000000000003'),
                  'and they are not eligible until verified again');
  call pg_temp.become('dddddddd-0000-0000-0000-000000000003');
  update public.logistics_providers set capacity_kg = 60
   where id = 'dddddddd-0000-0000-0000-000000000003';
  reset role;
  call pg_temp.become('dddddddd-0000-0000-0000-000000000004');
  perform public.set_provider_status('dddddddd-0000-0000-0000-000000000003', 'verified');
  reset role;
end $$;
reset role;

\echo ''
\echo '=== FR-18: jobs — what a provider sees, and first come ==='

do $$
declare
  v_cabbage uuid := (select id from public.commodities where code = 'cabbage');
  v_listing uuid; v_order uuid; v_line uuid; v_job uuid; v_job2 uuid; v_cold uuid; n int;
  v_pay numeric;
begin
  -- A confirmed order to carry.
  insert into public.produce_listings
    (farmer_id, farm_id, commodity_id, quantity, unit_code, availability, asking_price, status)
  values ('dddddddd-0000-0000-0000-000000000008', '66666666-0000-0000-0000-000000000001',
          v_cabbage, 200, 'kg', 'available_now', 30, 'active')
  returning id into v_listing;
  call pg_temp.become('dddddddd-0000-0000-0000-000000000006');
  v_order := public.place_order(array[v_listing], current_date + 3, 'Session Road', 'Baguio', 'Benguet');
  reset role;
  select id into v_line from public.order_lines where order_id = v_order;
  call pg_temp.become('dddddddd-0000-0000-0000-000000000008');
  perform public.respond_to_order_line(v_line, true);
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  call pg_temp.denied($q$select pg_temp.new_job()$q$, 'a provider cannot create a job');
  reset role;
  call pg_temp.become('dddddddd-0000-0000-0000-000000000006');
  call pg_temp.denied($q$select pg_temp.new_job()$q$, 'a buyer cannot create a job');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000009');
  v_job := pg_temp.new_job(v_line);
  v_job2 := pg_temp.new_job();
  v_cold := pg_temp.new_job(null, 100, 'van', true);
  call pg_temp.denied(
    $q$insert into public.delivery_jobs (site_id, destination_barangay, destination_city,
          destination_province, commodity_id, weight_kg, window_start, window_end,
          payment_amount, created_by)
       values ('77777777-0000-0000-0000-000000000001', 'a', 'b', 'c',
               (select id from public.commodities where code = 'cabbage'), 1,
               now(), now() + interval '1 hour', 1, 'dddddddd-0000-0000-0000-000000000009')$q$,
    'a job cannot be inserted directly, around the function');
  reset role;
  insert into t values ('job', v_job), ('job2', v_job2), ('cold', v_cold), ('line', v_line);

  perform pg_temp.okf((select destination_barangay = 'Session Road'
                              and buyer_id = 'dddddddd-0000-0000-0000-000000000006'
                         from public.delivery_jobs where id = v_job),
                      'a job for an order takes its destination and buyer from the order');

  -- Visibility.
  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  select count(*) into n from public.delivery_jobs;
  call pg_temp.ok(n = 2, 'an eligible provider sees open jobs that fit their vehicle (got ' || n || ')');
  select payment_amount into v_pay from public.delivery_jobs where id = v_job;
  call pg_temp.ok(v_pay = 1500, 'the payment is visible before accepting');
  call pg_temp.denied(format($q$select public.accept_job(%L)$q$, v_cold),
    'a provider without refrigeration cannot take a cold-chain job');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000003');
  select count(*) into n from public.delivery_jobs;
  call pg_temp.ok(n = 0, 'a motorcycle is not shown 200 kg van jobs');
  call pg_temp.denied(format($q$select public.accept_job(%L)$q$, v_job),
    'and cannot accept one by guessing its id');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000008');
  select count(*) into n from public.delivery_jobs;
  call pg_temp.ok(n = 0, 'somebody who is not a provider sees no jobs');
  call pg_temp.denied(format($q$select public.accept_job(%L)$q$, v_job),
    'and cannot accept one');
  reset role;

  -- Decline without penalty.
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  perform public.decline_job(v_job2);
  select count(*) into n from public.delivery_jobs;
  call pg_temp.ok(n = 1, 'a declined job leaves that provider''s view (got ' || n || ')');
  reset role;
  call pg_temp.ok(public.provider_is_eligible('dddddddd-0000-0000-0000-000000000002'),
                  'declining changes nothing about the provider');

  -- First come.
  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  perform public.accept_job(v_job);
  reset role;
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  select count(*) into n from public.delivery_jobs;
  call pg_temp.ok(n = 0, 'an accepted job is removed from other providers'' views');
  call pg_temp.denied(format($q$select public.accept_job(%L)$q$, v_job),
    'the second provider to accept is refused');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000009');
  call pg_temp.denied(format($q$select public.cancel_job(%L, 'changed plans')$q$, v_job),
    'a job cannot be cancelled once a provider has accepted it');
  reset role;
  call pg_temp.denied(
    format($q$update public.delivery_jobs set payment_amount = 1 where id = %L$q$, v_job),
    'the payment cannot be changed after acceptance, by any path');
end $$;
reset role;

\echo ''
\echo '=== FR-18: assigned mode, and FR-17 lapsed documents ==='

do $$
declare n int; v_job uuid;
begin
  update public.platform_settings set value = 'assigned' where key = 'logistics_assignment_mode';

  call pg_temp.become('dddddddd-0000-0000-0000-000000000009');
  v_job := pg_temp.new_job();
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  select count(*) into n from public.delivery_jobs where status = 'open';
  call pg_temp.ok(n = 0, 'in assigned mode an open job is shown to nobody until it is offered');
  call pg_temp.denied(format($q$select public.accept_job(%L)$q$, v_job),
    'and cannot be taken unoffered');
  call pg_temp.denied(
    format($q$select public.offer_job(%L, 'dddddddd-0000-0000-0000-000000000001')$q$, v_job),
    'a provider cannot offer a job to themselves');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  call pg_temp.denied(format($q$select * from public.providers_for_job(%L)$q$, v_job),
    'a provider cannot list the other providers who could take a job');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000005');
  select count(*) into n from public.providers_for_job(v_job);
  call pg_temp.ok(n = 2, 'the desk is shown exactly the providers who are eligible and fit (got ' || n || ')');
  select count(*) into n from public.profiles where id::text like 'dddddddd-%1';
  call pg_temp.ok(n = 0, 'without being able to read their profiles');
  call pg_temp.denied(
    format($q$select public.offer_job(%L, 'dddddddd-0000-0000-0000-000000000003')$q$, v_job),
    'a job cannot be offered to a provider whose vehicle does not fit');
  perform public.offer_job(v_job, 'dddddddd-0000-0000-0000-000000000002');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  select count(*) into n from public.delivery_jobs where status = 'open';
  call pg_temp.ok(n = 0, 'a job offered to one provider is not shown to another');
  reset role;

  -- The offered provider's registration lapses before they answer.
  update public.provider_documents set expires_on = current_date - 1
   where provider_id = 'dddddddd-0000-0000-0000-000000000002'
     and document_type = 'vehicle_registration';
  call pg_temp.ok(not public.provider_is_eligible('dddddddd-0000-0000-0000-000000000002'),
                  'a provider with a lapsed document is no longer eligible, with nobody acting');
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  select count(*) into n from public.delivery_jobs where status = 'open';
  call pg_temp.ok(n = 0, 'and stops seeing jobs');
  call pg_temp.denied(format($q$select public.accept_job(%L)$q$, v_job),
    'and cannot accept even a job already offered to them');
  reset role;
  call pg_temp.become('dddddddd-0000-0000-0000-000000000005');
  call pg_temp.denied(
    format($q$select public.offer_job(%L, 'dddddddd-0000-0000-0000-000000000002')$q$, v_job),
    'and cannot be offered another');
  reset role;

  update public.provider_documents set expires_on = current_date + 365
   where provider_id = 'dddddddd-0000-0000-0000-000000000002';
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  perform public.accept_job(v_job);
  reset role;
  perform pg_temp.okf((select status = 'assigned' and provider_id = 'dddddddd-0000-0000-0000-000000000002'
                         from public.delivery_jobs where id = v_job),
                      'the offered provider accepts once their papers are in order');
  insert into t values ('job_b', v_job);

  update public.platform_settings set value = 'first_come' where key = 'logistics_assignment_mode';
end $$;
reset role;

\echo ''
\echo '=== FR-19: tracking ==='

do $$
declare n int; r text; v_job uuid := pg_temp.g('job');
begin
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  call pg_temp.denied(format($q$select public.advance_job(%L, 'collected')$q$, v_job),
    'a provider cannot move somebody else''s job');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  call pg_temp.denied(format($q$select public.advance_job(%L, 'in_transit')$q$, v_job),
    'a job cannot skip collection');
  call pg_temp.denied(format($q$select public.advance_job(%L, 'delivered')$q$, v_job),
    'a job cannot be marked delivered without proof');
  call pg_temp.denied(format($q$select public.advance_job(%L, 'failed')$q$, v_job),
    'a failed delivery needs a reason');
  call pg_temp.denied(
    format($q$select public.record_job_location(%L, 16.41, 120.59)$q$, v_job),
    'location is not recorded before collection');

  r := public.advance_job(v_job, 'collected', now() - interval '5 minutes');
  r := public.advance_job(v_job, 'collected', now() - interval '5 minutes');
  call pg_temp.ok(r = 'duplicate', 'a status change replayed from offline is recognised');

  call pg_temp.denied(
    format($q$select public.record_job_location(%L, 16.41, 120.59)$q$, v_job),
    'location is not recorded without the provider''s consent');
  update public.logistics_providers set shares_location = true
   where id = 'dddddddd-0000-0000-0000-000000000001';
  perform public.record_job_location(v_job, 16.41, 120.59);
  perform public.advance_job(v_job, 'in_transit');
  call pg_temp.denied(
    format($q$insert into public.delivery_job_events (job_id, status, occurred_at)
              values (%L, 'delivered', now())$q$, v_job),
    'a provider cannot write a tracking event directly');
  reset role;

  select count(*) into n from public.delivery_job_events where job_id = v_job;
  call pg_temp.ok(n = 4, 'each transition is recorded once (open, assigned, collected, in transit; got ' || n || ')');
  perform pg_temp.okf((select bool_and(actor_id is not null) from public.delivery_job_events
                        where job_id = v_job),
                      'every transition names who made it');
  perform pg_temp.okf((select occurred_at < recorded_at from public.delivery_job_events
                        where job_id = v_job and status = 'collected'),
                      'the device''s time and the server''s time are kept separately');
  call pg_temp.denied(
    format($q$update public.delivery_job_events set note = 'x' where job_id = %L$q$, v_job),
    'tracking history cannot be edited');

  -- The buyer.
  call pg_temp.become('dddddddd-0000-0000-0000-000000000006');
  select count(*) into n from public.delivery_jobs;
  call pg_temp.ok(n = 1, 'a buyer sees their own delivery, and only that (got ' || n || ')');
  select count(*) into n from public.delivery_job_events;
  call pg_temp.ok(n = 4, 'with its status history');
  select count(*) into n from public.delivery_job_locations;
  call pg_temp.ok(n = 1, 'and where it is, since the provider agreed to share');
  select count(*) into n from public.logistics_providers;
  call pg_temp.ok(n = 0, 'but not the provider''s registration');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000007');
  select count(*) into n from public.delivery_jobs;
  call pg_temp.ok(n = 0, 'another buyer sees nothing');
  select count(*) into n from public.delivery_job_locations;
  call pg_temp.ok(n = 0, 'including no locations');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000009');
  select count(*) into n from public.delivery_job_locations;
  call pg_temp.ok(n = 0, 'site operators see the job but not the provider''s location');
  reset role;

  -- Failure, on provider B's job.
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  perform public.advance_job(pg_temp.g('job_b'), 'failed', now(), 'Road closed by landslide at Km 5.');
  call pg_temp.denied(
    format($q$select public.advance_job(%L, 'collected')$q$, pg_temp.g('job_b')),
    'a failed job goes no further');
  reset role;
  perform pg_temp.okf((select failure_reason like 'Road closed%' from public.delivery_jobs
                        where id = pg_temp.g('job_b')),
                      'the reason for a failed delivery is recorded');
end $$;
reset role;

\echo ''
\echo '=== FR-20: proof of delivery ==='

do $$
declare
  n int; r text; v_job uuid := pg_temp.g('job'); v_ref uuid := gen_random_uuid();
  v_path text := pg_temp.g('job')::text || '/signature.png';
begin
  call pg_temp.become('dddddddd-0000-0000-0000-000000000002');
  call pg_temp.denied(
    format($q$insert into storage.objects (bucket_id, name) values ('delivery-proofs', %L)$q$, v_path),
    'a provider cannot upload proof for a job they are not carrying');
  call pg_temp.denied(
    format($q$select public.submit_delivery_proof(%L, 'Somebody', 'signature', %L, now(), gen_random_uuid())$q$,
           v_job, v_path),
    'nor record proof for it');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000001');
  insert into storage.objects (bucket_id, name) values ('delivery-proofs', v_path);
  call pg_temp.denied(
    format($q$select public.submit_delivery_proof(%L, '  ', 'signature', %L, now(), gen_random_uuid())$q$,
           v_job, v_path),
    'proof needs the recipient''s name');
  call pg_temp.denied(
    format($q$select public.submit_delivery_proof(%L, 'Ana Reyes', 'signature', %L, now(), gen_random_uuid())$q$,
           v_job, pg_temp.g('job2')::text || '/signature.png'),
    'proof cannot point at another job''s file');

  r := public.submit_delivery_proof(v_job, 'Ana Reyes', 'signature', v_path,
                                    now() - interval '2 minutes', v_ref);
  call pg_temp.ok(r = 'recorded', 'the provider records proof: recipient, signature, time');
  r := public.submit_delivery_proof(v_job, 'Ana Reyes', 'signature', v_path,
                                    now() - interval '2 minutes', v_ref);
  call pg_temp.ok(r = 'duplicate', 'proof captured offline and sent twice is recognised');
  call pg_temp.denied(
    format($q$select public.submit_delivery_proof(%L, 'Somebody Else', 'signature', %L, now(), gen_random_uuid())$q$,
           v_job, v_path),
    'a second, different proof for the same job is refused');
  call pg_temp.denied(format($q$select public.confirm_delivery(%L)$q$, v_job),
    'the provider cannot confirm their own proof');
  reset role;

  perform pg_temp.okf((select status = 'delivered' from public.delivery_jobs where id = v_job),
                      'recording proof is what marks the job delivered');
  call pg_temp.denied(
    format($q$update public.delivery_proofs set recipient_name = 'Edited' where job_id = %L$q$, v_job),
    'proof cannot be edited by any path');
  call pg_temp.denied(
    format($q$delete from public.delivery_proofs where job_id = %L$q$, v_job),
    'or deleted');

  call pg_temp.become('dddddddd-0000-0000-0000-000000000007');
  call pg_temp.denied(format($q$select public.confirm_delivery(%L)$q$, v_job),
    'another buyer cannot confirm the delivery');
  select count(*) into n from storage.objects where bucket_id = 'delivery-proofs';
  call pg_temp.ok(n = 0, 'or see the signature');
  reset role;

  call pg_temp.become('dddddddd-0000-0000-0000-000000000006');
  select count(*) into n from storage.objects where bucket_id = 'delivery-proofs';
  call pg_temp.ok(n = 1, 'the buyer can see the proof for their delivery');
  perform public.confirm_delivery(v_job);
  call pg_temp.denied(format($q$select public.confirm_delivery(%L)$q$, v_job),
    'a delivery is confirmed once');
  reset role;

  perform pg_temp.okf((select confirmed_by = 'dddddddd-0000-0000-0000-000000000006'
                         from public.delivery_proofs where job_id = v_job),
                      'the confirmation is attributed to the buyer');
  call pg_temp.denied(
    format($q$update public.delivery_jobs set status = 'open' where id = %L$q$, v_job),
    'a delivered job cannot be reopened');

  select count(*) into n from public.audit_log
   where entity_table in ('logistics_providers', 'provider_documents', 'delivery_jobs', 'delivery_proofs');
  call pg_temp.ok(n > 15, 'provider, job and proof changes are in the audit trail (' || n || ' rows)');
end $$;
reset role;

rollback;

\echo ''
\echo 'All logistics tests passed.'
