import { importAppointmentEmails } from './gmail_import.mjs';

const gmailProfileUrl = 'https://gmail.googleapis.com/gmail/v1/users/me/profile';
const googleTokenUrl = 'https://oauth2.googleapis.com/token';
const overlapSeconds = 600;

async function checkedFetch(fetchRequest, url, init, operation) {
  const response = await fetchRequest(url, {
    ...init,
    redirect: 'error',
    signal: AbortSignal.timeout(15_000),
  });
  if (!response.ok) throw new Error(`${operation} failed (HTTP ${response.status}).`);
  return response;
}

export async function pollWebsiteAppointments(config, { fetchRequest = fetch, now = Date.now } = {}) {
  const {
    supabaseUrl, supabaseSecret, businessId, firstImportSeconds, mailbox,
    googleClientId, googleClientSecret, googleRefreshToken,
  } = config;
  const apiUrl = new URL(supabaseUrl);
  if (apiUrl.protocol !== 'https:' || apiUrl.username || apiUrl.password ||
      !/^[\da-f]{8}(?:-[\da-f]{4}){3}-[\da-f]{12}$/i.test(businessId ?? '') ||
      !supabaseSecret || !mailbox || !googleClientId || !googleClientSecret ||
      !googleRefreshToken || !Number.isSafeInteger(firstImportSeconds) || firstImportSeconds < 1) {
    throw new TypeError('Website appointment connector configuration is incomplete.');
  }
  const scanStartedAt = Math.floor(now() / 1000);
  if (firstImportSeconds > scanStartedAt) throw new TypeError('Import start is in the future.');

  function database(path, operation, body) {
    const headers = { apikey: supabaseSecret };
    if (supabaseSecret.startsWith('eyJ')) headers.Authorization = `Bearer ${supabaseSecret}`;
    if (body !== undefined) headers['Content-Type'] = 'application/json';
    return checkedFetch(fetchRequest, new URL('/rest/v1/' + path, apiUrl), {
      method: body === undefined ? 'GET' : 'POST',
      headers,
      body: body === undefined ? undefined : JSON.stringify(body),
    }, operation);
  }

  const response = await checkedFetch(fetchRequest, googleTokenUrl, {
    method: 'POST',
    body: new URLSearchParams({
      client_id: googleClientId,
      client_secret: googleClientSecret,
      refresh_token: googleRefreshToken,
      grant_type: 'refresh_token',
    }),
  }, 'Google authorization');
  const { access_token: accessToken } = await response.json();
  if (typeof accessToken !== 'string' || !accessToken) {
    throw new Error('Google authorization returned no access token.');
  }
  const profileResponse = await checkedFetch(fetchRequest, gmailProfileUrl, {
    headers: { Authorization: `Bearer ${accessToken}` },
  }, 'Gmail account check');
  const profile = await profileResponse.json();
  if (profile.emailAddress?.toLowerCase() !== mailbox.toLowerCase()) {
    throw new Error('Authorization belongs to a different Gmail account.');
  }

  const stateQuery = new URLSearchParams({
    business_id: `eq.${businessId}`,
    select: 'through_seconds',
  });
  const stateResponse = await database(
    `briskers_website_appointment_import_state?${stateQuery}`, 'Read import position',
  );
  const [state] = await stateResponse.json();
  const afterSeconds = Math.max(firstImportSeconds, (state?.through_seconds ?? 0) - overlapSeconds);
  await importAppointmentEmails({
    accessToken,
    includeEstimates: true,
    afterSeconds,
    fetchMessage: fetchRequest,
    async saveRequest({ gmailMessageId, receivedAt, submissionId, ...request }) {
      await database('rpc/briskers_receive_website_appointment', 'Save appointment request', {
        p_business_id: businessId,
        p_gmail_message_id: gmailMessageId,
        p_submission_reference: submissionId || null,
        p_received_at: receivedAt,
        p_request: request,
      });
    },
  });
  await database('rpc/briskers_advance_website_appointment_import', 'Save import position', {
    p_business_id: businessId,
    p_through_seconds: scanStartedAt,
  });
}
