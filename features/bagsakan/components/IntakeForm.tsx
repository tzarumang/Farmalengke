'use client';

import { useCallback, useEffect, useRef, useState, useSyncExternalStore, useTransition } from 'react';

import { Button } from '@/components/ui/Button';
import { Field } from '@/components/ui/Field';
import { Notice } from '@/components/ui/Notice';
import { Select } from '@/components/ui/Select';
import type { Commodity } from '@/features/reference/types';

import { lookupFarmer, submitIntake, type FarmerLookupState } from '../actions';
import { formatKg, matchKindLabels, type GradingStandard } from '../schema';

import { intakeQueue, type QueuedIntake } from './intakeQueue';
import styles from './IntakeForm.module.css';

type Feedback = { tone: 'success' | 'error' | 'info'; text: string } | null;

/**
 * Records produce arriving at the gate (FR-13, FR-14).
 *
 * The form works without a connection once the page is open. Saving always
 * tries the server first; if the server cannot be reached the record is kept on
 * the device and sent when the signal returns. What it cannot do offline is
 * look a farmer up or show what they were expected to bring, so an offline
 * record is a walk-in — and if it turns out a listing was waiting for it, the
 * server holds the two for a person to reconcile rather than guessing.
 */
export function IntakeForm({
  siteId,
  userId,
  commodities,
  standards,
}: {
  siteId: string;
  /** The signed-in operator: the offline queue is theirs alone. */
  userId: string;
  commodities: Commodity[];
  standards: GradingStandard[];
}) {
  const everyQueued = useSyncExternalStore(
    intakeQueue.subscribe,
    intakeQueue.getSnapshot,
    intakeQueue.getServerSnapshot,
  );
  const queue = everyQueued.filter((entry) => entry.userId === userId);
  const othersQueued = everyQueued.length - queue.length;

  const formRef = useRef<HTMLFormElement>(null);
  const [mobile, setMobile] = useState('');
  const [lookup, setLookup] = useState<FarmerLookupState>({});
  const [commodityId, setCommodityId] = useState('');
  const [standardId, setStandardId] = useState('');
  const [fieldErrors, setFieldErrors] = useState<Record<string, string>>({});
  const [feedback, setFeedback] = useState<Feedback>(null);
  const [looking, startLookup] = useTransition();
  const [saving, setSaving] = useState(false);
  const [sending, setSending] = useState(false);

  const commodityStandards = standards.filter((s) => s.commodityId === commodityId);
  const standard = commodityStandards.find((s) => s.id === standardId) ?? null;
  const expected = (lookup.expected ?? []).filter((e) => e.commodityId === commodityId);

  const flush = useCallback(async () => {
    setSending(true);
    try {
      for (const entry of intakeQueue.getSnapshot()) {
        if (entry.rejection || entry.userId !== userId) continue;
        const reference = entry.payload.clientReference ?? '';
        const result = await submitIntake(entry.payload);
        if (result.outcome === 'signed_out') {
          setFeedback({ tone: 'error', text: 'You are signed out. Sign in again to send the saved records.' });
          break;
        }
        if (result.outcome === 'rejected') {
          intakeQueue.markRejected(reference, result.error ?? 'The server refused this record.');
        } else {
          intakeQueue.remove(reference);
          if (result.outcome === 'conflict') {
            setFeedback({
              tone: 'info',
              text: 'A queued record clashed with one already received. It is listed under “Needs a decision” below.',
            });
          }
        }
      }
    } catch {
      // Still no connection. Everything unsent stays queued.
    } finally {
      setSending(false);
    }
  }, [userId]);

  useEffect(() => {
    const onOnline = () => void flush();
    window.addEventListener('online', onOnline);
    return () => window.removeEventListener('online', onOnline);
  }, [flush]);

  function runLookup() {
    const data = new FormData();
    data.set('mobileNumber', mobile);
    startLookup(async () => {
      try {
        setLookup(await lookupFarmer({}, data));
      } catch {
        setLookup({
          error:
            'No connection, so the farmer cannot be checked now. You can still save; the number is checked when it sends.',
        });
      }
    });
  }

  async function handleSubmit(event: React.FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const text = (name: string) => String(form.get(name) ?? '').trim();

    const payload: Record<string, string> = {
      siteId,
      mobileNumber: mobile,
      commodityId,
      gradingStandardId: standardId,
      grade: text('grade'),
      grossWeightKg: text('grossWeightKg'),
      tareWeightKg: text('tareWeightKg'),
      match: text('match') || 'walk_in',
      // The device's clock, now: when the produce arrived, not when it synced.
      arrivedAt: new Date().toISOString(),
      clientReference: crypto.randomUUID(),
    };

    setSaving(true);
    setFeedback(null);
    setFieldErrors({});

    try {
      const result = await submitIntake(payload);
      if (result.outcome === 'rejected' || result.outcome === 'signed_out') {
        setFieldErrors(result.fieldErrors ?? {});
        setFeedback({ tone: 'error', text: result.error ?? 'Could not record the intake.' });
        return;
      }
      setFeedback(
        result.outcome === 'conflict'
          ? {
              tone: 'info',
              text: 'This clashes with a record already received, so it has NOT been added. It is under “Needs a decision” below.',
            }
          : {
              tone: 'success',
              text: 'Recorded. Add the photograph below, then the farmer can agree it on their phone.',
            },
      );
    } catch {
      const commodity = commodities.find((c) => c.id === commodityId)?.nameEn ?? 'Produce';
      const entry: QueuedIntake = {
        userId,
        payload,
        summary: `${commodity}, ${payload.grossWeightKg} kg gross, ${payload.grade} — ${mobile}`,
        queuedAt: payload.arrivedAt ?? '',
      };
      if (!intakeQueue.add(entry)) {
        setFeedback({
          tone: 'error',
          text: 'No connection, and this device could not store the record. Write it down and enter it again when the signal is back.',
        });
        return;
      }
      setFeedback({
        tone: 'info',
        text: 'No connection. Saved on this device; it will send when the signal is back. Do not clear this browser’s data before then.',
      });
    } finally {
      setSaving(false);
    }

    formRef.current?.reset();
    setMobile('');
    setLookup({});
    setCommodityId('');
    setStandardId('');
  }

  return (
    <>
      {othersQueued > 0 ? (
        <Notice tone="info">
          {othersQueued === 1 ? 'One record' : `${othersQueued} records`} saved on this device by
          another account {othersQueued === 1 ? 'has' : 'have'} not been sent. Only that person can
          send {othersQueued === 1 ? 'it' : 'them'}: ask them to sign in here.
        </Notice>
      ) : null}
      {queue.length > 0 ? (
        <section className={styles.queue} aria-label="Records waiting to send">
          <h3>Waiting to send ({queue.length})</h3>
          <ul className={styles.queueList}>
            {queue.map((entry) => (
              <li key={entry.payload.clientReference} className={styles.queueItem}>
                <span>{entry.summary}</span>
                {entry.rejection ? (
                  <>
                    <span className={styles.rejected}>Refused: {entry.rejection}</span>
                    <Button
                      type="button"
                      variant="secondary"
                      onClick={() => intakeQueue.remove(entry.payload.clientReference ?? '')}
                    >
                      Discard
                    </Button>
                  </>
                ) : (
                  <span className={styles.waiting}>Not sent yet</span>
                )}
              </li>
            ))}
          </ul>
          <Button type="button" variant="secondary" pending={sending} onClick={() => void flush()}>
            Send now
          </Button>
        </section>
      ) : null}

      {feedback ? <Notice tone={feedback.tone}>{feedback.text}</Notice> : null}

      {standards.length === 0 ? (
        <Notice tone="error" title="No grading standard yet">
          Intake cannot be recorded until the trading desk has entered the grading
          standard for at least one commodity.
        </Notice>
      ) : (
        <form ref={formRef} onSubmit={(event) => void handleSubmit(event)} noValidate>
          <div className={styles.lookup}>
            <Field
              id="intake-mobile"
              name="mobileNumber"
              type="tel"
              inputMode="tel"
              label="Farmer’s mobile number"
              value={mobile}
              onChange={(event) => {
                setMobile(event.target.value);
                setLookup({});
              }}
              error={fieldErrors.mobileNumber}
              required
            />
            <Button type="button" variant="secondary" pending={looking} onClick={runLookup}>
              Check
            </Button>
          </div>
          {lookup.error ? <Notice tone="error">{lookup.error}</Notice> : null}
          {lookup.farmer ? (
            <p className={styles.found} role="status">
              Farmer: <strong>{lookup.farmer.name ?? 'Name not given'}</strong>
            </p>
          ) : null}

          <Select
            id="intake-commodity"
            name="commodityId"
            label="Commodity"
            placeholder="Choose…"
            options={commodities.map((c) => ({ value: c.id, label: `${c.nameEn} (${c.nameFil})` }))}
            value={commodityId}
            onChange={(event) => {
              setCommodityId(event.target.value);
              setStandardId('');
            }}
            error={fieldErrors.commodityId}
            required
          />

          {commodityId && commodityStandards.length === 0 ? (
            <Notice tone="error">
              No grading standard has been entered for this commodity, so it cannot
              be graded yet. Ask the trading desk.
            </Notice>
          ) : null}

          {commodityStandards.length > 0 ? (
            <Select
              id="intake-standard"
              name="gradingStandardId"
              label="Grading standard applied"
              placeholder="Choose…"
              options={commodityStandards.map((s) => ({ value: s.id, label: s.name }))}
              value={standardId}
              onChange={(event) => setStandardId(event.target.value)}
              error={fieldErrors.gradingStandardId}
              required
            />
          ) : null}

          {standard ? (
            <Select
              id="intake-grade"
              name="grade"
              label="Grade"
              placeholder="Choose…"
              options={standard.grades.map((g) => ({ value: g, label: g }))}
              error={fieldErrors.grade}
              required
            />
          ) : null}

          <Field
            id="intake-gross"
            name="grossWeightKg"
            type="text"
            inputMode="decimal"
            label="Weight on the scale (kg)"
            error={fieldErrors.grossWeightKg}
            required
          />
          <Field
            id="intake-tare"
            name="tareWeightKg"
            type="text"
            inputMode="decimal"
            label="Container weight (kg)"
            hint="Crates, sacks or the cart. Leave empty if weighed loose."
            error={fieldErrors.tareWeightKg}
          />

          <Select
            id="intake-match"
            name="match"
            label="What is this delivery for?"
            hint={
              lookup.farmer
                ? undefined
                : 'Check the farmer’s number to see listings and orders waiting for them.'
            }
            options={[
              { value: 'walk_in', label: matchKindLabels.walk_in },
              ...expected.map((e) => ({
                value: `${e.matchKind}:${e.matchId}`,
                label: `${matchKindLabels[e.matchKind]} — ${formatKg(e.quantityKg)}${
                  e.claimedGrade ? `, farmer said ${e.claimedGrade}` : ''
                }`,
              })),
            ]}
            defaultValue="walk_in"
          />

          <Button type="submit" pending={saving} disabled={saving || !standard}>
            Save intake
          </Button>
        </form>
      )}
    </>
  );
}
