-- Run as the deployment administrator after the same dedicated trigger key
-- has been saved in Edge Function Secrets and in Vault.
DO $setup$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM vault.decrypted_secrets
    WHERE name = 'briskers_appointment_import_url'
      AND decrypted_secret ~ '^https://[a-z0-9]+\.supabase\.co/functions/v1/briskers-appointment-import$'
  ) OR NOT EXISTS (
    SELECT 1 FROM vault.decrypted_secrets
    WHERE name = 'briskers_appointment_import_trigger_key'
      AND char_length(decrypted_secret) >= 32
  ) THEN
    RAISE EXCEPTION 'Save the appointment function URL and trigger key in Vault first.';
  END IF;
END
$setup$;

SELECT cron.schedule(
  'briskers-appointment-email-import',
  '* * * * *',
  $job$
    SELECT net.http_post(
      url := (SELECT decrypted_secret FROM vault.decrypted_secrets
              WHERE name = 'briskers_appointment_import_url'),
      headers := jsonb_build_object(
        'x-briskers-appointment-key',
        (SELECT decrypted_secret FROM vault.decrypted_secrets
         WHERE name = 'briskers_appointment_import_trigger_key')
      ),
      timeout_milliseconds := 45000
    );
  $job$
);
