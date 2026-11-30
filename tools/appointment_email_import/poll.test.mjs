import assert from 'node:assert/strict';
import test from 'node:test';
import { pollWebsiteAppointments } from './poll.mjs';

const config = {
  supabaseUrl: 'https://database.example.com',
  supabaseSecret: 'test-secret',
  businessId: 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa',
  firstImportSeconds: 1_796_000_000,
  mailbox: 'shop@example.com',
  googleClientId: 'test-client',
  googleClientSecret: 'test-client-secret',
  googleRefreshToken: 'test-refresh',
};

function fixture({ mailbox = config.mailbox, insertStatus = 201 } = {}) {
  const requests = [];
  async function fetchRequest(url, init) {
    url = new URL(url);
    requests.push({ url, init });
    if (url.pathname === '/token') {
      assert.equal(init.body.get('grant_type'), 'refresh_token');
      return Response.json({ access_token: 'test-access' });
    }
    if (url.pathname.endsWith('/profile')) return Response.json({ emailAddress: mailbox });
    if (url.pathname.endsWith('_state')) {
      return Response.json([{ through_seconds: 1_796_001_000 }]);
    }
    if (url.pathname.endsWith('/messages')) {
      assert.equal(init.headers.Authorization, 'Bearer test-access');
      assert.match(url.searchParams.get('q'), /after:1796000400/);
      return Response.json({ messages: [{ id: 'mail-1' }] });
    }
    if (url.pathname.endsWith('/messages/mail-1')) {
      return Response.json({
        id: 'mail-1',
        internalDate: '1796002000000',
        payload: {
          mimeType: 'text/plain',
          headers: [
            { name: 'From', value: 'noreply@briskers.com' },
            { name: 'Subject', value: 'Briskers Website – Appointment Request: Sample' },
          ],
          body: { data: Buffer.from('Name: Sample\nPhone: 504-555-0100').toString('base64url') },
        },
      });
    }
    if (url.pathname.endsWith('/briskers_receive_website_appointment')) {
      assert.equal(init.headers.apikey, 'test-secret');
      const record = JSON.parse(init.body);
      assert.equal(record.p_business_id, config.businessId);
      assert.equal(record.p_gmail_message_id, 'mail-1');
      assert.equal(record.p_request.name, 'Sample');
      return new Response(null, { status: insertStatus });
    }
    assert.match(url.pathname, /advance_website_appointment_import$/);
    assert.equal(JSON.parse(init.body).p_through_seconds, 1_796_002_100);
    return new Response(null, { status: 204 });
  }
  return { requests, fetchRequest, now: () => 1_796_002_100_000 };
}

test('saves the request before advancing the import position', async () => {
  const options = fixture();
  await pollWebsiteAppointments(config, options);
  assert.match(options.requests.at(-2).url.pathname, /receive_website_appointment$/);
  assert.match(options.requests.at(-1).url.pathname, /advance_website_appointment_import$/);
});

test('keeps the import position on a failed save', async () => {
  const options = fixture({ insertStatus: 503 });
  await assert.rejects(pollWebsiteAppointments(config, options), /Save appointment request failed/);
  assert.match(options.requests.at(-1).url.pathname, /receive_website_appointment$/);
});

test('stops before reading or writing requests for the wrong Gmail account', async () => {
  const options = fixture({ mailbox: 'other@example.com' });
  await assert.rejects(pollWebsiteAppointments(config, options), /different Gmail account/);
  assert.equal(options.requests.length, 2);
});
