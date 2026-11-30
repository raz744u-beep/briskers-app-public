import assert from 'node:assert/strict';
import test from 'node:test';
import { createAppointmentImportHandler } from './edge_handler.mjs';

const secret = 'synthetic-secret-for-testing-only';
const values = {
  SUPABASE_URL: 'https://synthetic.example.com',
  SUPABASE_SERVICE_ROLE_KEY: 'test-db-key',
  BRISKERS_APPOINTMENTS_TRIGGER_SECRET: secret,
  BRISKERS_APPOINTMENTS_BUSINESS_ID: 'synthetic-shop',
  BRISKERS_APPOINTMENTS_FIRST_IMPORT_SECONDS: '1796000000',
  BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_ID: 'synthetic-id',
  BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_SECRET: 'synthetic-client-secret',
  BRISKERS_APPOINTMENTS_GOOGLE_REFRESH_TOKEN: 'synthetic-refresh-token',
  BRISKERS_APPOINTMENTS_FIREBASE_CREDENTIALS: '{"project_id":"synthetic-project"}',
};

function request(key, method = 'POST') {
  return new Request('https://example.com/import', {
    method,
    headers: key ? { 'x-briskers-appointment-key': key } : {},
  });
}

test('runs neither worker for an unconfigured or unauthorized request', async () => {
  const never = async () => assert.fail('worker must not run');
  const workers = { poll: never, notify: never };
  const disabled = createAppointmentImportHandler(() => undefined, workers);
  assert.equal((await disabled(request())).status, 503);
  const handler = createAppointmentImportHandler(name => values[name], workers);
  assert.equal((await handler(request())).status, 401);
  assert.equal((await handler(request('x'.repeat(secret.length)))).status, 401);
  assert.equal((await handler(request(secret, 'GET'))).status, 405);
  const unconfigured = createAppointmentImportHandler(
    name => name.endsWith('GOOGLE_REFRESH_TOKEN') ? undefined : values[name], workers,
  );
  assert.equal((await unconfigured(request(secret))).status, 503);
});

test('a scheduled run sends only status back to its caller', async () => {
  const calls = [];
  const handler = createAppointmentImportHandler(name => values[name], {
    async poll(config) {
      assert.equal(config.mailbox, 'briskers.autorepair@gmail.com');
      assert.equal(config.firstImportSeconds, 1796000000);
      calls.push('import');
    },
    async notify(config) {
      assert.equal(config.firebaseCredentials.project_id, 'synthetic-project');
      calls.push('notify');
    },
  });
  const result = await handler(request(secret));
  assert.equal(result.status, 200);
  assert.deepEqual(await result.json(), { importSucceeded: true, alertsSucceeded: true });
  assert.deepEqual(calls, ['import', 'notify']);
});
