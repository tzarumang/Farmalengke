import type { Metadata } from 'next';
import Link from 'next/link';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { Notice } from '@/components/ui/Notice';
import { receiveTransfer } from '@/features/bagsakan/actions';
import { ActionButton } from '@/features/bagsakan/components/ActionButton';
import { LotActions } from '@/features/bagsakan/components/LotActions';
import {
  getLossReport,
  listAllSites,
  listIncomingTransfers,
  listSiteLots,
  listSiteWriteOffs,
  listWorkSites,
} from '@/features/bagsakan/data';
import {
  LOSS_TARGET,
  formatAge,
  formatKg,
  formatWhen,
  writeOffStageLabels,
  writeOffStatusLabels,
} from '@/features/bagsakan/schema';
import { formatPeso } from '@/features/pricing/schema';
import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';

import styles from '../bagsakan.module.css';

export const metadata: Metadata = { title: 'Stock on hand — Farmalengke' };

const percent = new Intl.NumberFormat('en-PH', { style: 'percent', maximumFractionDigits: 1 });

export default async function InventoryPage({
  searchParams,
}: {
  searchParams: Promise<{ site?: string }>;
}) {
  if (!(await getVerifiedUserId())) redirect('/login');

  const roles = await getVerifiedRoles();
  if (
    !roles.includes('bagsakan_operator') &&
    !roles.includes('trading_desk') &&
    !roles.includes('admin')
  ) {
    return (
      <>
        <h1>Stock on hand</h1>
        <Notice tone="error">Only bagsakan staff can see this page.</Notice>
      </>
    );
  }

  const sites = await listWorkSites();
  if (sites.length === 0) {
    return (
      <>
        <h1>Stock on hand</h1>
        <EmptyState title="You are not assigned to a site">
          An administrator has to assign you to a bagsakan first.
        </EmptyState>
      </>
    );
  }

  const { site: requested } = await searchParams;
  const site = sites.find((s) => s.id === requested) ?? sites[0]!;

  const [lots, incoming, writeOffs, loss, allSites] = await Promise.all([
    listSiteLots(site.id),
    listIncomingTransfers(site.id),
    listSiteWriteOffs(site.id),
    getLossReport(site.id),
    listAllSites(),
  ]);

  const otherSites = allSites.filter((s) => s.id !== site.id && s.isActive);
  const ageing = lots.filter((lot) => lot.isAgeing);

  return (
    <>
      <h1>Stock on hand</h1>

      {sites.length > 1 ? (
        <ul className={styles.sites} aria-label="Sites">
          {sites.map((s) => (
            <li key={s.id}>
              <Link
                href={{ pathname: '/bagsakan/inventory', query: { site: s.id } }}
                aria-current={s.id === site.id ? 'page' : undefined}
              >
                {s.name}
              </Link>
            </li>
          ))}
        </ul>
      ) : null}

      <p className={styles.meta}>
        {site.name} ·{' '}
        <Link href={{ pathname: '/bagsakan', query: { site: site.id } }}>Intake</Link>
      </p>

      {loss ? (
        <section className={styles.section} aria-label="Loss over the last 30 days">
          <dl className={styles.facts}>
            <div>
              <dt>Received, last 30 days</dt>
              <dd>{formatKg(loss.receivedKg)}</dd>
            </div>
            <div>
              <dt>Written off</dt>
              <dd>{formatKg(loss.writtenOffKg)}</dd>
            </div>
            <div>
              <dt>Loss rate (target under {percent.format(LOSS_TARGET)})</dt>
              <dd>
                {loss.lossRate === null
                  ? 'Nothing received yet'
                  : `${percent.format(loss.lossRate)} — ${
                      loss.lossRate < LOSS_TARGET ? 'within target' : 'over target'
                    }`}
              </dd>
            </div>
          </dl>
        </section>
      ) : null}

      {ageing.length > 0 ? (
        <Notice tone="info" title={`${ageing.length} lot${ageing.length === 1 ? '' : 's'} held too long`}>
          Marked “Ageing” below. Move them first, or write them off if they are
          no longer saleable.
        </Notice>
      ) : null}

      {incoming.length > 0 ? (
        <section className={styles.section}>
          <h2>On the way here</h2>
          {incoming.map((transfer) => (
            <div key={transfer.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {transfer.commodityName}, {transfer.grade} — {formatKg(transfer.quantityKg)}
                </h3>
                <span className={styles.status}>In transit</span>
              </div>
              <p className={styles.meta}>
                Sent {formatWhen(transfer.sentAt)} · {transfer.reason}
              </p>
              <ActionButton action={receiveTransfer} values={{ transferId: transfer.id }} variant="primary">
                Received
              </ActionButton>
            </div>
          ))}
        </section>
      ) : null}

      <section className={styles.section}>
        <h2>Lots</h2>
        {lots.length === 0 ? (
          <EmptyState title="Nothing in stock">
            A lot appears here once its farmer has agreed the intake.
          </EmptyState>
        ) : (
          lots.map((lot) => (
            <div key={lot.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {lot.commodityName}, {lot.grade}
                </h3>
                <span className={styles.status}>{lot.isAgeing ? 'Ageing' : 'Fresh'}</span>
              </div>
              <dl className={styles.facts}>
                <div>
                  <dt>On hand</dt>
                  <dd>{formatKg(lot.quantityKg)}</dd>
                </div>
                <div>
                  <dt>Held for</dt>
                  <dd>
                    {formatAge(lot.ageHours)} (limit {formatAge(lot.limitHours)})
                  </dd>
                </div>
                <div>
                  <dt>Assigned</dt>
                  <dd>{lot.orderLineId ? 'To a buyer’s order' : 'Not assigned'}</dd>
                </div>
              </dl>
              <LotActions lotId={lot.id} otherSites={otherSites} />
            </div>
          ))
        )}
      </section>

      <section className={styles.section}>
        <h2>Write-offs</h2>
        {writeOffs.length === 0 ? (
          <p>None recorded.</p>
        ) : (
          <div className={styles.tableWrap}>
            <table className={styles.table}>
              <caption className="sr-only">Recent write-offs at this site</caption>
              <thead>
                <tr>
                  <th scope="col">When</th>
                  <th scope="col">Lot</th>
                  <th scope="col">Quantity</th>
                  <th scope="col">Value</th>
                  <th scope="col">Stage</th>
                  <th scope="col">Reason</th>
                  <th scope="col">Status</th>
                </tr>
              </thead>
              <tbody>
                {writeOffs.map((w) => (
                  <tr key={w.id}>
                    <td>{formatWhen(w.requestedAt)}</td>
                    <td>
                      {w.commodityName}, {w.grade}
                    </td>
                    <td>{formatKg(w.quantityKg)}</td>
                    <td>{w.estimatedValue === null ? 'No price published' : formatPeso(w.estimatedValue)}</td>
                    <td>{writeOffStageLabels[w.stage]}</td>
                    <td>{w.reason}</td>
                    <td>
                      {writeOffStatusLabels[w.status]}
                      {w.decisionNote ? `: ${w.decisionNote}` : ''}
                    </td>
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
