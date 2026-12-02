import { timingSafeEqual } from 'node:crypto';
import { Buffer } from 'node:buffer';
import { pollWebsiteAppointments } from './poll.mjs';
import { sendWebsiteAppointmentAlerts } from './alerts.mjs';

export function createAppointmentImportHandler(
  getEnv,
  { poll = pollWebsiteAppointments, notify = sendWebsiteAppointmentAlerts } = {},
) {
  const reply = (status, body) => Response.json(body, {
    status,
    headers: { 'Cache-Control': 'no-store' },
  });
  return async request => {
    if (request.method !== 'POST') return reply(405, { error: 'Method not allowed' });
    const secret = getEnv('BRISKERS_APPOINTMENTS_TRIGGER_SECRET');
    if (!secret || secret.length < 32) return reply(503, { error: 'Connector is not active' });
    const provided = Buffer.from(request.headers.get('x-briskers-appointment-key') ?? '');
    const expected = Buffer.from(secret);
    if (provided.length !== expected.length || !timingSafeEqual(provided, expected)) {
      return reply(401, { error: 'Unauthorized' });
    }

    const database = {
      supabaseUrl: getEnv('SUPABASE_URL'),
      supabaseSecret: getEnv('SUPABASE_SERVICE_ROLE_KEY'),
      businessId: getEnv('BRISKERS_APPOINTMENTS_BUSINESS_ID'),
    };
    const firstImportSeconds = Number(getEnv('BRISKERS_APPOINTMENTS_FIRST_IMPORT_SECONDS'));
    const googleClientId = getEnv('BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_ID');
    const googleClientSecret = getEnv('BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_SECRET');
    const googleRefreshToken = getEnv('BRISKERS_APPOINTMENTS_GOOGLE_REFRESH_TOKEN');
    if (Object.values(database).some(value => !value) || !googleClientId ||
        !googleClientSecret || !googleRefreshToken ||
        !Number.isSafeInteger(firstImportSeconds) || firstImportSeconds < 1) {
      return reply(503, { error: 'Connector is not configured' });
    }

    let importSucceeded = true;
    let alertsSucceeded = null;
    try {
      await poll({
        ...database, firstImportSeconds, mailbox: 'briskers.autorepair@gmail.com',
        googleClientId, googleClientSecret, googleRefreshToken,
      });
    } catch (_) {
      importSucceeded = false;
      console.error('Website appointment import failed.');
    }
    const firebase = getEnv('BRISKERS_APPOINTMENTS_FIREBASE_CREDENTIALS');
    if (firebase) {
      try {
        await notify({ ...database, firebaseCredentials: JSON.parse(firebase) });
        alertsSucceeded = true;
      } catch (_) {
        alertsSucceeded = false;
        console.error('Website appointment alert dispatch failed.');
      }
    }
    return reply(importSucceeded && alertsSucceeded !== false ? 200 : 502, {
      importSucceeded, alertsSucceeded,
    });
  };
}
