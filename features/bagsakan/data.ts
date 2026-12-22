import 'server-only';

import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';
import { createClient } from '@/lib/supabase/server';

import type {
  GradingStandard,
  IncomingTransfer,
  Intake,
  LossReport,
  Lot,
  Site,
  SyncConflict,
  WriteOff,
} from './schema';

type Embedded<T> = T | T[] | null;

function one<T>(value: Embedded<T> | undefined): T | null {
  if (!value) return null;
  return Array.isArray(value) ? (value[0] ?? null) : value;
}

interface SiteRow {
  id: string;
  name: string;
  region_code: string;
  barangay: string;
  city_municipality: string;
  province: string;
  is_active: boolean;
}

const SITE_COLUMNS = 'id, name, region_code, barangay, city_municipality, province, is_active';

function toSite(row: SiteRow): Site {
  return {
    id: row.id,
    name: row.name,
    regionCode: row.region_code,
    barangay: row.barangay,
    cityMunicipality: row.city_municipality,
    province: row.province,
    isActive: row.is_active,
  };
}

export async function listAllSites(): Promise<Site[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.from('bagsakan_sites').select(SITE_COLUMNS).order('name');
  if (error || !data) return [];
  return (data as unknown as SiteRow[]).map(toSite);
}

/**
 * The sites the signed-in person may work at.
 *
 * An operator gets the sites they are assigned to; the trading desk and
 * administrators oversee all of them. The database decides the same thing
 * independently for every read and write — this only shapes the menu.
 */
export async function listWorkSites(): Promise<Site[]> {
  const userId = await getVerifiedUserId();
  if (!userId) return [];

  const roles = await getVerifiedRoles();
  if (roles.includes('trading_desk') || roles.includes('admin')) {
    return (await listAllSites()).filter((s) => s.isActive);
  }

  const supabase = await createClient();
  const { data, error } = await supabase
    .from('site_staff')
    .select(`bagsakan_sites(${SITE_COLUMNS})`)
    .eq('user_id', userId)
    .is('removed_at', null);

  if (error || !data) return [];
  return (data as unknown as { bagsakan_sites: Embedded<SiteRow> }[])
    .map((row) => one(row.bagsakan_sites))
    .filter((row): row is SiteRow => row !== null && row.is_active)
    .map(toSite);
}

export async function listGradingStandards(includeRetired = false): Promise<GradingStandard[]> {
  const supabase = await createClient();
  let query = supabase
    .from('grading_standards')
    .select('id, commodity_id, name, grades, is_active')
    .order('name');
  if (!includeRetired) query = query.eq('is_active', true);

  const { data, error } = await query;
  if (error || !data) return [];
  return (
    data as unknown as {
      id: string;
      commodity_id: string;
      name: string;
      grades: string[];
      is_active: boolean;
    }[]
  ).map((row) => ({
    id: row.id,
    commodityId: row.commodity_id,
    name: row.name,
    grades: row.grades,
    isActive: row.is_active,
  }));
}

interface IntakeRow {
  id: string;
  site_id: string;
  farmer_name: string | null;
  match_kind: Intake['matchKind'];
  gross_weight_kg: number;
  tare_weight_kg: number;
  net_weight_kg: number;
  grading_standard_name: string;
  grade: string;
  arrived_at: string;
  status: Intake['status'];
  photo_path: string | null;
  receipt_no: string | null;
  farmer_note: string | null;
  void_reason: string | null;
  commodities: Embedded<{ name_en: string }>;
  bagsakan_sites: Embedded<{ name: string }>;
}

const INTAKE_COLUMNS =
  'id, site_id, farmer_name, match_kind, gross_weight_kg, tare_weight_kg, net_weight_kg, ' +
  'grading_standard_name, grade, arrived_at, status, photo_path, receipt_no, farmer_note, ' +
  'void_reason, commodities(name_en), bagsakan_sites(name)';

function toIntake(row: IntakeRow, photoUrl: string | null): Intake {
  return {
    id: row.id,
    siteId: row.site_id,
    siteName: one(row.bagsakan_sites)?.name ?? null,
    farmerName: row.farmer_name,
    commodityName: one(row.commodities)?.name_en ?? 'Produce',
    matchKind: row.match_kind,
    grossWeightKg: Number(row.gross_weight_kg),
    tareWeightKg: Number(row.tare_weight_kg),
    netWeightKg: Number(row.net_weight_kg),
    gradingStandardName: row.grading_standard_name,
    grade: row.grade,
    arrivedAt: row.arrived_at,
    status: row.status,
    hasPhoto: row.photo_path !== null,
    photoUrl,
    receiptNo: row.receipt_no,
    farmerNote: row.farmer_note,
    voidReason: row.void_reason,
  };
}

/** Recent intakes at one site. Row-level security returns nothing for a site that is not the caller's. */
export async function listSiteIntakes(siteId: string): Promise<Intake[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('intakes')
    .select(INTAKE_COLUMNS)
    .eq('site_id', siteId)
    .order('arrived_at', { ascending: false })
    .limit(50);

  if (error || !data) return [];
  return (data as unknown as IntakeRow[]).map((row) => toIntake(row, null));
}

/**
 * The signed-in farmer's own deliveries.
 *
 * A delivery still waiting for an answer carries a short-lived link to the
 * photograph, so the farmer can see what they are being asked to agree to. The
 * storage policy is what actually permits that read; a link is only minted for
 * the farmer's own rows.
 */
export async function listOwnIntakes(): Promise<Intake[]> {
  const userId = await getVerifiedUserId();
  if (!userId) return [];

  const supabase = await createClient();
  const { data, error } = await supabase
    .from('intakes')
    .select(INTAKE_COLUMNS)
    .eq('farmer_id', userId)
    .order('arrived_at', { ascending: false })
    .limit(50);

  if (error || !data) return [];

  const rows = data as unknown as IntakeRow[];
  return Promise.all(
    rows.map(async (row) => {
      if (row.status !== 'recorded' || !row.photo_path) return toIntake(row, null);
      const { data: signed } = await supabase.storage
        .from('intake-photos')
        .createSignedUrl(row.photo_path, 300);
      return toIntake(row, signed?.signedUrl ?? null);
    }),
  );
}

export async function listOpenConflicts(siteId: string): Promise<SyncConflict[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('intake_sync_conflicts')
    .select('id, kind, detected_at, submitted, existing_intake_id')
    .eq('site_id', siteId)
    .is('resolution', null)
    .order('detected_at');

  if (error || !data) return [];
  return (
    data as unknown as {
      id: string;
      kind: SyncConflict['kind'];
      detected_at: string;
      submitted: { gross_weight_kg?: number; grade?: string } | null;
      existing_intake_id: string;
    }[]
  ).map((row) => ({
    id: row.id,
    kind: row.kind,
    detectedAt: row.detected_at,
    submittedGrossKg:
      typeof row.submitted?.gross_weight_kg === 'number' ? row.submitted.gross_weight_kg : null,
    submittedGrade: typeof row.submitted?.grade === 'string' ? row.submitted.grade : null,
    existingIntakeId: row.existing_intake_id,
  }));
}

interface LotRow {
  id: string;
  site_id: string;
  commodity_id: string;
  grade: string;
  quantity_kg: number;
  received_at: string;
  order_line_id: string | null;
  commodities: Embedded<{ name_en: string }>;
}

/**
 * Stock on hand at one site, oldest first, each lot marked if it has sat longer
 * than its commodity allows (FR-15).
 */
export async function listSiteLots(siteId: string): Promise<Lot[]> {
  const supabase = await createClient();

  const [lots, limits, fallback] = await Promise.all([
    supabase
      .from('inventory_lots')
      .select(
        'id, site_id, commodity_id, grade, quantity_kg, received_at, order_line_id, commodities(name_en)',
      )
      .eq('site_id', siteId)
      .gt('quantity_kg', 0)
      .order('received_at'),
    supabase.from('commodity_hold_limits').select('commodity_id, max_hours'),
    supabase
      .from('platform_settings')
      .select('value')
      .eq('key', 'inventory_age_flag_hours')
      .maybeSingle(),
  ]);

  if (lots.error || !lots.data) return [];

  const perCommodity = new Map<string, number>();
  for (const row of (limits.data ?? []) as unknown as {
    commodity_id: string;
    max_hours: number;
  }[]) {
    perCommodity.set(row.commodity_id, row.max_hours);
  }
  const parsedFallback = Number((fallback.data as { value?: string } | null)?.value);
  const fallbackHours = Number.isFinite(parsedFallback) && parsedFallback > 0 ? parsedFallback : 72;

  const now = Date.now();
  return (lots.data as unknown as LotRow[]).map((row) => {
    const ageHours = Math.max(0, (now - new Date(row.received_at).getTime()) / 3_600_000);
    const limitHours = perCommodity.get(row.commodity_id) ?? fallbackHours;
    return {
      id: row.id,
      siteId: row.site_id,
      commodityId: row.commodity_id,
      commodityName: one(row.commodities)?.name_en ?? 'Produce',
      grade: row.grade,
      quantityKg: Number(row.quantity_kg),
      receivedAt: row.received_at,
      ageHours,
      isAgeing: ageHours > limitHours,
      limitHours,
      orderLineId: row.order_line_id,
    };
  });
}

export async function listIncomingTransfers(siteId: string): Promise<IncomingTransfer[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('inventory_transfers')
    .select('id, grade, quantity_kg, reason, sent_at, commodities(name_en)')
    .eq('to_site_id', siteId)
    .is('received_at', null)
    .order('sent_at');

  if (error || !data) return [];
  return (
    data as unknown as {
      id: string;
      grade: string;
      quantity_kg: number;
      reason: string;
      sent_at: string;
      commodities: Embedded<{ name_en: string }>;
    }[]
  ).map((row) => ({
    id: row.id,
    commodityName: one(row.commodities)?.name_en ?? 'Produce',
    grade: row.grade,
    quantityKg: Number(row.quantity_kg),
    reason: row.reason,
    sentAt: row.sent_at,
  }));
}

interface WriteOffRow {
  id: string;
  quantity_kg: number;
  reason: string;
  responsible_stage: WriteOff['stage'];
  estimated_value: number | null;
  status: WriteOff['status'];
  requested_at: string;
  requested_by: string;
  decision_note: string | null;
  bagsakan_sites: Embedded<{ name: string }>;
  inventory_lots: Embedded<{ grade: string; commodities: Embedded<{ name_en: string }> }>;
}

const WRITE_OFF_COLUMNS =
  'id, quantity_kg, reason, responsible_stage, estimated_value, status, requested_at, ' +
  'requested_by, decision_note, bagsakan_sites(name), inventory_lots(grade, commodities(name_en))';

function toWriteOff(row: WriteOffRow, userId: string | null): WriteOff {
  const lot = one(row.inventory_lots);
  return {
    id: row.id,
    siteName: one(row.bagsakan_sites)?.name ?? null,
    commodityName: one(lot?.commodities)?.name_en ?? 'Produce',
    grade: lot?.grade ?? '',
    quantityKg: Number(row.quantity_kg),
    reason: row.reason,
    stage: row.responsible_stage,
    estimatedValue: row.estimated_value === null ? null : Number(row.estimated_value),
    status: row.status,
    requestedAt: row.requested_at,
    requestedByMe: row.requested_by === userId,
    decisionNote: row.decision_note,
  };
}

export async function listSiteWriteOffs(siteId: string): Promise<WriteOff[]> {
  const userId = await getVerifiedUserId();
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('write_offs')
    .select(WRITE_OFF_COLUMNS)
    .eq('site_id', siteId)
    .order('requested_at', { ascending: false })
    .limit(30);

  if (error || !data) return [];
  return (data as unknown as WriteOffRow[]).map((row) => toWriteOff(row, userId));
}

/** Every write-off waiting on a second person, across sites. Trading desk only, by policy. */
export async function listPendingWriteOffs(): Promise<WriteOff[]> {
  const userId = await getVerifiedUserId();
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('write_offs')
    .select(WRITE_OFF_COLUMNS)
    .eq('status', 'pending_approval')
    .order('requested_at');

  if (error || !data) return [];
  return (data as unknown as WriteOffRow[]).map((row) => toWriteOff(row, userId));
}

/** Loss against intake over the last 30 days, for PRD goal G2. */
export async function getLossReport(siteId: string): Promise<LossReport | null> {
  const supabase = await createClient();
  const to = new Date();
  const from = new Date(to.getTime() - 30 * 24 * 3_600_000);

  const { data, error } = await supabase.rpc('site_loss_report', {
    p_site_id: siteId,
    p_from: from.toISOString(),
    p_to: to.toISOString(),
  });

  const row = (Array.isArray(data) ? data[0] : data) as
    | { received_kg: number; written_off_kg: number; loss_rate: number | null }
    | null
    | undefined;
  if (error || !row) return null;

  return {
    receivedKg: Number(row.received_kg),
    writtenOffKg: Number(row.written_off_kg),
    lossRate: row.loss_rate === null ? null : Number(row.loss_rate),
  };
}

export interface StaffMember {
  assignmentId: string;
  siteId: string;
  displayName: string | null;
  mobileNumber: string;
}

/** Current staff, by site. Administrators only: nobody else can read other people's assignments. */
export async function listSiteStaff(): Promise<StaffMember[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('site_staff')
    .select('id, site_id, profiles(display_name, mobile_number)')
    .is('removed_at', null);

  if (error || !data) return [];
  return (
    data as unknown as {
      id: string;
      site_id: string;
      profiles: Embedded<{ display_name: string | null; mobile_number: string }>;
    }[]
  ).map((row) => ({
    assignmentId: row.id,
    siteId: row.site_id,
    displayName: one(row.profiles)?.display_name ?? null,
    mobileNumber: one(row.profiles)?.mobile_number ?? '',
  }));
}

export async function listHoldLimits(): Promise<{ commodityId: string; maxHours: number }[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('commodity_hold_limits')
    .select('commodity_id, max_hours');
  if (error || !data) return [];
  return (data as unknown as { commodity_id: string; max_hours: number }[]).map((row) => ({
    commodityId: row.commodity_id,
    maxHours: row.max_hours,
  }));
}
