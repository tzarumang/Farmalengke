-- M3 / FR-15, FR-16: what is on hand at a site, and what was lost.
--
-- A lot's quantity is never edited. It changes only by a movement, and every
-- movement names a reason and a person, so "how much is there" and "how did it
-- get to be that much" are always the same question with the same answer.

create type public.inventory_movement_type as enum (
  'in',            -- taken into stock from an agreed intake
  'out',           -- dispatched
  'transfer_out',  -- sent to another site
  'transfer_in',   -- received from another site
  'write_off'      -- spoiled, rejected or otherwise lost
);

create table public.inventory_lots (
  id             uuid primary key default gen_random_uuid(),
  site_id        uuid not null references public.bagsakan_sites (id) on delete restrict,

  -- Null only for a lot that arrived by transfer; then source_lot_id is set.
  intake_id      uuid references public.intakes (id) on delete restrict,
  source_lot_id  uuid references public.inventory_lots (id) on delete restrict,

  commodity_id   uuid not null references public.commodities (id),
  grade          text not null,

  -- What is physically there now. Never written directly: a trigger on
  -- inventory_movements maintains it, and a guard below refuses any value that
  -- is not the sum of the lot's movements.
  quantity_kg    numeric(12, 3) not null default 0,

  -- When the produce first came through a gate. A transferred lot keeps the
  -- original time: moving cabbage between sites does not make it fresher.
  received_at    timestamptz not null,

  -- The order this lot is held for, if any (FR-15).
  order_line_id  uuid references public.order_lines (id) on delete restrict,

  created_at     timestamptz not null default now(),

  constraint inventory_lots_quantity_non_negative check (quantity_kg >= 0),
  constraint inventory_lots_has_origin check (
    (intake_id is not null) <> (source_lot_id is not null)
  )
);

-- One intake makes one lot.
create unique index inventory_lots_intake_unique
  on public.inventory_lots (intake_id) where intake_id is not null;

create index inventory_lots_site_idx on public.inventory_lots (site_id)
  where quantity_kg > 0;
create index inventory_lots_commodity_idx on public.inventory_lots (commodity_id);
create index inventory_lots_order_line_idx on public.inventory_lots (order_line_id)
  where order_line_id is not null;

create table public.inventory_movements (
  id             uuid primary key default gen_random_uuid(),
  lot_id         uuid not null references public.inventory_lots (id) on delete restrict,
  movement_type  public.inventory_movement_type not null,
  quantity_kg    numeric(12, 3) not null,
  reason         text not null,
  -- Null means the system moved it (stock taken in when a farmer agreed).
  moved_by       uuid references auth.users (id),
  related_lot_id uuid references public.inventory_lots (id) on delete restrict,
  write_off_id   uuid,
  created_at     timestamptz not null default now(),

  constraint inventory_movements_quantity_positive check (quantity_kg > 0),
  constraint inventory_movements_reason_not_blank check (length(btrim(reason)) > 0)
);

create index inventory_movements_lot_idx on public.inventory_movements (lot_id, created_at);

comment on table public.inventory_movements is
  'Append-only. A lot''s quantity is the sum of these and nothing else.';

-- ---------------------------------------------------------------------------
-- Movements are history
-- ---------------------------------------------------------------------------

create or replace function public.reject_inventory_movement_mutation()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  raise exception
    'inventory_movements is append-only: record a correcting movement instead (%)', tg_op
    using errcode = 'insufficient_privilege';
end;
$$;

create trigger inventory_movements_no_update
  before update on public.inventory_movements
  for each row execute function public.reject_inventory_movement_mutation();

create trigger inventory_movements_no_delete
  before delete on public.inventory_movements
  for each row execute function public.reject_inventory_movement_mutation();

-- ---------------------------------------------------------------------------
-- A lot's quantity is the sum of its movements, enforced
-- ---------------------------------------------------------------------------

create or replace function public.movement_delta(
  p_type public.inventory_movement_type, p_quantity_kg numeric
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case when p_type in ('in', 'transfer_in') then p_quantity_kg
              else -p_quantity_kg end;
$$;

-- Before a movement is written: take the lot's row lock, so two dispatches of
-- the same lot queue rather than both seeing the full quantity, and refuse to
-- move more than is there.
create or replace function public.check_inventory_movement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_on_hand numeric;
begin
  select l.quantity_kg into v_on_hand
  from public.inventory_lots l where l.id = new.lot_id for update;

  if v_on_hand + public.movement_delta(new.movement_type, new.quantity_kg) < 0 then
    raise exception 'only % kg of this lot is on hand', v_on_hand
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

create or replace function public.apply_inventory_movement()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  update public.inventory_lots
     set quantity_kg = quantity_kg + public.movement_delta(new.movement_type, new.quantity_kg)
   where id = new.lot_id;
  return new;
end;
$$;

create trigger inventory_movements_check
  before insert on public.inventory_movements
  for each row execute function public.check_inventory_movement();

create trigger inventory_movements_apply
  after insert on public.inventory_movements
  for each row execute function public.apply_inventory_movement();

-- The other half. Whoever updates a lot, by whatever path, the quantity they
-- leave behind must be what the movements add up to. So stock cannot be
-- conjured or made to vanish without a movement that says who and why.
create or replace function public.guard_inventory_lot()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_sum numeric;
begin
  if tg_op = 'DELETE' then
    raise exception 'a lot is never deleted: write it off instead'
      using errcode = 'insufficient_privilege';
  end if;

  if tg_op = 'INSERT' then
    if new.quantity_kg <> 0 then
      raise exception 'a lot starts empty and is filled by a movement'
        using errcode = 'insufficient_privilege';
    end if;
    return new;
  end if;

  if new.site_id is distinct from old.site_id
     or new.intake_id is distinct from old.intake_id
     or new.source_lot_id is distinct from old.source_lot_id
     or new.commodity_id is distinct from old.commodity_id
     or new.grade is distinct from old.grade
     or new.received_at is distinct from old.received_at then
    raise exception 'what a lot is cannot be edited' using errcode = 'insufficient_privilege';
  end if;

  if new.quantity_kg is distinct from old.quantity_kg then
    select coalesce(sum(public.movement_delta(m.movement_type, m.quantity_kg)), 0)
      into v_sum
    from public.inventory_movements m where m.lot_id = new.id;

    if new.quantity_kg <> v_sum then
      raise exception 'a lot''s quantity changes only by a recorded movement'
        using errcode = 'insufficient_privilege';
    end if;
  end if;

  return new;
end;
$$;

create trigger inventory_lots_guard_insert
  before insert on public.inventory_lots
  for each row execute function public.guard_inventory_lot();

create trigger inventory_lots_guard_update
  before update on public.inventory_lots
  for each row execute function public.guard_inventory_lot();

create trigger inventory_lots_guard_delete
  before delete on public.inventory_lots
  for each row execute function public.guard_inventory_lot();

-- ---------------------------------------------------------------------------
-- Into stock
-- ---------------------------------------------------------------------------
--
-- A lot exists from the moment the farmer agrees the intake, and not before:
-- produce whose weight or grade is still disputed is not the platform's to count.

create or replace function public.take_intake_into_stock()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lot uuid;
begin
  insert into public.inventory_lots
    (site_id, intake_id, commodity_id, grade, received_at, order_line_id)
  values (new.site_id, new.id, new.commodity_id, new.grade, new.arrived_at,
          new.order_line_id)
  returning id into v_lot;

  -- Attributed to the operator who received it, not to the farmer whose
  -- agreement happened to trigger this.
  insert into public.inventory_movements
    (lot_id, movement_type, quantity_kg, reason, moved_by)
  values (v_lot, 'in', new.net_weight_kg, 'Intake ' || new.receipt_no, new.operator_id);

  return new;
end;
$$;

create trigger intakes_take_into_stock
  after update of status on public.intakes
  for each row
  when (new.status = 'agreed' and old.status is distinct from 'agreed')
  execute function public.take_intake_into_stock();

-- ---------------------------------------------------------------------------
-- Out of stock
-- ---------------------------------------------------------------------------

create or replace function public.dispatch_lot(
  p_lot_id      uuid,
  p_quantity_kg numeric,
  p_reason      text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lot      record;
  v_movement uuid;
begin
  select l.* into v_lot from public.inventory_lots l where l.id = p_lot_id;

  if not found or not public.is_site_staff(v_lot.site_id) then
    raise exception 'lot not found' using errcode = 'insufficient_privilege';
  end if;

  if length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'a movement needs a reason' using errcode = 'check_violation';
  end if;

  insert into public.inventory_movements (lot_id, movement_type, quantity_kg, reason, moved_by)
  values (p_lot_id, 'out', p_quantity_kg, btrim(p_reason), auth.uid())
  returning id into v_movement;

  return v_movement;
end;
$$;

create or replace function public.assign_lot_to_order(p_lot_id uuid, p_order_line_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lot  record;
  v_line record;
begin
  select l.* into v_lot from public.inventory_lots l where l.id = p_lot_id for update;

  if not found
     or not (public.is_site_staff(v_lot.site_id) or public.has_any_role('trading_desk', 'admin')) then
    raise exception 'lot not found' using errcode = 'insufficient_privilege';
  end if;

  if p_order_line_id is not null then
    select ol.status, pl.commodity_id into v_line
    from public.order_lines ol
    join public.produce_listings pl on pl.id = ol.listing_id
    where ol.id = p_order_line_id;

    if not found or v_line.status <> 'confirmed' then
      raise exception 'that order is not confirmed' using errcode = 'check_violation';
    end if;
    if v_line.commodity_id <> v_lot.commodity_id then
      raise exception 'that order is for a different commodity'
        using errcode = 'check_violation';
    end if;
  end if;

  update public.inventory_lots set order_line_id = p_order_line_id where id = p_lot_id;
end;
$$;

-- ---------------------------------------------------------------------------
-- Between sites
-- ---------------------------------------------------------------------------
--
-- Two steps, because it is two events. Stock leaves one site when it is loaded
-- and reaches the other when somebody there receives it. Recording both at once
-- would have the destination counting produce that is still on a truck.

create table public.inventory_transfers (
  id               uuid primary key default gen_random_uuid(),
  from_lot_id      uuid not null references public.inventory_lots (id) on delete restrict,
  to_site_id       uuid not null references public.bagsakan_sites (id) on delete restrict,
  -- Copied from the lot: the receiving site cannot read stock at the sending
  -- site, and has to know what is on the truck.
  commodity_id     uuid not null references public.commodities (id),
  grade            text not null,
  quantity_kg      numeric(12, 3) not null,
  reason           text not null,
  sent_by          uuid not null references auth.users (id),
  sent_at          timestamptz not null default now(),
  received_lot_id  uuid references public.inventory_lots (id) on delete restrict,
  received_by      uuid references auth.users (id),
  received_at      timestamptz,

  constraint inventory_transfers_quantity_positive check (quantity_kg > 0),
  constraint inventory_transfers_receipt_attributed check (
    (received_at is null) = (received_by is null) and
    (received_at is null) = (received_lot_id is null)
  )
);

create index inventory_transfers_to_site_idx on public.inventory_transfers (to_site_id)
  where received_at is null;
create index inventory_transfers_from_lot_idx on public.inventory_transfers (from_lot_id);

create or replace function public.transfer_lot(
  p_lot_id      uuid,
  p_to_site_id  uuid,
  p_quantity_kg numeric,
  p_reason      text
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_lot      record;
  v_transfer uuid;
begin
  select l.* into v_lot from public.inventory_lots l where l.id = p_lot_id;

  if not found or not public.is_site_staff(v_lot.site_id) then
    raise exception 'lot not found' using errcode = 'insufficient_privilege';
  end if;

  if p_to_site_id = v_lot.site_id then
    raise exception 'that lot is already at this site' using errcode = 'check_violation';
  end if;

  if not exists (select 1 from public.bagsakan_sites b where b.id = p_to_site_id and b.is_active) then
    raise exception 'the destination site is not operating' using errcode = 'check_violation';
  end if;

  if length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'a movement needs a reason' using errcode = 'check_violation';
  end if;

  insert into public.inventory_transfers
    (from_lot_id, to_site_id, commodity_id, grade, quantity_kg, reason, sent_by)
  values (p_lot_id, p_to_site_id, v_lot.commodity_id, v_lot.grade, p_quantity_kg,
          btrim(p_reason), auth.uid())
  returning id into v_transfer;

  insert into public.inventory_movements (lot_id, movement_type, quantity_kg, reason, moved_by)
  values (p_lot_id, 'transfer_out', p_quantity_kg, btrim(p_reason), auth.uid());

  return v_transfer;
end;
$$;

create or replace function public.receive_transfer(p_transfer_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_transfer record;
  v_source   record;
  v_lot      uuid;
begin
  select t.* into v_transfer
  from public.inventory_transfers t where t.id = p_transfer_id for update;

  if not found or not public.is_site_staff(v_transfer.to_site_id) then
    raise exception 'transfer not found' using errcode = 'insufficient_privilege';
  end if;

  if v_transfer.received_at is not null then
    raise exception 'that transfer has already been received'
      using errcode = 'check_violation';
  end if;

  select l.* into v_source from public.inventory_lots l where l.id = v_transfer.from_lot_id;

  insert into public.inventory_lots
    (site_id, source_lot_id, commodity_id, grade, received_at)
  values (v_transfer.to_site_id, v_source.id, v_source.commodity_id, v_source.grade,
          v_source.received_at)
  returning id into v_lot;

  insert into public.inventory_movements
    (lot_id, movement_type, quantity_kg, reason, moved_by, related_lot_id)
  values (v_lot, 'transfer_in', v_transfer.quantity_kg, v_transfer.reason, auth.uid(),
          v_source.id);

  update public.inventory_transfers
     set received_lot_id = v_lot, received_by = auth.uid(), received_at = now()
   where id = p_transfer_id;

  return v_lot;
end;
$$;

-- ---------------------------------------------------------------------------
-- Write-offs (FR-16)
-- ---------------------------------------------------------------------------

create type public.write_off_stage as enum ('intake', 'storage', 'dispatch', 'transit');

create type public.write_off_status as enum ('pending_approval', 'approved', 'rejected');

create table public.write_offs (
  id                 uuid primary key default gen_random_uuid(),
  lot_id             uuid not null references public.inventory_lots (id) on delete restrict,
  -- Denormalised so the read policy does not have to reach through the lot.
  site_id            uuid not null references public.bagsakan_sites (id) on delete restrict,

  quantity_kg        numeric(12, 3) not null,
  reason             text not null,
  responsible_stage  public.write_off_stage not null,

  -- Quantity at the platform's published price on the day. Null when no price
  -- was published: the value is then unknown, which is not the same as small.
  estimated_value    numeric(14, 2),
  currency           text not null default 'PHP',

  status             public.write_off_status not null,
  requested_by       uuid not null references auth.users (id),
  requested_at       timestamptz not null default now(),

  -- Null on an approved write-off means it was under the threshold and needed
  -- no second person.
  decided_by         uuid references auth.users (id),
  decided_at         timestamptz,
  decision_note      text,

  constraint write_offs_quantity_positive check (quantity_kg > 0),
  constraint write_offs_reason_not_blank check (length(btrim(reason)) > 0),
  constraint write_offs_pending_undecided check (
    status <> 'pending_approval' or (decided_by is null and decided_at is null)
  ),
  constraint write_offs_rejection_attributed check (
    status <> 'rejected' or (decided_by is not null and decided_at is not null
                             and length(btrim(coalesce(decision_note, ''))) > 0)
  ),
  -- The rule FR-16 exists for, stated where it cannot be coded around.
  constraint write_offs_second_person check (decided_by is null or decided_by <> requested_by)
);

create index write_offs_lot_idx on public.write_offs (lot_id);
create index write_offs_site_idx on public.write_offs (site_id, requested_at desc);
create index write_offs_pending_idx on public.write_offs (status)
  where status = 'pending_approval';
create index write_offs_requester_idx on public.write_offs (requested_by, requested_at desc);

alter table public.inventory_movements
  add constraint inventory_movements_write_off_fk
  foreign key (write_off_id) references public.write_offs (id) on delete restrict;

create or replace function public.request_write_off(
  p_lot_id      uuid,
  p_quantity_kg numeric,
  p_reason      text,
  p_stage       public.write_off_stage
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller    uuid := auth.uid();
  v_lot       record;
  v_price     numeric;
  v_value     numeric;
  v_threshold numeric;
  v_recent    numeric;
  v_status    public.write_off_status;
  v_id        uuid;
begin
  select l.*, b.region_code into v_lot
  from public.inventory_lots l
  join public.bagsakan_sites b on b.id = l.site_id
  where l.id = p_lot_id;

  if not found
     or not (public.is_site_staff(v_lot.site_id) or public.has_any_role('trading_desk', 'admin')) then
    raise exception 'lot not found' using errcode = 'insufficient_privilege';
  end if;

  if p_quantity_kg is null or p_quantity_kg <= 0 then
    raise exception 'enter how much was lost' using errcode = 'check_violation';
  end if;
  if p_quantity_kg > v_lot.quantity_kg then
    raise exception 'only % kg of this lot is on hand', v_lot.quantity_kg
      using errcode = 'check_violation';
  end if;
  if length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'a write-off needs a reason' using errcode = 'check_violation';
  end if;

  v_price := public.current_platform_price(v_lot.commodity_id, v_lot.region_code);
  v_value := round(p_quantity_kg * v_price, 2);   -- null when no price is published
  v_threshold := public.setting_int('write_off_approval_threshold_php', 5000);

  -- What this person has already written off, unreviewed, in the last day. A
  -- per-request threshold alone is met by ten small requests instead of one
  -- large one; the limit is on the person, not the form.
  select coalesce(sum(w.estimated_value), 0) into v_recent
  from public.write_offs w
  where w.requested_by = v_caller
    and w.status = 'approved'
    and w.decided_by is null
    and w.requested_at > now() - interval '24 hours';

  v_status := case
    when v_value is null                   then 'pending_approval'
    when v_value + v_recent > v_threshold  then 'pending_approval'
    else                                        'approved'
  end;

  insert into public.write_offs
    (lot_id, site_id, quantity_kg, reason, responsible_stage, estimated_value,
     status, requested_by)
  values (p_lot_id, v_lot.site_id, p_quantity_kg, btrim(p_reason), p_stage, v_value,
          v_status, v_caller)
  returning id into v_id;

  if v_status = 'approved' then
    insert into public.inventory_movements
      (lot_id, movement_type, quantity_kg, reason, moved_by, write_off_id)
    values (p_lot_id, 'write_off', p_quantity_kg, btrim(p_reason), v_caller, v_id);
  end if;

  return jsonb_build_object('write_off_id', v_id, 'status', v_status);
end;
$$;

create or replace function public.decide_write_off(
  p_write_off_id uuid,
  p_approve      boolean,
  p_note         text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_caller uuid := auth.uid();
  v_w      record;
begin
  if not public.has_any_role('trading_desk', 'admin') then
    raise exception 'only the trading desk may decide a write-off'
      using errcode = 'insufficient_privilege';
  end if;

  select w.* into v_w from public.write_offs w where w.id = p_write_off_id for update;

  if not found then
    raise exception 'write-off not found' using errcode = 'insufficient_privilege';
  end if;

  if v_w.status <> 'pending_approval' then
    raise exception 'this write-off has already been decided'
      using errcode = 'check_violation';
  end if;

  if v_w.requested_by = v_caller then
    raise exception 'a write-off must be approved by somebody other than the person who asked for it'
      using errcode = 'insufficient_privilege';
  end if;

  if not p_approve and length(btrim(coalesce(p_note, ''))) = 0 then
    raise exception 'a rejection must say why' using errcode = 'check_violation';
  end if;

  update public.write_offs
     set status = case when p_approve then 'approved' else 'rejected' end::public.write_off_status,
         decided_by = v_caller, decided_at = now(),
         decision_note = nullif(btrim(coalesce(p_note, '')), '')
   where id = p_write_off_id;

  -- Raises if the stock has gone since the request was made; the approval then
  -- fails as a whole and the request stays pending.
  if p_approve then
    insert into public.inventory_movements
      (lot_id, movement_type, quantity_kg, reason, moved_by, write_off_id)
    values (v_w.lot_id, 'write_off', v_w.quantity_kg, v_w.reason, v_w.requested_by, v_w.id);
  end if;
end;
$$;

-- A decided write-off does not change, and none is deleted.
create or replace function public.guard_write_off()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if tg_op = 'DELETE' then
    raise exception 'a write-off is never deleted' using errcode = 'insufficient_privilege';
  end if;
  if old.status <> 'pending_approval' then
    raise exception 'a decided write-off cannot be changed'
      using errcode = 'insufficient_privilege';
  end if;
  if new.lot_id is distinct from old.lot_id
     or new.quantity_kg is distinct from old.quantity_kg
     or new.reason is distinct from old.reason
     or new.responsible_stage is distinct from old.responsible_stage
     or new.estimated_value is distinct from old.estimated_value
     or new.requested_by is distinct from old.requested_by then
    raise exception 'what was asked for cannot be edited: reject it and ask again'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;

create trigger write_offs_guard_update
  before update on public.write_offs
  for each row execute function public.guard_write_off();

create trigger write_offs_guard_delete
  before delete on public.write_offs
  for each row execute function public.guard_write_off();

-- ---------------------------------------------------------------------------
-- Reporting against G2
-- ---------------------------------------------------------------------------
--
-- G2: spoilage and rejection below 5% of transacted volume by weight. The rate
-- is null, not zero, when nothing was received: no produce is not no loss.

create or replace function public.site_loss_report(
  p_site_id uuid,
  p_from    timestamptz,
  p_to      timestamptz
)
returns table (received_kg numeric, written_off_kg numeric, loss_rate numeric)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not (public.is_site_staff(p_site_id)
          or public.has_any_role('trading_desk', 'compliance', 'admin')) then
    raise exception 'not permitted' using errcode = 'insufficient_privilege';
  end if;

  return query
    with received as (
      select coalesce(sum(i.net_weight_kg), 0) as kg
      from public.intakes i
      where i.site_id = p_site_id and i.status = 'agreed'
        and i.farmer_responded_at >= p_from and i.farmer_responded_at < p_to
    ),
    lost as (
      select coalesce(sum(w.quantity_kg), 0) as kg
      from public.write_offs w
      where w.site_id = p_site_id and w.status = 'approved'
        and w.requested_at >= p_from and w.requested_at < p_to
    )
    select received.kg, lost.kg,
           case when received.kg > 0 then round(lost.kg / received.kg, 4) end
    from received, lost;
end;
$$;

-- ---------------------------------------------------------------------------
-- Audit
-- ---------------------------------------------------------------------------

create trigger inventory_lots_audit
  after insert or update on public.inventory_lots
  for each row execute function public.audit_row_change();

create trigger inventory_movements_audit
  after insert on public.inventory_movements
  for each row execute function public.audit_row_change();

create trigger inventory_transfers_audit
  after insert or update on public.inventory_transfers
  for each row execute function public.audit_row_change();

create trigger write_offs_audit
  after insert or update on public.write_offs
  for each row execute function public.audit_row_change();

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------
--
-- Read-only for everyone: every write above is a function. Farmers do not read
-- stock. Under the principal-buyer model the produce is the platform's once the
-- intake is agreed; whether it is ever held on consignment is PRD Q13, and the
-- answer would widen this.

alter table public.inventory_lots enable row level security;
alter table public.inventory_movements enable row level security;
alter table public.inventory_transfers enable row level security;
alter table public.write_offs enable row level security;

create policy "site staff read their site's lots"
  on public.inventory_lots for select to authenticated
  using (public.is_site_staff(site_id));

create policy "trading desk, compliance and admin read lots"
  on public.inventory_lots for select to authenticated
  using (public.has_any_role('trading_desk', 'compliance', 'admin'));

create policy "site staff read their site's movements"
  on public.inventory_movements for select to authenticated
  using (exists (
    select 1 from public.inventory_lots l
    where l.id = inventory_movements.lot_id and public.is_site_staff(l.site_id)
  ));

create policy "trading desk, compliance and admin read movements"
  on public.inventory_movements for select to authenticated
  using (public.has_any_role('trading_desk', 'compliance', 'admin'));

-- Both ends of a transfer can see it: the sender to know it arrived, the
-- receiver to know it is coming.
create policy "site staff read transfers to or from their site"
  on public.inventory_transfers for select to authenticated
  using (
    public.is_site_staff(to_site_id)
    or exists (
      select 1 from public.inventory_lots l
      where l.id = inventory_transfers.from_lot_id and public.is_site_staff(l.site_id)
    )
  );

create policy "trading desk, compliance and admin read transfers"
  on public.inventory_transfers for select to authenticated
  using (public.has_any_role('trading_desk', 'compliance', 'admin'));

create policy "site staff read their site's write-offs"
  on public.write_offs for select to authenticated
  using (public.is_site_staff(site_id));

create policy "trading desk, compliance and admin read write-offs"
  on public.write_offs for select to authenticated
  using (public.has_any_role('trading_desk', 'compliance', 'admin'));

revoke update, delete on public.inventory_movements from anon, authenticated;
