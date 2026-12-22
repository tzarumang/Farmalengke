'use client';

/**
 * Intakes recorded on this device that have not reached the server yet (FR-13).
 *
 * Kept in localStorage so a record survives the tab being closed or the phone
 * restarting before the signal comes back. Each entry carries the
 * `clientReference` chosen when the operator pressed save, which is what lets
 * the server recognise a resend as the same record rather than a second lot.
 *
 * An entry holds the farmer's mobile number, on what may be a shared site
 * device. It is removed the moment the server has answered for it, and it is
 * only ever shown to, or sent by, the account that recorded it: a second
 * operator signing in on the same device must not send the first one's records
 * under their own name.
 */

export interface QueuedIntake {
  /** The account that recorded it. Entries without one predate this field and are never sent. */
  userId?: string;
  payload: Record<string, string>;
  /** Shown to the operator so they can tell queued records apart. */
  summary: string;
  queuedAt: string;
  /** Set when the server refused the record outright. It stays until a person discards it. */
  rejection?: string;
}

const KEY = 'farmalengke.intake-queue.v1';
const EMPTY: QueuedIntake[] = [];
const listeners = new Set<() => void>();

let cachedRaw: string | null = null;
let cachedValue: QueuedIntake[] = EMPTY;

function read(): QueuedIntake[] {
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
    cachedValue = Array.isArray(parsed) ? (parsed as QueuedIntake[]) : EMPTY;
  } catch {
    cachedValue = EMPTY;
  }
  return cachedValue;
}

function write(next: QueuedIntake[]): boolean {
  try {
    window.localStorage.setItem(KEY, JSON.stringify(next));
  } catch {
    return false;
  }
  for (const listener of listeners) listener();
  return true;
}

export const intakeQueue = {
  subscribe(listener: () => void): () => void {
    listeners.add(listener);
    window.addEventListener('storage', listener);
    return () => {
      listeners.delete(listener);
      window.removeEventListener('storage', listener);
    };
  },
  getSnapshot: read,
  getServerSnapshot: (): QueuedIntake[] => EMPTY,

  /** False when the device refused to store it — the caller must not tell the operator it is safe. */
  add(entry: QueuedIntake): boolean {
    return write([...read(), entry]);
  },
  remove(clientReference: string): void {
    write(read().filter((e) => e.payload.clientReference !== clientReference));
  },
  markRejected(clientReference: string, rejection: string): void {
    write(
      read().map((e) =>
        e.payload.clientReference === clientReference ? { ...e, rejection } : e,
      ),
    );
  },
};
