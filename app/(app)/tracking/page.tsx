import type { Metadata } from 'next';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { ActionButton } from '@/features/bagsakan/components/ActionButton';
import { formatKg, formatWhen } from '@/features/bagsakan/schema';
import { confirmDelivery } from '@/features/logistics/actions';
import { listBuyerDeliveries } from '@/features/logistics/data';
import { jobStatusLabels } from '@/features/logistics/schema';
import { getVerifiedUserId } from '@/features/profile/data';

import styles from '../bagsakan/bagsakan.module.css';

export const metadata: Metadata = { title: 'Track deliveries — Farmalengke' };

export default async function TrackingPage() {
  if (!(await getVerifiedUserId())) redirect('/login');

  const deliveries = await listBuyerDeliveries();

  return (
    <>
      <h1>Track deliveries</h1>

      {deliveries.length === 0 ? (
        <EmptyState title="Nothing on the way">
          When an order of yours is sent out for delivery, you can follow it here.
        </EmptyState>
      ) : (
        deliveries.map((job) => (
          <section key={job.id} className={styles.card}>
            <div className={styles.cardHead}>
              <h2>
                {job.commodityName}, {formatKg(job.weightKg)}
              </h2>
              <span className={styles.status}>{jobStatusLabels[job.status]}</span>
            </div>
            <p className={styles.meta}>
              From {job.siteName} to {job.destination} · expected{' '}
              {formatWhen(job.windowStart)} to {formatWhen(job.windowEnd)}
            </p>

            <ol className={styles.stack}>
              {job.events.map((event) => (
                <li key={`${event.status}-${event.occurredAt}`}>
                  <strong>{jobStatusLabels[event.status]}</strong> — {formatWhen(event.occurredAt)}
                  {event.note ? `. ${event.note}` : ''}
                </li>
              ))}
            </ol>

            {job.status === 'failed' && job.failureReason ? (
              <p className={styles.meta}>Could not be delivered: {job.failureReason}</p>
            ) : null}

            {job.lastLocation && (job.status === 'collected' || job.status === 'in_transit') ? (
              <p className={styles.meta}>
                Last reported position, {formatWhen(job.lastLocation.recordedAt)}:{' '}
                <a
                  href={`https://www.openstreetmap.org/?mlat=${job.lastLocation.latitude}&mlon=${job.lastLocation.longitude}#map=14/${job.lastLocation.latitude}/${job.lastLocation.longitude}`}
                  rel="noopener noreferrer"
                  target="_blank"
                >
                  {job.lastLocation.latitude}, {job.lastLocation.longitude} (opens a map in a new tab)
                </a>
              </p>
            ) : null}

            {job.proof ? (
              <>
                <h3>Proof of delivery</h3>
                <p className={styles.meta}>
                  Received by {job.proof.recipientName}, {formatWhen(job.proof.capturedAt)}
                </p>
                {job.proof.url ? (
                  // A short-lived signed link to a private bucket; not for the optimiser.
                  // eslint-disable-next-line @next/next/no-img-element
                  <img
                    className={styles.photo}
                    src={job.proof.url}
                    alt={
                      job.proof.evidenceKind === 'signature'
                        ? `Signature of ${job.proof.recipientName}`
                        : 'Photograph taken at the handover'
                    }
                    width={480}
                    height={176}
                  />
                ) : null}
                {job.proof.confirmedAt ? (
                  <p className={styles.meta}>You confirmed this {formatWhen(job.proof.confirmedAt)}.</p>
                ) : (
                  <>
                    <p>
                      If this is right, confirm it. If it is not — you did not receive it, or
                      that is not your signature — do not confirm, and contact the bagsakan.
                    </p>
                    <ActionButton action={confirmDelivery} values={{ jobId: job.id }} variant="primary">
                      Confirm I received it
                    </ActionButton>
                  </>
                )}
              </>
            ) : null}
          </section>
        ))
      )}
    </>
  );
}
