import { createHandler } from './handler.mjs';
import { createEdgeHandler } from './edge.mjs';
import { createAppleSubscriptionVerifier } from './apple-subscriptions.mjs';
import { realtimeSpeech } from './realtime-speech.mjs';
import * as apple from 'npm:@apple/app-store-server-library@3.1.0';
import WebSocket from 'npm:ws@8.22.0';

let publicKeys: Record<string, string> = {};
try { publicKeys = JSON.parse(Deno.env.get('SUPABASE_PUBLISHABLE_KEYS') ?? '{}'); } catch { /* Legacy runtime fallback below. */ }

const env = {
  MAX_QWEN_WORKER_URL: Deno.env.get('MAX_QWEN_WORKER_URL'),
  MAX_QWEN_WORKER_TOKEN: Deno.env.get('MAX_QWEN_WORKER_TOKEN'),
  OPENAI_API_KEY: Deno.env.get('OPENAI_API_KEY') ?? '',
  MAX_PLAY_PRODUCT_IDS: Deno.env.get('MAX_PLAY_PRODUCT_IDS') ?? '',
  MAX_PLAY_SERVICE_EMAIL: Deno.env.get('MAX_PLAY_SERVICE_EMAIL') ?? '',
  MAX_PLAY_PRIVATE_KEY: Deno.env.get('MAX_PLAY_PRIVATE_KEY') ?? '',
  MAX_PLAY_ALLOW_TEST_PURCHASES: Deno.env.get('MAX_PLAY_ALLOW_TEST_PURCHASES') ?? 'false',
  OPENAI_TRANSCRIBE_MODEL: Deno.env.get('OPENAI_TRANSCRIBE_MODEL') ?? 'gpt-transcribe',
  OPENAI_VOICE_MODEL: Deno.env.get('OPENAI_VOICE_MODEL') ?? 'gpt-realtime-2.1-mini',
  APPLE_STORE_ENVIRONMENT: 'Sandbox',
  APPLE_IAP_KEY_ID: Deno.env.get('MAX_BETA_APPLE_IAP_KEY_ID') ?? '',
  APPLE_IAP_ISSUER_ID: Deno.env.get('MAX_BETA_APPLE_IAP_ISSUER_ID') ?? '',
  APPLE_IAP_PRIVATE_KEY: Deno.env.get('MAX_BETA_APPLE_IAP_PRIVATE_KEY') ?? '',
  APPLE_APP_ID: Deno.env.get('MAX_BETA_APPLE_APP_ID') ?? '',
  APPLE_ROOT_CERTIFICATES_BASE64: Deno.env.get('MAX_BETA_APPLE_ROOT_CERTIFICATES_BASE64') ?? '',
  MAX_VISUAL_MODEL: Deno.env.get('MAX_VISUAL_MODEL') ?? '',
  OPENAI_MODEL: Deno.env.get('OPENAI_MODEL') ?? '',
  MAX_APPLE_SIGN_IN_CLIENT_ID: Deno.env.get('MAX_APPLE_SIGN_IN_CLIENT_ID') ?? '',
  MAX_APPLE_SIGN_IN_CLIENT_SECRET: Deno.env.get('MAX_APPLE_SIGN_IN_CLIENT_SECRET') ?? '',
  SUPABASE_SERVICE_ROLE_KEY: Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '',
  SUPABASE_URL: Deno.env.get('SUPABASE_URL') ?? '',
  SUPABASE_ANON_KEY: Deno.env.get('MAX_SUPABASE_PUBLIC_KEY') ?? publicKeys.default ?? Deno.env.get('SUPABASE_ANON_KEY') ?? '',
};

// Gateway JWT verification is disabled because this shared handler validates
// every conversation token with Supabase Auth /user before quota or OpenAI.
// Public /health exposes readiness only; it cannot generate AI responses.
const verifyPaid = createAppleSubscriptionVerifier({ env, loadLibrary: async () => apple });
const handle = createEdgeHandler(createHandler({ env, verifyPaid,
  speak: (options: any) => realtimeSpeech({ ...options,
    socketFactory: (url: string, settings: any) => new WebSocket(url, settings),
  }),
}));

// Separate Sandbox endpoint. It never accepts Production Apple transactions.
Deno.serve((request: Request) => {
  const url = new URL(request.url);
  url.pathname = url.pathname.replace(/^(?:\/functions\/v1)?\/max-api-beta(?=\/|$)/, '/max-api');
  if (request.method === 'GET' && url.pathname === '/max-api/health') {
    return Response.json({ service: 'max-beta', status: 'running', environment: 'Sandbox',
      aiConfigured: Boolean(env.OPENAI_API_KEY.trim()),
      authConfigured: Boolean(env.SUPABASE_URL.trim() && env.SUPABASE_ANON_KEY.trim()),
      billingConfigured: Boolean(env.APPLE_IAP_KEY_ID && env.APPLE_IAP_ISSUER_ID && env.APPLE_IAP_PRIVATE_KEY && env.APPLE_ROOT_CERTIFICATES_BASE64),
    }, { headers: { 'Cache-Control': 'no-store' } });
  }
  return handle(new Request(url, request));
});

