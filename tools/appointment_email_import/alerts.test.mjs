import assert from 'node:assert/strict';
import { generateKeyPairSync } from 'node:crypto';
import test from 'node:test';
import { sendWebsiteAppointmentAlerts } from './alerts.mjs';

const { privateKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const setup = {
  supabaseUrl: 'https://db.example.com',
  supabaseSecret: 'test-secret',
  businessId: 'test-business',
  firebaseCredentials: {
    project_id: 'test-project',
    client_email: 'test@example.com',
    private_key: privateKey.export({ type: 'pkcs8', format: 'pem' }),
  },
};

test('sends generic notifications, retires unregistered tokens and keeps failed alerts for retry', async () => {
  const completed = [];
  const deliveries = [
    { id: 'one', lease: 'a', registration_token: 'delivered' },
    { id: 'two', lease: 'b', registration_token: 'unregistered' },
    { id: 'three', lease: 'c', registration_token: 'try-again' },
  ];
  await assert.rejects(sendWebsiteAppointmentAlerts(setup, {
    async fetchRequest(url, init) {
      const endpoint = new URL(url);
      if (endpoint.hostname === 'oauth2.googleapis.com') {
        const claims = JSON.parse(Buffer.from(init.body.get('assertion').split('.')[1], 'base64url'));
        assert.equal(claims.scope, 'https://www.googleapis.com/auth/firebase.messaging');
        return Response.json({ access_token: 'test-access' });
      }
      const body = JSON.parse(init.body);
      if (endpoint.hostname === 'fcm.googleapis.com') {
        assert.equal(init.headers.Authorization, 'Bearer test-access');
        assert.deepEqual(body.message.data, { route: 'website_appointments', business_id: 'test-business' });
        assert.equal(body.message.notification.body, 'New website appointment request');
        if (body.message.token === 'unregistered') {
          return Response.json({ error: { details: [{
            '@type': 'type.googleapis.com/google.firebase.fcm.v1.FcmError',
            errorCode: 'UNREGISTERED',
          }] } }, { status: 404 });
        }
        return new Response(null, { status: body.message.token === 'delivered' ? 200 : 503 });
      }
      if (endpoint.pathname.endsWith('briskers_claim_website_appointment_alerts')) {
        assert.equal(body.p_business_id, 'test-business');
        return Response.json(deliveries);
      }
      completed.push(body);
      return new Response(null, { status: 204 });
    },
  }), /queue will retry/);
  assert.deepEqual(completed.sort((a, b) => a.p_id.localeCompare(b.p_id)), [
    { p_id: 'one', p_lease: 'a', p_invalid_token: null },
    { p_id: 'two', p_lease: 'b', p_invalid_token: 'unregistered' },
  ]);
});
