import type { Metadata } from 'next';
import Link from 'next/link';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { Notice } from '@/components/ui/Notice';
import { ReasonForm } from '@/features/bagsakan/components/ReasonForm';
import { listSiteLots, listWorkSites } from '@/features/bagsakan/data';
import { formatKg, formatWhen } from '@/features/bagsakan/schema';
import { cancelJob } from '@/features/logistics/actions';
import { JobForm, OfferJob } from '@/features/logistics/components/JobForms';
import {
  getAssignmentMode,
  listJobCandidates,
  listSiteJobs,
  listVehicleTypes,
} from '@/features/logistics/data';
import { jobStatusLabels } from '@/features/logistics/schema';
import { formatPeso } from '@/features/pricing/schema';
import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';
import { listCommodities } from '@/features/reference/data';

import styles from '../bagsakan.module.css';

export const metadata: Metadata = { title: 'Delivery jobs — Farmalengke' };

export default async function SiteJobsPage({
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
        <h1>Delivery jobs</h1>
        <Notice tone="error">Only bagsakan staff can see this page.</Notice>
      </>
    );
  }

  const sites = await listWorkSites();
  if (sites.length === 0) {
    return (
      <>
        <h1>Delivery jobs</h1>
        <EmptyState title="You are not assigned to a site">
          An administrator has to assign you to a bagsakan first.
        </EmptyState>
      </>
    );
  }

  const { site: requested } = await searchParams;
  const site = sites.find((s) => s.id === requested) ?? sites[0]!;

  const [jobs, lots, commodities, vehicleTypes, mode] = await Promise.all([
    listSiteJobs(site.id),
    listSiteLots(site.id),
    listCommodities(),
    listVehicleTypes(),
    getAssignmentMode(),
  ]);

  const openJobs = jobs.filter((j) => j.status === 'open');
  const candidates = new Map(
    await Promise.all(
      openJobs.map(async (job) => [job.id, await listJobCandidates(job.id)] as const),
    ),
  );

  const orderOptions = lots
    .filter((lot) => lot.orderLineId !== null)
    .map((lot) => ({
      orderLineId: lot.orderLineId as string,
      label: `Order held by: ${lot.commodityName}, ${lot.grade}, ${formatKg(lot.quantityKg)}`,
    }))
    .filter((o, index, all) => all.findIndex((x) => x.orderLineId === o.orderLineId) === index);

  return (
    <>
      <h1>Delivery jobs</h1>

      {sites.length > 1 ? (
        <ul className={styles.sites} aria-label="Sites">
          {sites.map((s) => (
            <li key={s.id}>
              <Link
                href={{ pathname: '/bagsakan/jobs', query: { site: s.id } }}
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
        {mode === 'first_come'
          ? 'Open jobs are shown to every provider who can do them; the first to accept takes it.'
          : 'A job is shown only to the provider it is offered to.'}
      </p>

      <section className={styles.section}>
        <h2>Jobs</h2>
        {jobs.length === 0 ? (
          <p>No jobs yet.</p>
        ) : (
          jobs.map((job) => (
            <div key={job.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {job.commodityName}, {formatKg(job.weightKg)} to {job.destination}
                </h3>
                <span className={styles.status}>
                  {job.status === 'open' && job.isOfferedToSomeone
                    ? 'Offered, not yet accepted'
                    : jobStatusLabels[job.status]}
                </span>
              </div>
              <p className={styles.meta}>
                {formatWhen(job.windowStart)} to {formatWhen(job.windowEnd)} ·{' '}
                {formatPeso(job.paymentAmount)}
                {job.failureReason ? ` · Failed: ${job.failureReason}` : ''}
                {job.proof
                  ? ` · Received by ${job.proof.recipientName}${
                      job.proof.confirmedAt ? ', confirmed' : ', not yet confirmed'
                    }`
                  : ''}
              </p>

              {job.status === 'open' ? (
                <div className={styles.stack}>
                  <OfferJob jobId={job.id} candidates={candidates.get(job.id) ?? []} />
                  <details>
                    <summary>Cancel this job</summary>
                    <ReasonForm
                      action={cancelJob}
                      idPrefix={`cancel-${job.id}`}
                      values={{ jobId: job.id }}
                      fieldName="reason"
                      fieldLabel="Why is it cancelled?"
                      choices={[{ value: 'cancel', label: 'Cancel job' }]}
                    />
                  </details>
                </div>
              ) : null}
            </div>
          ))
        )}
      </section>

      <section className={styles.section}>
        <h2>New job</h2>
        <JobForm
          siteId={site.id}
          commodities={commodities}
          vehicleTypes={vehicleTypes}
          orderOptions={orderOptions}
        />
      </section>
    </>
  );
}
