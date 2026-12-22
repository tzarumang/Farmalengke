'use client';

import { useActionState } from 'react';

import { Button } from '@/components/ui/Button';
import { Field } from '@/components/ui/Field';
import { Notice } from '@/components/ui/Notice';

import type { BagsakanState } from '../actions';

import styles from './forms.module.css';

const initialState: BagsakanState = {};

export interface ReasonChoice {
  value: string;
  label: string;
  variant?: 'primary' | 'secondary';
}

/**
 * A decision with words attached: void, resolve, approve or reject, agree or
 * disagree. Every choice is a submit button on the same form, so the two sides
 * of a decision are always offered together and with equal weight.
 */
export function ReasonForm({
  action,
  idPrefix,
  values,
  fieldName,
  fieldLabel,
  fieldHint,
  choiceName = 'decision',
  choices,
}: {
  action: (previous: BagsakanState, formData: FormData) => Promise<BagsakanState>;
  idPrefix: string;
  values: Record<string, string>;
  fieldName: string;
  fieldLabel: string;
  fieldHint?: string;
  choiceName?: string;
  choices: ReasonChoice[];
}) {
  const [state, formAction, pending] = useActionState(action, initialState);

  if (state.message) return <Notice tone="success">{state.message}</Notice>;

  return (
    <form action={formAction} noValidate>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      {Object.entries(values).map(([name, value]) => (
        <input key={name} type="hidden" name={name} value={value} />
      ))}
      <Field
        id={`${idPrefix}-${fieldName}`}
        name={fieldName}
        label={fieldLabel}
        hint={fieldHint}
        maxLength={300}
      />
      <div className={styles.choices}>
        {choices.map((choice) => (
          <Button
            key={choice.value}
            type="submit"
            name={choiceName}
            value={choice.value}
            variant={choice.variant ?? 'secondary'}
            pending={pending}
          >
            {choice.label}
          </Button>
        ))}
      </div>
    </form>
  );
}
