// Contract exercise only. No listener, real credentials, database or inference calls.
import assert from 'node:assert/strict';
import { createHandler } from '../../backend/handler.mjs';
import { createEdgeHandler } from '../../backend/edge.mjs';
import { textStream } from '../../backend/tests/openai-fixtures.mjs';

const input = [];
for await (const bytes of process.stdin) input.push(bytes);
const wire = JSON.parse(Buffer.concat(input).toString('utf8'));
assert.equal(wire.url, 'https://max.invalid/functions/v1/max-api/v1/messages');
assert.equal(wire.method, 'POST');
const now = () => Date.parse('2026-12-24T12:00:00Z');
const calls = [];
const fetchImpl = async (url, options) => {
  calls.push(url);
  if (url === 'https://auth.invalid/auth/v1/user') {
    assert.equal(options.headers.Authorization, 'Bearer synthetic-session');
    return Response.json({id:'synthetic-user', is_anonymous:true, created_at:'2026-12-24T10:00:00Z'});
  }
  if (url === 'https://auth.invalid/rest/v1/rpc/consume_max_request') return Response.json(true);
  assert.equal(url, 'https://api.openai.com/v1/chat/completions');
  const payload = JSON.parse(options.body);
  assert.equal(payload.model, 'gpt-6-luna');
  assert.equal(payload.reasoning_effort, 'none');
  assert.equal(payload.stream, true);
  assert.equal(payload.store, false);
  assert.equal(payload.messages.at(-1).content, 'Test Max voice');
  assert.equal(JSON.stringify(options).includes('SYNTHETIC_PRIVATE_HISTORY'), false);
  assert.equal(JSON.stringify(options).includes('synthetic-session'), false);
  return new Response(textStream('Hello from Max ☀️'));
};
const env = { OPENAI_API_KEY:'fake-inference', SUPABASE_URL:'https://auth.invalid', SUPABASE_ANON_KEY:'fake-public' };
const handle = createEdgeHandler(createHandler({env,now,fetchImpl}));
const response = await handle(new Request(wire.url, wire));
assert.equal(response.status,200);
assert.equal(calls.length,3);
process.stdout.write(await response.text());
