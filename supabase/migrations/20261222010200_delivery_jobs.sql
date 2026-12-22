-- M5 / FR-18 to FR-20: delivery jobs, tracking, and proof of delivery.
--
-- A job is offered, taken, carried and proven. Each step is a function, each
-- step writes an event naming who did it and when, and the events are history.
-- Payment against proof (FR-26) is Vault work and is not here: this records the
-- amount promised and the proof it will one day be released against.

insert into public.platform_settings (key, value, description) values
  ('logistics_assignment_mode', 'first_come',
   'How delivery jobs reach providers (FR-18). "first_come": every eligible '
   'provider sees an open job and the first to accept takes it. "assigned": a '
   'job is visible only to the provider the trading desk offers it to.');

create or replace function public.setting_text(p_key text, p_default text)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select s.value from public.platform_settings s where s.key = p_key),
    p_default
  );
$$;

create type public.delivery_job_status as enum (
  'open',        -- waiting for a provider
  'assigned',    -- a provider has accepted
  'collected',   -- picked up from the site
  'in_transit',
  'delivered',   -- proof of delivery recorded
  'failed',      -- could not be completed; reason recorded
  'cancelled'    -- withdrawn before anyone accepted
);

create table public.delivery_jobs (
  id                     uuid primary key default gen_random_uuid(),

  -- Pickup is always a bagsakan.
  site_id                uuid not null references public.bagsakan_sites (id) on delete restrict,

  -- The order this carries, if any, and its buyer copied alongside so the
  -- buyer's read policy does not have to reach through order_lines.
  order_line_id          uuid references public.order_lines (id) on delete restrict,
  buyer_id               uuid references public.profiles (id) on delete restrict,

  destination_barangay   text not null,
  destination_city       text not null,
  destination_province   text not null,

  commodity_id           uuid not null references public.commodities (id),
  weight_kg              numeric(12, 3) not null,

  required_vehicle_type  text references public.vehicle_types (code),
  requires_refrigeration boolean not null default false,

  window_start           timestamptz not null,
  window_end             timestamptz not null,

  -- Shown before acceptance and fixed from the moment somebody accepts.
  payment_amount         numeric(12, 2) not null,
  currency               text not null default 'PHP',

  status                 public.delivery_job_status not null default 'open',

  -- Set when the desk offers the job to one provider; null means open to all
  -- eligible providers (in first-come mode) or to nobody yet (in assigned mode).
  offered_to             uuid references public.logistics_providers (id) on delete restrict,
  provider_id            uuid references public.logistics_providers (id) on delete restrict,
  accepted_at            timestamptz,

  failure_reason         text,

  created_by             uuid not null references auth.users (id),
  created_at             timestamptz not null default now(),
  updated_at             timestamptz not null default now(),

  constraint delivery_jobs_weight_positive check (weight_kg > 0),
  constraint delivery_jobs_payment_non_negative check (payment_amount >= 0),
  constraint delivery_jobs_window_ordered check (window_end > window_start),
  constraint delivery_jobs_buyer_with_order check ((order_line_id is null) = (buyer_id is null)),
  constraint delivery_jobs_provider_when_taken check (
    (status in ('open', 'cancelled')) = (provider_id is null)
  ),
  constraint delivery_jobs_failure_explained check (
    status <> 'failed' or length(btrim(coalesce(failure_reason, ''))) > 0
  )
);

create index delivery_jobs_site_idx     on public.delivery_jobs (site_id, window_start);
create index delivery_jobs_open_idx     on public.delivery_jobs (status) where status = 'open';
create index delivery_jobs_provider_idx on public.delivery_jobs (provider_id) where provider_id is not null;
create index delivery_jobs_buyer_idx    on public.delivery_jobs (buyer_id) where buyer_id is not null;
create index delivery_jobs_offered_idx  on public.delivery_jobs (offered_to) where offered_to is not null;

-- FR-18: a provider can decline without penalty. This remembers only that they
-- said no to this job, so it stops being shown to them. Nothing reads it to
-- score, rank or restrict a provider.
create table public.delivery_job_declines (
  job_id       uuid not null references public.delivery_jobs (id) on delete cascade,
  provider_id  uuid not null references public.logistics_providers (id) on delete cascade,
  declined_at  timestamptz not null default now(),
  primary key (job_id, provider_id)
);

-- FR-19: every transition, with its time and who made it.
create table public.delivery_job_events (
  id           bigint generated always as identity primary key,
  job_id       uuid not null references public.delivery_jobs (id) on delete restrict,
  status       public.delivery_job_status not null,
  -- When it happened, by the provider's device; and when the server heard.
  occurred_at  timestamptz not null,
  recorded_at  timestamptz not null default now(),
  actor_id     uuid references auth.users (id),
  note         text
);

create index delivery_job_events_job_idx on public.delivery_job_events (job_id, occurred_at);

create table public.delivery_job_locations (
  id           bigint generated always as identity primary key,
  job_id       uuid not null references public.delivery_jobs (id) on delete cascade,
  latitude     numeric(9, 6) not null,
  longitude    numeric(9, 6) not null,
  recorded_at  timestamptz not null default now(),

  constraint delivery_job_locations_latitude check (latitude between -90 and 90),
  constraint delivery_job_locations_longitude check (longitude between -180 and 180)
);

create index delivery_job_locations_job_idx
  on public.delivery_job_locations (job_id, recorded_at desc);

comment on table public.delivery_job_locations is
  'Where a provider was while carrying a job. Written only with their standing '
  'consent (logistics_providers.shares_location) and only between collection '
  'and delivery.';

create type public.proof_evidence_kind as enum ('signature', 'photo');

-- FR-20.
create table public.delivery_proofs (
  job_id            uuid primary key references public.delivery_jobs (id) on delete restrict,
  recipient_name    text not null,
  evidence_kind     public.proof_evidence_kind not null,
  evidence_path     text not null,
  -- When the handover happened, by the provider's device.
  captured_at       timestamptz not null,
  recorded_by       uuid not null references auth.users (id),
  client_reference  uuid not null,
  created_at        timestamptz not null default now(),

  -- FR-20: payment is released against *confirmed* proof.
  confirmed_by      uuid references auth.users (id),
  confirmed_at      timestamptz,

  constraint delivery_proofs_recipient_not_blank check (length(btrim(recipient_name)) > 0),
  constraint delivery_proofs_confirmation_attributed
    check ((confirmed_by is null) = (confirmed_at is null)),
  -- The provider does not confirm their own proof.
  constraint delivery_proofs_confirmed_by_another
    check (confirmed_by is null or confirmed_by <> recorded_by)
);

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

create or replace function public.log_job_event(
  p_job uuid, p_status public.delivery_job_status, p_occurred_at timestamptz, p_note text
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.delivery_job_events (job_id, status, occurred_at, actor_id, note)
  values (p_job, p_status, coalesce(p_occurred_at, now()), auth.uid(),
          nullif(btrim(coalesce(p_note, '')), ''));
$$;

-- Can this provider do this job at all? Vehicle, capacity, cold chain, area.
create or replace function public.provider_fits_job(p_provider uuid, p_job uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.delivery_jobs j
    join public.bagsakan_sites b on b.id = j.site_id
    join public.logistics_providers p on p.id = p_provider
    where j.id = p_job
      and (j.required_vehicle_type is null or j.required_vehicle_type = p.vehicle_type_code)
      and p.capacity_kg >= j.weight_kg
      and (not j.requires_refrigeration or p.is_refrigerated)
      and exists (
        select 1 from public.provider_service_areas a
        where a.provider_id = p.id and a.region_code = b.region_code
      )
  );
$$;

-- Is this open job on offer to the caller? The read policy and accept_job()
-- both ask this, so what a provider can see and what they can take never differ.
create or replace function public.job_on_offer_to_me(p_job uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.delivery_jobs j
    where j.id = p_job
      and j.status = 'open'
      and public.provider_is_eligible(auth.uid())
      and public.provider_fits_job(auth.uid(), j.id)
      and not exists (
        select 1 from public.delivery_job_declines d
        where d.job_id = j.id and d.provider_id = auth.uid()
      )
      and case
            when j.offered_to is not null then j.offered_to = auth.uid()
            else public.setting_text('logistics_assignment_mode', 'first_come') = 'first_come'
          end
  );
$$;

-- ---------------------------------------------------------------------------
-- Creating and offering jobs
-- ---------------------------------------------------------------------------

create or replace function public.create_delivery_job(
  p_site_id                uuid,
  p_order_line_id          uuid,
  p_destination_barangay   text,
  p_destination_city       text,
  p_destination_province   text,
  p_commodity_id           uuid,
  p_weight_kg              numeric,
  p_required_vehicle_type  text,
  p_requires_refrigeration boolean,
  p_window_start           timestamptz,
  p_window_end             timestamptz,
  p_payment_amount         numeric
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_line  record;
  v_buyer uuid;
  v_brgy  text := p_destination_barangay;
  v_city  text := p_destination_city;
  v_prov  text := p_destination_province;
  v_job   uuid;
begin
  if not (public.is_site_staff(p_site_id) or public.has_any_role('trading_desk', 'admin')) then
    raise exception 'only site staff or the trading desk may create a delivery job'
      using errcode = 'insufficient_privilege';
  end if;

  if p_order_line_id is not null then
    select ol.status, ol.buyer_id, o.delivery_barangay, o.delivery_city, o.delivery_province
      into v_line
    from public.order_lines ol
    join public.orders o on o.id = ol.order_id
    where ol.id = p_order_line_id;

    if not found or v_line.status <> 'confirmed' then
      raise exception 'that order is not confirmed' using errcode = 'check_violation';
    end if;

    -- The destination is the buyer's, as they gave it. Not retyped.
    v_buyer := v_line.buyer_id;
    v_brgy  := v_line.delivery_barangay;
    v_city  := v_line.delivery_city;
    v_prov  := v_line.delivery_province;
  end if;

  if length(btrim(coalesce(v_brgy, ''))) = 0 or length(btrim(coalesce(v_city, ''))) = 0
     or length(btrim(coalesce(v_prov, ''))) = 0 then
    raise exception 'a job needs a destination' using errcode = 'check_violation';
  end if;

  if p_window_end <= now() then
    raise exception 'the delivery window has already passed' using errcode = 'check_violation';
  end if;

  insert into public.delivery_jobs (
    site_id, order_line_id, buyer_id, destination_barangay, destination_city,
    destination_province, commodity_id, weight_kg, required_vehicle_type,
    requires_refrigeration, window_start, window_end, payment_amount, created_by
  )
  values (
    p_site_id, p_order_line_id, v_buyer, btrim(v_brgy), btrim(v_city), btrim(v_prov),
    p_commodity_id, p_weight_kg, nullif(p_required_vehicle_type, ''),
    coalesce(p_requires_refrigeration, false), p_window_start, p_window_end,
    p_payment_amount, auth.uid()
  )
  returning id into v_job;

  perform public.log_job_event(v_job, 'open', now(), null);
  return v_job;
end;
$$;

-- The desk offers an open job to one provider (the "assigned" half of FR-18).
-- The provider still has to accept: offering is not conscription.
create or replace function public.offer_job(p_job_id uuid, p_provider uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
begin
  select j.* into v_job from public.delivery_jobs j where j.id = p_job_id for update;

  if not found
     or not (public.is_site_staff(v_job.site_id) or public.has_any_role('trading_desk', 'admin')) then
    raise exception 'job not found' using errcode = 'insufficient_privilege';
  end if;
  if v_job.status <> 'open' then
    raise exception 'this job is no longer open' using errcode = 'check_violation';
  end if;

  if p_provider is not null then
    -- FR-17: documents verified before a job is assigned; lapsed stops jobs.
    if not public.provider_is_eligible(p_provider) then
      raise exception 'that provider is not verified, or has a document that has lapsed'
        using errcode = 'check_violation';
    end if;
    if not public.provider_fits_job(p_provider, p_job_id) then
      raise exception 'that provider''s vehicle, capacity or service area does not fit this job'
        using errcode = 'check_violation';
    end if;
  end if;

  update public.delivery_jobs set offered_to = p_provider where id = p_job_id;
end;
$$;

create or replace function public.cancel_job(p_job_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
begin
  select j.* into v_job from public.delivery_jobs j where j.id = p_job_id for update;

  if not found
     or not (public.is_site_staff(v_job.site_id) or public.has_any_role('trading_desk', 'admin')) then
    raise exception 'job not found' using errcode = 'insufficient_privilege';
  end if;
  -- Once a provider has accepted, they have planned their day around it.
  if v_job.status <> 'open' then
    raise exception 'only a job nobody has accepted can be cancelled'
      using errcode = 'check_violation';
  end if;
  if length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'say why the job is cancelled' using errcode = 'check_violation';
  end if;

  update public.delivery_jobs set status = 'cancelled', offered_to = null where id = p_job_id;
  perform public.log_job_event(p_job_id, 'cancelled', now(), p_reason);
end;
$$;

-- Who could take this job. The desk cannot read profiles, and does not need to:
-- to offer a job it needs a name, a vehicle and nothing else, and only for
-- providers who are eligible and fit.
create or replace function public.providers_for_job(p_job_id uuid)
returns table (
  provider_id       uuid,
  display_name      text,
  vehicle_type_code text,
  capacity_kg       numeric,
  is_refrigerated   boolean
)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_site uuid;
begin
  select j.site_id into v_site from public.delivery_jobs j where j.id = p_job_id;

  if not found
     or not (public.is_site_staff(v_site) or public.has_any_role('trading_desk', 'admin')) then
    raise exception 'job not found' using errcode = 'insufficient_privilege';
  end if;

  return query
    select p.id, pr.display_name, p.vehicle_type_code, p.capacity_kg, p.is_refrigerated
    from public.logistics_providers p
    join public.profiles pr on pr.id = p.id
    where public.provider_is_eligible(p.id)
      and public.provider_fits_job(p.id, p_job_id)
      and not exists (
        select 1 from public.delivery_job_declines d
        where d.job_id = p_job_id and d.provider_id = p.id
      )
    order by pr.display_name;
end;
$$;

-- ---------------------------------------------------------------------------
-- The provider's side
-- ---------------------------------------------------------------------------

create or replace function public.accept_job(p_job_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
begin
  -- The row lock is what makes first-come mean first: a second provider waits
  -- here, then finds the job no longer open.
  select j.* into v_job from public.delivery_jobs j where j.id = p_job_id for update;

  if not found then
    raise exception 'job not found' using errcode = 'insufficient_privilege';
  end if;
  if v_job.status <> 'open' then
    raise exception 'somebody else has already taken this job'
      using errcode = 'check_violation';
  end if;
  if not public.job_on_offer_to_me(p_job_id) then
    raise exception 'this job is not on offer to you' using errcode = 'insufficient_privilege';
  end if;

  update public.delivery_jobs
     set status = 'assigned', provider_id = auth.uid(), accepted_at = now()
   where id = p_job_id;

  perform public.log_job_event(p_job_id, 'assigned', now(), null);
end;
$$;

create or replace function public.decline_job(p_job_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.job_on_offer_to_me(p_job_id) then
    raise exception 'this job is not on offer to you' using errcode = 'insufficient_privilege';
  end if;

  insert into public.delivery_job_declines (job_id, provider_id)
  values (p_job_id, auth.uid())
  on conflict do nothing;

  -- If it had been offered to them alone, it goes back to the desk.
  update public.delivery_jobs set offered_to = null
   where id = p_job_id and offered_to = auth.uid();
end;
$$;

-- collected, in_transit, failed. Delivered is not reachable from here: it takes
-- proof. Returns 'duplicate' when the job is already there, so a status change
-- captured offline can be replayed safely.
create or replace function public.advance_job(
  p_job_id      uuid,
  p_status      public.delivery_job_status,
  p_occurred_at timestamptz default null,
  p_reason      text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
begin
  select j.* into v_job from public.delivery_jobs j where j.id = p_job_id for update;

  if not found or v_job.provider_id is distinct from auth.uid() then
    raise exception 'job not found' using errcode = 'insufficient_privilege';
  end if;

  if v_job.status = p_status then
    return 'duplicate';
  end if;

  if not (
    (p_status = 'collected'  and v_job.status = 'assigned') or
    (p_status = 'in_transit' and v_job.status = 'collected') or
    (p_status = 'failed'     and v_job.status in ('assigned', 'collected', 'in_transit'))
  ) then
    raise exception 'a job that is % cannot become %', v_job.status, p_status
      using errcode = 'check_violation';
  end if;

  if p_status = 'failed' and length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'a failed delivery needs a reason' using errcode = 'check_violation';
  end if;

  if p_occurred_at > now() + interval '10 minutes' then
    raise exception 'that time is in the future: check the device clock'
      using errcode = 'check_violation';
  end if;

  update public.delivery_jobs
     set status = p_status,
         failure_reason = case when p_status = 'failed' then btrim(p_reason) end
   where id = p_job_id;

  perform public.log_job_event(p_job_id, p_status, p_occurred_at, p_reason);
  return 'recorded';
end;
$$;

create or replace function public.record_job_location(
  p_job_id uuid, p_latitude numeric, p_longitude numeric
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not exists (
    select 1 from public.delivery_jobs j
    where j.id = p_job_id and j.provider_id = auth.uid()
      and j.status in ('collected', 'in_transit')
  ) then
    raise exception 'location is recorded only while you are carrying the job'
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (
    select 1 from public.logistics_providers p
    where p.id = auth.uid() and p.shares_location
  ) then
    raise exception 'you have not agreed to share your location'
      using errcode = 'insufficient_privilege';
  end if;

  insert into public.delivery_job_locations (job_id, latitude, longitude)
  values (p_job_id, p_latitude, p_longitude);
end;
$$;

-- ---------------------------------------------------------------------------
-- Proof of delivery (FR-20)
-- ---------------------------------------------------------------------------

create or replace function public.submit_delivery_proof(
  p_job_id           uuid,
  p_recipient_name   text,
  p_evidence_kind    public.proof_evidence_kind,
  p_evidence_path    text,
  p_captured_at      timestamptz,
  p_client_reference uuid
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job   record;
  v_proof record;
begin
  select j.* into v_job from public.delivery_jobs j where j.id = p_job_id for update;

  if not found or v_job.provider_id is distinct from auth.uid() then
    raise exception 'job not found' using errcode = 'insufficient_privilege';
  end if;

  -- Captured offline and sent twice: the same proof is the same proof.
  select p.* into v_proof from public.delivery_proofs p where p.job_id = p_job_id;
  if found then
    if v_proof.client_reference = p_client_reference then
      return 'duplicate';
    end if;
    raise exception 'proof of delivery has already been recorded for this job'
      using errcode = 'check_violation';
  end if;

  if v_job.status not in ('collected', 'in_transit') then
    raise exception 'a job that is % cannot be delivered', v_job.status
      using errcode = 'check_violation';
  end if;
  if length(btrim(coalesce(p_recipient_name, ''))) = 0 then
    raise exception 'record who received it' using errcode = 'check_violation';
  end if;
  if p_evidence_path is null or p_evidence_path not like p_job_id::text || '/%' then
    raise exception 'that file does not belong to this job' using errcode = 'check_violation';
  end if;
  if p_captured_at is null or p_captured_at > now() + interval '10 minutes' then
    raise exception 'that time is in the future: check the device clock'
      using errcode = 'check_violation';
  end if;
  if p_client_reference is null then
    raise exception 'proof needs a device reference' using errcode = 'check_violation';
  end if;

  insert into public.delivery_proofs
    (job_id, recipient_name, evidence_kind, evidence_path, captured_at, recorded_by,
     client_reference)
  values (p_job_id, btrim(p_recipient_name), p_evidence_kind, p_evidence_path,
          p_captured_at, auth.uid(), p_client_reference);

  update public.delivery_jobs set status = 'delivered' where id = p_job_id;
  perform public.log_job_event(p_job_id, 'delivered', p_captured_at, null);
  return 'recorded';
end;
$$;

-- The buyer (or, with no buyer, the desk) confirms the proof. This is the
-- "confirmed proof" FR-20 says payment is released against; the release itself
-- is FR-26 and waits on the Vault.
create or replace function public.confirm_delivery(p_job_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_job record;
begin
  select j.* into v_job from public.delivery_jobs j where j.id = p_job_id;

  if not found or not (
       v_job.buyer_id = auth.uid()
       or (v_job.buyer_id is null and public.has_any_role('trading_desk', 'admin'))
     ) then
    raise exception 'job not found' using errcode = 'insufficient_privilege';
  end if;

  update public.delivery_proofs
     set confirmed_by = auth.uid(), confirmed_at = now()
   where job_id = p_job_id and confirmed_at is null;

  if not found then
    raise exception 'there is no unconfirmed proof of delivery for this job'
      using errcode = 'check_violation';
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- History stays history
-- ---------------------------------------------------------------------------

create or replace function public.reject_delivery_history_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception '% is append-only (%)', tg_table_name, tg_op
    using errcode = 'insufficient_privilege';
end;
$$;

create trigger delivery_job_events_no_update
  before update or delete on public.delivery_job_events
  for each row execute function public.reject_delivery_history_mutation();

-- A proof may gain a confirmation, once. Nothing else about it changes.
create or replace function public.guard_delivery_proof()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'proof of delivery is never deleted' using errcode = 'insufficient_privilege';
  end if;
  if old.confirmed_at is not null
     or new.job_id is distinct from old.job_id
     or new.recipient_name is distinct from old.recipient_name
     or new.evidence_kind is distinct from old.evidence_kind
     or new.evidence_path is distinct from old.evidence_path
     or new.captured_at is distinct from old.captured_at
     or new.recorded_by is distinct from old.recorded_by
     or new.client_reference is distinct from old.client_reference then
    raise exception 'proof of delivery cannot be changed' using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;

create trigger delivery_proofs_guard
  before update or delete on public.delivery_proofs
  for each row execute function public.guard_delivery_proof();

-- The terms a provider accepted do not move under them.
create or replace function public.guard_delivery_job()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'a delivery job is never deleted: cancel it' using errcode = 'insufficient_privilege';
  end if;

  if old.status in ('delivered', 'failed', 'cancelled') then
    raise exception 'a job that is % cannot be changed', old.status
      using errcode = 'insufficient_privilege';
  end if;

  if old.status <> 'open' and (
       new.payment_amount is distinct from old.payment_amount
       or new.weight_kg is distinct from old.weight_kg
       or new.site_id is distinct from old.site_id
       or new.destination_barangay is distinct from old.destination_barangay
       or new.destination_city is distinct from old.destination_city
       or new.destination_province is distinct from old.destination_province
       or new.window_start is distinct from old.window_start
       or new.window_end is distinct from old.window_end
       or new.provider_id is distinct from old.provider_id) then
    raise exception 'the terms of a job cannot change once a provider has accepted it'
      using errcode = 'insufficient_privilege';
  end if;

  return new;
end;
$$;

create trigger delivery_jobs_guard
  before update or delete on public.delivery_jobs
  for each row execute function public.guard_delivery_job();

create trigger delivery_jobs_touch_updated_at
  before update on public.delivery_jobs
  for each row execute function public.touch_updated_at();

create trigger delivery_jobs_audit
  after insert or update on public.delivery_jobs
  for each row execute function public.audit_row_change();

create trigger delivery_proofs_audit
  after insert or update on public.delivery_proofs
  for each row execute function public.audit_row_change();

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------
--
-- Read-only for everyone; every write is a function above.

alter table public.delivery_jobs enable row level security;
alter table public.delivery_job_declines enable row level security;
alter table public.delivery_job_events enable row level security;
alter table public.delivery_job_locations enable row level security;
alter table public.delivery_proofs enable row level security;

-- A provider sees the jobs they hold, and open jobs on offer to them. An
-- accepted job is no longer open, so it leaves every other provider's view by
-- the same rule that put it there (FR-18).
create policy "provider reads own and offered jobs"
  on public.delivery_jobs for select to authenticated
  using (
    provider_id = (select auth.uid())
    or (status = 'open' and public.job_on_offer_to_me(id))
  );

create policy "buyer reads own deliveries"
  on public.delivery_jobs for select to authenticated
  using (buyer_id = (select auth.uid()));

create policy "site staff read their site's jobs"
  on public.delivery_jobs for select to authenticated
  using (public.is_site_staff(site_id));

create policy "trading desk, compliance and admin read jobs"
  on public.delivery_jobs for select to authenticated
  using (public.has_any_role('trading_desk', 'compliance', 'admin'));

-- Whoever may see a job may see its history. The subquery runs under the
-- caller's own rights, so it inherits the four policies above.
create policy "read events of visible jobs"
  on public.delivery_job_events for select to authenticated
  using (exists (select 1 from public.delivery_jobs j where j.id = delivery_job_events.job_id));

create policy "read proof of visible jobs"
  on public.delivery_proofs for select to authenticated
  using (exists (select 1 from public.delivery_jobs j where j.id = delivery_proofs.job_id));

-- Location is narrower than the job: the provider themselves, the buyer waiting
-- for it, and the desk. Not every operator at the site.
create policy "read locations of own deliveries"
  on public.delivery_job_locations for select to authenticated
  using (exists (
    select 1 from public.delivery_jobs j
    where j.id = delivery_job_locations.job_id
      and (j.provider_id = (select auth.uid()) or j.buyer_id = (select auth.uid())
           or public.has_any_role('trading_desk', 'admin'))
  ));

create policy "provider reads own declines"
  on public.delivery_job_declines for select to authenticated
  using (provider_id = (select auth.uid()));

revoke update, delete on public.delivery_job_events from anon, authenticated;

-- ---------------------------------------------------------------------------
-- Storage: signatures and photographs
-- ---------------------------------------------------------------------------
--
-- Paths are `{job_id}/{file}`.

insert into storage.buckets (id, name, public)
values ('delivery-proofs', 'delivery-proofs', false)
on conflict (id) do nothing;

create policy "provider uploads proof for a job they carry"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'delivery-proofs'
    and exists (
      select 1 from public.delivery_jobs j
      where j.id = public.try_uuid((storage.foldername(name))[1])
        and j.provider_id = (select auth.uid())
        and j.status in ('collected', 'in_transit')
    )
  );

-- Anybody who can see the job can see its proof: the same inheritance as above.
create policy "read proof images of visible jobs"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'delivery-proofs'
    and exists (
      select 1 from public.delivery_jobs j
      where j.id = public.try_uuid((storage.foldername(name))[1])
    )
  );
