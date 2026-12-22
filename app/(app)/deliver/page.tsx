import type { Metadata } from 'next';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { Notice } from '@/components/ui/Notice';
import { ReasonForm } from '@/features/bagsakan/components/ReasonForm';
import { formatKg, formatWhen } from '@/features/bagsakan/schema';
import { advanceJob } from '@/features/logistics/actions';
import { JobOffer } from '@/features/logistics/components/JobOffer';
import { ProofCapture } from '@/features/logistics/components/ProofCapture';
import {
  LocationSharing,
  ProviderDocumentUpload,
  ProviderForm,
} from '@/features/logistics/components/ProviderForms';
import { SendLocation } from '@/features/logistics/components/SendLocation';
import {
  getOwnProvider,
  listOfferedJobs,
  listOwnJobs,
  listVehicleTypes,
} from '@/features/logistics/data';
import {
  jobStatusLabels,
  providerDocumentLabels,
  providerDocumentStatusLabels,
  providerStatusLabels,
  type Job,
} from '@/features/logistics/schema';
import { formatPeso } from '@/features/pricing/schema';
import { getVerifiedUserId } from '@/features/profile/data';
import { listRegions } from '@/features/reference/data';

import styles from '../bagsakan/bagsakan.module.css';

export const metadata: Metadata = { title: 'Deliver — Farmalengke' };

function JobFacts({ job, vehicleName }: { job: Job; vehicleName: (code: string) => string }) {
  return (
    <dl className={styles.facts}>
      <div>
        <dt>Pick up</dt>
        <dd>{job.pickup}</dd>
      </div>
      <div>
        <dt>Deliver to</dt>
        <dd>{job.destination}</dd>
      </div>
      <div>
        <dt>Load</dt>
        <dd>
          {job.commodityName}, {formatKg(job.weightKg)}
        </dd>
      </div>
      <div>
        <dt>Vehicle</dt>
        <dd>
          {job.requiredVehicleType ? vehicleName(job.requiredVehicleType) : 'Any that can carry it'}
          {job.requiresRefrigeration ? ', refrigerated' : ''}
        </dd>
      </div>
      <div>
        <dt>Window</dt>
        <dd>
          {formatWhen(job.windowStart)} to {formatWhen(job.windowEnd)}
        </dd>
      </div>
      <div>
        <dt>Pays</dt>
        <dd>{formatPeso(job.paymentAmount)}</dd>
      </div>
    </dl>
  );
}

export default async function DeliverPage() {
  const userId = await getVerifiedUserId();
  if (!userId) redirect('/login');

  const [provider, vehicleTypes, regions] = await Promise.all([
    getOwnProvider(),
    listVehicleTypes(),
    listRegions(),
  ]);
  const vehicleName = (code: string) => vehicleTypes.find((v) => v.code === code)?.nameEn ?? code;

  if (!provider) {
    return (
      <>
        <h1>Deliver with Farmalengke</h1>
        <p>
          Register your vehicle to be offered delivery jobs from the bagsakan.
          You see what each job pays before you accept it, and you can always
          say no.
        </p>
        <ProviderForm provider={null} vehicleTypes={vehicleTypes} regions={regions} />
      </>
    );
  }

  const eligible = provider.status === 'verified' && provider.missingDocuments.length === 0;
  const [offered, mine] = eligible
    ? await Promise.all([listOfferedJobs(), listOwnJobs()])
    : [[], await listOwnJobs()];
  const active = mine.filter((j) => ['assigned', 'collected', 'in_transit'].includes(j.status));
  const finished = mine.filter((j) => ['delivered', 'failed'].includes(j.status));

  return (
    <>
      <h1>Deliver</h1>

      {eligible ? null : (
        <Notice tone="info" title="You are not being offered jobs yet">
          {provider.status === 'suspended'
            ? `Your registration is suspended${provider.statusReason ? `: ${provider.statusReason}` : '.'}`
            : provider.missingDocuments.length > 0
              ? `Still needed, checked and in date: ${provider.missingDocuments
                  .map((d) => providerDocumentLabels[d])
                  .join(', ')}.`
              : 'Your documents are in. We are checking your registration.'}
        </Notice>
      )}

      {active.length > 0 ? (
        <section className={styles.section}>
          <h2>Your jobs</h2>
          {active.map((job) => (
            <div key={job.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {job.commodityName} to {job.destination}
                </h3>
                <span className={styles.status}>{jobStatusLabels[job.status]}</span>
              </div>
              <JobFacts job={job} vehicleName={vehicleName} />

              <div className={styles.stack}>
                {job.status === 'assigned' ? (
                  <ReasonForm
                    action={advanceJob}
                    idPrefix={`advance-${job.id}`}
                    values={{ jobId: job.id }}
                    fieldName="reason"
                    fieldLabel="If it cannot be done, why?"
                    choices={[
                      { value: 'collected', label: 'I have collected it', variant: 'primary' },
                      { value: 'failed', label: 'Cannot complete' },
                    ]}
                  />
                ) : null}
                {job.status === 'collected' ? (
                  <ReasonForm
                    action={advanceJob}
                    idPrefix={`advance-${job.id}`}
                    values={{ jobId: job.id }}
                    fieldName="reason"
                    fieldLabel="If it cannot be done, why?"
                    choices={[
                      { value: 'in_transit', label: 'I am on the way', variant: 'primary' },
                      { value: 'failed', label: 'Cannot complete' },
                    ]}
                  />
                ) : null}
                {job.status === 'collected' || job.status === 'in_transit' ? (
                  <>
                    {provider.sharesLocation ? <SendLocation jobId={job.id} /> : null}
                    <details open={job.status === 'in_transit'}>
                      <summary>Record the delivery</summary>
                      <ProofCapture jobId={job.id} userId={userId} />
                    </details>
                  </>
                ) : null}
                {job.status === 'in_transit' ? (
                  <details>
                    <summary>It could not be delivered</summary>
                    <ReasonForm
                      action={advanceJob}
                      idPrefix={`fail-${job.id}`}
                      values={{ jobId: job.id }}
                      fieldName="reason"
                      fieldLabel="What happened?"
                      choices={[{ value: 'failed', label: 'Record as failed' }]}
                    />
                  </details>
                ) : null}
              </div>
            </div>
          ))}
        </section>
      ) : null}

      {eligible ? (
        <section className={styles.section}>
          <h2>Available jobs</h2>
          {offered.length === 0 ? (
            <EmptyState title="No jobs right now">
              Jobs that fit your vehicle and your areas appear here.
            </EmptyState>
          ) : (
            offered.map((job) => (
              <div key={job.id} className={styles.card}>
                <div className={styles.cardHead}>
                  <h3>
                    {job.commodityName} to {job.destination}
                  </h3>
                  <span className={styles.status}>
                    {job.isOfferedToSomeone ? 'Offered to you' : 'Open'}
                  </span>
                </div>
                <JobFacts job={job} vehicleName={vehicleName} />
                <JobOffer jobId={job.id} />
              </div>
            ))
          )}
        </section>
      ) : null}

      {finished.length > 0 ? (
        <section className={styles.section}>
          <h2>Finished</h2>
          {finished.map((job) => (
            <div key={job.id} className={styles.card}>
              <div className={styles.cardHead}>
                <h3>
                  {job.commodityName} to {job.destination}
                </h3>
                <span className={styles.status}>{jobStatusLabels[job.status]}</span>
              </div>
              <p className={styles.meta}>
                {formatPeso(job.paymentAmount)}
                {job.proof
                  ? ` · received by ${job.proof.recipientName}, ${formatWhen(job.proof.capturedAt)} · ${
                      job.proof.confirmedAt ? 'confirmed by the buyer' : 'not yet confirmed'
                    }`
                  : ''}
                {job.failureReason ? ` · ${job.failureReason}` : ''}
              </p>
            </div>
          ))}
        </section>
      ) : null}

      <section className={styles.section}>
        <h2>Your documents</h2>
        {provider.documents.length === 0 ? (
          <p>None sent yet.</p>
        ) : (
          <ul className={styles.stack}>
            {provider.documents.map((d) => (
              <li key={d.id}>
                <strong>{providerDocumentLabels[d.type]}</strong> —{' '}
                {d.isExpired && d.status === 'verified'
                  ? 'Expired'
                  : providerDocumentStatusLabels[d.status]}
                , expires {d.expiresOn}
                {d.rejectionReason ? `. ${d.rejectionReason}` : ''}
              </li>
            ))}
          </ul>
        )}
        <h3>Send a document</h3>
        <ProviderDocumentUpload providerId={provider.id} />
      </section>

      <section className={styles.section}>
        <h2>Your vehicle</h2>
        <p className={styles.meta}>Registration: {providerStatusLabels[provider.status]}</p>
        <ProviderForm provider={provider} vehicleTypes={vehicleTypes} regions={regions} />
      </section>

      <section className={styles.section}>
        <h2>Location</h2>
        <LocationSharing enabled={provider.sharesLocation} />
      </section>
    </>
  );
}
