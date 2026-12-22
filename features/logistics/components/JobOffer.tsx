'use client';

import { useActionState } from 'react';

import { Button } from '@/components/ui/Button';
import { Notice } from '@/components/ui/Notice';

import { respondToJob, type LogisticsState } from '../actions';

import styles from './logistics.module.css';

const initialState: LogisticsState = {};

/** Accept and decline, side by side and equal: saying no costs nothing (FR-18). */
export function JobOffer({ jobId }: { jobId: string }) {
  const [state, formAction, pending] = useActionState(respondToJob, initialState);

  if (state.message) return <Notice tone="success">{state.message}</Notice>;

  return (
    <form action={formAction}>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      <input type="hidden" name="jobId" value={jobId} />
      <div className={styles.row}>
        <Button type="submit" name="decision" value="accept" pending={pending}>
          Accept
        </Button>
        <Button type="submit" name="decision" value="decline" pending={pending}>
          Decline
        </Button>
      </div>
    </form>
  );
}
