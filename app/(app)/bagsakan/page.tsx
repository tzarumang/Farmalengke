import type { Metadata } from 'next';
import Link from 'next/link';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { Notice } from '@/components/ui/Notice';
import { voidIntake, resolveConflict } from '@/features/bagsakan/actions';
import { IntakeForm } from '@/features/bagsakan/components/IntakeForm';
import { IntakePhoto } from '@/features/bagsakan/components/IntakePhoto';
import { ReasonForm } from '@/features/bagsakan/components/ReasonForm';
import {
  listGradingStandards,
  listOpenConflicts,
  listSiteIntakes,
  listWorkSites,
} from '@/features/bagsakan/data';
import {
  formatKg,
  formatWhen,
  intakeStatusLabels,
  matchKindLabels,
} from '@/features/bagsakan/schema';
import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';
import { listCommodities } from '@/features/reference/data';

import styles from './bagsakan.module.css';

export const metadata: Metadata = { title: 'Intake — Farmalengke' };

export default async function BagsakanPage({
  searchParams,
}: {
  searchParams: Promise<{ site?: string }>;
}) {
  const userId = await getVerifiedUserId();
  if (!userId) redirect('/login');

  const roles = await getVerifiedRoles();
  const isOperator = roles.includes('bagsakan_operator');
  if (!isOperator && !roles.includes('trading_desk') && !roles.includes('admin')) {
    return (
      <>
        <h1>Intake</h1>
        <Notice tone="error">Only bagsakan staff can see this page.</Notice>
      </>
    );
  }

  const sites = await listWorkSites();
  if (sites.length === 0) {
    return (
      <>
        <h1>Intake</h1>
        <EmptyState title="You are not assigned to a site">
          An administrator has to assign you to a bagsakan before you can record
          anything there.
        </EmptyState>
      </>
    );
  }

  const { site: requested } = await searchParams;
  const site = sites.find((s) => s.id === requested) ?? sites[0]!;

  const [intakes, conflicts, standards, commodities] = await Promise.all([
    listSiteIntakes(site.id),
    listOpenConflicts(site.id),
    listGradingStandards(),
    listCommodities(),
  ]);

  const open = intakes.filter((i) => i.status === 'recorded' || i.status === 'disputed');
  const settled = intakes.filter((i) => i.status === 'agreed' || i.status === 'voided');

  return (
    <>
      <h1>Intake</h1>

      {sites.length > 1 ? (
        <ul className={styles.sites} aria-label="Sites">
          {sites.map((s) => (
            <li key={s.id}>
              <Link
                href={{ pathname: '/bagsakan', query: { site: s.id } }}
                aria-current={s.id === site.id ? 'page' : undefined}
              >
                {s.name}
              </Link>
            </li>
          ))}
        </ul>
      ) : null}

      <p className={styles.meta}>
        {site.name} · {site.barangay}, {site.cityMunicipality} ·{' '}
        <Link href={{ pathname: '/bagsakan/inventory', query: { site: site.id } }}>
          Stock on hand
        </Link>
      </p>

      {isOperator ? (
        <section className={styles.section}>
          <h2>Record a delivery</h2>
          <IntakeForm siteId={site.id} userId={userId} commodities={commodities} standards={standards} />
        </section>
      ) : (
        <Notice tone="info">
          You can see this site’s records. Recording intake is for operators
          assigned to it.
        </Notice>
      )}

      {conflicts.length > 0 ? (
        <section className={styles.section}>
          <h2>Needs a decision ({conflicts.length})</h2>
          <p>
            These records arrived but clash with one already on file. Nothing was
            merged and nothing was thrown away: somebody has to decide.
          </p>
          {conflicts.map((conflict) => (
            <div key={conflict.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {conflict.kind === 'already_received'
                    ? 'A delivery for this listing or order was already received'
                    : 'The same record arrived twice with different details'}
                </h3>
                <span className={styles.status}>Unresolved</span>
              </div>
              <p className={styles.meta}>
                Arrived {formatWhen(conflict.detectedAt)}
                {conflict.submittedGrossKg !== null
                  ? ` · ${formatKg(conflict.submittedGrossKg)} gross`
                  : ''}
                {conflict.submittedGrade ? ` · ${conflict.submittedGrade}` : ''}
              </p>
              {isOperator ? (
                <ReasonForm
                  action={resolveConflict}
                  idPrefix={`conflict-${conflict.id}`}
                  values={{ conflictId: conflict.id }}
                  fieldName="note"
                  fieldLabel="What was decided, and why"
                  choices={[
                    { value: 'separate', label: 'It was a separate lot' },
                    { value: 'discard', label: 'Discard it' },
                  ]}
                />
              ) : null}
            </div>
          ))}
        </section>
      ) : null}

      <section className={styles.section}>
        <h2>Open</h2>
        {open.length === 0 ? (
          <p>Nothing is waiting.</p>
        ) : (
          open.map((intake) => (
            <div key={intake.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {intake.commodityName} — {intake.farmerName ?? 'Farmer'}
                </h3>
                <span className={styles.status}>{intakeStatusLabels[intake.status]}</span>
              </div>
              <dl className={styles.facts}>
                <div>
                  <dt>Net weight</dt>
                  <dd>{formatKg(intake.netWeightKg)}</dd>
                </div>
                <div>
                  <dt>Grade</dt>
                  <dd>{intake.grade}</dd>
                </div>
                <div>
                  <dt>Arrived</dt>
                  <dd>{formatWhen(intake.arrivedAt)}</dd>
                </div>
                <div>
                  <dt>For</dt>
                  <dd>{matchKindLabels[intake.matchKind]}</dd>
                </div>
              </dl>
              {intake.status === 'disputed' ? (
                <Notice tone="info" title="The farmer disagreed">
                  {intake.farmerNote ?? 'No reason given.'} Nothing has been taken into
                  stock. Void this record and weigh it again with the farmer.
                </Notice>
              ) : null}
              {isOperator ? (
                <div className={styles.stack}>
                  {intake.status === 'recorded' ? (
                    <IntakePhoto siteId={site.id} intakeId={intake.id} hasPhoto={intake.hasPhoto} />
                  ) : null}
                  <details>
                    <summary>Void this record</summary>
                    <ReasonForm
                      action={voidIntake}
                      idPrefix={`void-${intake.id}`}
                      values={{ intakeId: intake.id }}
                      fieldName="reason"
                      fieldLabel="Why is it being voided?"
                      choices={[{ value: 'void', label: 'Void' }]}
                    />
                  </details>
                </div>
              ) : null}
            </div>
          ))
        )}
      </section>

      <section className={styles.section}>
        <h2>Recent</h2>
        {settled.length === 0 ? (
          <p>No agreed deliveries yet.</p>
        ) : (
          <div className={styles.tableWrap}>
            <table className={styles.table}>
              <caption className="sr-only">Recently agreed and voided deliveries</caption>
              <thead>
                <tr>
                  <th scope="col">Arrived</th>
                  <th scope="col">Farmer</th>
                  <th scope="col">Commodity</th>
                  <th scope="col">Net</th>
                  <th scope="col">Grade</th>
                  <th scope="col">Status</th>
                  <th scope="col">Receipt</th>
                </tr>
              </thead>
              <tbody>
                {settled.map((intake) => (
                  <tr key={intake.id}>
                    <td>{formatWhen(intake.arrivedAt)}</td>
                    <td>{intake.farmerName ?? '—'}</td>
                    <td>{intake.commodityName}</td>
                    <td>{formatKg(intake.netWeightKg)}</td>
                    <td>{intake.grade}</td>
                    <td>
                      {intakeStatusLabels[intake.status]}
                      {intake.voidReason ? `: ${intake.voidReason}` : ''}
                    </td>
                    <td>{intake.receiptNo ?? '—'}</td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}
      </section>
    </>
  );
}
