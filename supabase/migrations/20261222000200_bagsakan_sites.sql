-- M3: bagsakan sites, who works at them, and the reference data intake needs.
--
-- platform_prices used the region as a stand-in for the site "until sites exist
-- at M3". They exist now. A site belongs to exactly one region, so prices stay
-- keyed to the region and a site reads its region's price.

create table public.bagsakan_sites (
  id                 uuid primary key default gen_random_uuid(),
  name               text not null,
  region_code        text not null references public.regions (code) on delete restrict,
  barangay           text not null,
  city_municipality  text not null,
  province           text not null,
  is_active          boolean not null default true,
  created_at         timestamptz not null default now(),
  updated_at         timestamptz not null default now(),

  constraint bagsakan_sites_name_not_blank check (length(btrim(name)) > 0)
);

create unique index bagsakan_sites_name_unique on public.bagsakan_sites (lower(name));
create index bagsakan_sites_region_idx on public.bagsakan_sites (region_code);

-- ---------------------------------------------------------------------------
-- Staff
-- ---------------------------------------------------------------------------
--
-- The bagsakan_operator role says what somebody may do; this says where. An
-- operator at one site has no business recording intake, or reading inventory,
-- at another.

create table public.site_staff (
  id           uuid primary key default gen_random_uuid(),
  site_id      uuid not null references public.bagsakan_sites (id) on delete cascade,
  user_id      uuid not null references public.profiles (id) on delete cascade,
  assigned_by  uuid not null references auth.users (id),
  assigned_at  timestamptz not null default now(),
  removed_at   timestamptz,
  removed_by   uuid references auth.users (id),

  constraint site_staff_removal_attributed
    check ((removed_at is null) = (removed_by is null))
);

-- Removed assignments are kept, like revoked role grants, so who could act at a
-- site on a given day stays answerable.
create unique index site_staff_active_unique
  on public.site_staff (site_id, user_id)
  where removed_at is null;

create index site_staff_user_idx on public.site_staff (user_id);

-- SECURITY DEFINER so policies on other tables can ask the question without
-- every one of them needing read access to the staff list.
create or replace function public.is_site_staff(p_site uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public.has_role('bagsakan_operator')
     and exists (
       select 1 from public.site_staff s
       where s.site_id = p_site
         and s.user_id = auth.uid()
         and s.removed_at is null
     );
$$;

comment on function public.is_site_staff(uuid) is
  'True when the caller holds the operator role AND is assigned to this site. '
  'Both are required: a role without a site, or a stale assignment after the '
  'role is revoked, grants nothing.';

-- ---------------------------------------------------------------------------
-- Grading standards
-- ---------------------------------------------------------------------------
--
-- FR-14 requires each assessment to record the standard applied. PRD Q11 (which
-- standard, per commodity) is unanswered, so none is seeded: a made-up grade
-- scale would decide what farmers are paid. Operations records the real ones.

create table public.grading_standards (
  id            uuid primary key default gen_random_uuid(),
  commodity_id  uuid not null references public.commodities (id) on delete cascade,
  name          text not null,
  -- Best grade first. Order matters to people reading it, not to the system.
  grades        text[] not null,
  is_active     boolean not null default true,
  created_by    uuid references auth.users (id),
  created_at    timestamptz not null default now(),

  constraint grading_standards_name_not_blank check (length(btrim(name)) > 0),
  constraint grading_standards_has_grades check (array_length(grades, 1) >= 1)
);

create unique index grading_standards_unique
  on public.grading_standards (commodity_id, lower(name));

comment on table public.grading_standards is
  'The grade scales intake may apply. Deliberately unseeded pending PRD Q11.';

-- ---------------------------------------------------------------------------
-- How long a lot may sit
-- ---------------------------------------------------------------------------
--
-- FR-15 flags lots past a per-commodity age threshold. The default is a setting
-- and a commodity may override it. Both numbers are operations' to set.

create table public.commodity_hold_limits (
  commodity_id  uuid primary key references public.commodities (id) on delete cascade,
  max_hours     int not null,
  updated_by    uuid references auth.users (id),
  updated_at    timestamptz not null default now(),

  constraint commodity_hold_limits_positive check (max_hours > 0)
);

insert into public.platform_settings (key, value, description) values
  ('inventory_age_flag_hours', '72',
   'PLACEHOLDER. Hours after intake at which a lot is flagged as ageing (FR-15), '
   'unless the commodity has its own limit. Operations has not set this.'),
  ('write_off_approval_threshold_php', '5000',
   'PLACEHOLDER. A write-off valued above this needs a second person to approve '
   'it (FR-16). Also the most one person may write off unreviewed in 24 hours.');

create or replace function public.hold_limit_hours(p_commodity_id uuid)
returns int
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select l.max_hours from public.commodity_hold_limits l
      where l.commodity_id = p_commodity_id),
    public.setting_int('inventory_age_flag_hours', 72)
  );
$$;

-- ---------------------------------------------------------------------------
-- Triggers
-- ---------------------------------------------------------------------------

create trigger bagsakan_sites_touch_updated_at
  before update on public.bagsakan_sites
  for each row execute function public.touch_updated_at();

create trigger bagsakan_sites_audit
  after insert or update or delete on public.bagsakan_sites
  for each row execute function public.audit_row_change();

create trigger site_staff_audit
  after insert or update or delete on public.site_staff
  for each row execute function public.audit_row_change();

create trigger grading_standards_audit
  after insert or update or delete on public.grading_standards
  for each row execute function public.audit_row_change();

create trigger commodity_hold_limits_audit
  after insert or update or delete on public.commodity_hold_limits
  for each row execute function public.audit_row_change();

-- ---------------------------------------------------------------------------
-- Row-level security
-- ---------------------------------------------------------------------------

alter table public.bagsakan_sites enable row level security;
alter table public.site_staff enable row level security;
alter table public.grading_standards enable row level security;
alter table public.commodity_hold_limits enable row level security;

-- Where the trading posts are is not a secret: a farmer needs it to deliver.
create policy "signed-in users read sites"
  on public.bagsakan_sites for select to authenticated using (true);

create policy "admin writes sites"
  on public.bagsakan_sites for all to authenticated
  using (public.has_role('admin')) with check (public.has_role('admin'));

create policy "read own site assignments"
  on public.site_staff for select to authenticated
  using ((select auth.uid()) = user_id);

create policy "admin and compliance read site assignments"
  on public.site_staff for select to authenticated
  using (public.has_any_role('admin', 'compliance'));

-- An administrator assigns staff, in their own name, and never themselves: the
-- same rule as role grants, for the same reason.
create policy "admin assigns site staff"
  on public.site_staff for insert to authenticated
  with check (
    public.has_role('admin')
    and assigned_by = (select auth.uid())
    and user_id <> (select auth.uid())
  );

create policy "admin removes site staff"
  on public.site_staff for update to authenticated
  using (public.has_role('admin'))
  with check (public.has_role('admin'));

create policy "signed-in users read grading standards"
  on public.grading_standards for select to authenticated using (true);

-- The trading desk owns what a grade means, because it owns what a grade pays.
-- Operators apply a standard; they do not write one.
create policy "trading desk writes grading standards"
  on public.grading_standards for insert to authenticated
  with check (
    public.has_any_role('trading_desk', 'admin')
    and created_by = (select auth.uid())
  );

create policy "trading desk retires grading standards"
  on public.grading_standards for update to authenticated
  using (public.has_any_role('trading_desk', 'admin'))
  with check (public.has_any_role('trading_desk', 'admin'));

create policy "signed-in users read hold limits"
  on public.commodity_hold_limits for select to authenticated using (true);

create policy "trading desk writes hold limits"
  on public.commodity_hold_limits for all to authenticated
  using (public.has_any_role('trading_desk', 'admin'))
  with check (public.has_any_role('trading_desk', 'admin'));

-- ---------------------------------------------------------------------------
-- A standard, once written, means what it meant
-- ---------------------------------------------------------------------------
--
-- Intake records point at the standard they applied. Rewording a standard's
-- grades afterwards would restate every assessment made under it, so a standard
-- can be retired but not edited: publish a new one instead.

create or replace function public.guard_grading_standard_edit()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.commodity_id is distinct from old.commodity_id
     or new.name is distinct from old.name
     or new.grades is distinct from old.grades then
    raise exception
      'a grading standard cannot be edited once written: retire it and add a new one'
      using errcode = 'insufficient_privilege';
  end if;
  return new;
end;
$$;

create trigger grading_standards_guard_edit
  before update on public.grading_standards
  for each row execute function public.guard_grading_standard_edit();
