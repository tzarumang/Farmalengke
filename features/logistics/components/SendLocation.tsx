'use client';

import { useState } from 'react';

import { Button } from '@/components/ui/Button';

import { sendJobLocation } from '../actions';

import styles from './logistics.module.css';

/**
 * Sends one position, when pressed (FR-19). There is no background tracking:
 * the browser asks its own permission, the provider has separately agreed in
 * their settings, and each reading is a deliberate act.
 */
export function SendLocation({ jobId }: { jobId: string }) {
  const [busy, setBusy] = useState(false);
  const [note, setNote] = useState<string | null>(null);

  function send() {
    if (!('geolocation' in navigator)) {
      setNote('This device cannot report a location.');
      return;
    }
    setBusy(true);
    setNote(null);
    navigator.geolocation.getCurrentPosition(
      (position) => {
        sendJobLocation(jobId, position.coords.latitude, position.coords.longitude)
          .then((result) => setNote(result.error ?? 'Location sent.'))
          .catch(() => setNote('No connection. Location not sent.'))
          .finally(() => setBusy(false));
      },
      () => {
        setBusy(false);
        setNote('The device did not give a location. Nothing was sent.');
      },
      { enableHighAccuracy: false, timeout: 15_000, maximumAge: 60_000 },
    );
  }

  return (
    <div>
      <Button type="button" variant="secondary" pending={busy} onClick={send}>
        Send my location
      </Button>
      {note ? (
        <p className={styles.note} role="status">
          {note}
        </p>
      ) : null}
    </div>
  );
}
