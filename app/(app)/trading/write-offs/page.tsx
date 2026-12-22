import type { Metadata } from 'next';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { Notice } from '@/components/ui/Notice';
import { decideWriteOff } from '@/features/bagsakan/actions';
import { ReasonForm } from '@/features/bagsakan/components/ReasonForm';
import { listPendingWriteOffs } from '@/features/bagsakan/data';
import { formatKg, formatWhen, writeOffStageLabels } from '@/features/bagsakan/schema';
import { formatPeso } from '@/features/pricing/schema';
import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';

import styles from '../../bagsakan/bagsakan.module.css';

export const metadata: Metadata = { title: 'Write-off approvals — Farmalengke' };

export default async function WriteOffApprovalsPage() {
  if (!(await getVerifiedUserId())) redirect('/login');

  const roles = await getVerifiedRoles();
  if (!roles.includes('trading_desk') && !roles.includes('admin')) {
    return (
      <>
        <h1>Write-off approvals</h1>
        <Notice tone="error">Only the trading desk can approve write-offs.</Notice>
      </>
    );
  }

  const pending = await listPendingWriteOffs();

  return (
    <>
      <h1>Write-off approvals</h1>
      <p>
        A loss above the threshold, or one with no published price to value it
        by, stays on the books until somebody other than the person who reported
        it approves it here.
      </p>

      {pending.length === 0 ? (
        <EmptyState title="Nothing is waiting">No write-off needs a decision.</EmptyState>
      ) : (
        pending.map((w) => (
          <div key={w.id} className={styles.card}>
            <div className={styles.cardHead}>
              <h2>
                {w.commodityName}, {w.grade} — {formatKg(w.quantityKg)}
              </h2>
              <span className={styles.status}>Waiting</span>
            </div>
            <dl className={styles.facts}>
              <div>
                <dt>Site</dt>
                <dd>{w.siteName ?? '—'}</dd>
              </div>
              <div>
                <dt>Value</dt>
                <dd>{w.estimatedValue === null ? 'No price published' : formatPeso(w.estimatedValue)}</dd>
              </div>
              <div>
                <dt>Stage</dt>
                <dd>{writeOffStageLabels[w.stage]}</dd>
              </div>
              <div>
                <dt>Reported</dt>
                <dd>{formatWhen(w.requestedAt)}</dd>
              </div>
            </dl>
            <p className={styles.meta}>Reason given: {w.reason}</p>

            {w.requestedByMe ? (
              <Notice tone="info">
                You reported this one, so somebody else has to decide it.
              </Notice>
            ) : (
              <ReasonForm
                action={decideWriteOff}
                idPrefix={`decide-${w.id}`}
                values={{ writeOffId: w.id }}
                fieldName="note"
                fieldLabel="Note"
                fieldHint="Required if you reject it."
                choices={[
                  { value: 'approve', label: 'Approve', variant: 'primary' },
                  { value: 'reject', label: 'Reject', variant: 'primary' },
                ]}
              />
            )}
          </div>
        ))
      )}
    </>
  );
}
