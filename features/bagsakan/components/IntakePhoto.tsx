'use client';

import { useActionState, useState } from 'react';

import { Notice } from '@/components/ui/Notice';
import { createClient } from '@/lib/supabase/client';

import { attachIntakePhoto, type BagsakanState } from '../actions';
import { ACCEPTED_PHOTO_TYPES, MAX_PHOTO_BYTES, intakePhotoPath } from '../schema';

import styles from './forms.module.css';

const initialState: BagsakanState = {};

/**
 * Photographs the lot (FR-14) — straight from the browser to the private
 * bucket, then records the path against the intake.
 *
 * The storage policy only accepts a path under the operator's own site, and the
 * database only accepts a path under this intake, so the two checks together
 * mean a photograph cannot be filed against a record it does not belong to.
 */
export function IntakePhoto({
  siteId,
  intakeId,
  hasPhoto,
}: {
  siteId: string;
  intakeId: string;
  hasPhoto: boolean;
}) {
  const [state, formAction] = useActionState(attachIntakePhoto, initialState);
  const [path, setPath] = useState('');
  const [uploading, setUploading] = useState(false);
  const [uploadError, setUploadError] = useState<string | null>(null);

  async function handleFile(file: File, submit: () => void) {
    setUploadError(null);
    if (!ACCEPTED_PHOTO_TYPES.includes(file.type as (typeof ACCEPTED_PHOTO_TYPES)[number])) {
      setUploadError('Use a JPEG, PNG or WebP photo.');
      return;
    }
    if (file.size > MAX_PHOTO_BYTES) {
      setUploadError('That photo is too large. Keep it under 5 MB.');
      return;
    }

    const target = intakePhotoPath(siteId, intakeId, file.type);
    setUploading(true);
    const { error } = await createClient()
      .storage.from('intake-photos')
      .upload(target, file, { contentType: file.type });
    setUploading(false);

    // "Already exists" means an earlier attempt uploaded it but did not get as
    // far as recording it. Recording it now is the right recovery.
    if (error && !/exists|duplicate/i.test(error.message)) {
      setUploadError('The upload did not finish. Check your signal and try again.');
      return;
    }

    setPath(target);
    // The hidden input has to carry the new path before the form is submitted.
    requestAnimationFrame(submit);
  }

  if (state.message || (hasPhoto && !path)) {
    return <p className={styles.done}>Photograph on file.</p>;
  }

  return (
    <form action={formAction}>
      {uploadError ? <Notice tone="error">{uploadError}</Notice> : null}
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      <input type="hidden" name="intakeId" value={intakeId} />
      <input type="hidden" name="path" value={path} />

      <label className={styles.fileLabel} htmlFor={`photo-${intakeId}`}>
        <span className={styles.fileLabelText}>
          {uploading ? 'Sending photo…' : 'Photograph the lot'}
        </span>
        <input
          id={`photo-${intakeId}`}
          type="file"
          accept={ACCEPTED_PHOTO_TYPES.join(',')}
          capture="environment"
          className={styles.file}
          disabled={uploading}
          onChange={(event) => {
            const file = event.target.files?.[0];
            if (!file) return;
            const form = event.target.form;
            void handleFile(file, () => form?.requestSubmit());
          }}
        />
      </label>
    </form>
  );
}
