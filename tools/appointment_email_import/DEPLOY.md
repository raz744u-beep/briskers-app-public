# Deploy the Briskers appointment connector

Use the existing Supabase backend configured in the Android build. Apply the website appointment inbox migration there after staging verification. Deploy the function with its request-key check:

```sh
supabase functions deploy briskers-appointment-import --no-verify-jwt --project-ref PROJECT_REF
```

The project URL and service-role key are supplied by the hosted Edge Function environment. Put the Gmail approval file from the Mac in **Edge Function Secrets**, using its three names and values. From an authenticated Supabase CLI on the Mac, the file can be supplied directly without printing its contents:

```sh
supabase secrets set --project-ref PROJECT_REF --env-file \
  "$HOME/Library/Application Support/Briskers Appointment Connector/authorization.env"
```

Set the remaining secrets in the same project:

- `BRISKERS_APPOINTMENTS_BUSINESS_ID` is the authorized Briskers business UUID.
- `BRISKERS_APPOINTMENTS_FIRST_IMPORT_SECONDS` is the UTC Unix timestamp at which to start importing. Set it immediately before sending the rollout test, to avoid importing historical tests.
- `BRISKERS_APPOINTMENTS_TRIGGER_SECRET` is a new random secret at least 32 characters long. Use the same value in Vault as `briskers_appointment_import_trigger_key`. Store the exact hosted function URL in Vault as `briskers_appointment_import_url`.
- `BRISKERS_APPOINTMENTS_FIREBASE_CREDENTIALS` is the server-side credentials JSON for a service account that can send Firebase Cloud Messaging messages. The importer can be smoke-tested before adding it.

Invoke the function once with the dedicated trigger secret and confirm a successful status. Apply `schedule.sql` to schedule the existing function once per minute. Remove the schedule with `select cron.unschedule('briskers-appointment-email-import');`.

For Android, register `com.briskers.briskers_app` in the same Firebase project as the messaging service account. Store its Android client `google-services.json` as the `BRISKERS_FIREBASE_ANDROID_CONFIG` repository variable for the signed build workflow. Keep the messaging service account and Gmail approval files out of source control.

Google's External OAuth **Testing** mode issues seven-day refresh tokens for Gmail access. Use it for the S26 smoke test. Before a durable rollout, resolve the project's OAuth publishing and verification requirements and renew the Gmail authorization.

The appointment feature branch runs the signed Android build when source changes. It requires the Android Firebase variable before building.
