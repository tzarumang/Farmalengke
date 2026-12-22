-- M5 / FR-17: delivery providers — who they are, what they drive, and whether
-- their papers are in order today.
--
-- Eligibility is never stored. It is asked fresh each time, from the provider's
-- status and the expiry dates on their documents, so a licence that lapsed this
-- morning stops new jobs this morning without anybody having to notice.

-- ---------------------------------------------------------------------------
-- Vehicle types and what each must carry
-- ---------------------------------------------------------------------------

create table public.vehicle_types (
  code        text primary key,
  name_en     text not null,
  name_fil    text not null,
  sort_order  int not null default 0,
  is_active   boolean not null default true
);

-- Product vocabulary, not a statement about any vehicle: an administrator can
-- add, rename or retire these without a migration.
insert into public.vehicle_types (code, name_en, name_fil, sort_order) values
  ('motorcycle', 'Motorcycle',        'Motorsiklo',  10),
  ('tricycle',   'Tricycle',          'Traysikel',   20),
  ('multicab',   'Multicab',          'Multicab',    30),
  ('pickup',     'Pickup',            'Pickup',      40),
  ('van',        'Van',               'Van',         50),
  ('truck',      'Truck',             'Trak',        60);

create type public.provider_document_type as enum (
  'drivers_licence',
  'vehicle_registration',
  'insurance'
);

create table public.vehicle_document_requirements (
  vehicle_type_code  text not null references public.vehicle_types (code) on delete cascade,
  document_type      public.provider_document_type not null,
  primary key (vehicle_type_code, document_type)
);

-- PLACEHOLDER. FR-17 says "licence and insurance where required" and does not
-- say where. Which papers the law requires for which vehicle is a question for
-- counsel alongside Q6. Until it is answered, every vehicle needs a licence and
-- a registration, and none needs insurance: the stricter reading of what is
-- certain, and nothing asserted about what is not.
insert into public.vehicle_document_requirements (vehicle_type_code, document_type)
select v.code, d.doc
from public.vehicle_types v
cross join (values ('drivers_licence'::public.provider_document_type),
                   ('vehicle_registration'::public.provider_document_type)) as d(doc);

comment on table public.vehicle_document_requirements is
  'Which documents a provider must hold, verified and unexpired, to take jobs '
  'with each vehicle type. Seeded values are placeholders pending legal review.';

-- ---------------------------------------------------------------------------
-- Providers
-- ---------------------------------------------------------------------------

create type public.provider_status as enum (
  'pending',    -- registered, not yet checked
  'verified',   -- compliance has checked the person and the vehicle
  'suspended'
);

create table public.logistics_providers (
  -- One provider record per person. Identity is the profile, and FR-2's
  -- verification of it; this adds the vehicle.
  id                 uuid primary key references public.profiles (id) on delete restrict,

  vehicle_type_code  text not null references public.vehicle_types (code),
  plate_number       text not null,
  capacity_kg        numeric(10, 2) not null,
  is_refrigerated    boolean not null default false,

  -- FR-19: location is shared only where the provider has said so. Off by
  -- default; theirs to turn on and off.
  shares_location    boolean not null default false,

  status             public.provider_status not null default 'pending',
  status_reason      text,
  status_changed_by  uuid references auth.users (id),
  status_changed_at  timestamptz,

  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),

  constraint logistics_providers_capacity_positive check (capacity_kg > 0),
  constraint logistics_providers_plate_not_blank check (length(btrim(plate_number)) > 0)
);

create index logistics_providers_status_idx on public.logistics_providers (status);

create table public.provider_service_areas (
  provider_id  uuid not null references public.logistics_providers (id) on delete cascade,
  region_code  text not null references public.regions (code) on delete cascade,
  primary key (provider_id, region_code)
);

create type public.provider_document_status as enum ('submitted', 'verified', 'rejected');

create table public.provider_documents (
  id               uuid primary key default gen_random_uuid(),
  provider_id      uuid not null references public.logistics_providers (id) on delete cascade,
  document_type    public.provider_document_type not null,
  storage_path     text not null,
  -- The date printed on the document. Entered by the provider and checked
  -- against the image by the reviewer.
  expires_on       date not null,
  status           public.provider_document_status not null default 'submitted',
  reviewed_by      uuid references auth.users (id),
  reviewed_at      timestamptz,
  rejection_reason text,
  created_at       timestamptz not null default now(),

  constraint provider_documents_review_attributed check (
    (status = 'submitted') = (reviewed_by is null) and
    (status = 'submitted') = (reviewed_at is null)
  ),
  constraint provider_documents_rejection_explained check (
    status <> 'rejected' or length(btrim(coalesce(rejection_reason, ''))) > 0
  )
);

create index provider_documents_provider_idx on public.provider_documents (provider_id);
create index provider_documents_status_idx on public.provider_documents (status)
  where status = 'submitted';

-- ---------------------------------------------------------------------------
-- Eligibility
-- ---------------------------------------------------------------------------

-- The documents this provider's vehicle requires and that they do not currently
-- hold verified and in date. Empty means their papers are in order.
create or replace function public.provider_missing_documents(p_provider uuid)
returns public.provider_document_type[]
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(array_agg(r.document_type order by r.document_type), '{}')
  from public.logistics_providers p
  join public.vehicle_document_requirements r on r.vehicle_type_code = p.vehicle_type_code
  where p.id = p_provider
    and not exists (
      select 1 from public.provider_documents d
      where d.provider_id = p.id
        and d.document_type = r.document_type
        and d.status = 'verified'
        and d.expires_on >= (now() at time zone 'Asia/Manila')::date
    );
$$;

create or replace function public.provider_is_eligible(p_provider uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
           select 1 from public.logistics_providers p
           where p.id = p_provider and p.status = 'verified'
         )
     and cardinality(public.provider_missing_documents(p_provider)) = 0;
$$;

comment on function public.provider_is_eligible(uuid) is
  'Computed on every call from status and document expiry. Deliberately not a '
  'stored flag: a lapsed document must stop new jobs without anyone acting.';

-- ---------------------------------------------------------------------------
-- What a provider may change about themselves
-- ---------------------------------------------------------------------------

create or replace function public.guard_provider_update()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_staff boolean := public.has_any_role('compliance', 'admin');
begin
  -- A session with no JWT is the database owner or a SECURITY DEFINER function
  -- that has done its own checks.
  if auth.uid() is null or current_user not in ('authenticated', 'anon') then
    return new;
  end if;

  if new.status is distinct from old.status
     or new.status_reason is distinct from old.status_reason
     or new.status_changed_by is distinct from old.status_changed_by
     or new.status_changed_at is distinct from old.status_changed_at then
    raise exception 'a provider''s status is set by review, not by editing it'
      using errcode = 'insufficient_privilege';
  end if;

  -- Changing the vehicle changes what was verified. The provider may do it, and
  -- goes back to the queue for it.
  if not v_staff and old.status = 'verified' and (
       new.vehicle_type_code is distinct from old.vehicle_type_code
       or new.plate_number is distinct from old.plate_number
       or new.capacity_kg is distinct from old.capacity_kg
       or new.is_refrigerated is distinct from old.is_refrigerated) then
    new.status := 'pending';
    new.status_reason := 'Vehicle details changed; awaiting re-verification.';
    new.status_changed_by := null;
    new.status_changed_at := now();
  end if;

  return new;
end;
$$;

create trigger logistics_providers_guard_update
  before update on public.logistics_providers
  for each row execute function public.guard_provider_update();

create trigger logistics_providers_touch_updated_at
  before update on public.logistics_providers
  for each row execute function public.touch_updated_at();

-- ---------------------------------------------------------------------------
-- Review
-- ---------------------------------------------------------------------------

create or replace function public.review_provider_document(
  p_document_id uuid,
  p_approve     boolean,
  p_reason      text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_doc record;
begin
  if not public.has_any_role('compliance', 'admin') then
    raise exception 'only compliance may review provider documents'
      using errcode = 'insufficient_privilege';
  end if;

  select d.* into v_doc from public.provider_documents d where d.id = p_document_id for update;
  if not found then
    raise exception 'document not found' using errcode = 'insufficient_privilege';
  end if;

  if v_doc.provider_id = auth.uid() then
    raise exception 'you cannot review your own document'
      using errcode = 'insufficient_privilege';
  end if;
  if v_doc.status <> 'submitted' then
    raise exception 'this document has already been reviewed' using errcode = 'check_violation';
  end if;
  if not p_approve and length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'a rejection must say why' using errcode = 'check_violation';
  end if;
  if p_approve and v_doc.expires_on < (now() at time zone 'Asia/Manila')::date then
    raise exception 'this document has already expired' using errcode = 'check_violation';
  end if;

  update public.provider_documents
     set status = case when p_approve then 'verified' else 'rejected' end::public.provider_document_status,
         reviewed_by = auth.uid(), reviewed_at = now(),
         rejection_reason = case when p_approve then null else btrim(p_reason) end
   where id = p_document_id;
end;
$$;

create or replace function public.set_provider_status(
  p_provider uuid,
  p_status   public.provider_status,
  p_reason   text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_missing public.provider_document_type[];
begin
  if not public.has_any_role('compliance', 'admin') then
    raise exception 'only compliance may verify or suspend a provider'
      using errcode = 'insufficient_privilege';
  end if;
  if p_provider = auth.uid() then
    raise exception 'you cannot decide your own registration'
      using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from public.logistics_providers p where p.id = p_provider) then
    raise exception 'provider not found' using errcode = 'insufficient_privilege';
  end if;

  if p_status = 'verified' then
    -- FR-17: documents are verified before the first job is assigned.
    v_missing := public.provider_missing_documents(p_provider);
    if cardinality(v_missing) > 0 then
      raise exception 'still needed, verified and in date: %', array_to_string(v_missing, ', ')
        using errcode = 'check_violation';
    end if;
  elsif length(btrim(coalesce(p_reason, ''))) = 0 then
    raise exception 'say why' using errcode = 'check_violation';
  end if;

  update public.logistics_providers
     set status = p_status, status_reason = nullif(btrim(coalesce(p_reason, '')), ''),
         status_changed_by = auth.uid(), status_changed_at = now()
   where id = p_provider;

  -- The role is a label for the interface. Nothing below trusts it: every job
  -- function asks provider_is_eligible(), which reads this table, so a stale or
  -- missing role in somebody's token neither grants nor withholds anything.
  if p_status = 'verified' then
    insert into public.user_roles (user_id, role, granted_by)
    values (p_provider, 'logistics_provider', auth.uid())
    on conflict do nothing;
  end if;
end;
$$;

-- ---------------------------------------------------------------------------
-- Audit
-- ---------------------------------------------------------------------------

create trigger logistics_providers_audit
  after insert or update or delete on public.logistics_providers
  for each row execute function public.audit_row_change();

create trigger provider_documents_audit
  after insert or update or delete on public.provider_documents
  for each row execute function public.audit_row_change();

create trigger vehicle_document_requirements_audit
  after insert or update or delete on public.vehicle_document_requirements
  for each row execute function public.audit_row_change();

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------

alter table public.vehicle_types enable row level security;
alter table public.vehicle_document_requirements enable row level security;
alter table public.logistics_providers enable row level security;
alter table public.provider_service_areas enable row level security;
alter table public.provider_documents enable row level security;

create policy "signed-in users read vehicle types"
  on public.vehicle_types for select to authenticated using (true);
create policy "admin writes vehicle types"
  on public.vehicle_types for all to authenticated
  using (public.has_role('admin')) with check (public.has_role('admin'));

create policy "signed-in users read document requirements"
  on public.vehicle_document_requirements for select to authenticated using (true);
create policy "admin writes document requirements"
  on public.vehicle_document_requirements for all to authenticated
  using (public.has_role('admin')) with check (public.has_role('admin'));

create policy "provider reads own registration"
  on public.logistics_providers for select to authenticated
  using ((select auth.uid()) = id);

-- The trading desk assigns jobs, so it has to see who can take them. It does
-- not see their documents.
create policy "staff read providers"
  on public.logistics_providers for select to authenticated
  using (public.has_any_role('compliance', 'admin', 'trading_desk'));

-- Anybody may register themselves, always as pending.
create policy "register self as provider"
  on public.logistics_providers for insert to authenticated
  with check (
    (select auth.uid()) = id
    and status = 'pending'
    and status_changed_by is null
  );

create policy "provider updates own registration"
  on public.logistics_providers for update to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id);

create policy "provider reads own service areas"
  on public.provider_service_areas for select to authenticated
  using ((select auth.uid()) = provider_id);
create policy "staff read service areas"
  on public.provider_service_areas for select to authenticated
  using (public.has_any_role('compliance', 'admin', 'trading_desk'));
create policy "provider sets own service areas"
  on public.provider_service_areas for insert to authenticated
  with check ((select auth.uid()) = provider_id);
create policy "provider removes own service areas"
  on public.provider_service_areas for delete to authenticated
  using ((select auth.uid()) = provider_id);

create policy "provider reads own documents"
  on public.provider_documents for select to authenticated
  using ((select auth.uid()) = provider_id);
create policy "compliance reads provider documents"
  on public.provider_documents for select to authenticated
  using (public.has_any_role('compliance', 'admin'));

-- A provider files a document as submitted, in their own folder. Review is the
-- function above; there is no update policy, so a document cannot be edited
-- into a verified one or have its expiry date pushed back.
create policy "provider submits own documents"
  on public.provider_documents for insert to authenticated
  with check (
    (select auth.uid()) = provider_id
    and status = 'submitted'
    and reviewed_by is null
    and storage_path like (select auth.uid())::text || '/%'
  );

-- ---------------------------------------------------------------------------
-- Storage: licence, registration and insurance images
-- ---------------------------------------------------------------------------

insert into storage.buckets (id, name, public)
values ('provider-documents', 'provider-documents', false)
on conflict (id) do nothing;

create policy "provider uploads own documents"
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'provider-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "provider reads own document images"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'provider-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "compliance reads provider document images"
  on storage.objects for select to authenticated
  using (
    bucket_id = 'provider-documents'
    and public.has_any_role('compliance', 'admin')
  );
