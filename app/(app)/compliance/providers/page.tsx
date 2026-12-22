import type { Metadata } from 'next';
import { redirect } from 'next/navigation';

import { EmptyState } from '@/components/ui/EmptyState';
import { Notice } from '@/components/ui/Notice';
import { ReasonForm } from '@/features/bagsakan/components/ReasonForm';
import { reviewProviderDocument, setProviderStatus } from '@/features/logistics/actions';
import { listProvidersForReview, listVehicleTypes } from '@/features/logistics/data';
import {
  providerDocumentLabels,
  providerDocumentStatusLabels,
  providerStatusLabels,
} from '@/features/logistics/schema';
import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';

import styles from '../../bagsakan/bagsakan.module.css';

export const metadata: Metadata = { title: 'Delivery providers — Farmalengke' };

export default async function ProviderReviewPage() {
  const userId = await getVerifiedUserId();
  if (!userId) redirect('/login');

  const roles = await getVerifiedRoles();
  if (!roles.includes('compliance') && !roles.includes('admin')) {
    return (
      <>
        <h1>Delivery providers</h1>
        <Notice tone="error">Only compliance can review delivery providers.</Notice>
      </>
    );
  }

  const [providers, vehicleTypes] = await Promise.all([listProvidersForReview(), listVehicleTypes()]);
  const vehicleName = (code: string) => vehicleTypes.find((v) => v.code === code)?.nameEn ?? code;

  return (
    <>
      <h1>Delivery providers</h1>
      <p>
        A provider is offered jobs only while verified and holding every document
        their vehicle requires, checked and in date. Check the date you type
        against the one printed on the image.
      </p>

      {providers.length === 0 ? (
        <EmptyState title="Nothing to review">No registration or document is waiting.</EmptyState>
      ) : (
        providers.map((provider) => (
          <section key={provider.id} className={styles.card}>
            <div className={styles.cardHead}>
              <h2>{provider.displayName ?? provider.mobileNumber ?? 'Provider'}</h2>
              <span className={styles.status}>{providerStatusLabels[provider.status]}</span>
            </div>
            <p className={styles.meta}>
              {vehicleName(provider.vehicleTypeCode)} · {provider.plateNumber} ·{' '}
              {provider.capacityKg} kg{provider.isRefrigerated ? ' · refrigerated' : ''} · areas:{' '}
              {provider.serviceRegions.join(', ') || 'none chosen'}
            </p>

            {provider.id === userId ? (
              <Notice tone="info">This is your own registration. Somebody else has to review it.</Notice>
            ) : (
              <>
                {provider.documents.map((doc) => (
                  <div key={doc.id} className={styles.card}>
                    <div className={styles.cardHead}>
                      <h3>{providerDocumentLabels[doc.type]}</h3>
                      <span className={styles.status}>
                        {doc.isExpired ? 'Expired' : providerDocumentStatusLabels[doc.status]}
                      </span>
                    </div>
                    <p className={styles.meta}>Expiry entered by the provider: {doc.expiresOn}</p>
                    {doc.status === 'submitted' ? (
                      <>
                        {doc.url ? (
                          // A short-lived signed link to a private bucket; not for the optimiser.
                          // eslint-disable-next-line @next/next/no-img-element
                          <img
                            className={styles.photo}
                            src={doc.url}
                            alt={`${providerDocumentLabels[doc.type]} submitted by the provider`}
                            width={480}
                            height={320}
                          />
                        ) : (
                          <Notice tone="error">The image could not be loaded.</Notice>
                        )}
                        <ReasonForm
                          action={reviewProviderDocument}
                          idPrefix={`doc-${doc.id}`}
                          values={{ documentId: doc.id }}
                          fieldName="reason"
                          fieldLabel="If rejecting, what is wrong?"
                          choices={[
                            { value: 'approve', label: 'Verify', variant: 'primary' },
                            { value: 'reject', label: 'Reject', variant: 'primary' },
                          ]}
                        />
                      </>
                    ) : doc.rejectionReason ? (
                      <p className={styles.meta}>Rejected: {doc.rejectionReason}</p>
                    ) : null}
                  </div>
                ))}

                {provider.missingDocuments.length > 0 ? (
                  <p className={styles.meta}>
                    Cannot be verified yet. Still needed, verified and in date:{' '}
                    {provider.missingDocuments.map((d) => providerDocumentLabels[d]).join(', ')}.
                  </p>
                ) : null}

                {provider.status === 'suspended' && provider.missingDocuments.length > 0 ? null : (
                  <ReasonForm
                    action={setProviderStatus}
                    idPrefix={`provider-${provider.id}`}
                    values={{ providerId: provider.id }}
                    fieldName="reason"
                    fieldLabel="If suspending, why?"
                    choices={[
                      ...(provider.status !== 'verified' && provider.missingDocuments.length === 0
                        ? [{ value: 'verified', label: 'Verify provider', variant: 'primary' as const }]
                        : []),
                      ...(provider.status !== 'suspended'
                        ? [{ value: 'suspended', label: 'Suspend' }]
                        : []),
                    ]}
                  />
                )}
              </>
            )}
          </section>
        ))
      )}
    </>
  );
}
