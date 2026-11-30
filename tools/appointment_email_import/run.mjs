import { pollWebsiteAppointments } from './poll.mjs';

const env = process.env;

try {
  await pollWebsiteAppointments({
    supabaseUrl: env.BRISKERS_APPOINTMENTS_SUPABASE_URL,
    supabaseSecret: env.BRISKERS_APPOINTMENTS_SUPABASE_SECRET,
    businessId: env.BRISKERS_APPOINTMENTS_BUSINESS_ID,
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
