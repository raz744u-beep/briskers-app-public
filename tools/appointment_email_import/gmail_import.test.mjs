import assert from 'node:assert/strict';
import test from 'node:test';
import { importAppointmentEmails, readAppointmentEmail } from './gmail_import.mjs';

const source = {
  sender: 'website@example.com',
  subjectPrefix: 'New appointment request',
};

function email(id, body, {
  sender = source.sender,
  subject = 'New appointment request: Sample Driver',
} = {}) {
  return {
    id,
    internalDate: String(Date.parse('2026-11-29T15:51:05Z')),
    payload: {
      mimeType: 'text/plain',
      headers: [
        { name: 'From', value: `Shop Website <${sender}>` },
        { name: 'Subject', value: subject },
      ],
      body: { data: Buffer.from(body).toString('base64url') },
    },
  };
}

test('reads the current format and flags an ambiguous date for review', () => {
  const message = email('legacy', [
    'Name: Sample Driver',
    'Phone: 5045550100',
    'Email: driver@example.com',
    'Vehicle: BMW X3',
    'Year: 2018',
    'Requested date: 01/12/2026',
    'Requested time: 10:15 PM',
    'Sent from the appointment form on briskers.com',
  ].join('\r\n'));

  assert.deepEqual(readAppointmentEmail(message, source), {
    gmailMessageId: 'legacy',
    receivedAt: '2026-11-29T15:51:05.000Z',
    status: 'pending',
    name: 'Sample Driver',
    phone: '5045550100',
    email: 'driver@example.com',
    vehicle: 'BMW X3',
    vehicleYear: '2018',
    requestedDate: '01/12/2026',
    requestedTime: '10:15 PM',
    reviewIssues: ['Confirm the requested date.'],
  });
});

test('keeps multiline service notes and restricts the sender and subject', () => {
  const body = 'Request ID: form-123\nName: Sample Driver\nPhone: 5045550100\n'
    + 'Requested date: 2026-12-03\nService needed: Please check the brakes.\n'
    + 'Phone: line from a pasted note';
  const request = readAppointmentEmail(email('new', body), source);
  assert.equal(request.submissionId, 'form-123');
  assert.equal(request.phone, '5045550100');
  assert.equal(request.serviceNeeded, 'Please check the brakes.\nPhone: line from a pasted note');
  assert.deepEqual(request.reviewIssues, []);
  assert.equal(readAppointmentEmail(email('wrong-sender', body, { sender: 'other@example.com' }), source), null);
  assert.equal(readAppointmentEmail(email('wrong-subject', body, { subject: 'General question' }), source), null);
});

test('reads the static site format and ignores estimates and general questions', () => {
  const body = [
    'A new appointment request was submitted on the Briskers website.',
    '',
    'Name: Sample Driver',
    'Phone: 504-555-0100',
    'Email: sample@example.com',
    'Year: 2020',
    'Make: BMW',
    'Model: X3',
    'Request: Appointment',
    'Preferred date: 2026-12-01',
    'Preferred time: 9:00 AM',
    '',
    'Description of the issue:',
    'Check the brakes.',
    '',
    'Submitted: 2026-11-29T22:07:33-06:00 (America/Chicago)',
    'Reference: sample-web-123',
    '',
  ].join('\r\n');
  const sender = 'noreply@briskers.com';
  const subject = type => `Briskers Website – ${type}: Sample Driver`;
  const request = readAppointmentEmail(email('website', body, { sender, subject: subject('Appointment Request') }));
  assert.equal(request.submissionId, 'sample-web-123');
  assert.equal(request.vehicleMake, 'BMW');
  assert.equal(request.vehicleModel, 'X3');
  assert.equal(request.requestedDate, '2026-12-01');
  assert.equal(request.requestedTime, '9:00 AM');
  assert.equal(request.serviceNeeded, 'Check the brakes.');
  assert.deepEqual(request.reviewIssues, []);

  const noPreference = body.replace('2026-12-01', 'not given').replace('9:00 AM', 'not given');
  const optional = readAppointmentEmail(email('optional', noPreference, { sender, subject: subject('Appointment Request') }));
  assert.equal(optional.requestedDate, undefined);
  assert.equal(optional.requestedTime, undefined);
  assert.deepEqual(optional.reviewIssues, []);
  for (const type of ['Estimate Request', 'General Question']) {
    assert.equal(readAppointmentEmail(email('ignored', body, { sender, subject: subject(type) })), null);
  }
});

test('imports every page and uses the same message identity on retry', async () => {
  const delivered = new Map();
  const scan = () => importAppointmentEmails({
    ...source,
    accessToken: 'test-token',
    afterSeconds: 1795900000,
    async fetchMessage(url, options) {
      assert.equal(options.headers.Authorization, 'Bearer test-token');
      if (url.pathname.endsWith('/messages')) {
        assert.match(url.searchParams.get('q'), /after:1795900000/);
        return Response.json(url.searchParams.has('pageToken')
          ? { messages: [{ id: 'second' }] }
          : { messages: [{ id: 'first' }], nextPageToken: 'next' });
      }
      assert.equal(url.searchParams.get('format'), 'full');
      return Response.json(email(url.pathname.split('/').at(-1), 'Name: Sample Driver\nPhone: 5045550100'));
    },
    async saveRequest(request) {
      delivered.set(request.gmailMessageId, request);
    },
  });
  await scan();
  await scan();
  assert.deepEqual([...delivered.keys()], ['first', 'second']);
});

test('the website request scan includes estimate messages with their own type', async () => {
  const saved = [];
  await importAppointmentEmails({
    accessToken: 'synthetic',
    afterSeconds: 100,
    includeEstimates: true,
    saveRequest: async request => saved.push(request),
    fetchMessage: async url => {
      if (url.pathname.endsWith('/messages')) {
        assert.match(url.searchParams.get('q'), /subject:".*Estimate Request:/);
        return Response.json({ messages: [{ id: 'estimate' }] });
      }
      return Response.json({
        id: 'estimate',
        internalDate: '100000',
        payload: {
          mimeType: 'text/plain',
          headers: [
            { name: 'From', value: 'noreply@briskers.com' },
            { name: 'Subject', value: 'Briskers Website – Estimate Request: Test' },
          ],
          body: { data: Buffer.from('Name: Test\nEmail: test@example.com').toString('base64url') },
        },
      });
    },
  });
  assert.equal(saved.length, 1);
  assert.equal(saved[0].requestType, 'estimate');
});
