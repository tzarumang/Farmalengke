'use server';

import { revalidatePath } from 'next/cache';

import { getVerifiedUserId } from '@/features/profile/data';
import { createClient } from '@/lib/supabase/server';

import {
  jobInputSchema,
  proofInputSchema,
  providerDocumentInputSchema,
  providerInputSchema,
} from './schema';

export interface LogisticsState {
  error?: string;
  message?: string;
  fieldErrors?: Record<string, string>;
}

const SESSION_EXPIRED = 'Your session has expired. Sign in again.';

function collectFieldErrors(issues: { path: PropertyKey[]; message: string }[]) {
  const fieldErrors: Record<string, string> = {};
  for (const issue of issues) {
    const key = String(issue.path[0] ?? 'form');
    fieldErrors[key] ??= issue.message;
  }
  return fieldErrors;
}

/**
 * The database's own refusals are written as sentences for the person reading
 * them ("only 12.000 kg of this lot is on hand"), and are raised with one of
 * three codes. Only those are passed through. Anything else — an unknown
 * function, a type error, an expired token, a constraint name — describes the
 * system rather than the request, and gets the fallback.
 */
const REFUSAL_CODES = new Set(['23514', '42501', 'P0001']);

function refusal(
  error: { message?: string; code?: string } | null | undefined,
  fallback: string,
): string {
  const message = error?.message;
  if (!message || !error?.code || !REFUSAL_CODES.has(error.code)) return fallback;
  if (/violates|constraint|relation|column|syntax|permission denied|row-level|schema|function/i.test(message)) {
    return fallback;
  }
  return message.charAt(0).toUpperCase() + message.slice(1) + (/[.!?]$/.test(message) ? '' : '.');
}

// ---------------------------------------------------------------------------
// Registration (FR-17)
// ---------------------------------------------------------------------------

/**
 * Registers the signed-in person as a provider, or updates their vehicle.
 *
 * The id comes from the session. Status is never sent: a new registration is
 * pending by policy, and changing the vehicle on a verified one returns it to
 * pending by trigger, because what was verified is no longer what is driven.
 */
export async function saveProvider(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  const userId = await getVerifiedUserId();
  if (!userId) return { error: SESSION_EXPIRED };

  const parsed = providerInputSchema.safeParse({
    vehicleTypeCode: formData.get('vehicleTypeCode'),
    plateNumber: formData.get('plateNumber'),
    capacityKg: formData.get('capacityKg'),
    isRefrigerated: formData.get('isRefrigerated') === 'on',
    serviceRegions: formData.getAll('serviceRegions').map(String),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }
  const v = parsed.data;

  const supabase = await createClient();
  const vehicle = {
    vehicle_type_code: v.vehicleTypeCode,
    plate_number: v.plateNumber.toUpperCase(),
    capacity_kg: v.capacityKg,
    is_refrigerated: v.isRefrigerated,
  };

  const { data: existing } = await supabase
    .from('logistics_providers')
    .select('id')
    .eq('id', userId)
    .maybeSingle();

  const { error } = existing
    ? await supabase.from('logistics_providers').update(vehicle).eq('id', userId)
    : await supabase.from('logistics_providers').insert({ id: userId, ...vehicle });
  if (error) return { error: refusal(error, 'Could not save your registration.') };

  // Add the chosen areas before removing the others, so a failure part-way
  // leaves the provider with too many areas rather than none.
  const { error: addError } = await supabase.from('provider_service_areas').upsert(
    v.serviceRegions.map((region_code) => ({ provider_id: userId, region_code })),
    { onConflict: 'provider_id,region_code', ignoreDuplicates: true },
  );
  if (addError) return { error: 'Your vehicle was saved, but not your delivery areas. Try again.' };

  const { data: current } = await supabase
    .from('provider_service_areas')
    .select('region_code')
    .eq('provider_id', userId);
  const stale = ((current ?? []) as { region_code: string }[])
    .map((row) => row.region_code)
    .filter((code) => !v.serviceRegions.includes(code));
  if (stale.length > 0) {
    await supabase
      .from('provider_service_areas')
      .delete()
      .eq('provider_id', userId)
      .in('region_code', stale);
  }

  revalidatePath('/deliver');
  return {
    message: existing
      ? 'Saved. If you changed the vehicle, it has to be checked again before you get new jobs.'
      : 'Registered. Add your documents below so we can check them.',
  };
}

/** Records an uploaded document. The policy only accepts a path in the caller's own folder. */
export async function recordProviderDocument(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  const userId = await getVerifiedUserId();
  if (!userId) return { error: SESSION_EXPIRED };

  const parsed = providerDocumentInputSchema.safeParse({
    documentType: formData.get('documentType'),
    path: formData.get('path'),
    expiresOn: formData.get('expiresOn'),
  });
  if (!parsed.success) {
    return { error: parsed.error.issues[0]?.message ?? 'Check the document details.' };
  }

  const supabase = await createClient();
  const { error } = await supabase.from('provider_documents').insert({
    provider_id: userId,
    document_type: parsed.data.documentType,
    storage_path: parsed.data.path,
    expires_on: parsed.data.expiresOn,
  });
  if (error) return { error: 'Could not record the document. Try again.' };

  revalidatePath('/deliver');
  return { message: 'Received. We will check it.' };
}

export async function setLocationSharing(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  const userId = await getVerifiedUserId();
  if (!userId) return { error: SESSION_EXPIRED };

  const share = formData.get('share') === 'on';
  const supabase = await createClient();
  const { data, error } = await supabase
    .from('logistics_providers')
    .update({ shares_location: share })
    .eq('id', userId)
    .select('id');
  if (error || !data || data.length === 0) return { error: 'Could not save your choice.' };

  revalidatePath('/deliver');
  return {
    message: share
      ? 'Location sharing is on. It is only ever sent while you are carrying a job, when you press the button.'
      : 'Location sharing is off.',
  };
}

export async function reviewProviderDocument(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const documentId = String(formData.get('documentId') ?? '');
  const approve = formData.get('decision') === 'approve';
  const reason = String(formData.get('reason') ?? '').trim();
  if (!documentId) return { error: 'Missing document.' };
  if (!approve && !reason) return { error: 'Say what was wrong, so they know what to send instead.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('review_provider_document', {
    p_document_id: documentId,
    p_approve: approve,
    p_reason: reason || null,
  });
  if (error) return { error: refusal(error, 'Could not record the decision.') };

  revalidatePath('/compliance/providers');
  return { message: approve ? 'Document verified.' : 'Document rejected.' };
}

export async function setProviderStatus(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const providerId = String(formData.get('providerId') ?? '');
  const decision = String(formData.get('decision') ?? '');
  const reason = String(formData.get('reason') ?? '').trim();
  if (!providerId) return { error: 'Missing provider.' };
  if (decision !== 'verified' && decision !== 'suspended') return { error: 'Unknown decision.' };
  if (decision === 'suspended' && !reason) return { error: 'Say why they are suspended.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('set_provider_status', {
    p_provider: providerId,
    p_status: decision,
    p_reason: reason || null,
  });
  if (error) return { error: refusal(error, 'Could not record the decision.') };

  revalidatePath('/compliance/providers');
  return { message: decision === 'verified' ? 'Provider verified.' : 'Provider suspended.' };
}

// ---------------------------------------------------------------------------
// Jobs (FR-18)
// ---------------------------------------------------------------------------

export async function createJob(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const parsed = jobInputSchema.safeParse({
    siteId: formData.get('siteId'),
    orderLineId: String(formData.get('orderLineId') ?? ''),
    destinationBarangay: String(formData.get('destinationBarangay') ?? ''),
    destinationCity: String(formData.get('destinationCity') ?? ''),
    destinationProvince: String(formData.get('destinationProvince') ?? ''),
    commodityId: formData.get('commodityId'),
    weightKg: formData.get('weightKg'),
    requiredVehicleType: String(formData.get('requiredVehicleType') ?? ''),
    requiresRefrigeration: formData.get('requiresRefrigeration') === 'on',
    windowStart: String(formData.get('windowStart') ?? ''),
    windowEnd: String(formData.get('windowEnd') ?? ''),
    paymentAmount: formData.get('paymentAmount'),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }
  const v = parsed.data;

  // A datetime-local field has no zone. The sites are in the Philippines, which
  // keeps one offset all year, so the time typed is Manila time.
  const manila = (local: string) => new Date(`${local}:00+08:00`);
  const start = manila(v.windowStart);
  const end = manila(v.windowEnd);
  if (Number.isNaN(start.getTime()) || Number.isNaN(end.getTime())) {
    return { fieldErrors: { windowStart: 'Enter the pickup and delivery times.' } };
  }
  if (end <= start) {
    return { fieldErrors: { windowEnd: 'The latest delivery time must be after pickup opens.' } };
  }

  const supabase = await createClient();
  const { error } = await supabase.rpc('create_delivery_job', {
    p_site_id: v.siteId,
    p_order_line_id: v.orderLineId || null,
    p_destination_barangay: v.destinationBarangay,
    p_destination_city: v.destinationCity,
    p_destination_province: v.destinationProvince,
    p_commodity_id: v.commodityId,
    p_weight_kg: v.weightKg,
    p_required_vehicle_type: v.requiredVehicleType || null,
    p_requires_refrigeration: v.requiresRefrigeration,
    p_window_start: start.toISOString(),
    p_window_end: end.toISOString(),
    p_payment_amount: v.paymentAmount,
  });
  if (error) return { error: refusal(error, 'Could not create the job.') };

  revalidatePath('/bagsakan/jobs');
  return { message: 'Job created.' };
}

export async function offerJob(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const jobId = String(formData.get('jobId') ?? '');
  const providerId = String(formData.get('providerId') ?? '');
  if (!jobId) return { error: 'Missing job.' };
  if (!providerId) return { error: 'Choose a provider.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('offer_job', { p_job_id: jobId, p_provider: providerId });
  if (error) return { error: refusal(error, 'Could not offer the job.') };

  revalidatePath('/bagsakan/jobs');
  return { message: 'Offered. They still have to accept it.' };
}

export async function cancelJob(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const jobId = String(formData.get('jobId') ?? '');
  const reason = String(formData.get('reason') ?? '').trim();
  if (!jobId) return { error: 'Missing job.' };
  if (!reason) return { error: 'Say why the job is cancelled.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('cancel_job', { p_job_id: jobId, p_reason: reason });
  if (error) return { error: refusal(error, 'Could not cancel the job.') };

  revalidatePath('/bagsakan/jobs');
  return { message: 'Cancelled.' };
}

export async function respondToJob(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const jobId = String(formData.get('jobId') ?? '');
  const accept = formData.get('decision') === 'accept';
  if (!jobId) return { error: 'Missing job.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc(accept ? 'accept_job' : 'decline_job', {
    p_job_id: jobId,
  });
  if (error) return { error: refusal(error, 'Could not record your answer.') };

  revalidatePath('/deliver');
  return {
    message: accept ? 'It is yours. It is listed under your jobs.' : 'Declined. Nothing is held against you.',
  };
}

// ---------------------------------------------------------------------------
// Tracking (FR-19)
// ---------------------------------------------------------------------------

export async function advanceJob(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const jobId = String(formData.get('jobId') ?? '');
  const status = String(formData.get('decision') ?? '');
  const reason = String(formData.get('reason') ?? '').trim();
  if (!jobId) return { error: 'Missing job.' };
  if (status !== 'collected' && status !== 'in_transit' && status !== 'failed') {
    return { error: 'Unknown step.' };
  }
  if (status === 'failed' && !reason) return { error: 'Say why the delivery could not be completed.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('advance_job', {
    p_job_id: jobId,
    p_status: status,
    p_occurred_at: new Date().toISOString(),
    p_reason: reason || null,
  });
  if (error) return { error: refusal(error, 'Could not update the job.') };

  revalidatePath('/deliver');
  return { message: 'Updated.' };
}

/** Called from the browser with a position the provider chose to send. */
export async function sendJobLocation(
  jobId: string,
  latitude: number,
  longitude: number,
): Promise<{ error?: string }> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };
  if (
    typeof jobId !== 'string' ||
    !Number.isFinite(latitude) ||
    !Number.isFinite(longitude) ||
    Math.abs(latitude) > 90 ||
    Math.abs(longitude) > 180
  ) {
    return { error: 'That position is not valid.' };
  }

  const supabase = await createClient();
  const { error } = await supabase.rpc('record_job_location', {
    p_job_id: jobId,
    // About eleven metres. Enough for a buyer to plan receiving; no more.
    p_latitude: Number(latitude.toFixed(4)),
    p_longitude: Number(longitude.toFixed(4)),
  });
  if (error) return { error: refusal(error, 'Could not send your location.') };
  return {};
}

// ---------------------------------------------------------------------------
// Proof of delivery (FR-20)
// ---------------------------------------------------------------------------

export interface ProofResult {
  /** `signed_out` means nothing was decided: sign in and send it again. */
  outcome: 'recorded' | 'duplicate' | 'rejected' | 'signed_out';
  error?: string;
}

/**
 * Records proof of delivery. Called directly, and replayed from the device's
 * offline queue: the device chose `clientReference` when the recipient signed,
 * so a resend is answered with `duplicate` rather than a second proof.
 */
export async function submitProof(input: Record<string, string>): Promise<ProofResult> {
  if (!(await getVerifiedUserId())) return { outcome: 'signed_out', error: SESSION_EXPIRED };

  const parsed = proofInputSchema.safeParse(input);
  if (!parsed.success) {
    return {
      outcome: 'rejected',
      error: parsed.error.issues[0]?.message ?? 'The proof is incomplete.',
    };
  }
  const v = parsed.data;

  const supabase = await createClient();
  const { data, error } = await supabase.rpc('submit_delivery_proof', {
    p_job_id: v.jobId,
    p_recipient_name: v.recipientName,
    p_evidence_kind: v.evidenceKind,
    p_evidence_path: v.evidencePath,
    p_captured_at: v.capturedAt,
    p_client_reference: v.clientReference,
  });
  if (error) {
    return { outcome: 'rejected', error: refusal(error, 'Could not record the proof.') };
  }

  revalidatePath('/deliver');
  return { outcome: data === 'duplicate' ? 'duplicate' : 'recorded' };
}

export async function confirmDelivery(
  _previous: LogisticsState,
  formData: FormData,
): Promise<LogisticsState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const jobId = String(formData.get('jobId') ?? '');
  if (!jobId) return { error: 'Missing delivery.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('confirm_delivery', { p_job_id: jobId });
  if (error) return { error: refusal(error, 'Could not confirm the delivery.') };

  revalidatePath('/tracking');
  return { message: 'Confirmed. Thank you.' };
}
