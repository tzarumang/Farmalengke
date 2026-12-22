'use client';

import { useActionState } from 'react';

import { Button } from '@/components/ui/Button';
import { Field } from '@/components/ui/Field';
import { Notice } from '@/components/ui/Notice';
import { Select } from '@/components/ui/Select';
import type { Commodity } from '@/features/reference/types';

import { createJob, offerJob, type LogisticsState } from '../actions';
import type { JobCandidate, VehicleType } from '../schema';

import styles from './logistics.module.css';

const initialState: LogisticsState = {};

export interface OrderOption {
  orderLineId: string;
  label: string;
}

export function JobForm({
  siteId,
  commodities,
  vehicleTypes,
  orderOptions,
}: {
  siteId: string;
  commodities: Commodity[];
  vehicleTypes: VehicleType[];
  orderOptions: OrderOption[];
}) {
  const [state, formAction, pending] = useActionState(createJob, initialState);

  return (
    <form action={formAction} noValidate>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      {state.message ? <Notice tone="success">{state.message}</Notice> : null}
      <input type="hidden" name="siteId" value={siteId} />

      {orderOptions.length > 0 ? (
        <Select
          id="job-order"
          name="orderLineId"
          label="Is this for a buyer’s order?"
          hint="If so, the destination is taken from the order and the buyer can follow the delivery."
          placeholder="No — enter the destination below"
          options={orderOptions.map((o) => ({ value: o.orderLineId, label: o.label }))}
        />
      ) : null}

      <fieldset className={styles.fieldset}>
        <legend>Destination</legend>
        <Field
          id="job-barangay"
          name="destinationBarangay"
          label="Barangay"
          error={state.fieldErrors?.destinationBarangay}
        />
        <Field id="job-city" name="destinationCity" label="City or municipality" />
        <Field id="job-province" name="destinationProvince" label="Province" />
      </fieldset>

      <Select
        id="job-commodity"
        name="commodityId"
        label="Commodity"
        placeholder="Choose…"
        options={commodities.map((c) => ({ value: c.id, label: c.nameEn }))}
        error={state.fieldErrors?.commodityId}
        required
      />
      <Field
        id="job-weight"
        name="weightKg"
        type="text"
        inputMode="decimal"
        label="Weight (kg)"
        error={state.fieldErrors?.weightKg}
        required
      />
      <Select
        id="job-vehicle"
        name="requiredVehicleType"
        label="Vehicle required"
        placeholder="Any vehicle that can carry it"
        options={vehicleTypes.map((v) => ({ value: v.code, label: v.nameEn }))}
      />
      <label className={styles.check}>
        <input type="checkbox" name="requiresRefrigeration" />
        <span>Needs a refrigerated vehicle</span>
      </label>
      <Field
        id="job-start"
        name="windowStart"
        type="datetime-local"
        label="Pickup from (Philippine time)"
        error={state.fieldErrors?.windowStart}
        required
      />
      <Field
        id="job-end"
        name="windowEnd"
        type="datetime-local"
        label="Deliver by (Philippine time)"
        error={state.fieldErrors?.windowEnd}
        required
      />
      <Field
        id="job-payment"
        name="paymentAmount"
        type="text"
        inputMode="decimal"
        label="What the job pays (PHP)"
        hint="Shown to providers before they accept, and fixed once somebody does."
        error={state.fieldErrors?.paymentAmount}
        required
      />
      <Button type="submit" pending={pending}>
        Create job
      </Button>
    </form>
  );
}

export function OfferJob({ jobId, candidates }: { jobId: string; candidates: JobCandidate[] }) {
  const [state, formAction, pending] = useActionState(offerJob, initialState);

  if (state.message) return <Notice tone="success">{state.message}</Notice>;
  if (candidates.length === 0) {
    return (
      <p className={styles.note}>
        No verified provider with papers in date has a vehicle that fits this job.
      </p>
    );
  }

  return (
    <form action={formAction} noValidate>
      {state.error ? <Notice tone="error">{state.error}</Notice> : null}
      <input type="hidden" name="jobId" value={jobId} />
      <Select
        id={`offer-${jobId}`}
        name="providerId"
        label="Offer to"
        placeholder="Choose…"
        options={candidates.map((c) => ({
          value: c.providerId,
          label: `${c.displayName ?? 'Provider'} — ${c.vehicleTypeCode}, ${c.capacityKg} kg`,
        }))}
        required
      />
      <Button type="submit" variant="secondary" pending={pending}>
        Offer
      </Button>
    </form>
  );
}
