-- Security hardening, from a review of everything built so far.
--
-- Each section closes one way a signed-in (or, for the first, signed-out)
-- person could do something the design says they cannot. The tests are in
-- supabase/tests/09_security_hardening_test.sql.

-- ---------------------------------------------------------------------------
-- 1. Who may call which function
-- ---------------------------------------------------------------------------
--
-- PostgreSQL lets everybody execute a new function unless told otherwise, and
-- Supabase additionally grants it to `anon`. So every internal helper written
-- as SECURITY DEFINER — the one that appends to the audit log, the one that
-- appends to a delivery's history — was callable directly, by anyone, with any
-- arguments. Nothing is callable now unless it is granted here.
--
-- Trigger functions need no grant: the privilege is checked when the trigger is
-- created, not when it fires. Helpers that are only ever called from inside a
-- SECURITY DEFINER function run as that function's owner, and need none either.

do $$
declare
  f record;
  internal constant text[] := array[
    'record_audit_event',        -- append to the audit log
    'log_job_event',             -- append to a delivery's history
    'refresh_order_status',
    'custom_access_token_hook',  -- for the auth server only
    'kyc_ceiling_breach',        -- reveals a person's tier and volume
    'transacted_last_30_days',
    'group_ceiling_breach'       -- names members
  ];
begin
  for f in
    select p.oid::regprocedure as signature, p.proname, p.prorettype
    from pg_catalog.pg_proc p
    where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
  loop
    execute format('revoke execute on function %s from public, anon', f.signature);
    if f.prorettype = 'pg_catalog.trigger'::regtype or f.proname = any (internal) then
      execute format('revoke execute on function %s from authenticated', f.signature);
    else
      execute format('grant execute on function %s to authenticated, service_role', f.signature);
    end if;
  end loop;
end
$$;

-- Supabase grants every new function in this schema to `anon` by default. Stop
-- that. PostgreSQL's own grant to everybody is a global default that cannot be
-- withdrawn for one schema, so a function added later must revoke it itself; the
-- test suite fails if one in this schema is left open.
alter default privileges in schema public revoke execute on functions from anon;

-- The auth server calls the hook as its own role, which needs to be let in. The
-- role exists only on a Supabase stack, so this is skipped anywhere else.
do $$
begin
  if exists (select 1 from pg_catalog.pg_roles where rolname = 'supabase_auth_admin') then
    grant usage on schema public to supabase_auth_admin;
    grant execute on function public.custom_access_token_hook(jsonb) to supabase_auth_admin;
    grant select on public.user_roles to supabase_auth_admin;
    if not exists (
      select 1 from pg_catalog.pg_policies
      where schemaname = 'public' and tablename = 'user_roles'
        and policyname = 'auth server reads roles for the token'
    ) then
      create policy "auth server reads roles for the token"
        on public.user_roles for select to supabase_auth_admin using (true);
    end if;
  end if;
end
$$;

-- ---------------------------------------------------------------------------
-- 2. A new profile starts unverified
-- ---------------------------------------------------------------------------
--
-- The trigger that stops a person editing their own KYC tier fires on update.
-- Nothing stopped them choosing it on insert.

drop policy "create own profile" on public.profiles;

create policy "create own profile"
  on public.profiles for insert to authenticated
  with check (
    (select auth.uid()) = id
    and kyc_tier = 'tier_0'
    and status = 'pending'
  );

-- ---------------------------------------------------------------------------
-- 3. A profile's mobile number is the one that was verified
-- ---------------------------------------------------------------------------
--
-- The bagsakan finds a farmer by mobile number. If a profile could carry any
-- number, a person could register somebody else's and receive their deliveries.

create or replace function public.guard_profile_mobile_number()
returns trigger
language plpgsql
security definer          -- reads auth.users, which the caller cannot
set search_path = ''
as $$
declare
  v_phone text;
begin
  select u.phone into v_phone from auth.users u where u.id = new.id;

  -- An account with no verified phone has no number it may claim. Sign-in is by
  -- phone only, so this refuses nobody real.
  if regexp_replace(new.mobile_number, '\D', '', 'g')
     is distinct from regexp_replace(v_phone, '\D', '', 'g') then
    raise exception 'the mobile number on a profile must be the one you signed in with'
      using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

revoke execute on function public.guard_profile_mobile_number() from public, anon, authenticated;

create trigger profiles_guard_mobile_number
  before insert or update of mobile_number on public.profiles
  for each row execute function public.guard_profile_mobile_number();

-- ---------------------------------------------------------------------------
-- 4. A buyer cancels an order; they do not edit it
-- ---------------------------------------------------------------------------
--
-- The update policy was meant for cancelling, but a policy cannot say which
-- columns change: the buyer could set the total, or mark the order confirmed.

drop policy "buyer cancels own pending order" on public.orders;

create or replace function public.cancel_order(p_order_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_order     record;
  v_confirmed int;
begin
  select * into v_order from public.orders where id = p_order_id for update;

  if not found or v_order.buyer_id is distinct from auth.uid() then
    raise exception 'order not found' using errcode = 'insufficient_privilege';
  end if;
  if v_order.status <> 'pending' then
    raise exception 'this order has already been answered and cannot be cancelled'
      using errcode = 'check_violation';
  end if;

  -- Only what nobody has answered yet. A line a farmer confirmed stands.
  with cancelled as (
    update public.order_lines
       set status = 'cancelled', responded_at = now()
     where order_id = p_order_id and status = 'pending'
    returning listing_id
  )
  update public.produce_listings l
     set status = 'active'
    from cancelled
   where l.id = cancelled.listing_id and l.status = 'committed';

  select count(*) into v_confirmed
  from public.order_lines where order_id = p_order_id and status = 'confirmed';

  update public.orders
     set status = case when v_confirmed > 0 then 'partial' else 'cancelled' end::public.order_status
   where id = p_order_id;
end;
$$;

revoke execute on function public.cancel_order(uuid) from public, anon;
grant execute on function public.cancel_order(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------------------
-- 5. The write-off threshold holds under simultaneous requests
-- ---------------------------------------------------------------------------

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
  -- One request at a time per person. Without this, several requests sent at the
  -- same moment each read the same 24-hour total, each see room under the
  -- threshold, and all approve themselves.
  perform pg_advisory_xact_lock(hashtextextended('write_off:' || v_caller::text, 0));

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

-- ---------------------------------------------------------------------------
-- 6. The 30-day ceiling counts what is still pending, and suspension stops trade
-- ---------------------------------------------------------------------------

create or replace function public.kyc_ceiling_breach(p_user uuid, p_amount numeric)
returns text
language plpgsql
volatile                  -- takes a lock
security definer
set search_path = ''
as $$
declare
  v_tier      public.kyc_tier;
  v_max_txn   numeric;
  v_max_30    numeric;
  v_used      numeric;
  v_tier_name text;
  v_status    public.account_status;
  v_pending   numeric;
begin
  -- One ceiling decision at a time per person, so two orders placed at the same
  -- moment cannot each be measured against the total before the other.
  perform pg_advisory_xact_lock(hashtextextended('ceiling:' || p_user::text, 0));

  select kyc_tier, status into v_tier, v_status from public.profiles where id = p_user;
  if v_tier is null then
    return 'We could not find your account.';
  end if;

  -- Suspending an account has to stop it trading, or it is only a label.
  if v_status in ('suspended', 'closed') then
    return 'This account is ' || v_status::text || ' and cannot trade. Contact Farmalengke support.';
  end if;

  v_tier_name := replace(v_tier::text, '_', ' ');

  v_max_txn := public.setting_int('kyc_' || v_tier::text || '_max_transaction_php', 0);
  v_max_30  := public.setting_int('kyc_' || v_tier::text || '_max_30day_php', 0);

  if v_tier = 'tier_0' then
    return 'Your account is not verified yet, so it cannot be used to trade. '
        || 'Send a photo of yourself to get started.';
  end if;

  if p_amount > v_max_txn then
    return format(
      'This is %s pesos, and %s allows up to %s pesos in one transaction. '
      || 'Send a government ID and a selfie to raise the limit.',
      trim(to_char(p_amount, 'FM999999999.00')),
      v_tier_name,
      trim(to_char(v_max_txn, 'FM999999999')));
  end if;

  v_used := public.transacted_last_30_days(p_user);

  -- What this person has already asked to buy and is waiting on. Counting only
  -- confirmed trades would let a buyer place any number of orders while none had
  -- been answered yet, and end up far over the ceiling once they were.
  select coalesce(sum(ol.line_total), 0) into v_pending
  from public.order_lines ol
  where ol.buyer_id = p_user and ol.status = 'pending';

  v_used := v_used + v_pending;

  if v_used + p_amount > v_max_30 then
    return format(
      'This would take you to %s pesos in 30 days, and %s allows up to %s. '
      || 'Send a government ID and a selfie to raise the limit.',
      trim(to_char(v_used + p_amount, 'FM999999999.00')),
      v_tier_name,
      trim(to_char(v_max_30, 'FM999999999')));
  end if;

  return null;
end;
$$;

revoke execute on function public.kyc_ceiling_breach(uuid, numeric) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 7. Identity documents cannot be swapped after they are submitted
-- ---------------------------------------------------------------------------
--
-- The path is {subject}/{submission}/{document}. A document may be added or
-- withdrawn only while its submission is still a draft: once it is with a
-- reviewer, or decided, what was looked at has to stay what is stored.

create or replace function public.own_draft_kyc_submission(p_submission text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1 from public.kyc_submissions s
    where s.id = public.try_uuid(p_submission)
      and s.subject_id = auth.uid()
      and s.status = 'draft'
  );
$$;

revoke execute on function public.own_draft_kyc_submission(text) from public, anon;
grant execute on function public.own_draft_kyc_submission(text) to authenticated;

drop policy "upload own kyc documents" on storage.objects;
drop policy "delete own kyc documents" on storage.objects;

create policy "upload own kyc documents"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'kyc-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and public.own_draft_kyc_submission((storage.foldername(name))[2])
  );

create policy "delete own kyc documents"
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'kyc-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
    and public.own_draft_kyc_submission((storage.foldername(name))[2])
  );

-- ---------------------------------------------------------------------------
-- 8. Uploads are images, of a bounded size, enforced by the server
-- ---------------------------------------------------------------------------
--
-- The browser checked type and size, which stops nobody who calls storage
-- directly. Without a limit a signed-in person could fill the disk, or store an
-- HTML file for a reviewer to open.

update storage.buckets
   set file_size_limit = 5242880,
       allowed_mime_types = array['image/jpeg', 'image/png', 'image/webp']
 where id in ('kyc-documents', 'intake-photos', 'provider-documents', 'delivery-proofs');

-- ---------------------------------------------------------------------------
-- 9. A recorded file is a file that exists
-- ---------------------------------------------------------------------------
--
-- A proof of delivery, an intake photograph and a provider's document are each
-- recorded as a path. Checking only the path's prefix let a delivery be marked
-- delivered against a file that was never uploaded, and let a path climb out of
-- its folder with "..".

create or replace function public.require_stored_object()
returns trigger
language plpgsql
security definer          -- reads storage.objects regardless of the caller's policies
set search_path = ''
as $$
declare
  v_bucket text := tg_argv[0];
  v_path   text := to_jsonb(new) ->> tg_argv[1];
begin
  if v_path is null then
    return new;
  end if;

  if tg_op = 'UPDATE' and v_path is not distinct from (to_jsonb(old) ->> tg_argv[1]) then
    return new;
  end if;

  if v_path ~ '(^|/)\.\.?(/|$)' or v_path like '%//%' or v_path like '%\\%' then
    raise exception 'that is not a file we stored' using errcode = 'check_violation';
  end if;

  if not exists (
    select 1 from storage.objects o where o.bucket_id = v_bucket and o.name = v_path
  ) then
    raise exception 'the file has not been uploaded yet' using errcode = 'check_violation';
  end if;

  return new;
end;
$$;

revoke execute on function public.require_stored_object() from public, anon, authenticated;

create trigger delivery_proofs_evidence_exists
  before insert or update of evidence_path on public.delivery_proofs
  for each row execute function public.require_stored_object('delivery-proofs', 'evidence_path');

create trigger provider_documents_file_exists
  before insert or update of storage_path on public.provider_documents
  for each row execute function public.require_stored_object('provider-documents', 'storage_path');

create trigger intakes_photo_exists
  before insert or update of photo_path on public.intakes
  for each row execute function public.require_stored_object('intake-photos', 'photo_path');

-- ---------------------------------------------------------------------------
-- 10. Nobody weighs in their own produce
-- ---------------------------------------------------------------------------
--
-- A person holding both the operator and the farmer role could record a
-- delivery from themselves and then agree it, creating stock and a receipt
-- with no second person involved.

alter table public.intakes
  add constraint intakes_operator_is_not_the_farmer check (operator_id <> farmer_id);
