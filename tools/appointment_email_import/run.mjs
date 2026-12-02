import { pollWebsiteAppointments } from './poll.mjs';
import { sendWebsiteAppointmentAlerts } from './alerts.mjs';

const env = process.env;
const database = {
  supabaseUrl: env.BRISKERS_APPOINTMENTS_SUPABASE_URL,
  supabaseSecret: env.BRISKERS_APPOINTMENTS_SUPABASE_SECRET,
  businessId: env.BRISKERS_APPOINTMENTS_BUSINESS_ID,
};

try {
  await pollWebsiteAppointments({
    ...database,
    firstImportSeconds: Number(env.BRISKERS_APPOINTMENTS_FIRST_IMPORT_SECONDS),
    mailbox: 'briskers.autorepair@gmail.com',
    googleClientId: env.BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_ID,
    googleClientSecret: env.BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_SECRET,
    googleRefreshToken: env.BRISKERS_APPOINTMENTS_GOOGLE_REFRESH_TOKEN,
  });
} catch (error) {
  console.error(error instanceof Error ? error.message : 'Website appointment import failed.');
  process.exitCode = 1;
}

if (env.BRISKERS_APPOINTMENTS_FIREBASE_CREDENTIALS) {
  try {
    await sendWebsiteAppointmentAlerts({
      ...database,
      firebaseCredentials: JSON.parse(env.BRISKERS_APPOINTMENTS_FIREBASE_CREDENTIALS),
    });
  } catch {
    console.error('Website appointment alert dispatch failed.');
    process.exitCode = 1;
  }
}
