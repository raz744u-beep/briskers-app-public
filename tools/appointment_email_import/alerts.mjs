import { Buffer } from 'node:buffer';
import { createSign } from 'node:crypto';

const googleTokenUrl = 'https://oauth2.googleapis.com/token';

function firebaseAssertion({ client_email: email, private_key: key }, epochSeconds) {
  const encode = value => Buffer.from(JSON.stringify(value)).toString('base64url');
  const header = encode({ alg: 'RS256', typ: 'JWT' });
  const claims = encode({
    iss: email,
    scope: 'https://www.googleapis.com/auth/firebase.messaging',
    aud: googleTokenUrl,
    iat: epochSeconds,
    exp: epochSeconds + 900,
  });
  const input = `${header}.${claims}`;
  return `${input}.${createSign('RSA-SHA256').update(input).sign(key, 'base64url')}`;
}

export async function sendWebsiteAppointmentAlerts({
  supabaseUrl, supabaseSecret, businessId, firebaseCredentials,
}, { fetchRequest = fetch, now = Date.now } = {}) {
  const { project_id: projectId, client_email: email, private_key: key } = firebaseCredentials;
  const apiUrl = new URL(supabaseUrl);
  if (apiUrl.protocol !== 'https:' || apiUrl.username || apiUrl.password ||
      !supabaseSecret || !businessId || !email || !key ||
      !/^[a-z][a-z0-9-]{4,62}$/.test(projectId ?? '')) {
    throw new TypeError('Website appointment alert configuration is incomplete.');
  }
  const apiHeaders = { apikey: supabaseSecret, 'Content-Type': 'application/json' };
  if (supabaseSecret.startsWith('eyJ')) apiHeaders.Authorization = `Bearer ${supabaseSecret}`;
  const post = (url, headers, body) => fetchRequest(url, {
    method: 'POST',
    headers,
    body,
    redirect: 'error',
    signal: AbortSignal.timeout(12_000),
  });
  async function rpc(name, args) {
    const response = await post(new URL('/rest/v1/rpc/' + name, apiUrl), apiHeaders, JSON.stringify(args));
    if (!response.ok) throw new Error(`Appointment alert queue failed (HTTP ${response.status}).`);
    return response;
  }

  const claimed = await rpc('briskers_claim_website_appointment_alerts', { p_business_id: businessId });
  const alerts = await claimed.json();
  if (alerts.length === 0) return;

  const assertion = firebaseAssertion(firebaseCredentials, Math.floor(now() / 1000));
  const tokenResponse = await post(googleTokenUrl, {}, new URLSearchParams({
    grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
    assertion,
  }));
  if (!tokenResponse.ok) throw new Error(`Firebase authorization failed (HTTP ${tokenResponse.status}).`);
  const { access_token: accessToken } = await tokenResponse.json();
  if (!accessToken) throw new Error('Google returned no Firebase access token.');

  const firebaseUrl = `https://fcm.googleapis.com/v1/projects/${projectId}/messages:send`;
  const outcomes = await Promise.allSettled(alerts.map(async alert => {
    const sent = await post(firebaseUrl, {
      Authorization: `Bearer ${accessToken}`,
      'Content-Type': 'application/json',
    }, JSON.stringify({
      message: {
        token: alert.registration_token,
        notification: {
          title: 'Briskers',
          body: 'New website request',
        },
        data: { route: 'website_appointments', business_id: businessId },
        android: {
          priority: 'high',
          ttl: '86400s',
          notification: { tag: alert.id },
        },
      },
    }));
    let invalidToken = null;
    if (!sent.ok) {
      const error = sent.status === 404 ? await sent.json().catch(() => null) : null;
      if (!error?.error?.details?.some(detail =>
        detail['@type'] === 'type.googleapis.com/google.firebase.fcm.v1.FcmError' &&
        detail.errorCode === 'UNREGISTERED')) {
        throw new Error(`Appointment alert was not accepted (HTTP ${sent.status}).`);
      }
      invalidToken = alert.registration_token;
    }
    await rpc('briskers_finish_website_appointment_alert', {
      p_id: alert.id,
      p_lease: alert.lease,
      p_invalid_token: invalidToken,
    });
  }));
  if (outcomes.some(result => result.status === 'rejected')) {
    throw new Error('Some appointment alerts could not be delivered. The queue will retry them.');
  }
}
