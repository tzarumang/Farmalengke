import type { Metadata } from 'next';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { Notice } from '@/components/ui/Notice';
import { respondToIntake } from '@/features/bagsakan/actions';
import { ReasonForm } from '@/features/bagsakan/components/ReasonForm';
import { listOwnIntakes } from '@/features/bagsakan/data';
import { formatKg, formatWhen, intakeStatusLabels } from '@/features/bagsakan/schema';
import { getVerifiedUserId } from '@/features/profile/data';

import styles from '../bagsakan/bagsakan.module.css';

export const metadata: Metadata = { title: 'Your deliveries — Farmalengke' };

export default async function DeliveriesPage() {
  if (!(await getVerifiedUserId())) redirect('/login');

  const intakes = await listOwnIntakes();
  const waiting = intakes.filter((i) => i.status === 'recorded');
  const past = intakes.filter((i) => i.status !== 'recorded');

  return (
    <>
      <h1>Your deliveries</h1>
      <p>
        When you bring produce to a bagsakan, the weight and grade they record
        appear here. It counts only once you agree. If it is wrong, say so — you
        lose nothing by disagreeing.
      </p>

      {intakes.length === 0 ? (
        <EmptyState title="No deliveries yet">
          Deliveries you make to a bagsakan will show here for you to check.
        </EmptyState>
      ) : null}

      {waiting.length > 0 ? (
        <section className={styles.section}>
          <h2>Waiting for your answer</h2>
          {waiting.map((intake) => (
            <div key={intake.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {intake.commodityName} at {intake.siteName ?? 'the bagsakan'}
                </h3>
                <span className={styles.status}>{intakeStatusLabels[intake.status]}</span>
              </div>
              <dl className={styles.facts}>
                <div>
                  <dt>On the scale</dt>
                  <dd>{formatKg(intake.grossWeightKg)}</dd>
                </div>
                <div>
                  <dt>Container</dt>
                  <dd>{formatKg(intake.tareWeightKg)}</dd>
                </div>
                <div>
                  <dt>Your produce</dt>
                  <dd>{formatKg(intake.netWeightKg)}</dd>
                </div>
                <div>
                  <dt>Grade</dt>
                  <dd>{intake.grade}</dd>
                </div>
                <div>
                  <dt>Graded by</dt>
                  <dd>{intake.gradingStandardName}</dd>
                </div>
                <div>
                  <dt>Arrived</dt>
                  <dd>{formatWhen(intake.arrivedAt)}</dd>
                </div>
              </dl>

              {intake.photoUrl ? (
                // A short-lived signed link to a private bucket: not something the
                // image optimiser can or should fetch and cache.
                // eslint-disable-next-line @next/next/no-img-element
                <img
                  className={styles.photo}
                  src={intake.photoUrl}
                  alt={`Photograph of your ${intake.commodityName} taken at the site`}
                  width={480}
                  height={360}
                />
              ) : (
                <Notice tone="info">
                  The site has not added a photograph of your produce yet. You can
                  agree once they have; you can disagree now.
                </Notice>
              )}

              <ReasonForm
                action={respondToIntake}
                idPrefix={`respond-${intake.id}`}
                values={{ intakeId: intake.id }}
                fieldName="note"
                fieldLabel="Anything to add? (optional)"
                fieldHint="If you disagree, say what is wrong: the weight, the grade, or something else."
                choices={[
                  { value: 'agree', label: 'I agree', variant: 'primary' },
                  { value: 'disagree', label: 'I disagree', variant: 'primary' },
                ]}
              />
            </div>
          ))}
        </section>
      ) : null}

      {past.length > 0 ? (
        <section className={styles.section}>
          <h2>Receipts and history</h2>
          {past.map((intake) => (
            <div key={intake.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {intake.commodityName} — {formatKg(intake.netWeightKg)}, {intake.grade}
                </h3>
                <span className={styles.status}>{intakeStatusLabels[intake.status]}</span>
              </div>
              <p className={styles.meta}>
                {intake.siteName ?? 'Bagsakan'} · {formatWhen(intake.arrivedAt)}
                {intake.receiptNo ? ` · Receipt ${intake.receiptNo}` : ''}
              </p>
              {intake.status === 'disputed' ? (
                <p className={styles.meta}>
                  You disagreed{intake.farmerNote ? `: “${intake.farmerNote}”` : '.'} Nothing
                  was accepted.
                </p>
              ) : null}
              {intake.status === 'voided' && intake.voidReason ? (
                <p className={styles.meta}>Withdrawn by the site: {intake.voidReason}</p>
              ) : null}
            </div>
          ))}
        </section>
      ) : null}
    </>
  );
}
