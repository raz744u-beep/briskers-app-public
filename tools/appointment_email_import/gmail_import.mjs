const gmailMessagesUrl = 'https://gmail.googleapis.com/gmail/v1/users/me/messages';
const websiteSource = {
  sender: 'noreply@briskers.com',
  subjectPrefix: 'Briskers Website – Appointment Request:',
};

const estimateSubject = 'Briskers Website – Estimate Request:';

const fieldNames = new Map([
  ['name', 'name'],
  ['phone', 'phone'],
  ['email', 'email'],
  ['vehicle', 'vehicle'],
  ['year', 'vehicleYear'],
  ['make', 'vehicleMake'],
  ['model', 'vehicleModel'],
  ['requested date', 'requestedDate'],
  ['requested time', 'requestedTime'],
  ['preferred date', 'requestedDate'],
  ['preferred time', 'requestedTime'],
  ['service needed', 'serviceNeeded'],
  ['description of the issue', 'serviceNeeded'],
  ['request id', 'submissionId'],
]);

function plainTextPart(part) {
  if (!part) return null;
  if (part.mimeType === 'text/plain' && part.body?.data && !part.filename) {
    return part.body.data;
  }
  if (!part.mimeType?.startsWith('multipart/')) return null;
  for (const child of part.parts ?? []) {
    const body = plainTextPart(child);
    if (body) return body;
  }
  return null;
}

function decodeBody(data) {
  const ascii = atob(data.replace(/-/g, '+').replace(/_/g, '/'));
  return new TextDecoder().decode(Uint8Array.from(ascii, char => char.charCodeAt(0)));
}

function readFields(body) {
  const fields = {};
  const footer = body.match(/\r?\nSubmitted:[^\r\n]+\r?\nReference:[ \t]*([\w-]+)[ \t]*\s*$/i);
  if (footer) {
    fields.submissionId = footer[1];
    body = body.slice(0, footer.index);
  }
  const repeatedFields = new Set();
  let readingService = false;
  for (const line of body.split(/\r?\n/)) {
    if (/^Sent from the appointment form on briskers\.com\s*$/i.test(line)) break;
    // Free-form service details go last, so pasted text cannot add form fields.
    if (readingService) {
      fields.serviceNeeded += '\n' + line;
      continue;
    }
    const separator = line.indexOf(':');
    if (separator < 0) continue;
    const name = fieldNames.get(line.slice(0, separator).trim().toLowerCase());
    if (!name) continue;
    if (Object.hasOwn(fields, name)) {
      repeatedFields.add(name);
      continue;
    }
    fields[name] = line.slice(separator + 1).trim();
    readingService = name === 'serviceNeeded';
  }
  if (fields.serviceNeeded) fields.serviceNeeded = fields.serviceNeeded.trim();
  for (const name of repeatedFields) delete fields[name];
  for (const name of ['requestedDate', 'requestedTime']) {
    if (fields[name]?.toLowerCase() === 'not given') delete fields[name];
  }
  return { fields, repeatedFields: [...repeatedFields] };
}

function address(header) {
  const text = (header ?? '').trim();
  return (text.match(/<([^<>]+)>$/)?.[1] ?? text).trim().toLowerCase();
}

export function readAppointmentEmail(message, { sender, subjectPrefix } = websiteSource) {
  const headers = new Map(
    (message.payload?.headers ?? []).map(({ name, value }) => [name.toLowerCase(), value]),
  );
  const subject = headers.get('subject') ?? '';
  if (address(headers.get('from')) !== address(sender) ||
      !subject.toLowerCase().startsWith(subjectPrefix.toLowerCase())) return null;

  const body = plainTextPart(message.payload);
  const { fields, repeatedFields } = readFields(body ? decodeBody(body) : '');
  const reviewIssues = repeatedFields.map(name => `Repeated field: ${name}`);
  if (!body) reviewIssues.push('The submission has no plain-text body.');
  if (!fields.name) reviewIssues.push('Customer name is missing.');
  if (!fields.phone && !fields.email) reviewIssues.push('Customer contact information is missing.');
  if (fields.requestedDate && !/^\d{4}-\d{2}-\d{2}$/.test(fields.requestedDate)) {
    reviewIssues.push('Confirm the requested date.');
  }

  return {
    gmailMessageId: message.id,
    receivedAt: new Date(Number(message.internalDate)).toISOString(),
    status: 'pending',
    ...fields,
    reviewIssues,
  };
}

async function gmailGet(url, accessToken, fetchMessage) {
  const response = await fetchMessage(url, {
    headers: { Authorization: `Bearer ${accessToken}` },
    signal: AbortSignal.timeout(15_000),
  });
  if (!response.ok) throw new Error(`Gmail request failed (HTTP ${response.status}).`);
  return response.json();
}

// The caller supplies a read-only Gmail access token and an idempotent writer.
// Keep the same time window on retry and upsert by Gmail message ID.
export async function importAppointmentEmails({
  accessToken,
  sender = websiteSource.sender,
  subjectPrefix = websiteSource.subjectPrefix,
  afterSeconds,
  saveRequest,
  includeEstimates = false,
  fetchMessage = fetch,
}) {
  if (!accessToken || !/^[^\s"@]+@[^\s"@]+$/.test(sender ?? '') ||
      !subjectPrefix?.trim() || /["\r\n]/.test(subjectPrefix) ||
      !Number.isSafeInteger(afterSeconds) || afterSeconds < 1) {
    throw new TypeError('Gmail appointment import configuration is incomplete.');
  }
  const listUrl = new URL(gmailMessagesUrl);
  const subjectQuery = includeEstimates
    ? `{subject:"${subjectPrefix}" subject:"${estimateSubject}"}`
    : `subject:"${subjectPrefix}"`;
  listUrl.searchParams.set('q', `from:${sender} ${subjectQuery} after:${afterSeconds}`);
  listUrl.searchParams.set('maxResults', '100');

  let pageToken;
  do {
    if (pageToken) listUrl.searchParams.set('pageToken', pageToken);
    const page = await gmailGet(listUrl, accessToken, fetchMessage);
    for (const { id } of page.messages ?? []) {
      const messageUrl = new URL(`${gmailMessagesUrl}/${encodeURIComponent(id)}`);
      messageUrl.searchParams.set('format', 'full');
      const message = await gmailGet(messageUrl, accessToken, fetchMessage);
      const request = readAppointmentEmail(message, { sender, subjectPrefix });
      const estimate = !request && includeEstimates
        ? readAppointmentEmail(message, { sender, subjectPrefix: estimateSubject })
        : null;
      if (request) await saveRequest(request);
      if (estimate) await saveRequest({ ...estimate, requestType: 'estimate' });
    }
    pageToken = page.nextPageToken;
  } while (pageToken);
}
