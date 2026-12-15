// Run against a local MLX worker. Only the Supabase and purchase responses are fixtures.
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { once } from 'node:events';
import { createMaxServer } from '../backend/server.mjs';
import { createHandler } from '../backend/handler.mjs';
import { PCM_FORMAT, QWEN_VOICE } from '../backend/qwen-speech.mjs';

const worker = new URL(process.env.MAX_QWEN_WORKER_URL);
assert.equal(worker.hostname, '127.0.0.1');
const session = 'Bearer ' + randomUUID();
const auth = 'https://auth-fixture.invalid';
const env = { MAX_QWEN_WORKER_URL: worker.origin, MAX_QWEN_WORKER_TOKEN: process.env.MAX_QWEN_WORKER_TOKEN,
  SUPABASE_URL: auth, SUPABASE_ANON_KEY: 'fixture' };
const service = createMaxServer({ handle: createHandler({
  env, verifyPaid: async () => ({ active: true }),
  fetchImpl: (url, options) => {
    if (url === auth + '/auth/v1/user') {
      return options.headers.Authorization === session ? Response.json({ id: 'fixture', is_anonymous: false })
        : new Response(null, { status: 401 });
    }
    if (url === auth + '/rest/v1/rpc/consume_max_voice') return Response.json(true);
    assert.equal(url, worker.origin + '/v1/speech');
    assert.deepEqual(Object.keys(options.headers).sort(), ['Authorization', 'Content-Type']);
    return fetch(url, options);
  },
}) });
service.listen(0, '127.0.0.1');
await once(service, 'listening');
const endpoint = 'http://127.0.0.1:' + service.address().port + '/v1/speech';
function speak(text, authorization = session) {
  return fetch(endpoint, { method: 'POST',
    headers: { 'Content-Type': 'application/json', Authorization: authorization, 'X-Max-OpenAI-Consent': '1' },
    body: JSON.stringify({ text, voice: QWEN_VOICE }) });
}
const seconds = ms => Number((ms / 1000).toFixed(3));
async function measure(text) {
  const start = performance.now();
  const response = await speak(text);
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('x-max-audio-format'), PCM_FORMAT);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  let first, bytes = 0, chunks = 0;
  for await (const chunk of response.body) {
    first ??= performance.now();
    bytes += chunk.length;
    chunks++;
  }
  assert.ok(chunks > 1 && bytes % 2 === 0 && bytes > 24000);
  return { first_pcm_s: seconds(first - start), total_s: seconds(performance.now() - start),
    audio_s: Number((bytes / 48000).toFixed(3)), chunks };
}
try {
  assert.equal((await speak('Access check.', 'Bearer invalid')).status, 401);
  const first = await measure('Hello there. What would you like to do today?');
  const interrupted = await speak('We can take our time and go through each part of this together. '.repeat(4));
  assert.equal(interrupted.status, 200);
  const reader = interrupted.body.getReader();
  assert.ok((await reader.read()).value.length);
  const next = measure('I hear you. What would you like to change?');
  await reader.cancel();
  const following = await next;
  console.log(JSON.stringify({ transport: 'loopback HTTP, live MLX model, fixture account and quota',
    invalid_session_status: 401, first, interrupted_after_audio: true, following }, null, 2));
} finally {
  service.closeAllConnections();
  service.close();
}
