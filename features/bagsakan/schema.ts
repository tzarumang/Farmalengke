import { z } from 'zod';

export const INTAKE_STATUSES = ['recorded', 'agreed', 'disputed', 'voided'] as const;
export type IntakeStatus = (typeof INTAKE_STATUSES)[number];

export const intakeStatusLabels: Record<IntakeStatus, string> = {
  recorded: 'Waiting for the farmer',
  agreed: 'Agreed',
  disputed: 'Farmer disagreed',
  voided: 'Voided',
};

export type IntakeMatchKind = 'listing' | 'order_line' | 'walk_in';

export const matchKindLabels: Record<IntakeMatchKind, string> = {
  listing: 'Listed beforehand',
  order_line: 'For a buyer’s order',
  walk_in: 'Walk-in',
};

export const WRITE_OFF_STAGES = ['intake', 'storage', 'dispatch', 'transit'] as const;
export type WriteOffStage = (typeof WRITE_OFF_STAGES)[number];

export const writeOffStageLabels: Record<WriteOffStage, string> = {
  intake: 'At intake',
  storage: 'In storage',
  dispatch: 'At dispatch',
  transit: 'In transit',
};

export type WriteOffStatus = 'pending_approval' | 'approved' | 'rejected';

export const writeOffStatusLabels: Record<WriteOffStatus, string> = {
  pending_approval: 'Waiting for approval',
  approved: 'Approved',
  rejected: 'Rejected',
};

export interface Site {
  id: string;
  name: string;
  regionCode: string;
  barangay: string;
  cityMunicipality: string;
  province: string;
  isActive: boolean;
}

export interface GradingStandard {
  id: string;
  commodityId: string;
  name: string;
  grades: string[];
  isActive: boolean;
}

export interface Intake {
  id: string;
  siteId: string;
  siteName: string | null;
  farmerName: string | null;
  commodityName: string;
  matchKind: IntakeMatchKind;
  grossWeightKg: number;
  tareWeightKg: number;
  netWeightKg: number;
  gradingStandardName: string;
  grade: string;
  arrivedAt: string;
  status: IntakeStatus;
  hasPhoto: boolean;
  /** A short-lived link, present only where the caller may see the photograph. */
  photoUrl: string | null;
  receiptNo: string | null;
  farmerNote: string | null;
  voidReason: string | null;
}

export interface SyncConflict {
  id: string;
  kind: 'reference_reused' | 'already_received';
  detectedAt: string;
  submittedGrossKg: number | null;
  submittedGrade: string | null;
  existingIntakeId: string;
}

export interface Lot {
  id: string;
  siteId: string;
  commodityId: string;
  commodityName: string;
  grade: string;
  quantityKg: number;
  receivedAt: string;
  ageHours: number;
  /** FR-15: past the commodity's hold limit. */
  isAgeing: boolean;
  limitHours: number;
  orderLineId: string | null;
}

export interface IncomingTransfer {
  id: string;
  commodityName: string;
  grade: string;
  quantityKg: number;
  reason: string;
  sentAt: string;
}

export interface WriteOff {
  id: string;
  siteName: string | null;
  commodityName: string;
  grade: string;
  quantityKg: number;
  reason: string;
  stage: WriteOffStage;
  /** Null when no price was published on the day: unknown, not zero. */
  estimatedValue: number | null;
  status: WriteOffStatus;
  requestedAt: string;
  requestedByMe: boolean;
  decisionNote: string | null;
}

export interface LossReport {
  receivedKg: number;
  writtenOffKg: number;
  /** Null when nothing was received in the period. */
  lossRate: number | null;
}

export interface ExpectedDelivery {
  matchKind: Exclude<IntakeMatchKind, 'walk_in'>;
  matchId: string;
  commodityId: string;
  quantityKg: number;
  claimedGrade: string | null;
}

/** PRD G2: spoilage and rejection below 5% of transacted volume by weight. */
export const LOSS_TARGET = 0.05;

export const MAX_PHOTO_BYTES = 5 * 1024 * 1024;
export const ACCEPTED_PHOTO_TYPES = ['image/jpeg', 'image/png', 'image/webp'] as const;

/** `{site}/{intake}/lot.{ext}` — the layout the storage policies and the database check. */
export function intakePhotoPath(siteId: string, intakeId: string, mimeType: string): string {
  const ext = mimeType === 'image/png' ? 'png' : mimeType === 'image/webp' ? 'webp' : 'jpg';
  return `${siteId}/${intakeId}/lot.${ext}`;
}

const mobileNumber = z
  .string()
  .trim()
  .transform((v) => v.replace(/[\s()-]/g, ''))
  .pipe(
    z.string().regex(/^(\+63|0)9\d{9}$/, 'Enter a Philippine mobile number, like 0917 123 4567.'),
  )
  .transform((v) => (v.startsWith('0') ? `+63${v.slice(1)}` : v));

const kilograms = (message: string) =>
  z
    .string()
    .trim()
    .min(1, message)
    .transform(Number)
    .refine((v) => Number.isFinite(v) && v > 0, { message });

export const farmerLookupSchema = z.object({ mobileNumber });

export const intakeInputSchema = z
  .object({
    siteId: z.string().uuid('Choose a site.'),
    mobileNumber,
    commodityId: z.string().uuid('Choose a commodity.'),
    gradingStandardId: z.string().uuid('Choose the grading standard.'),
    grade: z.string().trim().min(1, 'Choose a grade.'),
    grossWeightKg: kilograms('Enter the weight on the scale.'),
    tareWeightKg: z
      .string()
      .trim()
      .transform((v) => (v === '' ? 0 : Number(v)))
      .refine((v) => Number.isFinite(v) && v >= 0, {
        message: 'The container weight cannot be negative.',
      }),
    /** `walk_in`, or `listing:<id>` / `order_line:<id>` from the expected deliveries. */
    match: z.string().trim().regex(/^(walk_in|(listing|order_line):[0-9a-f-]{36})$/i),
    arrivedAt: z.string().datetime({ offset: true }),
    clientReference: z.string().uuid(),
  })
  .refine((v) => v.grossWeightKg > v.tareWeightKg, {
    path: ['grossWeightKg'],
    message: 'The weight on the scale must be more than the container.',
  });

export type IntakeInput = z.infer<typeof intakeInputSchema>;

export const movementInputSchema = z.object({
  lotId: z.string().uuid(),
  quantityKg: kilograms('Enter how many kilograms.'),
  reason: z.string().trim().min(1, 'Say why.').max(300),
});

export const transferInputSchema = movementInputSchema.extend({
  toSiteId: z.string().uuid('Choose where it is going.'),
});

export const writeOffInputSchema = movementInputSchema.extend({
  stage: z.enum(WRITE_OFF_STAGES, { message: 'Choose where the loss happened.' }),
});

export const siteInputSchema = z.object({
  name: z.string().trim().min(1, 'Give the site a name.').max(160),
  regionCode: z.string().trim().min(1, 'Choose a region.'),
  barangay: z.string().trim().min(1, 'Enter the barangay.').max(120),
  cityMunicipality: z.string().trim().min(1, 'Enter the city or municipality.').max(120),
  province: z.string().trim().min(1, 'Enter the province.').max(120),
});

export const staffInputSchema = z.object({ siteId: z.string().uuid(), mobileNumber });

export const standardInputSchema = z.object({
  commodityId: z.string().uuid('Choose a commodity.'),
  name: z.string().trim().min(1, 'Name the standard.').max(160),
  grades: z
    .string()
    .transform((v) =>
      v
        .split(/[\n,]/)
        .map((g) => g.trim())
        .filter(Boolean),
    )
    .refine((g) => g.length >= 1, { message: 'List at least one grade.' })
    .refine((g) => new Set(g).size === g.length, { message: 'Each grade can appear once.' }),
});

export const holdLimitInputSchema = z.object({
  commodityId: z.string().uuid('Choose a commodity.'),
  maxHours: z
    .string()
    .trim()
    .transform(Number)
    .refine((v) => Number.isInteger(v) && v > 0, { message: 'Enter a whole number of hours.' }),
});

export function formatKg(value: number): string {
  return `${new Intl.NumberFormat('en-PH', { maximumFractionDigits: 3 }).format(value)} kg`;
}

export function formatAge(hours: number): string {
  if (hours < 1) return 'under an hour';
  if (hours < 48) return `${Math.floor(hours)} h`;
  return `${Math.floor(hours / 24)} days`;
}

export function formatWhen(iso: string): string {
  return new Intl.DateTimeFormat('en-PH', {
    dateStyle: 'medium',
    timeStyle: 'short',
    timeZone: 'Asia/Manila',
  }).format(new Date(iso));
}
