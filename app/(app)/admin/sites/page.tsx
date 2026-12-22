import type { Metadata } from 'next';
import { redirect } from 'next/navigation';

import { Notice } from '@/components/ui/Notice';
import { removeStaff } from '@/features/bagsakan/actions';
import { ActionButton } from '@/features/bagsakan/components/ActionButton';
import { SiteForm, StaffForm } from '@/features/bagsakan/components/SetupForms';
import { listAllSites, listSiteStaff } from '@/features/bagsakan/data';
import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';
import { listRegions } from '@/features/reference/data';

import styles from '../../bagsakan/bagsakan.module.css';

export const metadata: Metadata = { title: 'Bagsakan sites — Farmalengke' };

export default async function AdminSitesPage() {
  if (!(await getVerifiedUserId())) redirect('/login');

  const roles = await getVerifiedRoles();
  if (!roles.includes('admin')) {
    return (
      <>
        <h1>Bagsakan sites</h1>
        <Notice tone="error">Only an administrator can manage sites.</Notice>
      </>
    );
  }

  const [sites, staff, regions] = await Promise.all([
    listAllSites(),
    listSiteStaff(),
    listRegions(),
  ]);

  return (
    <>
      <h1>Bagsakan sites</h1>
      <p>
        An operator can record and see only at the sites they are assigned to.
        Assigning somebody here does not give them the operator role; they need
        both.
      </p>

      {sites.map((site) => {
        const assigned = staff.filter((s) => s.siteId === site.id);
        return (
          <section key={site.id} className={styles.card}>
            <div className={styles.cardHead}>
              <h2>{site.name}</h2>
              <span className={styles.status}>{site.isActive ? 'Operating' : 'Closed'}</span>
            </div>
            <p className={styles.meta}>
              {site.barangay}, {site.cityMunicipality}, {site.province}
            </p>

            <h3>Staff</h3>
            {assigned.length === 0 ? (
              <p>Nobody is assigned.</p>
            ) : (
              <ul className={styles.stack}>
                {assigned.map((person) => (
                  <li key={person.assignmentId}>
                    {person.displayName ?? person.mobileNumber}
                    <ActionButton action={removeStaff} values={{ assignmentId: person.assignmentId }}>
                      Remove from site
                    </ActionButton>
                  </li>
                ))}
              </ul>
            )}
            <StaffForm siteId={site.id} />
          </section>
        );
      })}

      <section className={styles.section}>
        <h2>Add a site</h2>
        <SiteForm regions={regions} />
      </section>
    </>
  );
}
