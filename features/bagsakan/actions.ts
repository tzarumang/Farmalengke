'use server';

import { revalidatePath } from 'next/cache';

import { getVerifiedUserId } from '@/features/profile/data';
import { createClient } from '@/lib/supabase/server';

import {
  farmerLookupSchema,
  holdLimitInputSchema,
  intakeInputSchema,
  movementInputSchema,
  siteInputSchema,
  staffInputSchema,
  standardInputSchema,
  transferInputSchema,
  writeOffInputSchema,
  type ExpectedDelivery,
} from './schema';

export interface BagsakanState {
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
// Intake (FR-13, FR-14)
// ---------------------------------------------------------------------------

export interface FarmerLookupState {
  error?: string;
  farmer?: { name: string | null; mobileNumber: string };
  expected?: ExpectedDelivery[];
}

/**
 * Finds the farmer at the gate by mobile number, and what they are expected to
 * bring. Returns a name and nothing else about them — the lookup function is
 * the only thing an operator can ask of a farmer's profile, and it logs each use.
 */
export async function lookupFarmer(
  _previous: FarmerLookupState,
  formData: FormData,
): Promise<FarmerLookupState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const parsed = farmerLookupSchema.safeParse({ mobileNumber: formData.get('mobileNumber') });
  if (!parsed.success) {
    return { error: parsed.error.issues[0]?.message ?? 'Enter a mobile number.' };
  }

  const supabase = await createClient();
  const { data, error } = await supabase.rpc('find_farmer_by_mobile', {
    p_mobile: parsed.data.mobileNumber,
  });
  if (error) return { error: refusal(error, 'Could not look that number up.') };

  const found = (data as { id: string; display_name: string | null }[] | null)?.[0];
  if (!found) return { error: 'No farmer is registered with that number.' };

  const { data: candidates } = await supabase.rpc('intake_candidates', {
    p_farmer_id: found.id,
  });

  return {
    farmer: { name: found.display_name, mobileNumber: parsed.data.mobileNumber },
    expected: (
      (candidates ?? []) as {
        match_kind: ExpectedDelivery['matchKind'];
        match_id: string;
        commodity_id: string;
        quantity_kg: number;
        claimed_grade: string | null;
      }[]
    ).map((row) => ({
      matchKind: row.match_kind,
      matchId: row.match_id,
      commodityId: row.commodity_id,
      quantityKg: Number(row.quantity_kg),
      claimedGrade: row.claimed_grade,
    })),
  };
}

export interface IntakeResult {
  /** `signed_out` means nothing was decided: sign in and send it again. */
  outcome: 'recorded' | 'duplicate' | 'conflict' | 'rejected' | 'signed_out';
  /** For `rejected`: why, in words for the operator. */
  error?: string;
  fieldErrors?: Record<string, string>;
}

/**
 * Records one intake.
 *
 * Called directly by the intake form rather than through a form action, because
 * the same call is replayed from the device's offline queue. It is safe to
 * replay: the device chose `clientReference` before it first tried, and the
 * database answers a repeat with `duplicate` instead of a second record.
 *
 * `rejected` means the record itself is wrong and resending it will not help.
 * A thrown error (no connection) means nothing is known, and the caller keeps
 * the record queued.
 */
export async function submitIntake(input: Record<string, string>): Promise<IntakeResult> {
  if (!(await getVerifiedUserId())) return { outcome: 'signed_out', error: SESSION_EXPIRED };

  const parsed = intakeInputSchema.safeParse(input);
  if (!parsed.success) {
    return {
      outcome: 'rejected',
      error: 'Check the highlighted fields.',
      fieldErrors: collectFieldErrors(parsed.error.issues),
    };
  }
  const v = parsed.data;

  const supabase = await createClient();

  const { data: farmers, error: lookupError } = await supabase.rpc('find_farmer_by_mobile', {
    p_mobile: v.mobileNumber,
  });
  if (lookupError) {
    return { outcome: 'rejected', error: refusal(lookupError, 'Could not find the farmer.') };
  }
  const farmer = (farmers as { id: string }[] | null)?.[0];
  if (!farmer) {
    return {
      outcome: 'rejected',
      error: 'No farmer is registered with that number.',
      fieldErrors: { mobileNumber: 'No farmer is registered with this number.' },
    };
  }

  const [kind, matchId] = v.match === 'walk_in' ? ['walk_in', null] : v.match.split(':');

  const { data, error } = await supabase.rpc('record_intake', {
    p_site_id: v.siteId,
    p_farmer_id: farmer.id,
    p_commodity_id: v.commodityId,
    p_match_kind: kind,
    p_listing_id: kind === 'listing' ? matchId : null,
    p_order_line_id: kind === 'order_line' ? matchId : null,
    p_gross_weight_kg: v.grossWeightKg,
    p_tare_weight_kg: v.tareWeightKg,
    p_grading_standard_id: v.gradingStandardId,
    p_grade: v.grade,
    p_arrived_at: v.arrivedAt,
    p_client_reference: v.clientReference,
  });

  if (error) {
    return { outcome: 'rejected', error: refusal(error, 'Could not record the intake.') };
  }

  revalidatePath('/bagsakan');
  const outcome = (data as { outcome?: string } | null)?.outcome;
  return {
    outcome: outcome === 'duplicate' ? 'duplicate' : outcome === 'conflict' ? 'conflict' : 'recorded',
  };
}

/** Records that the lot's photograph is in storage. The database checks the path is this intake's own. */
export async function attachIntakePhoto(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const intakeId = String(formData.get('intakeId') ?? '');
  const path = String(formData.get('path') ?? '');
  if (!intakeId || !path) return { error: 'Missing photograph.' };
  // `{site}/{intake}/photo.{ext}` exactly: no `..`, no extra segments, and the
  // intake named in the path is the one being attached to.
  const match = /^[0-9a-f-]{36}\/([0-9a-f-]{36})\/[a-z0-9_-]{1,40}\.(jpg|png|webp)$/i.exec(path);
  if (!match || match[1]!.toLowerCase() !== intakeId.toLowerCase()) {
    return { error: 'That is not a photograph we stored.' };
  }

  const supabase = await createClient();
  const { error } = await supabase.rpc('attach_intake_photo', {
    p_intake_id: intakeId,
    p_path: path,
  });
  if (error) return { error: refusal(error, 'Could not save the photograph.') };

  revalidatePath('/bagsakan');
  return { message: 'Photograph saved.' };
}

export async function voidIntake(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const intakeId = String(formData.get('intakeId') ?? '');
  const reason = String(formData.get('reason') ?? '').trim();
  if (!intakeId) return { error: 'Missing intake.' };
  if (!reason) return { error: 'Say why this intake is being voided.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('void_intake', { p_intake_id: intakeId, p_reason: reason });
  if (error) return { error: refusal(error, 'Could not void the intake.') };

  revalidatePath('/bagsakan');
  return { message: 'Voided.' };
}

export async function resolveConflict(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const conflictId = String(formData.get('conflictId') ?? '');
  const decision = formData.get('decision') === 'separate' ? 'recorded_separately' : 'discarded';
  const note = String(formData.get('note') ?? '').trim();
  if (!conflictId) return { error: 'Missing conflict.' };
  if (!note) return { error: 'Say what was decided and why.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('resolve_intake_conflict', {
    p_conflict_id: conflictId,
    p_resolution: decision,
    p_note: note,
  });
  if (error) return { error: refusal(error, 'Could not resolve the conflict.') };

  revalidatePath('/bagsakan');
  return {
    message:
      decision === 'discarded'
        ? 'Discarded. The first record stands.'
        : 'Recorded as a separate walk-in lot. The farmer still has to agree it.',
  };
}

/** The farmer's answer. Agreeing and disagreeing go through the same door. */
export async function respondToIntake(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const intakeId = String(formData.get('intakeId') ?? '');
  const agree = formData.get('decision') === 'agree';
  const note = String(formData.get('note') ?? '').trim();
  if (!intakeId) return { error: 'Missing delivery.' };

  const supabase = await createClient();
  const { data, error } = await supabase.rpc('respond_to_intake', {
    p_intake_id: intakeId,
    p_agree: agree,
    p_note: note || null,
  });
  if (error) return { error: refusal(error, 'Could not record your answer.') };

  revalidatePath('/deliveries');
  return {
    message: agree
      ? `Agreed. Your receipt number is ${String(data)}.`
      : 'Your disagreement is recorded. Nothing has been accepted; speak to the site staff.',
  };
}

// ---------------------------------------------------------------------------
// Inventory (FR-15)
// ---------------------------------------------------------------------------

function movementFields(formData: FormData) {
  return {
    lotId: formData.get('lotId'),
    quantityKg: formData.get('quantityKg'),
    reason: formData.get('reason'),
  };
}

export async function dispatchLot(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const parsed = movementInputSchema.safeParse(movementFields(formData));
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }

  const supabase = await createClient();
  const { error } = await supabase.rpc('dispatch_lot', {
    p_lot_id: parsed.data.lotId,
    p_quantity_kg: parsed.data.quantityKg,
    p_reason: parsed.data.reason,
  });
  if (error) return { error: refusal(error, 'Could not record the dispatch.') };

  revalidatePath('/bagsakan/inventory');
  return { message: 'Dispatch recorded.' };
}

export async function transferLot(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const parsed = transferInputSchema.safeParse({
    ...movementFields(formData),
    toSiteId: formData.get('toSiteId'),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }

  const supabase = await createClient();
  const { error } = await supabase.rpc('transfer_lot', {
    p_lot_id: parsed.data.lotId,
    p_to_site_id: parsed.data.toSiteId,
    p_quantity_kg: parsed.data.quantityKg,
    p_reason: parsed.data.reason,
  });
  if (error) return { error: refusal(error, 'Could not record the transfer.') };

  revalidatePath('/bagsakan/inventory');
  return { message: 'Sent. It counts at the other site once they receive it.' };
}

export async function receiveTransfer(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const transferId = String(formData.get('transferId') ?? '');
  if (!transferId) return { error: 'Missing transfer.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('receive_transfer', { p_transfer_id: transferId });
  if (error) return { error: refusal(error, 'Could not receive the transfer.') };

  revalidatePath('/bagsakan/inventory');
  return { message: 'Received into stock.' };
}

// ---------------------------------------------------------------------------
// Write-offs (FR-16)
// ---------------------------------------------------------------------------

export async function requestWriteOff(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const parsed = writeOffInputSchema.safeParse({
    ...movementFields(formData),
    stage: formData.get('stage'),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }

  const supabase = await createClient();
  const { data, error } = await supabase.rpc('request_write_off', {
    p_lot_id: parsed.data.lotId,
    p_quantity_kg: parsed.data.quantityKg,
    p_reason: parsed.data.reason,
    p_stage: parsed.data.stage,
  });
  if (error) return { error: refusal(error, 'Could not record the write-off.') };

  revalidatePath('/bagsakan/inventory');
  const pending = (data as { status?: string } | null)?.status === 'pending_approval';
  return {
    message: pending
      ? 'Sent for approval. The stock stays on the books until somebody else approves it.'
      : 'Written off.',
  };
}

export async function decideWriteOff(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const writeOffId = String(formData.get('writeOffId') ?? '');
  const approve = formData.get('decision') === 'approve';
  const note = String(formData.get('note') ?? '').trim();
  if (!writeOffId) return { error: 'Missing write-off.' };
  if (!approve && !note) return { error: 'Say why it is rejected.' };

  const supabase = await createClient();
  const { error } = await supabase.rpc('decide_write_off', {
    p_write_off_id: writeOffId,
    p_approve: approve,
    p_note: note || null,
  });
  if (error) return { error: refusal(error, 'Could not record the decision.') };

  revalidatePath('/trading/write-offs');
  return { message: approve ? 'Approved. The stock has been written off.' : 'Rejected.' };
}

// ---------------------------------------------------------------------------
// Set-up: sites, staff, standards, hold limits
// ---------------------------------------------------------------------------

export async function createSite(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const parsed = siteInputSchema.safeParse({
    name: formData.get('name'),
    regionCode: formData.get('regionCode'),
    barangay: formData.get('barangay'),
    cityMunicipality: formData.get('cityMunicipality'),
    province: formData.get('province'),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }

  const supabase = await createClient();
  const { error } = await supabase.from('bagsakan_sites').insert({
    name: parsed.data.name,
    region_code: parsed.data.regionCode,
    barangay: parsed.data.barangay,
    city_municipality: parsed.data.cityMunicipality,
    province: parsed.data.province,
  });
  if (error) {
    return {
      error:
        error.code === '23505'
          ? 'A site with that name already exists.'
          : 'Could not add the site. Only an administrator can.',
    };
  }

  revalidatePath('/admin/sites');
  return { message: 'Site added.' };
}

export async function assignStaff(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  const userId = await getVerifiedUserId();
  if (!userId) return { error: SESSION_EXPIRED };

  const parsed = staffInputSchema.safeParse({
    siteId: formData.get('siteId'),
    mobileNumber: formData.get('mobileNumber'),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }

  const supabase = await createClient();
  const { data: person } = await supabase
    .from('profiles')
    .select('id')
    .eq('mobile_number', parsed.data.mobileNumber)
    .maybeSingle();

  if (!person) {
    return { fieldErrors: { mobileNumber: 'Nobody is registered with this number.' } };
  }

  const { error } = await supabase.from('site_staff').insert({
    site_id: parsed.data.siteId,
    user_id: (person as { id: string }).id,
    assigned_by: userId,
  });
  if (error) {
    return {
      error:
        error.code === '23505'
          ? 'They are already assigned to this site.'
          : 'Could not assign them. You cannot assign yourself, and only an administrator can assign staff.',
    };
  }

  revalidatePath('/admin/sites');
  return {
    message:
      'Assigned. They also need the bagsakan operator role before they can record anything.',
  };
}

export async function removeStaff(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  const userId = await getVerifiedUserId();
  if (!userId) return { error: SESSION_EXPIRED };

  const assignmentId = String(formData.get('assignmentId') ?? '');
  if (!assignmentId) return { error: 'Missing assignment.' };

  const supabase = await createClient();
  const { data, error } = await supabase
    .from('site_staff')
    .update({ removed_at: new Date().toISOString(), removed_by: userId })
    .eq('id', assignmentId)
    .is('removed_at', null)
    .select('id');

  // Row-level security filters rather than refuses, so "no error" is not "done".
  if (error || !data || data.length === 0) return { error: 'Could not remove them.' };

  revalidatePath('/admin/sites');
  return { message: 'Removed. Their access to the site has ended.' };
}

export async function createGradingStandard(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  const userId = await getVerifiedUserId();
  if (!userId) return { error: SESSION_EXPIRED };

  const parsed = standardInputSchema.safeParse({
    commodityId: formData.get('commodityId'),
    name: formData.get('name'),
    grades: String(formData.get('grades') ?? ''),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }

  const supabase = await createClient();
  const { error } = await supabase.from('grading_standards').insert({
    commodity_id: parsed.data.commodityId,
    name: parsed.data.name,
    grades: parsed.data.grades,
    created_by: userId,
  });
  if (error) {
    return {
      error:
        error.code === '23505'
          ? 'That commodity already has a standard with this name.'
          : 'Could not add the standard. Only the trading desk can.',
    };
  }

  revalidatePath('/trading/grading');
  return { message: 'Standard added. It cannot be edited; retire it and add another to change it.' };
}

export async function retireGradingStandard(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  if (!(await getVerifiedUserId())) return { error: SESSION_EXPIRED };

  const standardId = String(formData.get('standardId') ?? '');
  if (!standardId) return { error: 'Missing standard.' };

  const supabase = await createClient();
  const { data, error } = await supabase
    .from('grading_standards')
    .update({ is_active: false })
    .eq('id', standardId)
    .select('id');
  if (error || !data || data.length === 0) return { error: 'Could not retire the standard.' };

  revalidatePath('/trading/grading');
  return { message: 'Retired. Past intakes still show it.' };
}

export async function setHoldLimit(
  _previous: BagsakanState,
  formData: FormData,
): Promise<BagsakanState> {
  const userId = await getVerifiedUserId();
  if (!userId) return { error: SESSION_EXPIRED };

  const parsed = holdLimitInputSchema.safeParse({
    commodityId: formData.get('commodityId'),
    maxHours: String(formData.get('maxHours') ?? ''),
  });
  if (!parsed.success) {
    return { error: 'Check the highlighted fields.', fieldErrors: collectFieldErrors(parsed.error.issues) };
  }

  const supabase = await createClient();
  const { error } = await supabase.from('commodity_hold_limits').upsert(
    {
      commodity_id: parsed.data.commodityId,
      max_hours: parsed.data.maxHours,
      updated_by: userId,
      updated_at: new Date().toISOString(),
    },
    { onConflict: 'commodity_id' },
  );
  if (error) return { error: 'Could not save the limit. Only the trading desk can.' };

  revalidatePath('/trading/grading');
  return { message: 'Saved.' };
}
