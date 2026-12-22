'use client';

import { useActionState, useRef, useState } from 'react';

import { Button } from '@/components/ui/Button';
import { Field } from '@/components/ui/Field';
import { Notice } from '@/components/ui/Notice';
import { Select } from '@/components/ui/Select';
import type { Region } from '@/features/reference/types';
import { createClient } from '@/lib/supabase/client';

import {
  recordProviderDocument,
  saveProvider,
  setLocationSharing,
  type LogisticsState,
} from '../actions';
import {
  ACCEPTED_IMAGE_TYPES,
  MAX_UPLOAD_BYTES,
  PROVIDER_DOCUMENT_TYPES,
  providerDocumentLabels,
  providerDocumentPath,
  type Provider,
  type ProviderDocumentType,
  type VehicleType,
} from '../schema';

import styles from './logistics.module.css';

const initialState: LogisticsState = {};

function Feedback({ state }: { state: LogisticsState }) {
  return (
    <>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      {state.message ? <Notice tone="success">{state.message}</Notice> : null}
    </>
  );
}

export function ProviderForm({
  provider,
  vehicleTypes,
  regions,
}: {
  provider: Provider | null;
  vehicleTypes: VehicleType[];
  regions: Region[];
}) {
  const [state, formAction, pending] = useActionState(saveProvider, initialState);

  return (
    <form action={formAction} noValidate>
      <Feedback state={state} />
      <Select
        id="provider-vehicle"
        name="vehicleTypeCode"
        label="Vehicle"
        placeholder="Choose…"
        options={vehicleTypes.map((v) => ({ value: v.code, label: `${v.nameEn} (${v.nameFil})` }))}
        defaultValue={provider?.vehicleTypeCode ?? ''}
        error={state.fieldErrors?.vehicleTypeCode}
        required
      />
      <Field
        id="provider-plate"
        name="plateNumber"
        label="Plate number"
        defaultValue={provider?.plateNumber ?? ''}
        autoCapitalize="characters"
        error={state.fieldErrors?.plateNumber}
        required
      />
      <Field
        id="provider-capacity"
        name="capacityKg"
        type="text"
        inputMode="decimal"
        label="How much it can carry (kg)"
        hint="You will only be shown jobs at or under this weight."
        defaultValue={provider ? String(provider.capacityKg) : ''}
        error={state.fieldErrors?.capacityKg}
        required
      />
      <label className={styles.check}>
        <input
          type="checkbox"
          name="isRefrigerated"
          defaultChecked={provider?.isRefrigerated ?? false}
        />
        <span>The vehicle is refrigerated</span>
      </label>

      <fieldset className={styles.fieldset}>
        <legend>Where you deliver from</legend>
        {regions.map((region) => (
          <label key={region.code} className={styles.check}>
            <input
              type="checkbox"
              name="serviceRegions"
              value={region.code}
              defaultChecked={provider?.serviceRegions.includes(region.code) ?? false}
            />
            <span>{region.name}</span>
          </label>
        ))}
        {state.fieldErrors?.serviceRegions ? (
          <p className={styles.error} role="alert">
            {state.fieldErrors.serviceRegions}
          </p>
        ) : null}
      </fieldset>

      <Button type="submit" pending={pending}>
        {provider ? 'Save changes' : 'Register'}
      </Button>
    </form>
  );
}

/**
 * Uploads a licence, registration or insurance image to the provider's own
 * folder in the private bucket, then records it with its expiry date. A new
 * file each time: a document that has been reviewed is never overwritten.
 */
export function ProviderDocumentUpload({ providerId }: { providerId: string }) {
  const [state, formAction, pending] = useActionState(recordProviderDocument, initialState);
  const [path, setPath] = useState('');
  const [uploading, setUploading] = useState(false);
  const [uploadError, setUploadError] = useState<string | null>(null);
  // True only for the one submit that follows a finished upload. Every other
  // submit uploads first, so a second document never reuses the first one's file.
  const uploaded = useRef(false);

  async function handleSubmit(event: React.FormEvent<HTMLFormElement>) {
    if (uploaded.current) {
      uploaded.current = false;
      return; // Let the form action run with the path just set.
    }
    event.preventDefault();
    const form = event.currentTarget;
    const data = new FormData(form);
    const file = data.get('file');
    const type = String(data.get('documentType') ?? '') as ProviderDocumentType;

    setUploadError(null);
    if (!PROVIDER_DOCUMENT_TYPES.includes(type)) {
      setUploadError('Choose which document this is.');
      return;
    }
    if (!(file instanceof File) || file.size === 0) {
      setUploadError('Choose a photo of the document.');
      return;
    }
    if (!ACCEPTED_IMAGE_TYPES.includes(file.type as (typeof ACCEPTED_IMAGE_TYPES)[number])) {
      setUploadError('Use a JPEG, PNG or WebP photo.');
      return;
    }
    if (file.size > MAX_UPLOAD_BYTES) {
      setUploadError('That photo is too large. Keep it under 5 MB.');
      return;
    }

    const target = providerDocumentPath(providerId, type, file.type, Date.now());
    setUploading(true);
    const { error } = await createClient()
      .storage.from('provider-documents')
      .upload(target, file, { contentType: file.type });
    setUploading(false);
    if (error) {
      setUploadError('The upload did not finish. Check your signal and try again.');
      return;
    }

    setPath(target);
    uploaded.current = true;
    requestAnimationFrame(() => form.requestSubmit());
  }

  return (
    <form action={formAction} onSubmit={(event) => void handleSubmit(event)} noValidate>
      {uploadError ? <Notice tone="error">{uploadError}</Notice> : null}
      <Feedback state={state} />
      <input type="hidden" name="path" value={path} />
      <Select
        id="document-type"
        name="documentType"
        label="Document"
        placeholder="Choose…"
        options={PROVIDER_DOCUMENT_TYPES.map((t) => ({ value: t, label: providerDocumentLabels[t] }))}
        required
      />
      <Field
        id="document-expiry"
        name="expiresOn"
        type="date"
        label="Expiry date printed on it"
        hint="When it lapses you stop being offered jobs until you send the renewed one."
        required
      />
      <div className={styles.fileField}>
        <label htmlFor="document-file" className={styles.fileFieldLabel}>
          Photo of the document
        </label>
        <input
          id="document-file"
          name="file"
          type="file"
          accept={ACCEPTED_IMAGE_TYPES.join(',')}
          capture="environment"
        />
      </div>
      <Button type="submit" pending={uploading || pending}>
        Send document
      </Button>
    </form>
  );
}

export function LocationSharing({ enabled }: { enabled: boolean }) {
  const [state, formAction, pending] = useActionState(setLocationSharing, initialState);

  return (
    <form action={formAction}>
      <Feedback state={state} />
      <label className={styles.check}>
        <input type="checkbox" name="share" defaultChecked={enabled} />
        <span>
          Let the buyer see where their delivery is. Sent only while you are
          carrying a job, and only when you press “Send my location”.
        </span>
      </label>
      <Button type="submit" variant="secondary" pending={pending}>
        Save choice
      </Button>
    </form>
  );
}
