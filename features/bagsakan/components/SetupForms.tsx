'use client';

import { useActionState } from 'react';

import { Button } from '@/components/ui/Button';
import { Field } from '@/components/ui/Field';
import { Notice } from '@/components/ui/Notice';
import { Select } from '@/components/ui/Select';
import type { Commodity, Region } from '@/features/reference/types';

import {
  assignStaff,
  createGradingStandard,
  createSite,
  setHoldLimit,
  type BagsakanState,
} from '../actions';

const initialState: BagsakanState = {};

function Feedback({ state }: { state: BagsakanState }) {
  return (
    <>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      {state.message ? <Notice tone="success">{state.message}</Notice> : null}
    </>
  );
}

export function SiteForm({ regions }: { regions: Region[] }) {
  const [state, formAction, pending] = useActionState(createSite, initialState);

  return (
    <form action={formAction} noValidate>
      <Feedback state={state} />
      <Field id="site-name" name="name" label="Site name" error={state.fieldErrors?.name} required />
      <Select
        id="site-region"
        name="regionCode"
        label="Region"
        hint="The site buys at this region’s published prices."
        placeholder="Choose…"
        options={regions.map((r) => ({ value: r.code, label: r.name }))}
        error={state.fieldErrors?.regionCode}
        required
      />
      <Field id="site-barangay" name="barangay" label="Barangay" error={state.fieldErrors?.barangay} required />
      <Field
        id="site-city"
        name="cityMunicipality"
        label="City or municipality"
        error={state.fieldErrors?.cityMunicipality}
        required
      />
      <Field id="site-province" name="province" label="Province" error={state.fieldErrors?.province} required />
      <Button type="submit" pending={pending}>
        Add site
      </Button>
    </form>
  );
}

export function StaffForm({ siteId }: { siteId: string }) {
  const [state, formAction, pending] = useActionState(assignStaff, initialState);

  return (
    <form action={formAction} noValidate>
      <Feedback state={state} />
      <input type="hidden" name="siteId" value={siteId} />
      <Field
        id={`staff-${siteId}`}
        name="mobileNumber"
        type="tel"
        inputMode="tel"
        label="Assign by mobile number"
        error={state.fieldErrors?.mobileNumber}
        required
      />
      <Button type="submit" variant="secondary" pending={pending}>
        Assign
      </Button>
    </form>
  );
}

export function StandardForm({ commodities }: { commodities: Commodity[] }) {
  const [state, formAction, pending] = useActionState(createGradingStandard, initialState);

  return (
    <form action={formAction} noValidate>
      <Feedback state={state} />
      <Select
        id="standard-commodity"
        name="commodityId"
        label="Commodity"
        placeholder="Choose…"
        options={commodities.map((c) => ({ value: c.id, label: c.nameEn }))}
        error={state.fieldErrors?.commodityId}
        required
      />
      <Field
        id="standard-name"
        name="name"
        label="Name of the standard"
        hint="As it is officially known, so a farmer can look it up."
        error={state.fieldErrors?.name}
        required
      />
      <Field
        id="standard-grades"
        name="grades"
        label="Grades, best first"
        hint="Separate with commas."
        error={state.fieldErrors?.grades}
        required
      />
      <Button type="submit" pending={pending}>
        Add standard
      </Button>
    </form>
  );
}

export function HoldLimitForm({ commodities }: { commodities: Commodity[] }) {
  const [state, formAction, pending] = useActionState(setHoldLimit, initialState);

  return (
    <form action={formAction} noValidate>
      <Feedback state={state} />
      <Select
        id="limit-commodity"
        name="commodityId"
        label="Commodity"
        placeholder="Choose…"
        options={commodities.map((c) => ({ value: c.id, label: c.nameEn }))}
        error={state.fieldErrors?.commodityId}
        required
      />
      <Field
        id="limit-hours"
        name="maxHours"
        type="text"
        inputMode="numeric"
        label="Flag a lot after this many hours"
        error={state.fieldErrors?.maxHours}
        required
      />
      <Button type="submit" variant="secondary" pending={pending}>
        Save limit
      </Button>
    </form>
  );
}
