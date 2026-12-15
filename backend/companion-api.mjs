import { authorizeMax, requireAIConsent, apiError, readJSON } from './access.mjs';
import { createAppleSubscriptionVerifier, SubscriptionUnavailable } from './apple-subscriptions.mjs';
import { realtimeSpeech } from './realtime-speech.mjs';
import { safeProviderCode } from './provider-errors.mjs';
import { QWEN_VOICE, qwenWorker, streamQwen } from './qwen-speech.mjs';

export function createCompanionAPI({ env = process.env, fetchImpl = fetch, now = Date.now,
  verifyPaid = createAppleSubscriptionVerifier({ env, now }), speak = realtimeSpeech, log = console.error } = {}) {
  return async request => {
    const path = new URL(request.url).pathname;
    if (!['/v1/speech', '/v1/subscription'].includes(path)) return null;
    if (request.method !== 'POST') return apiError(405, 'Use POST');
    const parsed = await readJSON(request, 24000);
    if (parsed.error) return parsed.error;
    const body = parsed.body;
    const speech = path === '/v1/speech';
    const signature = speech && body.voice === QWEN_VOICE;
    if (speech && (typeof body.text !== 'string' || !body.text.trim() || body.text.length > 1000 || !['marin', 'cedar', QWEN_VOICE].includes(body.voice))) return apiError(400, 'Use a supported voice and up to 1,000 characters.');
    const worker = signature ? qwenWorker(env) : null;
    if (speech && (signature ? !worker : !env.OPENAI_API_KEY?.trim())) return apiError(503, 'Max voice is not connected yet.');
    const signal = AbortSignal.any([request.signal, AbortSignal.timeout(signature ? 120000 : 45000)]);
    try {
      const access = await authorizeMax({ request, env, fetchImpl, verifyPaid, now, signal,
        ...(speech ? {} : { proof: body.signedTransaction ?? '' }) });
      if (access.error) return access.error;
      if (!speech) {
        if (!access.subscription) return apiError(402, 'Continue with Apple before subscribing.', 'subscription_required');
        return Response.json(access.subscription, { headers: { 'Cache-Control': 'no-store' } });
      }
      const consentError = requireAIConsent(request);
      if (consentError) return consentError;
      const quota = await fetchImpl(access.base + '/rest/v1/rpc/consume_max_voice', {
        method: 'POST', headers: { ...access.headers, 'Content-Type': 'application/json' },
        body: JSON.stringify({ characters: body.text.length }), signal,
      });
      if (!quota.ok) return apiError(503, 'Max voice is temporarily unavailable.');
      const allowed = await quota.json();
      if (allowed === false) return apiError(429, signature
        ? 'Your Max voice limit has been reached.'
        : 'Your Max voice limit has been reached. The iPhone voice is still available.', 'voice_limit');
      if (allowed !== true) return apiError(503, 'Max voice is temporarily unavailable.');
      if (signature) return await streamQwen({ worker, text: body.text, fetchImpl, signal });
      const wav = await speak({ text: body.text, voice: body.voice, env, signal });
      return new Response(wav, { headers: { 'Content-Type': 'audio/wav', 'Cache-Control': 'no-store' } });
    } catch (error) {
      if (request.signal.aborted) return apiError(499, 'Playback stopped');
      const reason = ['voice_text_mismatch', 'voice_unavailable', 'voice_closed', 'voice_incomplete', 'timeout', 'cancelled', 'voice_too_long'].includes(error?.message) ? error.message : 'unknown';
      const status = [400, 401, 403, 404, 429, 500, 502, 503].includes(error?.providerStatus) ? error.providerStatus : undefined;
      log('Max companion request failed', { operation: speech ? 'speech' : 'subscription', reason, code: safeProviderCode(error?.providerCode), ...(status ? { status } : {}) });
      return apiError(error instanceof SubscriptionUnavailable ? 503 : 502, 'Max could not verify access or play this voice. Please try again.');
    }
  };
}
