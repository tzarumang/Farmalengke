'use client';

/**
 * Proofs of delivery captured without a connection (FR-20).
 *
 * A signature is small enough to keep on the device as a data URL until the
 * signal returns. A photograph is not, so photographs need a connection.
 * `clientReference` is fixed when the recipient signs, which is what lets the
 * server treat a resend as the same proof.
 */

export interface QueuedProof {
  /** The account that captured it. Only that account is shown it or may send it. */
  userId?: string;
  jobId: string;
  recipientName: string;
  signatureDataUrl: string;
  capturedAt: string;
  clientReference: string;
  rejection?: string;
}

const KEY = 'farmalengke.proof-queue.v1';
const EMPTY: QueuedProof[] = [];
const listeners = new Set<() => void>();

let cachedRaw: string | null = null;
let cachedValue: QueuedProof[] = EMPTY;

function read(): QueuedProof[] {
  let raw: string | null = null;
  try {
    raw = window.localStorage.getItem(KEY);
  } catch {
    return EMPTY;
  }
  if (raw === cachedRaw) return cachedValue;
  cachedRaw = raw;
  try {
    const parsed: unknown = raw ? JSON.parse(raw) : [];
    cachedValue = Array.isArray(parsed) ? (parsed as QueuedProof[]) : EMPTY;
  } catch {
    cachedValue = EMPTY;
  }
  return cachedValue;
}

function write(next: QueuedProof[]): boolean {
  try {
    window.localStorage.setItem(KEY, JSON.stringify(next));
  } catch {
    return false;
  }
  for (const listener of listeners) listener();
  return true;
}

export const proofQueue = {
  subscribe(listener: () => void): () => void {
    listeners.add(listener);
    window.addEventListener('storage', listener);
    return () => {
      listeners.delete(listener);
      window.removeEventListener('storage', listener);
    };
  },
  getSnapshot: read,
  getServerSnapshot: (): QueuedProof[] => EMPTY,
  add(entry: QueuedProof): boolean {
    return write([
      ...read().filter((e) => !(e.jobId === entry.jobId && e.userId === entry.userId)),
      entry,
    ]);
  },
  remove(clientReference: string): void {
    write(read().filter((e) => e.clientReference !== clientReference));
  },
  markRejected(clientReference: string, rejection: string): void {
    write(read().map((e) => (e.clientReference === clientReference ? { ...e, rejection } : e)));
  },
};
