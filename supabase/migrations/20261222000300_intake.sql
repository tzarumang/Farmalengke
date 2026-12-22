-- M3 / FR-13, FR-14: intake at the bagsakan, and the farmer's agreement to it.
--
-- An intake is the basis for what a farmer is paid (PRD section 9: retained ten
-- years). So it is written once, by a function that checks who is writing it and
-- where; it is answered once, by the farmer it names; and after that nothing
-- changes it. A wrong assessment is voided and recorded again, never corrected
-- in place.

create type public.intake_match_kind as enum (
  'listing',     -- the farmer listed this lot beforehand
  'order_line',  -- a buyer ordered it and the farmer confirmed
  'walk_in'      -- arrived unannounced
  -- FR-13 also names contracts. Forward contracts (FR-10) arrive at M7; the
  -- value is added with them rather than left here pointing at nothing.
);

create type public.intake_status as enum (
  'recorded',  -- assessed by the operator, awaiting the farmer
  'agreed',    -- the farmer accepted the weight and grade
  'disputed',  -- the farmer disagreed; nothing is taken into stock
  'voided'     -- withdrawn by the site, with a reason
);

create table public.intakes (
  id                     uuid primary key default gen_random_uuid(),

  site_id                uuid not null references public.bagsakan_sites (id) on delete restrict,
  farmer_id              uuid not null references public.profiles (id) on delete restrict,
  -- The farmer's name as registered on the day, copied so the site can show who
  -- a record is for without operators being able to read profiles.
  farmer_name            text,
  -- Taken from the session by record_intake(), never from its arguments.
  operator_id            uuid not null references public.profiles (id) on delete restrict,

  commodity_id           uuid not null references public.commodities (id),

  match_kind             public.intake_match_kind not null,
  listing_id             uuid references public.produce_listings (id) on delete restrict,
  order_line_id          uuid references public.order_lines (id) on delete restrict,

  gross_weight_kg        numeric(12, 3) not null,
  tare_weight_kg         numeric(12, 3) not null default 0,
  net_weight_kg          numeric(12, 3)
    generated always as (gross_weight_kg - tare_weight_kg) stored,

  -- The standard is referenced and its name copied: the reference says which
  -- one, the copy says what it was called on the day.
  grading_standard_id    uuid not null references public.grading_standards (id) on delete restrict,
  grading_standard_name  text not null,
  grade                  text not null,

  -- When the produce arrived, by the clock of the device that recorded it. An
  -- intake captured offline may reach the server hours later, so this and
  -- created_at are different facts and both are kept.
  arrived_at             timestamptz not null,

  photo_path             text,

  status                 public.intake_status not null default 'recorded',
  farmer_responded_at    timestamptz,
  farmer_note            text,
  receipt_no             text,

  voided_by              uuid references auth.users (id),
  voided_at              timestamptz,
  void_reason            text,

  -- Chosen by the device before it has a connection. The same record arriving
  -- twice is then recognisably the same record.
  client_reference       uuid not null,

  created_at             timestamptz not null default now(),

  constraint intakes_gross_positive check (gross_weight_kg > 0),
  constraint intakes_tare_non_negative check (tare_weight_kg >= 0),
  constraint intakes_net_positive check (gross_weight_kg > tare_weight_kg),

  constraint intakes_match_consistent check (
    (match_kind = 'listing'    and listing_id is not null and order_line_id is null) or
    (match_kind = 'order_line' and order_line_id is not null and listing_id is null) or
    (match_kind = 'walk_in'    and listing_id is null and order_line_id is null)
  ),

  constraint intakes_response_recorded check (
    (status in ('agreed', 'disputed')) = (farmer_responded_at is not null)
    or status = 'voided'
  ),
  constraint intakes_receipt_on_agreement check (
    (status = 'agreed') = (receipt_no is not null) or status = 'voided'
  ),
  -- FR-14: a photograph of the lot is stored against the record. Agreement
  -- without one is refused.
  constraint intakes_agreed_has_photo check (status <> 'agreed' or photo_path is not null),
  constraint intakes_void_attributed check (
    (status = 'voided') = (voided_by is not null and voided_at is not null
                           and length(btrim(coalesce(void_reason, ''))) > 0)
  )
);

create index intakes_site_idx       on public.intakes (site_id, arrived_at desc);
create index intakes_farmer_idx     on public.intakes (farmer_id);
create index intakes_operator_idx   on public.intakes (operator_id);
create index intakes_listing_idx    on public.intakes (listing_id) where listing_id is not null;
create index intakes_order_line_idx on public.intakes (order_line_id) where order_line_id is not null;

create unique index intakes_client_reference_unique
  on public.intakes (operator_id, client_reference);

create unique index intakes_receipt_no_unique
  on public.intakes (receipt_no) where receipt_no is not null;

comment on table public.intakes is
  'Produce received at a bagsakan. Written and answered only through functions; '
  'immutable once agreed or voided.';

-- ---------------------------------------------------------------------------
-- Sync conflicts
-- ---------------------------------------------------------------------------
--
-- FR-13: intake captured offline syncs on reconnection "with conflicts surfaced
-- for human resolution, never silently merged". So a submission that collides
-- with something already on record is neither applied nor dropped: it is kept
-- here, whole, until a person decides.

create type public.intake_conflict_kind as enum (
  'reference_reused',   -- same device reference, different contents
  'already_received'    -- the listing or order line already has a live intake
);

create type public.intake_conflict_resolution as enum (
  'discarded',            -- the submission was a mistake or a duplicate
  'recorded_separately'   -- it was a real, separate lot; recorded as a walk-in
);

create table public.intake_sync_conflicts (
  id                  uuid primary key default gen_random_uuid(),
  site_id             uuid not null references public.bagsakan_sites (id) on delete restrict,
  operator_id         uuid not null references public.profiles (id) on delete restrict,
  client_reference    uuid not null,
  kind                public.intake_conflict_kind not null,
  existing_intake_id  uuid not null references public.intakes (id) on delete restrict,
  -- Exactly what the device sent.
  submitted           jsonb not null,
  detected_at         timestamptz not null default now(),

  resolution          public.intake_conflict_resolution,
  resolved_by         uuid references auth.users (id),
  resolved_at         timestamptz,
  resolution_note     text,
  resulting_intake_id uuid references public.intakes (id) on delete restrict,

  constraint intake_conflicts_resolution_attributed check (
    (resolution is null) = (resolved_by is null) and
    (resolution is null) = (resolved_at is null) and
    (resolution is null or length(btrim(coalesce(resolution_note, ''))) > 0)
  )
);

-- A device retrying the same queued record must not pile up a conflict per try.
create unique index intake_conflicts_open_unique
  on public.intake_sync_conflicts (operator_id, client_reference, kind)
  where resolution is null;

create index intake_conflicts_site_idx on public.intake_sync_conflicts (site_id)
  where resolution is null;

-- ---------------------------------------------------------------------------
-- Helpers
-- ---------------------------------------------------------------------------

-- A storage path segment is arbitrary text. A bare cast would raise inside a
-- policy and take the whole query down with it.
create or replace function public.try_uuid(p_text text)
returns uuid
language plpgsql
immutable
set search_path = ''
as $$
begin
  return p_text::uuid;
exception when others then
  return null;
end;
$$;

-- True when the caller is an operator with a live assignment at any site.
create or replace function public.is_any_site_staff()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.has_role('bagsakan_operator')
     and exists (
       select 1 from public.site_staff s
       join public.bagsakan_sites b on b.id = s.site_id
       where s.user_id = auth.uid() and s.removed_at is null and b.is_active
     );
$$;

-- ---------------------------------------------------------------------------
-- Finding the farmer at the gate
-- ---------------------------------------------------------------------------
--
-- An operator cannot read profiles, and should not: the trading posts have no
-- business browsing who farms where. But the farmer standing in front of them
-- has to be identified, and FR-1 makes the mobile number the identity. So an
-- operator may ask one exact question — whose number is this? — and gets back a
-- name and nothing else. Every asking is logged.
create or replace function public.find_farmer_by_mobile(p_mobile text)
returns table (id uuid, display_name text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_found uuid;
begin
  if not (public.is_any_site_staff() or public.has_role('admin')) then
    raise exception 'only a bagsakan operator may look up a farmer'
      using errcode = 'insufficient_privilege';
  end if;

  select p.id into v_found
  from public.profiles p
  where p.mobile_number = p_mobile
    and exists (
      select 1 from public.user_roles ur
      where ur.user_id = p.id and ur.revoked_at is null
        and ur.role in ('farmer', 'coop_officer')
    );

  -- The number itself is not written to the trail: an append-only table is the
  -- wrong place for a list of phone numbers somebody typed.
  perform public.record_audit_event(
    p_action       => 'profiles.lookup_by_mobile',
    p_entity_table => 'profiles',
    p_entity_id    => v_found::text,
    p_context      => jsonb_build_object('found', v_found is not null)
  );

  return query
    select p.id, p.display_name from public.profiles p where p.id = v_found;
end;
$$;

-- What this farmer is expected to bring, so the operator can attribute the lot.
create or replace function public.intake_candidates(p_farmer_id uuid)
returns table (
  match_kind    public.intake_match_kind,
  match_id      uuid,
  commodity_id  uuid,
  quantity_kg   numeric,
  claimed_grade text
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (public.is_any_site_staff() or public.has_role('admin')) then
    raise exception 'only a bagsakan operator may list expected deliveries'
      using errcode = 'insufficient_privilege';
  end if;

  return query
    select 'order_line'::public.intake_match_kind, ol.id, l.commodity_id,
           ol.quantity_kg, l.claimed_grade
    from public.order_lines ol
    join public.produce_listings l on l.id = ol.listing_id
    where ol.farmer_id = p_farmer_id
      and ol.status = 'confirmed'
      and not exists (
        select 1 from public.intakes i
        where i.order_line_id = ol.id and i.status <> 'voided'
      )
    union all
    select 'listing'::public.intake_match_kind, l.id, l.commodity_id,
           l.quantity_kg, l.claimed_grade
    from public.produce_listings l
    where l.farmer_id = p_farmer_id
      and l.status = 'active'
      and not exists (
        select 1 from public.intakes i
        where i.listing_id = l.id and i.status <> 'voided'
      );
end;
$$;

-- ---------------------------------------------------------------------------
-- Recording an intake
-- ---------------------------------------------------------------------------

create or replace function public.record_intake(
  p_site_id             uuid,
  p_farmer_id           uuid,
  p_commodity_id        uuid,
  p_match_kind          public.intake_match_kind,
  p_listing_id          uuid,
  p_order_line_id       uuid,
  p_gross_weight_kg     numeric,
  p_tare_weight_kg      numeric,
  p_grading_standard_id uuid,
  p_grade               text,
  p_arrived_at          timestamptz,
  p_client_reference    uuid
)
returns jsonb
language plpgsql
-- SECURITY DEFINER: intakes carries no write policy, so this is the only way in
-- and owns the checks it bypasses — who is recording, at which site, for whom.
security definer
set search_path = ''
as $$
declare
  v_operator  uuid := auth.uid();
  v_submitted jsonb;
  v_existing  record;
  v_standard  record;
  v_listing   record;
  v_line      record;
  v_conflict  uuid;
  v_intake    uuid;
  v_tare      numeric := coalesce(p_tare_weight_kg, 0);
  v_name      text;
begin
  if v_operator is null then
    raise exception 'not signed in' using errcode = 'insufficient_privilege';
  end if;

  if not public.is_site_staff(p_site_id) then
    raise exception 'you are not assigned to this site'
      using errcode = 'insufficient_privilege';
  end if;

  if not exists (select 1 from public.bagsakan_sites b where b.id = p_site_id and b.is_active) then
    raise exception 'this site is not operating' using errcode = 'check_violation';
  end if;

  if p_client_reference is null then
    raise exception 'an intake needs a device reference' using errcode = 'check_violation';
  end if;

  v_submitted := jsonb_build_object(
    'site_id', p_site_id, 'farmer_id', p_farmer_id, 'commodity_id', p_commodity_id,
    'match_kind', p_match_kind, 'listing_id', p_listing_id,
    'order_line_id', p_order_line_id,
    'gross_weight_kg', p_gross_weight_kg, 'tare_weight_kg', v_tare,
    'grading_standard_id', p_grading_standard_id, 'grade', p_grade,
    'arrived_at', p_arrived_at
  );

  -- The same device reference again. Identical contents are a retry and change
  -- nothing; different contents are two records claiming to be one, which is a
  -- person's call to untangle.
  select i.* into v_existing
  from public.intakes i
  where i.operator_id = v_operator and i.client_reference = p_client_reference;

  if found then
    if v_existing.site_id = p_site_id
       and v_existing.farmer_id = p_farmer_id
       and v_existing.commodity_id = p_commodity_id
       and v_existing.match_kind = p_match_kind
       and v_existing.listing_id is not distinct from p_listing_id
       and v_existing.order_line_id is not distinct from p_order_line_id
       and v_existing.gross_weight_kg = p_gross_weight_kg
       and v_existing.tare_weight_kg = v_tare
       and v_existing.grading_standard_id = p_grading_standard_id
       and v_existing.grade = p_grade
       and v_existing.arrived_at = p_arrived_at
    then
      return jsonb_build_object('outcome', 'duplicate', 'intake_id', v_existing.id);
    end if;

    insert into public.intake_sync_conflicts
      (site_id, operator_id, client_reference, kind, existing_intake_id, submitted)
    values (p_site_id, v_operator, p_client_reference, 'reference_reused',
            v_existing.id, v_submitted)
    on conflict (operator_id, client_reference, kind) where resolution is null
      do nothing
    returning id into v_conflict;

    if v_conflict is null then
      select c.id into v_conflict from public.intake_sync_conflicts c
      where c.operator_id = v_operator and c.client_reference = p_client_reference
        and c.kind = 'reference_reused' and c.resolution is null;
    end if;

    return jsonb_build_object('outcome', 'conflict', 'conflict_id', v_conflict,
                              'kind', 'reference_reused');
  end if;

  -- The farmer.
  if not exists (
    select 1 from public.user_roles ur
    where ur.user_id = p_farmer_id and ur.revoked_at is null
      and ur.role in ('farmer', 'coop_officer')
  ) or not exists (select 1 from public.profiles p where p.id = p_farmer_id) then
    raise exception 'that person is not registered as a farmer'
      using errcode = 'check_violation';
  end if;

  -- The assessment.
  select g.* into v_standard
  from public.grading_standards g
  where g.id = p_grading_standard_id;

  if not found or not v_standard.is_active then
    raise exception 'that grading standard is not in use' using errcode = 'check_violation';
  end if;
  if v_standard.commodity_id <> p_commodity_id then
    raise exception 'that grading standard is for a different commodity'
      using errcode = 'check_violation';
  end if;
  if not (p_grade = any (v_standard.grades)) then
    raise exception 'grade "%" is not part of the standard "%"', p_grade, v_standard.name
      using errcode = 'check_violation';
  end if;

  if p_gross_weight_kg is null or p_gross_weight_kg <= 0 or v_tare < 0
     or p_gross_weight_kg <= v_tare then
    raise exception 'the weight after the container must be more than zero'
      using errcode = 'check_violation';
  end if;

  -- A device clock can be wrong, but produce cannot arrive tomorrow.
  if p_arrived_at is null or p_arrived_at > now() + interval '10 minutes' then
    raise exception 'the arrival time is in the future: check the device clock'
      using errcode = 'check_violation';
  end if;

  -- What it is matched to.
  if p_match_kind = 'listing' then
    select l.* into v_listing from public.produce_listings l where l.id = p_listing_id;
    if not found or v_listing.farmer_id <> p_farmer_id then
      raise exception 'that listing does not belong to this farmer'
        using errcode = 'check_violation';
    end if;
    if v_listing.commodity_id <> p_commodity_id then
      raise exception 'that listing is for a different commodity'
        using errcode = 'check_violation';
    end if;
    if v_listing.status not in ('active', 'committed') then
      raise exception 'that listing is no longer open' using errcode = 'check_violation';
    end if;
  elsif p_match_kind = 'order_line' then
    select ol.*, l.commodity_id as listing_commodity into v_line
    from public.order_lines ol
    join public.produce_listings l on l.id = ol.listing_id
    where ol.id = p_order_line_id;
    if not found or v_line.farmer_id <> p_farmer_id then
      raise exception 'that order does not belong to this farmer'
        using errcode = 'check_violation';
    end if;
    if v_line.listing_commodity <> p_commodity_id then
      raise exception 'that order is for a different commodity'
        using errcode = 'check_violation';
    end if;
    if v_line.status <> 'confirmed' then
      raise exception 'that order has not been confirmed by the farmer'
        using errcode = 'check_violation';
    end if;
  elsif p_listing_id is not null or p_order_line_id is not null then
    raise exception 'a walk-in is not matched to a listing or an order'
      using errcode = 'check_violation';
  end if;

  -- Two operators, both offline, each receiving "the" lot for one listing. The
  -- second is not merged into the first and not dropped.
  if p_match_kind <> 'walk_in' then
    select i.id into v_existing
    from public.intakes i
    where i.status <> 'voided'
      and ((p_match_kind = 'listing'    and i.listing_id = p_listing_id) or
           (p_match_kind = 'order_line' and i.order_line_id = p_order_line_id))
    limit 1;

    if found then
      insert into public.intake_sync_conflicts
        (site_id, operator_id, client_reference, kind, existing_intake_id, submitted)
      values (p_site_id, v_operator, p_client_reference, 'already_received',
              v_existing.id, v_submitted)
      on conflict (operator_id, client_reference, kind) where resolution is null
        do nothing
      returning id into v_conflict;

      if v_conflict is null then
        select c.id into v_conflict from public.intake_sync_conflicts c
        where c.operator_id = v_operator and c.client_reference = p_client_reference
          and c.kind = 'already_received' and c.resolution is null;
      end if;

      return jsonb_build_object('outcome', 'conflict', 'conflict_id', v_conflict,
                                'kind', 'already_received');
    end if;
  end if;

  select p.display_name into v_name from public.profiles p where p.id = p_farmer_id;

  insert into public.intakes (
    site_id, farmer_id, farmer_name, operator_id, commodity_id, match_kind, listing_id,
    order_line_id, gross_weight_kg, tare_weight_kg, grading_standard_id,
    grading_standard_name, grade, arrived_at, client_reference
  )
  values (
    p_site_id, p_farmer_id, v_name, v_operator, p_commodity_id, p_match_kind, p_listing_id,
    p_order_line_id, p_gross_weight_kg, v_tare, p_grading_standard_id,
    v_standard.name, p_grade, p_arrived_at, p_client_reference
  )
  returning id into v_intake;

  return jsonb_build_object('outcome', 'recorded', 'intake_id', v_intake);
end;
$$;

-- ---------------------------------------------------------------------------
-- The photograph
-- ---------------------------------------------------------------------------

create or replace function public.attach_intake_photo(p_intake_id uuid, p_path text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_intake record;
begin
  select i.* into v_intake from public.intakes i where i.id = p_intake_id for update;

  if not found or not public.is_site_staff(v_intake.site_id) then
    raise exception 'intake not found' using errcode = 'insufficient_privilege';
  end if;

  if v_intake.status <> 'recorded' then
    raise exception 'a photograph can only be added before the farmer answers'
      using errcode = 'check_violation';
  end if;

  -- The path is not free text: it must be this intake's own folder, so one
  -- record cannot be pointed at another's evidence.
  if p_path is null
     or p_path not like v_intake.site_id::text || '/' || v_intake.id::text || '/%' then
    raise exception 'that file does not belong to this intake'
      using errcode = 'check_violation';
  end if;

  update public.intakes set photo_path = p_path where id = p_intake_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- The farmer's answer
-- ---------------------------------------------------------------------------

create or replace function public.respond_to_intake(
  p_intake_id uuid,
  p_agree     boolean,
  p_note      text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_intake  record;
  v_receipt text;
begin
  select i.* into v_intake from public.intakes i where i.id = p_intake_id for update;

  -- Same answer whether it does not exist or is somebody else's: the caller
  -- learns nothing about records that are not theirs.
  if not found or v_intake.farmer_id <> auth.uid() then
    raise exception 'intake not found' using errcode = 'insufficient_privilege';
  end if;

  if v_intake.status <> 'recorded' then
    raise exception 'this delivery has already been answered'
      using errcode = 'check_violation';
  end if;

  if not p_agree then
    -- Disagreeing is never conditional. A farmer must always be able to say no.
    update public.intakes
       set status = 'disputed', farmer_responded_at = now(),
           farmer_note = nullif(btrim(coalesce(p_note, '')), '')
     where id = p_intake_id;
    return null;
  end if;

  if v_intake.photo_path is null then
    raise exception
      'the site has not attached a photograph of this lot yet, so it cannot be agreed'
      using errcode = 'check_violation';
  end if;

  v_receipt := 'FL-' || to_char(now() at time zone 'Asia/Manila', 'YYMMDD') || '-'
            || upper(substr(replace(v_intake.id::text, '-', ''), 1, 8));

  update public.intakes
     set status = 'agreed', farmer_responded_at = now(),
         farmer_note = nullif(btrim(coalesce(p_note, '')), ''),
         receipt_no = v_receipt
   where id = p_intake_id;

  -- The lot has arrived, so its listing is no longer something to offer.
  if v_intake.match_kind = 'listing' then
    update public.produce_listings
       set status = 'delivered'
     where id = v_intake.listing_id and status in ('active', 'committed');
  elsif v_intake.match_kind = 'order_line' then
    update public.produce_listings l
       set status = 'delivered'
      from public.order_lines ol
     where ol.id = v_intake.order_line_id and l.id = ol.listing_id
       and l.status = 'committed';
  end if;

  return v_receipt;
end;
$$;

-- ---------------------------------------------------------------------------
-- Voiding
-- ---------------------------------------------------------------------------

create or replace function public.void_intake(p_intake_id uuid, p_reason text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_intake record;
begin
  select i.* into v_intake from public.intakes i where i.id = p_intake_id for update;

  if not found or not public.is_site_staff(v_intake.site_id) then
    raise exception 'intake not found' using errcode = 'insufficient_privilege';
  end if;

  -- An agreed intake is what the farmer is paid on. Undoing it is a dispute,
  -- not a button.
  if v_intake.status not in ('recorded', 'disputed') then
    raise exception 'only an intake the farmer has not agreed can be voided'
      using errcode = 'check_violation';
  end if;

  if length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'voiding an intake needs a reason' using errcode = 'check_violation';
  end if;

  update public.intakes
     set status = 'voided', voided_by = auth.uid(), voided_at = now(),
         void_reason = btrim(p_reason)
   where id = p_intake_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Resolving a sync conflict
-- ---------------------------------------------------------------------------

create or replace function public.resolve_intake_conflict(
  p_conflict_id uuid,
  p_resolution  public.intake_conflict_resolution,
  p_note        text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_conflict record;
  v_standard record;
  v_intake   uuid;
  s          jsonb;
begin
  select c.* into v_conflict
  from public.intake_sync_conflicts c where c.id = p_conflict_id for update;

  if not found or not public.is_site_staff(v_conflict.site_id) then
    raise exception 'conflict not found' using errcode = 'insufficient_privilege';
  end if;

  if v_conflict.resolution is not null then
    raise exception 'this conflict has already been resolved'
      using errcode = 'check_violation';
  end if;

  if length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'say what was decided and why' using errcode = 'check_violation';
  end if;

  if p_resolution = 'recorded_separately' then
    s := v_conflict.submitted;

    select g.* into v_standard from public.grading_standards g
    where g.id = (s ->> 'grading_standard_id')::uuid;

    -- A separate lot, recorded as a walk-in under a fresh reference: it is
    -- deliberately not attached to the listing or order the first intake holds.
    -- Still attributed to the operator who weighed it, not to whoever resolved.
    insert into public.intakes (
      site_id, farmer_id, farmer_name, operator_id, commodity_id, match_kind,
      gross_weight_kg, tare_weight_kg, grading_standard_id, grading_standard_name,
      grade, arrived_at, client_reference
    )
    values (
      v_conflict.site_id, (s ->> 'farmer_id')::uuid,
      (select p.display_name from public.profiles p where p.id = (s ->> 'farmer_id')::uuid),
      v_conflict.operator_id,
      (s ->> 'commodity_id')::uuid, 'walk_in',
      (s ->> 'gross_weight_kg')::numeric, (s ->> 'tare_weight_kg')::numeric,
      v_standard.id, v_standard.name, s ->> 'grade',
      (s ->> 'arrived_at')::timestamptz, gen_random_uuid()
    )
    returning id into v_intake;
  end if;

  update public.intake_sync_conflicts
     set resolution = p_resolution, resolved_by = auth.uid(), resolved_at = now(),
         resolution_note = btrim(p_note), resulting_intake_id = v_intake
   where id = p_conflict_id;

  return v_intake;
end;
$$;

-- ---------------------------------------------------------------------------
-- Immutability
-- ---------------------------------------------------------------------------
--
-- The functions above already refuse to touch a settled intake. This catches
-- every other path, including the table owner.

create or replace function public.guard_intake_immutability()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'an intake is never deleted: void it instead'
      using errcode = 'insufficient_privilege';
  end if;

  if old.status in ('agreed', 'voided') then
    raise exception 'an intake that is % cannot be changed', old.status
      using errcode = 'insufficient_privilege';
  end if;

  -- While it is still open, only the answer, the photograph and a void may
  -- change. What was weighed, for whom and by whom is fixed from the start.
  if new.site_id is distinct from old.site_id
     or new.farmer_id is distinct from old.farmer_id
     or new.farmer_name is distinct from old.farmer_name
     or new.operator_id is distinct from old.operator_id
     or new.commodity_id is distinct from old.commodity_id
     or new.match_kind is distinct from old.match_kind
     or new.listing_id is distinct from old.listing_id
     or new.order_line_id is distinct from old.order_line_id
     or new.gross_weight_kg is distinct from old.gross_weight_kg
     or new.tare_weight_kg is distinct from old.tare_weight_kg
     or new.grading_standard_id is distinct from old.grading_standard_id
     or new.grading_standard_name is distinct from old.grading_standard_name
     or new.grade is distinct from old.grade
     or new.arrived_at is distinct from old.arrived_at
     or new.client_reference is distinct from old.client_reference then
    raise exception 'the assessment on an intake cannot be edited: void it and record it again'
      using errcode = 'insufficient_privilege';
  end if;

  return new;
end;
$$;

create trigger intakes_guard_update
  before update on public.intakes
  for each row execute function public.guard_intake_immutability();

create trigger intakes_guard_delete
  before delete on public.intakes
  for each row execute function public.guard_intake_immutability();

create trigger intakes_audit
  after insert or update on public.intakes
  for each row execute function public.audit_row_change();

create trigger intake_conflicts_audit
  after insert or update or delete on public.intake_sync_conflicts
  for each row execute function public.audit_row_change();

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------

alter table public.intakes enable row level security;
alter table public.intake_sync_conflicts enable row level security;

create policy "farmer reads own intakes"
  on public.intakes for select to authenticated
  using ((select auth.uid()) = farmer_id);

create policy "site staff read their site's intakes"
  on public.intakes for select to authenticated
  using (public.is_site_staff(site_id));

create policy "trading desk, compliance and admin read intakes"
  on public.intakes for select to authenticated
  using (public.has_any_role('trading_desk', 'compliance', 'admin'));

-- A buyer sees what actually arrived against their own order (FR-32), and
-- nothing else that came through the gate.
create policy "buyer reads intakes against own order lines"
  on public.intakes for select to authenticated
  using (
    order_line_id is not null
    and exists (
      select 1 from public.order_lines ol
      where ol.id = intakes.order_line_id
        and ol.buyer_id = (select auth.uid())
    )
  );

-- No insert, update or delete policy. Every write goes through a function above.

create policy "site staff read their site's conflicts"
  on public.intake_sync_conflicts for select to authenticated
  using (public.is_site_staff(site_id));

create policy "trading desk, compliance and admin read conflicts"
  on public.intake_sync_conflicts for select to authenticated
  using (public.has_any_role('trading_desk', 'compliance', 'admin'));

-- ---------------------------------------------------------------------------
-- Storage: photographs of the lot
-- ---------------------------------------------------------------------------
--
-- Paths are `{site_id}/{intake_id}/{file}`.

insert into storage.buckets (id, name, public)
values ('intake-photos', 'intake-photos', false)
on conflict (id) do nothing;

create policy "site staff upload intake photos"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'intake-photos'
    and public.is_site_staff(public.try_uuid((storage.foldername(name))[1]))
  );

create policy "site staff read their site's intake photos"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'intake-photos'
    and public.is_site_staff(public.try_uuid((storage.foldername(name))[1]))
  );

create policy "farmer reads photos of own intakes"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'intake-photos'
    and exists (
      select 1 from public.intakes i
      where i.id = public.try_uuid((storage.foldername(name))[2])
        and i.farmer_id = (select auth.uid())
    )
  );

create policy "trading desk, compliance and admin read intake photos"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'intake-photos'
    and public.has_any_role('trading_desk', 'compliance', 'admin')
  );

-- No update or delete policy: the photograph is evidence for a payment.

-- ---------------------------------------------------------------------------
-- 'delivered' is a fact about the gate, not a choice
-- ---------------------------------------------------------------------------
--
-- A farmer may edit their own listings. Without this, they could mark one
-- delivered that never arrived, or — worse — reopen one that did and sell the
-- same produce twice.
create or replace function public.guard_listing_delivered()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if old.status = 'delivered' then
    raise exception 'a delivered listing cannot be changed'
      using errcode = 'insufficient_privilege';
  end if;

  if new.status = 'delivered' and not exists (
    select 1 from public.intakes i
    left join public.order_lines ol on ol.id = i.order_line_id
    where i.status = 'agreed'
      and (i.listing_id = new.id or ol.listing_id = new.id)
  ) then
    raise exception 'a listing is delivered only when its intake has been agreed'
      using errcode = 'insufficient_privilege';
  end if;

  return new;
end;
$$;

create trigger produce_listings_guard_delivered
  before update on public.produce_listings
  for each row
  when (old.status = 'delivered' or new.status = 'delivered')
  execute function public.guard_listing_delivered();
