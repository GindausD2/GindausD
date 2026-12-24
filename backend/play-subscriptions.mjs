import { Buffer } from 'node:buffer';
import { createHash, createPrivateKey, sign } from 'node:crypto';
import { SubscriptionUnavailable } from './apple-subscriptions.mjs';

// These destinations and the production application ID are never client inputs.
const OAUTH = 'https://oauth2.googleapis.com/token';
const SCOPE = 'https://www.googleapis.com/auth/androidpublisher';
const PURCHASES = 'https://androidpublisher.googleapis.com/androidpublisher/v3/applications/com.gindausd.max/purchases/subscriptionsv2/tokens/';
const STATES = new Set([
  'SUBSCRIPTION_STATE_ACTIVE', 'SUBSCRIPTION_STATE_CANCELED', 'SUBSCRIPTION_STATE_IN_GRACE_PERIOD',
]);

const base64url = value => Buffer.from(JSON.stringify(value), 'utf8').toString('base64url');

// Service account delegation without a subject. No purchase, user or client JWT
// is sent to OAuth. Only the resulting short-lived bearer goes to Android Publisher.
async function authorize({ email, key, now, fetchImpl }) {
  const issued = Math.floor(now() / 1000);
  const header = base64url({ alg: 'RS256', typ: 'JWT' });
  const claims = base64url({ iss: email, scope: SCOPE, aud: OAUTH, iat: issued, exp: issued + 300 });
  const input = header + '.' + claims;
  const signature = sign('RSA-SHA256', Buffer.from(input), key).toString('base64url');
  const response = await fetchImpl(OAUTH, {
    method: 'POST', redirect: 'error', signal: AbortSignal.timeout(8000),
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer', assertion: input + '.' + signature,
    }).toString(),
  });
  if (response.status !== 200 || response.redirected) throw new SubscriptionUnavailable();
  const token = await response.json();
  if (token?.token_type !== 'Bearer' || typeof token.access_token !== 'string' ||
      !token.access_token || /\s/.test(token.access_token) ||
      !Number.isSafeInteger(token.expires_in) || token.expires_in <= 0) throw new SubscriptionUnavailable();
  return { value: token.access_token, until: (issued + Math.min(3600, token.expires_in) - 60) * 1000 };
}

// Google emits UTC RFC3339 with zero, three, six or nine fractional digits.
// Reject date rollover (for example February 30) and truncate sub-ms precision.
function timestamp(value) {
  if (typeof value !== 'string' || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(?:\.\d{3}(?:\d{3}){0,2})?Z$/.test(value)) return NaN;
  const ms = Date.parse(value);
  return Number.isFinite(ms) && new Date(ms).toISOString().slice(0, 19) === value.slice(0, 19) ? ms : NaN;
}

function entitlement(purchase, owner, products, allowTest, now) {
  if (!STATES.has(purchase?.subscriptionState) ||
      purchase.acknowledgementState !== 'ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED' ||
      purchase.externalAccountIdentifiers?.obfuscatedExternalAccountId !== owner ||
      !Array.isArray(purchase.lineItems) || purchase.lineItems.length !== 1) return null;
  if (purchase.testPurchase != null &&
      (!allowTest || typeof purchase.testPurchase !== 'object' || Array.isArray(purchase.testPurchase))) return null;
  if (purchase.startTime != null && !(timestamp(purchase.startTime) <= now)) return null;

  // Do not infer ownership across replacement chains or grant deferred items.
  // Upgrade support requires reconciling and retiring the predecessor token.
  const item = purchase.lineItems[0];
  if (!products.has(item?.productId) ||
      typeof item.latestSuccessfulOrderId !== 'string' || !item.latestSuccessfulOrderId.trim() ||
      purchase.linkedPurchaseToken != null || purchase.canceledStateContext?.replacementCancellation != null ||
      item.itemReplacement != null || item.deferredItemReplacement != null || item.deferredItemRemoval != null ||
      purchase.onHoldStateContext != null || purchase.pausedStateContext != null) return null;

  // Cancellations and payment grace keep only the time Google still grants.
  // There is no local grace interval, including when the Publisher API is down.
  const expires = timestamp(item.expiryTime);
  if (!(expires > now)) return null;
  return { active: true, productID: item.productId, expiresAt: new Date(expires).toISOString() };
}

/** Restore acknowledged Google Play subscriptions. The caller has already
 * authenticated a non-anonymous Supabase user and stripped the play: prefix.
 * @param {{env?: Record<string,string|undefined>, now?: () => number, fetchImpl?: typeof fetch}} options
 */
export function createPlaySubscriptionVerifier({ env = process.env, now = Date.now, fetchImpl = fetch } = {}) {
  const products = new Set((env.MAX_PLAY_PRODUCT_IDS || '').split(',').map(id => id.trim()).filter(Boolean));
  const email = env.MAX_PLAY_SERVICE_EMAIL?.trim();
  const allowTest = env.MAX_PLAY_ALLOW_TEST_PURCHASES === 'true';
  let key, cached, pending;
  // Evaluate once, locally. A bad Play setting must not break the Apple API
  // or make health checks contact OAuth or Android Publisher.
  if (products.size && email && /^[^\s@]+@[^\s@]+$/.test(email) && env.MAX_PLAY_PRIVATE_KEY) {
    try {
      const parsed = createPrivateKey(env.MAX_PLAY_PRIVATE_KEY.replaceAll('\\n', '\n'));
      if (parsed.asymmetricKeyType === 'rsa') key = parsed;
    } catch { /* unavailable, with no key material in logs */ }
  }
  async function credentials() {
    if (cached && now() < cached.until) return cached;
    if (!key) throw new SubscriptionUnavailable();
    // Coalesce concurrent OAuth requests, never cache a user's entitlement.
    pending ??= authorize({ email, key, now, fetchImpl })
      .then(result => { cached = result; return result; })
      .finally(() => { pending = undefined; });
    return pending;
  }

  async function verifyPlay(token, userID, signal) {
    if (typeof userID !== 'string' || !/^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(userID) ||
        typeof token !== 'string' || token.length > 4096 || !/[A-Za-z0-9]/.test(token) ||
        /[^A-Za-z0-9._~:+=-]/.test(token)) return null;
    try {
      signal?.throwIfAborted();
      const owner = createHash('sha256').update('max-play-v1:' + userID.toLowerCase(), 'utf8').digest('hex');
      const credential = await credentials();
      signal?.throwIfAborted();
      const deadline = AbortSignal.timeout(8000);
      const result = await fetchImpl(PURCHASES + encodeURIComponent(token), {
        method: 'GET', redirect: 'error', signal: signal ? AbortSignal.any([signal, deadline]) : deadline,
        headers: { Authorization: 'Bearer ' + credential.value },
      });
      if (result.status === 401 && cached === credential) cached = undefined;
      if ([400, 404, 410].includes(result.status)) return null;
      if (result.status !== 200 || result.redirected) throw new SubscriptionUnavailable();
      return entitlement(await result.json(), owner, products, allowTest, now());
    } catch {
      // Network errors can embed the entire purchase URL, assertion or key.
      // Do not forward upstream exceptions, response bodies or error metadata.
      throw new SubscriptionUnavailable();
    }
  }
  return Object.assign(verifyPlay, { configured: Boolean(key) });
}
