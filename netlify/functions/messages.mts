import type { Config } from '@netlify/functions';
import { connect } from '../../lib/backend.mts';
import { AppError, json, readJson } from '../../lib/http.mts';
import { messageInput, messageResult } from '../../lib/messages.mts';
import { resolveVault } from '../../lib/vault.mts';

export async function handleMessages(request: Request, env: (key: string) => string | undefined, fetcher = fetch) {
  const requestId = crypto.randomUUID();
  try {
    if (env('PK_MESSAGES_ENABLED') !== 'true') throw new AppError(404, 'This feature is unavailable.');
    if (request.method !== 'POST') throw new AppError(405, 'Use POST.');
    if (new URL(request.url).search) throw new AppError(400, 'Use the request body only.');
    if (request.headers.get('content-type')?.split(';')[0].trim().toLowerCase() !== 'application/json') {
      throw new AppError(415, 'Send application/json.');
    }
    const { rpc, arg } = messageInput(await readJson(request));
    const client = await connect(request, env, fetcher);
    await resolveVault(client.call);
    const result = await client.call('/rest/v1/rpc/' + rpc, { method: 'POST', body: JSON.stringify({ arg }) });
    return json(messageResult(result, arg.action));
  } catch (cause) {
    const error = cause instanceof AppError ? cause : new AppError(503, 'Message history is temporarily unavailable.');
    return json({ requestId, error: error.status === 504 ? 'Request timed out. Try a narrower search.' : error.message }, error.status);
  }
}

export default async (request: Request) => handleMessages(request, name => Netlify.env.get(name));
export const config: Config = { path: '/api/messages', rateLimit: { windowLimit: 120, windowSize: 60, aggregateBy: ['ip', 'domain'] } };
