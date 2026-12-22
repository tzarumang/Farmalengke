import 'server-only';

import { getVerifiedUserId } from '@/features/profile/data';
import { createClient } from '@/lib/supabase/server';

import type {
  Job,
  JobCandidate,
  JobEvent,
  Provider,
  ProviderDocument,
  ProviderDocumentType,
  VehicleType,
} from './schema';

type Embedded<T> = T | T[] | null;

function one<T>(value: Embedded<T> | undefined): T | null {
  if (!value) return null;
  return Array.isArray(value) ? (value[0] ?? null) : value;
}

function many<T>(value: Embedded<T> | undefined): T[] {
  if (!value) return [];
  return Array.isArray(value) ? value : [value];
}

type Client = Awaited<ReturnType<typeof createClient>>;

/** Today's date in Manila, as the database compares expiry dates. */
function manilaToday(): string {
  return new Intl.DateTimeFormat('en-CA', { timeZone: 'Asia/Manila' }).format(new Date());
}

export async function listVehicleTypes(): Promise<VehicleType[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('vehicle_types')
    .select('code, name_en, name_fil')
    .eq('is_active', true)
    .order('sort_order');
  if (error || !data) return [];
  return (data as unknown as { code: string; name_en: string; name_fil: string }[]).map((r) => ({
    code: r.code,
    nameEn: r.name_en,
    nameFil: r.name_fil,
  }));
}

interface DocumentRow {
  id: string;
  document_type: ProviderDocumentType;
  storage_path: string;
  expires_on: string;
  status: ProviderDocument['status'];
  rejection_reason: string | null;
  created_at: string;
}

interface ProviderRow {
  id: string;
  vehicle_type_code: string;
  plate_number: string;
  capacity_kg: number;
  is_refrigerated: boolean;
  shares_location: boolean;
  status: Provider['status'];
  status_reason: string | null;
  profiles?: Embedded<{ display_name: string | null; mobile_number: string }>;
  provider_service_areas: Embedded<{ region_code: string }>;
  provider_documents: Embedded<DocumentRow>;
}

const PROVIDER_COLUMNS =
  'id, vehicle_type_code, plate_number, capacity_kg, is_refrigerated, shares_location, status, ' +
  'status_reason, provider_service_areas(region_code), ' +
  'provider_documents(id, document_type, storage_path, expires_on, status, rejection_reason, created_at)';

async function toProvider(
  supabase: Client,
  row: ProviderRow,
  withDocumentLinks: boolean,
): Promise<Provider> {
  const today = manilaToday();
  const rows = many(row.provider_documents).sort((a, b) =>
    b.created_at.localeCompare(a.created_at),
  );

  const documents = await Promise.all(
    rows.map(async (d): Promise<ProviderDocument> => {
      let url: string | null = null;
      if (withDocumentLinks && d.status === 'submitted') {
        const { data } = await supabase.storage
          .from('provider-documents')
          .createSignedUrl(d.storage_path, 300);
        url = data?.signedUrl ?? null;
      }
      return {
        id: d.id,
        type: d.document_type,
        expiresOn: d.expires_on,
        status: d.status,
        rejectionReason: d.rejection_reason,
        isExpired: d.expires_on < today,
        url,
      };
    }),
  );

  const { data: missing } = await supabase.rpc('provider_missing_documents', {
    p_provider: row.id,
  });

  const profile = one(row.profiles);
  return {
    id: row.id,
    displayName: profile?.display_name ?? null,
    mobileNumber: profile?.mobile_number ?? null,
    vehicleTypeCode: row.vehicle_type_code,
    plateNumber: row.plate_number,
    capacityKg: Number(row.capacity_kg),
    isRefrigerated: row.is_refrigerated,
    sharesLocation: row.shares_location,
    status: row.status,
    statusReason: row.status_reason,
    serviceRegions: many(row.provider_service_areas).map((a) => a.region_code),
    documents,
    missingDocuments: (missing ?? []) as ProviderDocumentType[],
  };
}

/** The signed-in person's own provider registration, if they have one. */
export async function getOwnProvider(): Promise<Provider | null> {
  const userId = await getVerifiedUserId();
  if (!userId) return null;

  const supabase = await createClient();
  const { data, error } = await supabase
    .from('logistics_providers')
    .select(PROVIDER_COLUMNS)
    .eq('id', userId)
    .maybeSingle();

  if (error || !data) return null;
  return toProvider(supabase, data as unknown as ProviderRow, false);
}

/**
 * Providers with something for a reviewer to do: a registration not yet
 * verified, or a document waiting. Compliance only — the document policies
 * return nothing to anybody else.
 */
export async function listProvidersForReview(): Promise<Provider[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('logistics_providers')
    .select(`${PROVIDER_COLUMNS}, profiles(display_name, mobile_number)`)
    .order('created_at');

  if (error || !data) return [];

  const providers = await Promise.all(
    (data as unknown as ProviderRow[]).map((row) => toProvider(supabase, row, true)),
  );
  return providers.filter(
    (p) => p.status !== 'verified' || p.documents.some((d) => d.status === 'submitted'),
  );
}

interface JobRow {
  id: string;
  site_id: string;
  destination_barangay: string;
  destination_city: string;
  destination_province: string;
  weight_kg: number;
  required_vehicle_type: string | null;
  requires_refrigeration: boolean;
  window_start: string;
  window_end: string;
  payment_amount: number;
  status: Job['status'];
  offered_to: string | null;
  provider_id: string | null;
  failure_reason: string | null;
  commodities: Embedded<{ name_en: string }>;
  bagsakan_sites: Embedded<{ name: string; barangay: string; city_municipality: string }>;
  delivery_job_events?: Embedded<{ status: Job['status']; occurred_at: string; note: string | null }>;
  delivery_job_locations?: Embedded<{ latitude: number; longitude: number; recorded_at: string }>;
  delivery_proofs?: Embedded<{
    recipient_name: string;
    evidence_kind: 'signature' | 'photo';
    evidence_path: string;
    captured_at: string;
    confirmed_at: string | null;
  }>;
}

const JOB_COLUMNS =
  'id, site_id, destination_barangay, destination_city, destination_province, weight_kg, ' +
  'required_vehicle_type, requires_refrigeration, window_start, window_end, payment_amount, ' +
  'status, offered_to, provider_id, failure_reason, commodities(name_en), ' +
  'bagsakan_sites(name, barangay, city_municipality)';

const JOB_DETAIL_COLUMNS =
  `${JOB_COLUMNS}, delivery_job_events(status, occurred_at, note), ` +
  'delivery_job_locations(latitude, longitude, recorded_at), ' +
  'delivery_proofs(recipient_name, evidence_kind, evidence_path, captured_at, confirmed_at)';

async function toJob(supabase: Client, row: JobRow, withProofLink: boolean): Promise<Job> {
  const site = one(row.bagsakan_sites);
  const events: JobEvent[] = many(row.delivery_job_events)
    .map((e) => ({ status: e.status, occurredAt: e.occurred_at, note: e.note }))
    .sort((a, b) => a.occurredAt.localeCompare(b.occurredAt));
  const latest = many(row.delivery_job_locations).sort((a, b) =>
    b.recorded_at.localeCompare(a.recorded_at),
  )[0];
  const proofRow = one(row.delivery_proofs);

  let proofUrl: string | null = null;
  if (withProofLink && proofRow) {
    const { data } = await supabase.storage
      .from('delivery-proofs')
      .createSignedUrl(proofRow.evidence_path, 300);
    proofUrl = data?.signedUrl ?? null;
  }

  return {
    id: row.id,
    siteId: row.site_id,
    siteName: site?.name ?? 'Bagsakan',
    pickup: site ? `${site.name}, ${site.barangay}, ${site.city_municipality}` : 'Bagsakan',
    destination: `${row.destination_barangay}, ${row.destination_city}, ${row.destination_province}`,
    commodityName: one(row.commodities)?.name_en ?? 'Produce',
    weightKg: Number(row.weight_kg),
    requiredVehicleType: row.required_vehicle_type,
    requiresRefrigeration: row.requires_refrigeration,
    windowStart: row.window_start,
    windowEnd: row.window_end,
    paymentAmount: Number(row.payment_amount),
    status: row.status,
    isOfferedToSomeone: row.offered_to !== null,
    hasProvider: row.provider_id !== null,
    failureReason: row.failure_reason,
    events,
    lastLocation: latest
      ? {
          latitude: Number(latest.latitude),
          longitude: Number(latest.longitude),
          recordedAt: latest.recorded_at,
        }
      : null,
    proof: proofRow
      ? {
          recipientName: proofRow.recipient_name,
          evidenceKind: proofRow.evidence_kind,
          capturedAt: proofRow.captured_at,
          confirmedAt: proofRow.confirmed_at,
          url: proofUrl,
        }
      : null,
  };
}

/**
 * Open jobs on offer to the signed-in provider.
 *
 * The filter is the database's, not this query's: the read policy shows an open
 * job only to a provider who is eligible today, whose vehicle fits, and who has
 * not declined it. A job somebody else accepts stops being open and so drops
 * out of everyone else's result.
 */
export async function listOfferedJobs(): Promise<Job[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('delivery_jobs')
    .select(JOB_COLUMNS)
    .eq('status', 'open')
    .order('window_start');
  if (error || !data) return [];
  return Promise.all((data as unknown as JobRow[]).map((row) => toJob(supabase, row, false)));
}

/** Jobs the signed-in provider has accepted, newest first. */
export async function listOwnJobs(): Promise<Job[]> {
  const userId = await getVerifiedUserId();
  if (!userId) return [];

  const supabase = await createClient();
  const { data, error } = await supabase
    .from('delivery_jobs')
    .select(JOB_DETAIL_COLUMNS)
    .eq('provider_id', userId)
    .order('window_start', { ascending: false })
    .limit(30);
  if (error || !data) return [];
  return Promise.all((data as unknown as JobRow[]).map((row) => toJob(supabase, row, false)));
}

/** Deliveries on their way to the signed-in buyer (FR-19). */
export async function listBuyerDeliveries(): Promise<Job[]> {
  const userId = await getVerifiedUserId();
  if (!userId) return [];

  const supabase = await createClient();
  const { data, error } = await supabase
    .from('delivery_jobs')
    .select(JOB_DETAIL_COLUMNS)
    .eq('buyer_id', userId)
    .order('window_start', { ascending: false })
    .limit(30);
  if (error || !data) return [];
  return Promise.all((data as unknown as JobRow[]).map((row) => toJob(supabase, row, true)));
}

export async function listSiteJobs(siteId: string): Promise<Job[]> {
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('delivery_jobs')
    .select(JOB_DETAIL_COLUMNS)
    .eq('site_id', siteId)
    .order('created_at', { ascending: false })
    .limit(40);
  if (error || !data) return [];
  return Promise.all((data as unknown as JobRow[]).map((row) => toJob(supabase, row, false)));
}

/** Who could take a job: eligible today, vehicle fits, has not declined. Names only. */
export async function listJobCandidates(jobId: string): Promise<JobCandidate[]> {
  const supabase = await createClient();
  const { data, error } = await supabase.rpc('providers_for_job', { p_job_id: jobId });
  if (error || !data) return [];
  return (
    data as {
      provider_id: string;
      display_name: string | null;
      vehicle_type_code: string;
      capacity_kg: number;
    }[]
  ).map((row) => ({
    providerId: row.provider_id,
    displayName: row.display_name,
    vehicleTypeCode: row.vehicle_type_code,
    capacityKg: Number(row.capacity_kg),
  }));
}

export async function getAssignmentMode(): Promise<'first_come' | 'assigned'> {
  const supabase = await createClient();
  const { data } = await supabase
    .from('platform_settings')
    .select('value')
    .eq('key', 'logistics_assignment_mode')
    .maybeSingle();
  return (data as { value?: string } | null)?.value === 'assigned' ? 'assigned' : 'first_come';
}
