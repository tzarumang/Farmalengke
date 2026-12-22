'use client';

import { useActionState } from 'react';

import { Button } from '@/components/ui/Button';
import { Field } from '@/components/ui/Field';
import { Notice } from '@/components/ui/Notice';
import { Select } from '@/components/ui/Select';

import { dispatchLot, requestWriteOff, transferLot, type BagsakanState } from '../actions';
import { WRITE_OFF_STAGES, writeOffStageLabels, type Site } from '../schema';

import styles from './forms.module.css';

const initialState: BagsakanState = {};

function MovementFields({
  lotId,
  prefix,
  state,
  reasonLabel,
}: {
  lotId: string;
  prefix: string;
  state: BagsakanState;
  reasonLabel: string;
}) {
  return (
    <>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      {state.message ? <Notice tone="success">{state.message}</Notice> : null}
      <input type="hidden" name="lotId" value={lotId} />
      <Field
        id={`${prefix}-qty-${lotId}`}
        name="quantityKg"
        type="text"
        inputMode="decimal"
        label="Kilograms"
        error={state.fieldErrors?.quantityKg}
        required
      />
      <Field
        id={`${prefix}-reason-${lotId}`}
        name="reason"
        label={reasonLabel}
        maxLength={300}
        error={state.fieldErrors?.reason}
        required
      />
    </>
  );
}

/**
 * The three ways stock leaves a lot. Each is its own recorded movement with a
 * reason and the person who made it (FR-15); there is no way to edit a quantity.
 */
export function LotActions({ lotId, otherSites }: { lotId: string; otherSites: Site[] }) {
  const [dispatchState, dispatchAction, dispatching] = useActionState(dispatchLot, initialState);
  const [transferState, transferAction, transferring] = useActionState(transferLot, initialState);
  const [writeOffState, writeOffAction, writingOff] = useActionState(requestWriteOff, initialState);

  return (
    <div className={styles.lotActions}>
      <details className={styles.details}>
        <summary>Dispatch</summary>
        <form action={dispatchAction} noValidate>
          <MovementFields
            lotId={lotId}
            prefix="dispatch"
            state={dispatchState}
            reasonLabel="Where is it going?"
          />
          <Button type="submit" pending={dispatching}>
            Record dispatch
          </Button>
        </form>
      </details>

      {otherSites.length > 0 ? (
        <details className={styles.details}>
          <summary>Transfer to another site</summary>
          <form action={transferAction} noValidate>
            <Select
              id={`transfer-site-${lotId}`}
              name="toSiteId"
              label="To"
              placeholder="Choose…"
              options={otherSites.map((s) => ({ value: s.id, label: s.name }))}
              error={transferState.fieldErrors?.toSiteId}
              required
            />
            <MovementFields
              lotId={lotId}
              prefix="transfer"
              state={transferState}
              reasonLabel="Why is it moving?"
            />
            <Button type="submit" pending={transferring}>
              Send
            </Button>
          </form>
        </details>
      ) : null}

      <details className={styles.details}>
        <summary>Write off</summary>
        <form action={writeOffAction} noValidate>
          <Select
            id={`writeoff-stage-${lotId}`}
            name="stage"
            label="Where did the loss happen?"
            placeholder="Choose…"
            options={WRITE_OFF_STAGES.map((s) => ({ value: s, label: writeOffStageLabels[s] }))}
            error={writeOffState.fieldErrors?.stage}
            required
          />
          <MovementFields
            lotId={lotId}
            prefix="writeoff"
            state={writeOffState}
            reasonLabel="What happened to it?"
          />
          <p className={styles.note}>
            A large loss, or one with no published price to value it by, waits for
            somebody on the trading desk to approve it.
          </p>
          <Button type="submit" pending={writingOff}>
            Write off
          </Button>
        </form>
      </details>
    </div>
  );
}
