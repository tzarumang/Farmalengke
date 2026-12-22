import type { Metadata } from 'next';
import { redirect } from 'next/navigation';

import { Notice } from '@/components/ui/Notice';
import { retireGradingStandard } from '@/features/bagsakan/actions';
import { ActionButton } from '@/features/bagsakan/components/ActionButton';
import { HoldLimitForm, StandardForm } from '@/features/bagsakan/components/SetupForms';
import { listGradingStandards, listHoldLimits } from '@/features/bagsakan/data';
import { getVerifiedRoles, getVerifiedUserId } from '@/features/profile/data';
import { listCommodities } from '@/features/reference/data';

import styles from '../../bagsakan/bagsakan.module.css';

export const metadata: Metadata = { title: 'Grading and holding — Farmalengke' };

export default async function GradingPage() {
  if (!(await getVerifiedUserId())) redirect('/login');

  const roles = await getVerifiedRoles();
  if (!roles.includes('trading_desk') && !roles.includes('admin')) {
    return (
      <>
        <h1>Grading and holding</h1>
        <Notice tone="error">Only the trading desk can set grading standards.</Notice>
      </>
    );
  }

  const [standards, limits, commodities] = await Promise.all([
    listGradingStandards(true),
    listHoldLimits(),
    listCommodities(),
  ]);
  const commodityName = (id: string) => commodities.find((c) => c.id === id)?.nameEn ?? 'Unknown';

  return (
    <>
      <h1>Grading and holding</h1>

      <section className={styles.section}>
        <h2>Grading standards</h2>
        <p>
          Every intake records the standard it was graded by. Enter the real,
          published standard for each commodity — a grade decides what a farmer
          is paid. A standard cannot be edited afterwards, because that would
          restate every delivery graded under it.
        </p>

        {standards.length === 0 ? (
          <Notice tone="info" title="None entered">
            Intake cannot start until at least one standard exists.
          </Notice>
        ) : (
          <div className={styles.tableWrap}>
            <table className={styles.table}>
              <caption className="sr-only">Grading standards</caption>
              <thead>
                <tr>
                  <th scope="col">Commodity</th>
                  <th scope="col">Standard</th>
                  <th scope="col">Grades, best first</th>
                  <th scope="col">Status</th>
                </tr>
              </thead>
              <tbody>
                {standards.map((s) => (
                  <tr key={s.id}>
                    <td>{commodityName(s.commodityId)}</td>
                    <td>{s.name}</td>
                    <td>{s.grades.join(', ')}</td>
                    <td>
                      {s.isActive ? (
                        <ActionButton action={retireGradingStandard} values={{ standardId: s.id }}>
                          Retire
                        </ActionButton>
                      ) : (
                        'Retired'
                      )}
                    </td>
                  </tr>
                ))}
              </tbody>
            </table>
          </div>
        )}

        <h3>Add a standard</h3>
        <StandardForm commodities={commodities} />
      </section>

      <section className={styles.section}>
        <h2>How long a lot may be held</h2>
        <p>
          A lot older than its commodity’s limit is flagged on the stock page.
          Commodities without their own limit use the platform default.
        </p>
        {limits.length > 0 ? (
          <ul>
            {limits.map((l) => (
              <li key={l.commodityId}>
                {commodityName(l.commodityId)}: {l.maxHours} hours
              </li>
            ))}
          </ul>
        ) : null}
        <HoldLimitForm commodities={commodities} />
      </section>
    </>
  );
}
