import { z } from 'zod';

export type ProviderStatus = 'pending' | 'verified' | 'suspended';

export const providerStatusLabels: Record<ProviderStatus, string> = {
  pending: 'Waiting to be checked',
  verified: 'Verified',
  suspended: 'Suspended',
};

export const PROVIDER_DOCUMENT_TYPES = [
  'drivers_licence',
  'vehicle_registration',
  'insurance',
] as const;
export type ProviderDocumentType = (typeof PROVIDER_DOCUMENT_TYPES)[number];

export const providerDocumentLabels: Record<ProviderDocumentType, string> = {
  drivers_licence: 'Driver’s licence',
  vehicle_registration: 'Vehicle registration',
  insurance: 'Insurance',
};

export type ProviderDocumentStatus = 'submitted' | 'verified' | 'rejected';

export const providerDocumentStatusLabels: Record<ProviderDocumentStatus, string> = {
  submitted: 'Waiting to be checked',
  verified: 'Verified',
  rejected: 'Rejected',
};

export const JOB_STATUSES = [
  'open',
  'assigned',
  'collected',
  'in_transit',
  'delivered',
  'failed',
  'cancelled',
] as const;
export type JobStatus = (typeof JOB_STATUSES)[number];

export const jobStatusLabels: Record<JobStatus, string> = {
  open: 'Waiting for a provider',
  assigned: 'Assigned',
  collected: 'Collected',
  in_transit: 'In transit',
  delivered: 'Delivered',
  failed: 'Failed',
  cancelled: 'Cancelled',
};

export interface VehicleType {
  code: string;
  nameEn: string;
  nameFil: string;
}

export interface ProviderDocument {
  id: string;
  type: ProviderDocumentType;
  expiresOn: string;
  status: ProviderDocumentStatus;
  rejectionReason: string | null;
  isExpired: boolean;
  /** Short-lived link, minted only for a reviewer. */
  url: string | null;
}

export interface Provider {
  id: string;
  displayName: string | null;
  mobileNumber: string | null;
  vehicleTypeCode: string;
  plateNumber: string;
  capacityKg: number;
  isRefrigerated: boolean;
  sharesLocation: boolean;
  status: ProviderStatus;
  statusReason: string | null;
  serviceRegions: string[];
  documents: ProviderDocument[];
  /** Required for this vehicle and not currently held verified and in date. */
  missingDocuments: ProviderDocumentType[];
}

export interface JobEvent {
  status: JobStatus;
  occurredAt: string;
  note: string | null;
}

export interface Job {
  id: string;
  siteId: string;
  siteName: string;
  pickup: string;
  destination: string;
  commodityName: string;
  weightKg: number;
  requiredVehicleType: string | null;
  requiresRefrigeration: boolean;
  windowStart: string;
  windowEnd: string;
  paymentAmount: number;
  status: JobStatus;
  isOfferedToSomeone: boolean;
  hasProvider: boolean;
  failureReason: string | null;
  events: JobEvent[];
  lastLocation: { latitude: number; longitude: number; recordedAt: string } | null;
  proof: {
    recipientName: string;
    evidenceKind: 'signature' | 'photo';
    capturedAt: string;
    confirmedAt: string | null;
    url: string | null;
  } | null;
}

export interface JobCandidate {
  providerId: string;
  displayName: string | null;
  vehicleTypeCode: string;
  capacityKg: number;
}

export const MAX_UPLOAD_BYTES = 5 * 1024 * 1024;
export const ACCEPTED_IMAGE_TYPES = ['image/jpeg', 'image/png', 'image/webp'] as const;

function extension(mimeType: string): string {
  return mimeType === 'image/png' ? 'png' : mimeType === 'image/webp' ? 'webp' : 'jpg';
}

/** `{provider}/{type}-{stamp}.{ext}` — a new file each time, so a reviewed image is never overwritten. */
export function providerDocumentPath(
  providerId: string,
  type: ProviderDocumentType,
  mimeType: string,
  stamp: number,
): string {
  return `${providerId}/${type}-${stamp}.${extension(mimeType)}`;
}

/** `{job}/{kind}.{ext}` — the layout the storage policy and the database check. */
export function proofPath(jobId: string, kind: 'signature' | 'photo', mimeType: string): string {
  return `${jobId}/${kind}.${extension(mimeType)}`;
}

const positiveNumber = (message: string) =>
  z
    .string()
    .trim()
    .min(1, message)
    .transform(Number)
    .refine((v) => Number.isFinite(v) && v > 0, { message });

export const providerInputSchema = z.object({
  vehicleTypeCode: z.string().trim().min(1, 'Choose your vehicle.'),
  plateNumber: z.string().trim().min(1, 'Enter the plate number.').max(20),
  capacityKg: positiveNumber('Enter how many kilograms it can carry.'),
  isRefrigerated: z.boolean(),
  serviceRegions: z.array(z.string().min(1)).min(1, 'Choose at least one area you deliver in.'),
});

export const providerDocumentInputSchema = z.object({
  documentType: z.enum(PROVIDER_DOCUMENT_TYPES),
  path: z.string().min(1),
  expiresOn: z
    .string()
    .regex(/^\d{4}-\d{2}-\d{2}$/, 'Enter the expiry date printed on the document.'),
});

export const jobInputSchema = z
  .object({
    siteId: z.string().uuid(),
    orderLineId: z.string().uuid().optional().or(z.literal('')),
    destinationBarangay: z.string().trim().max(120),
    destinationCity: z.string().trim().max(120),
    destinationProvince: z.string().trim().max(120),
    commodityId: z.string().uuid('Choose a commodity.'),
    weightKg: positiveNumber('Enter the weight.'),
    requiredVehicleType: z.string().trim(),
    requiresRefrigeration: z.boolean(),
    windowStart: z.string().min(1, 'Enter when pickup opens.'),
    windowEnd: z.string().min(1, 'Enter the latest delivery time.'),
    paymentAmount: z
      .string()
      .trim()
      .min(1, 'Enter what the job pays.')
      .transform(Number)
      .refine((v) => Number.isFinite(v) && v >= 0, { message: 'Enter what the job pays.' }),
  })
  .refine((v) => v.orderLineId || (v.destinationBarangay && v.destinationCity && v.destinationProvince), {
    path: ['destinationBarangay'],
    message: 'Enter the destination, or choose the order this is for.',
  });

export const proofInputSchema = z.object({
  jobId: z.string().uuid(),
  recipientName: z.string().trim().min(1, 'Enter who received it.').max(160),
  evidenceKind: z.enum(['signature', 'photo']),
  evidencePath: z.string().min(1),
  capturedAt: z.string().datetime({ offset: true }),
  clientReference: z.string().uuid(),
});
