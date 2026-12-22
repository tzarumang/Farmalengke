'use client';

import { useCallback, useEffect, useRef, useState, useSyncExternalStore } from 'react';
import { useRouter } from 'next/navigation';

import { Button } from '@/components/ui/Button';
import { Field } from '@/components/ui/Field';
import { Notice } from '@/components/ui/Notice';
import { createClient } from '@/lib/supabase/client';

import { submitProof } from '../actions';
import { ACCEPTED_IMAGE_TYPES, MAX_UPLOAD_BYTES, proofPath } from '../schema';

import { proofQueue, type QueuedProof } from './proofQueue';
import styles from './logistics.module.css';

type Feedback = { tone: 'success' | 'error' | 'info'; text: string } | null;

async function dataUrlToBlob(dataUrl: string): Promise<Blob> {
  return (await fetch(dataUrl)).blob();
}

/** True when a failure is the network's, not the server's answer. */
function looksOffline(message: string | undefined): boolean {
  return !navigator.onLine || /fetch|network|load failed/i.test(message ?? '');
}

/**
 * Uploads the evidence and records the proof. Throws only when the server could
 * not be reached, so the caller knows to keep the proof and try again.
 */
async function deliver(
  entry: QueuedProof,
): Promise<{ ok: boolean; signedOut?: boolean; error?: string }> {
  const path = proofPath(entry.jobId, 'signature', 'image/png');
  const { error } = await createClient()
    .storage.from('delivery-proofs')
    .upload(path, await dataUrlToBlob(entry.signatureDataUrl), { contentType: 'image/png' });

  // "Already exists" is an earlier attempt that uploaded and then lost signal.
  if (error && !/exists|duplicate/i.test(error.message)) {
    if (looksOffline(error.message)) throw new Error('offline');
    return { ok: false, error: 'The signature could not be stored.' };
  }

  const result = await submitProof({
    jobId: entry.jobId,
    recipientName: entry.recipientName,
    evidenceKind: 'signature',
    evidencePath: path,
    capturedAt: entry.capturedAt,
    clientReference: entry.clientReference,
  });
  if (result.outcome === 'signed_out') return { ok: false, signedOut: true, error: result.error };
  return result.outcome === 'rejected' ? { ok: false, error: result.error } : { ok: true };
}

/**
 * Proof of delivery (FR-20): who received it, their signature or a photograph,
 * and when — by this device's clock at the handover, not when it synced.
 */
export function ProofCapture({ jobId, userId }: { jobId: string; userId: string }) {
  const router = useRouter();
  const queue = useSyncExternalStore(
    proofQueue.subscribe,
    proofQueue.getSnapshot,
    proofQueue.getServerSnapshot,
  );
  // Only the account that captured a proof is shown it or may send it.
  const queued = queue.find((e) => e.jobId === jobId && e.userId === userId) ?? null;

  const canvasRef = useRef<HTMLCanvasElement>(null);
  const drawing = useRef(false);
  const [hasInk, setHasInk] = useState(false);
  const [busy, setBusy] = useState(false);
  const [feedback, setFeedback] = useState<Feedback>(null);

  const flush = useCallback(async () => {
    const entry = proofQueue
      .getSnapshot()
      .find((e) => e.jobId === jobId && e.userId === userId && !e.rejection);
    if (!entry) return;
    try {
      const result = await deliver(entry);
      if (result.ok) {
        proofQueue.remove(entry.clientReference);
        router.refresh();
      } else if (result.signedOut) {
        setFeedback({ tone: 'error', text: 'You are signed out. Sign in again to send the saved proof.' });
      } else {
        proofQueue.markRejected(entry.clientReference, result.error ?? 'Refused.');
      }
    } catch {
      // Still offline; it stays queued.
    }
  }, [jobId, userId, router]);

  useEffect(() => {
    const onOnline = () => void flush();
    window.addEventListener('online', onOnline);
    return () => window.removeEventListener('online', onOnline);
  }, [flush]);

  function point(event: React.PointerEvent<HTMLCanvasElement>) {
    const canvas = event.currentTarget;
    const rect = canvas.getBoundingClientRect();
    return {
      x: ((event.clientX - rect.left) / rect.width) * canvas.width,
      y: ((event.clientY - rect.top) / rect.height) * canvas.height,
    };
  }

  function startStroke(event: React.PointerEvent<HTMLCanvasElement>) {
    const context = event.currentTarget.getContext('2d');
    if (!context) return;
    event.currentTarget.setPointerCapture(event.pointerId);
    drawing.current = true;
    const { x, y } = point(event);
    context.lineWidth = 3;
    context.lineCap = 'round';
    context.strokeStyle = '#111';
    context.beginPath();
    context.moveTo(x, y);
  }

  function continueStroke(event: React.PointerEvent<HTMLCanvasElement>) {
    if (!drawing.current) return;
    const context = event.currentTarget.getContext('2d');
    if (!context) return;
    const { x, y } = point(event);
    context.lineTo(x, y);
    context.stroke();
    setHasInk(true);
  }

  function clearSignature() {
    const canvas = canvasRef.current;
    canvas?.getContext('2d')?.clearRect(0, 0, canvas.width, canvas.height);
    setHasInk(false);
  }

  async function handleSubmit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const data = new FormData(event.currentTarget);
    const recipientName = String(data.get('recipientName') ?? '').trim();
    const photo = data.get('photo');
    const hasPhoto = photo instanceof File && photo.size > 0;

    setFeedback(null);
    if (!recipientName) {
      setFeedback({ tone: 'error', text: 'Enter the name of the person who received it.' });
      return;
    }
    if (!hasInk && !hasPhoto) {
      setFeedback({ tone: 'error', text: 'Get a signature, or take a photograph of the handover.' });
      return;
    }

    const capturedAt = new Date().toISOString();
    const clientReference = crypto.randomUUID();
    setBusy(true);

    try {
      if (hasInk) {
        const entry: QueuedProof = {
          userId,
          jobId,
          recipientName,
          signatureDataUrl: canvasRef.current?.toDataURL('image/png') ?? '',
          capturedAt,
          clientReference,
        };
        try {
          const result = await deliver(entry);
          if (!result.ok) {
            setFeedback({ tone: 'error', text: result.error ?? 'Could not record the proof.' });
            return;
          }
        } catch {
          setFeedback(
            proofQueue.add(entry)
              ? {
                  tone: 'info',
                  text: 'No connection. The signature is saved on this device and will send when the signal is back.',
                }
              : {
                  tone: 'error',
                  text: 'No connection, and this device could not store the signature. Keep this screen open and try again when the signal is back.',
                },
          );
          return;
        }
      } else if (hasPhoto) {
        if (!ACCEPTED_IMAGE_TYPES.includes(photo.type as (typeof ACCEPTED_IMAGE_TYPES)[number])) {
          setFeedback({ tone: 'error', text: 'Use a JPEG, PNG or WebP photo.' });
          return;
        }
        if (photo.size > MAX_UPLOAD_BYTES) {
          setFeedback({ tone: 'error', text: 'That photo is too large. Keep it under 5 MB.' });
          return;
        }
        const path = proofPath(jobId, 'photo', photo.type);
        const { error } = await createClient()
          .storage.from('delivery-proofs')
          .upload(path, photo, { contentType: photo.type });
        if (error && !/exists|duplicate/i.test(error.message)) {
          setFeedback({
            tone: 'error',
            text: looksOffline(error.message)
              ? 'A photograph needs a connection. Get a signature instead — that can be saved now and sent later.'
              : 'The photograph could not be stored.',
          });
          return;
        }
        const result = await submitProof({
          jobId,
          recipientName,
          evidenceKind: 'photo',
          evidencePath: path,
          capturedAt,
          clientReference,
        });
        if (result.outcome === 'rejected' || result.outcome === 'signed_out') {
          setFeedback({ tone: 'error', text: result.error ?? 'Could not record the proof.' });
          return;
        }
      }
      setFeedback({ tone: 'success', text: 'Delivery recorded.' });
      router.refresh();
    } catch {
      setFeedback({ tone: 'error', text: 'No connection. Try again when the signal is back.' });
    } finally {
      setBusy(false);
    }
  }

  if (queued) {
    return (
      <div>
        {feedback ? <Notice tone={feedback.tone}>{feedback.text}</Notice> : null}
        {queued.rejection ? (
          <Notice tone="error" title="The saved proof was refused">
            {queued.rejection}
          </Notice>
        ) : (
          <Notice tone="info" title="Proof saved on this device">
            Signed for by {queued.recipientName}. Not sent yet — it will send when
            the signal is back.
          </Notice>
        )}
        <div className={styles.row}>
          {queued.rejection ? (
            <Button
              type="button"
              variant="secondary"
              onClick={() => proofQueue.remove(queued.clientReference)}
            >
              Discard and capture again
            </Button>
          ) : (
            <Button type="button" variant="secondary" onClick={() => void flush()}>
              Send now
            </Button>
          )}
        </div>
      </div>
    );
  }

  return (
    <form onSubmit={(event) => void handleSubmit(event)} noValidate>
      {feedback ? <Notice tone={feedback.tone}>{feedback.text}</Notice> : null}
      <Field
        id={`proof-recipient-${jobId}`}
        name="recipientName"
        label="Who received it?"
        autoComplete="off"
        maxLength={160}
        required
      />

      <p className={styles.canvasLabel} id={`proof-sign-label-${jobId}`}>
        Their signature
      </p>
      <canvas
        ref={canvasRef}
        className={styles.canvas}
        width={600}
        height={220}
        role="img"
        aria-labelledby={`proof-sign-label-${jobId}`}
        onPointerDown={startStroke}
        onPointerMove={continueStroke}
        onPointerUp={() => (drawing.current = false)}
        onPointerCancel={() => (drawing.current = false)}
      />
      <div className={styles.row}>
        <Button type="button" variant="secondary" onClick={clearSignature} disabled={!hasInk}>
          Clear signature
        </Button>
      </div>

      <div className={styles.fileField}>
        <label htmlFor={`proof-photo-${jobId}`} className={styles.fileFieldLabel}>
          Or a photograph of the handover
        </label>
        <input
          id={`proof-photo-${jobId}`}
          name="photo"
          type="file"
          accept={ACCEPTED_IMAGE_TYPES.join(',')}
          capture="environment"
        />
        <p className={styles.note}>
          If they cannot sign. A photograph needs a connection; a signature can
          be saved without one.
        </p>
      </div>

      <Button type="submit" pending={busy}>
        Record delivery
      </Button>
    </form>
  );
}
