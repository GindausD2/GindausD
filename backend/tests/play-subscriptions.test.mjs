import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, verify } from 'node:crypto';
import { createHandler } from '../handler.mjs';
import { textStream } from './openai-fixtures.mjs';

// Ephemeral key and synthetic vendor responses. Every request goes through
// the fixture, including OAuth, Publisher, Supabase, quota and generation.
const { privateKey, publicKey } = generateKeyPairSync('rsa', { modulusLength: 2048 });
const pem = privateKey.export({ format: 'pem', type: 'pkcs8' });
const account = 'ABCDEF12-1234-4567-ABCD-123456789ABC';
const binding = '9765b20e10f6d04f725c0482ded61ea57c76e8e8691567e5b218a21e0b2bb905';
const products = 'monthly.max, yearly.max';
const productID = 'yearly.max';
const token = 'test-only:private.test_+~=-';
const proof = 'play:' + token;
const serviceEmail = 'fixture@example.iam.gserviceaccount.com';
const tokenURL = 'https://oauth2.googleapis.com/token';
const playURL = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.gindausd.max/purchases/subscriptionsv2/tokens/';
const now = Date.parse('2026-10-12T12:00:00.000Z');
const expiresAt = '2026-11-12T12:00:00.000Z';
const expected = { active: true, productID, expiresAt };
const item = { productId: productID, latestSuccessfulOrderId: 'private-order', expiryTime: expiresAt };
const active = {
  subscriptionState: 'SUBSCRIPTION_STATE_ACTIVE', acknowledgementState: 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED',
  externalAccountIdentifiers: { obfuscatedExternalAccountId: binding },
  startTime: '2026-10-01T12:00:00Z', lineItems: [item], linkedPurchaseToken: null, testPurchase: null,
};

function fixture(overrides = {}) {
  const env = {
    SUPABASE_URL: 'https://auth.example', SUPABASE_ANON_KEY: 'public-key', OPENAI_API_KEY: 'private-model-key',
    MAX_PLAY_PRODUCT_IDS: products, MAX_PLAY_SERVICE_EMAIL: serviceEmail,
    MAX_PLAY_PRIVATE_KEY: pem.replaceAll('\n', '\\n'), ...overrides,
  };
  const f = {
    time: now, purchase: active, user: { id: account, is_anonymous: false },
    calls: [], apple: [], logs: [], status: 200, oauthStatus: 200, authStatus: 200,
  };
  const handler = createHandler({
    env, now: () => f.time, log: (...args) => f.logs.push(args),
    verifyPaid: async (receipt, id) => {
      f.apple.push([receipt, id]);
      return receipt === 'apple-jws' ? { ...expected, productID: 'apple-only' } : null;
    },
    fetchImpl: async (url, options) => {
      f.calls.push({ url, options });
      if (url === 'https://auth.example/auth/v1/user') return Response.json(f.user, { status: f.authStatus });
      if (url === tokenURL) return Response.json({
        access_token: 'private-access', expires_in: 3600, token_type: 'Bearer',
      }, { status: f.oauthStatus });
      if (url.startsWith(playURL)) {
        if (f.throws) throw Object.assign(new Error(url + 'private-access' + pem), {
          name: token, providerCode: token, providerStatus: 403,
        });
        return Response.json(f.purchase, { status: f.status });
      }
      if (url === 'https://auth.example/rest/v1/rpc/consume_max_request') return Response.json(true);
      if (url === 'https://api.openai.com/v1/chat/completions') return new Response(textStream('Ready'));
      throw new Error('Unexpected destination');
    },
  });
  f.send = (path, body, headerProof = '', consent = false) => handler(new Request('https://max.example' + path, {
    method: 'POST', body: JSON.stringify(body), headers: {
      'Content-Type': 'application/json', Authorization: 'Bearer private-session',
      ...(headerProof && { 'X-Max-Transaction': headerProof }),
      ...(consent && { 'X-Max-OpenAI-Consent': '1' }),
    },
  }));
  f.health = () => handler(new Request('https://max.example/health'));
  f.restore = (signedTransaction = proof) => f.send('/v1/subscription', { signedTransaction });
  return f;
}

test('Play readiness requires usable local settings and never queries Google or exposes credentials', async () => {
  for (const overrides of [
    {}, { MAX_PLAY_PRODUCT_IDS: ' , ' }, { MAX_PLAY_SERVICE_EMAIL: 'bad' },
    { MAX_PLAY_PRIVATE_KEY: 'bad' }, { MAX_PLAY_PRIVATE_KEY: '' },
    { SUPABASE_URL: 'http://auth.example' }, { SUPABASE_ANON_KEY: ' ' },
  ]) {
    const f = fixture(overrides);
    const response = await f.health();
    assert.equal(response.status, 200);
    assert.equal(response.headers.get('cache-control'), 'no-store');
    assert.deepEqual(await response.json(), {
      service: 'max', status: 'running', aiConfigured: true,
      authConfigured: !Object.keys(overrides).some(key => key.startsWith('SUPABASE_')),
      playRestoreConfigured: Object.keys(overrides).length === 0,
    });
    assert.deepEqual([f.calls, f.apple, f.logs], [[], [], []]);
  }
});

test('Play restoration binds the managed service assertion and production package to trusted destinations', async () => {
  const f = fixture();
  const response = await f.restore();
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), expected);
  assert.deepEqual(f.apple, []);
  assert.deepEqual(f.calls.map(c => c.url), [
    'https://auth.example/auth/v1/user', tokenURL, playURL + encodeURIComponent(token),
  ]);
  const [, oauth, play] = f.calls;
  assert.equal(oauth.options.redirect, 'error');
  assert.equal(oauth.options.method, 'POST');
  assert.deepEqual(oauth.options.headers, { 'Content-Type': 'application/x-www-form-urlencoded' });
  const form = new URLSearchParams(oauth.options.body);
  assert.equal(form.get('grant_type'), 'urn:ietf:params:oauth:grant-type:jwt-bearer');
  const [header, payload, signature] = form.get('assertion').split('.');
  assert.deepEqual(JSON.parse(Buffer.from(header, 'base64url')), { alg: 'RS256', typ: 'JWT' });
  assert.deepEqual(JSON.parse(Buffer.from(payload, 'base64url')), {
    iss: serviceEmail, scope: 'https://www.googleapis.com/auth/androidpublisher',
    aud: tokenURL, iat: now / 1000, exp: now / 1000 + 300,
  });
  assert.ok(verify('RSA-SHA256', Buffer.from(header + '.' + payload), publicKey, Buffer.from(signature, 'base64url')));
  assert.equal(play.options.redirect, 'error');
  assert.equal(play.options.method, 'GET');
  assert.deepEqual(play.options.headers, { Authorization: 'Bearer private-access' });
  assert.equal(play.options.body, undefined);
});

test('Play accepts acknowledged cancellations and grace only while Google reports remaining access', async () => {
  const f = fixture();
  for (const state of ['ACTIVE', 'CANCELED', 'IN_GRACE_PERIOD']) {
    f.purchase = { ...active, subscriptionState: 'SUBSCRIPTION_STATE_' + state,
      lineItems: [{ ...item, expiryTime: '2026-11-12T12:00:00.000123456Z' }] };
    assert.deepEqual(await (await f.restore()).json(), expected);
    f.purchase = { ...f.purchase, lineItems: [{ ...item, expiryTime: new Date(now).toISOString() }] };
    assert.equal((await f.restore()).status, 402);
  }
  // OAuth is reused, but each proof was checked again with Publisher.
  assert.equal(f.calls.filter(c => c.url === tokenURL).length, 1);
  assert.equal(f.calls.filter(c => c.url.startsWith(playURL)).length, 6);
});

test('Play fails closed on revoked, pending, unacknowledged, foreign and replacement purchases', async () => {
  const f = fixture();
  const invalid = [
    ...['PENDING', 'EXPIRED', 'PAUSED', 'ON_HOLD', 'PENDING_PURCHASE_CANCELED', 'REVOKED', 'UNSPECIFIED']
      .map(state => ({ subscriptionState: 'SUBSCRIPTION_STATE_' + state })),
    { acknowledgementState: 'ACKNOWLEDGEMENT_STATE_PENDING' }, { acknowledgementState: undefined },
    { externalAccountIdentifiers: undefined }, { externalAccountIdentifiers: { externalAccountId: binding } },
    { externalAccountIdentifiers: { obfuscatedExternalAccountId: 'another-account' } },
    { startTime: '2030-01-01T00:00:00Z' }, { startTime: 'invalid' }, { testPurchase: {} },
    { linkedPurchaseToken: 'predecessor' }, { canceledStateContext: { replacementCancellation: {} } },
    { lineItems: [] }, { lineItems: [item, item] }, { lineItems: null }, { lineItems: [null] },
    ...[{ productId: 'other-product' }, { latestSuccessfulOrderId: undefined }, { expiryTime: undefined },
      { expiryTime: '2099-02-30T00:00:00Z' }, { expiryTime: '2100' }, { expiryTime: '2001-07-05T00:00:00Z' },
      { itemReplacement: {} }, { deferredItemReplacement: {} }, { deferredItemRemoval: {} }]
      .map(change => ({ lineItems: [{ ...item, ...change }] })),
  ];
  for (const change of invalid) {
    f.purchase = { ...active, ...change };
    const result = await f.restore();
    assert.equal(result.status, 402, JSON.stringify(change));
    assert.equal((await result.json()).code, 'subscription_required');
  }
  for (const status of [400, 404, 410]) {
    f.status = status;
    assert.equal((await f.restore()).status, 402);
  }
  assert.deepEqual(f.apple, []);
});

test('Play test products require explicit literal server opt-in and still check ownership', async () => {
  for (const flag of ['TRUE', ' true ', 'false', '1', true, 'true']) {
    const f = fixture({ MAX_PLAY_ALLOW_TEST_PURCHASES: flag });
    f.purchase = { ...active, testPurchase: {} };
    assert.equal((await f.restore()).status, flag === 'true' ? 200 : 402);
    f.user = { ...f.user, id: '11111111-1111-4111-8111-111111111111' };
    assert.equal((await f.restore()).status, 402);
  }
});

test('Only valid explicit Play proofs reach Publisher, with an authenticated permanent UUID', async () => {
  const f = fixture();
  for (const invalid of ['Play:token', ' play:token', 'play:', 'play:..', 'play:x?y', 'play:A/B',
    'play:space here', 'play:abc\n', 'play:x%2Fy', 'play:' + 'a'.repeat(4097)]) {
    assert.equal((await f.restore(invalid)).status, 402);
  }
  f.user = { ...f.user, id: 'malformed-identity' };
  assert.equal((await f.restore()).status, 402);
  f.user = { id: account, is_anonymous: true, created_at: new Date(now).toISOString() };
  assert.equal((await f.restore()).status, 402);
  f.authStatus = 401;
  assert.equal((await f.restore()).status, 401);
  assert.deepEqual(f.apple, []);
  assert.ok(f.calls.every(c => c.url.endsWith('/auth/v1/user')));
});

test('Unconfigured Play cannot grant access or block Apple proofs', async () => {
  for (const change of [
    { MAX_PLAY_PRODUCT_IDS: ' , ' }, { MAX_PLAY_PRIVATE_KEY: '' },
    { MAX_PLAY_PRIVATE_KEY: 'private-invalid' }, { MAX_PLAY_SERVICE_EMAIL: '' },
  ]) {
    const f = fixture(change);
    assert.equal((await f.restore()).status, 503);
    assert.equal(f.calls.length, 1);
    assert.deepEqual(f.apple, []);
    assert.equal((await f.restore('apple-jws')).status, 200);
    assert.deepEqual(f.apple, [['apple-jws', account]]);
  }
});

test('Play credentials and exceptions remain private, OAuth failures and Publisher outages cannot grant access', async () => {
  for (const change of [{ throws: true }, { status: 403 }, { status: 429 }, { status: 500 }, { oauthStatus: 401 }]) {
    const f = Object.assign(fixture(), change);
    const response = await f.restore();
    assert.equal(response.status, 503);
    const outputs = (await response.text()) + JSON.stringify(f.logs);
    for (const secret of [serviceEmail, 'private-access', 'private-session', token, binding, 'PRIVATE KEY']) {
      assert.equal(outputs.includes(secret), false);
    }
  }
  const f = fixture();
  f.status = 401;
  assert.equal((await f.restore()).status, 503);
  f.status = 200;
  assert.equal((await f.restore()).status, 200);
  f.time += 3_600_000;
  assert.equal((await f.restore()).status, 200);
  assert.equal(f.calls.filter(c => c.url === tokenURL).length, 3);
});

test('Chat uses the Play header, keeps AI consent and quotas, and does not forward proof or service credentials', async () => {
  const f = fixture();
  const body = { messages: [{ role: 'user', content: 'Hello' }], signedTransaction: proof, active: true };
  assert.equal((await f.send('/v1/messages', body, '', true)).status, 402);
  assert.equal((await f.send('/v1/messages', body, proof)).status, 403);
  assert.ok(f.calls.every(c => !c.url.includes('/rpc/') && !c.url.includes('api.openai.com')));
  const response = await f.send('/v1/messages', body, proof, true);
  assert.equal(response.status, 200);
  assert.match(await response.text(), /Ready/);
  const [quota, generation] = f.calls.slice(-2);
  assert.equal(quota.options.headers.Authorization, 'Bearer private-session');
  assert.equal(generation.options.headers.Authorization, 'Bearer private-model-key');
  assert.ok(!JSON.stringify([quota, generation]).includes(token));
  assert.ok(!JSON.stringify([quota, generation]).includes('private-access'));
  f.purchase = { ...active, subscriptionState: 'SUBSCRIPTION_STATE_EXPIRED' };
  assert.equal((await f.send('/v1/messages', body, proof, true)).status, 402);
  assert.equal(f.calls.filter(c => c.url.includes('api.openai.com')).length, 1);
});
