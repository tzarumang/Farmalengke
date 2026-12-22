'use client';

import { useActionState } from 'react';

import { Button } from '@/components/ui/Button';
import { Notice } from '@/components/ui/Notice';

import type { BagsakanState } from '../actions';

const initialState: BagsakanState = {};

/** One button that runs one server action with fixed values, and shows what came back. */
export function ActionButton({
  action,
  values,
  variant = 'secondary',
  children,
}: {
  action: (previous: BagsakanState, formData: FormData) => Promise<BagsakanState>;
  values: Record<string, string>;
  variant?: 'primary' | 'secondary';
  children: React.ReactNode;
}) {
  const [state, formAction, pending] = useActionState(action, initialState);

  if (state.message) return <Notice tone="success">{state.message}</Notice>;

  return (
    <form action={formAction}>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      {Object.entries(values).map(([name, value]) => (
        <input key={name} type="hidden" name={name} value={value} />
      ))}
      <Button type="submit" variant={variant} pending={pending}>
        {children}
      </Button>
    </form>
  );
}
