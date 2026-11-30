import { createHash, randomBytes } from 'node:crypto';
import { readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { pathToFileURL } from 'node:url';

const mailbox = 'briskers.autorepair@gmail.com';
const gmailScope = 'https://www.googleapis.com/auth/gmail.readonly';

export function googleAuthorizationUrl({ clientId, redirectUri, state, verifier }) {
  const url = new URL('https://accounts.google.com/o/oauth2/v2/auth');
  url.search = new URLSearchParams({
    client_id: clientId,
    redirect_uri: redirectUri,
    response_type: 'code',
    scope: gmailScope,
    access_type: 'offline',
    prompt: 'consent',
    login_hint: mailbox,
    state,
    code_challenge: createHash('sha256').update(verifier).digest('base64url'),
    code_challenge_method: 'S256',
  });
  return url;
}

export async function verifiedGoogleRefreshToken(
  { clientId, clientSecret, code, redirectUri, verifier },
  fetchRequest = fetch,
) {
  const response = await fetchRequest('https://oauth2.googleapis.com/token', {
    method: 'POST',
    body: new URLSearchParams({
      client_id: clientId,
      client_secret: clientSecret,
      code,
      redirect_uri: redirectUri,
      code_verifier: verifier,
      grant_type: 'authorization_code',
    }),
    redirect: 'error',
    signal: AbortSignal.timeout(15_000),
  });
  if (!response.ok) throw new Error(`Google code exchange failed (HTTP ${response.status}).`);
  const tokens = await response.json();
  if (!tokens.access_token || !tokens.refresh_token) {
    throw new Error('Google did not return an authorization for scheduled imports.');
  }
  if (tokens.scope && !tokens.scope.split(/\s+/).includes(gmailScope)) {
    throw new Error('Google did not grant Gmail read-only access.');
  }
  const profileResponse = await fetchRequest('https://gmail.googleapis.com/gmail/v1/users/me/profile', {
    headers: { Authorization: `Bearer ${tokens.access_token}` },
    redirect: 'error',
    signal: AbortSignal.timeout(15_000),
  });
  if (!profileResponse.ok) throw new Error('Could not verify the authorized Gmail account.');
  const profile = await profileResponse.json();
  if (profile.emailAddress?.toLowerCase() !== mailbox) {
    throw new Error('Choose the Briskers Gmail account when Google asks you to sign in.');
  }
  return tokens.refresh_token;
}

async function authorize(credentialsPath, outputPath) {
  const { installed } = JSON.parse(await readFile(credentialsPath, 'utf8'));
  if (typeof installed?.client_id !== 'string' || typeof installed?.client_secret !== 'string') {
    throw new Error('Choose the JSON downloaded for the Briskers Desktop OAuth client.');
  }
  const clientId = installed.client_id;
  const clientSecret = installed.client_secret;
  const state = randomBytes(32).toString('base64url');
  const verifier = randomBytes(32).toString('base64url');
  const server = createServer();
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  const redirectUri = `http://127.0.0.1:${server.address().port}/oauth/callback`;
  let timer;
  try {
    const code = await new Promise((resolve, reject) => {
      timer = setTimeout(() => reject(new Error('Google sign-in timed out. Run the command again.')), 300_000);
      server.on('request', (request, response) => {
        const url = new URL(request.url, redirectUri);
        response.setHeader('Cache-Control', 'no-store');
        response.setHeader('Content-Type', 'text/plain; charset=utf-8');
        if (request.method !== 'GET' || url.pathname !== '/oauth/callback' ||
            url.searchParams.get('state') !== state) {
          response.writeHead(400).end('Invalid Briskers authorization callback.');
          return;
        }
        const value = url.searchParams.get('code');
        if (!value) {
          response.writeHead(400).end('Google authorization was not completed.');
          reject(new Error('Google authorization was not completed.'));
          return;
        }
        response.end('Sign-in received. Return to Terminal to check the result.');
        resolve(value);
      });
      console.log('Open this link in a browser on this Mac and choose Briskers Gmail:');
      console.log(googleAuthorizationUrl({ clientId, redirectUri, state, verifier }).href);
    });
    const refreshToken = await verifiedGoogleRefreshToken({ clientId, clientSecret, code, redirectUri, verifier });
    const contents = [
      ['BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_ID', clientId],
      ['BRISKERS_APPOINTMENTS_GOOGLE_CLIENT_SECRET', clientSecret],
      ['BRISKERS_APPOINTMENTS_GOOGLE_REFRESH_TOKEN', refreshToken],
    ].map(([key, value]) => `${key}=${JSON.stringify(value)}`).join('\n');
    await writeFile(outputPath, contents + '\n', { flag: 'wx', mode: 0o600 });
    console.log('Briskers Gmail verified. The authorization file was saved privately.');
  } finally {
    clearTimeout(timer);
    server.close();
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const [, , credentialsPath, outputPath] = process.argv;
  if (!credentialsPath || !outputPath) {
    console.error('Usage: node authorize.mjs <desktop-client.json> <private-authorization.env>');
    process.exitCode = 1;
  } else {
    try {
      await authorize(credentialsPath, outputPath);
    } catch (error) {
      console.error(error instanceof SyntaxError ? 'The Google OAuth JSON could not be read.' : error.message);
      process.exitCode = 1;
    }
  }
}
