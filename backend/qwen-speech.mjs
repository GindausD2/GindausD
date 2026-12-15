import { apiError } from './access.mjs';

export const QWEN_VOICE = 'max-qwen-v1';
export const PCM_FORMAT = 's16le;rate=24000;channels=1';
const MAX_BYTES = 24000 * 2 * 90;

export function qwenWorker(env) {
  try {
    const origin = new URL(env.MAX_QWEN_WORKER_URL);
    const token = env.MAX_QWEN_WORKER_TOKEN;
    const loopback = origin.protocol === 'http:' && ['127.0.0.1', '[::1]'].includes(origin.hostname);
    if ((!loopback && origin.protocol !== 'https:') || origin.username || origin.password ||
        origin.search || origin.hash || origin.pathname !== '/' || !token || token.length < 32) return null;
    return { url: new URL('/v1/speech', origin), token };
  } catch { return null; }
}

export async function streamQwen({ worker, text, fetchImpl, signal }) {
  const upstream = await fetchImpl(worker.url.href, {
    method: 'POST', redirect: 'error', signal,
    headers: { Authorization: 'Bearer ' + worker.token, 'Content-Type': 'application/json' },
    body: JSON.stringify({ text }),
  });
  if (!upstream.ok || !upstream.body || upstream.headers.get('x-max-audio-format') !== PCM_FORMAT ||
      upstream.headers.get('content-type')?.split(';')[0] !== 'audio/pcm') {
    await upstream.body?.cancel();
    return apiError(upstream.status === 429 ? 429 : 503, 'Max’s signature voice is busy or unavailable.', 'qwen_unavailable');
  }
  const reader = upstream.body.getReader();
  let bytes = 0;
  const body = new ReadableStream({
    async pull(controller) {
      const part = await reader.read();
      if (part.done) {
        if (!bytes || bytes % 2) throw new Error('Incomplete PCM audio');
        controller.close();
        return;
      }
      bytes += part.value.byteLength;
      if (bytes > MAX_BYTES) {
        await reader.cancel();
        throw new Error('Voice duration limit exceeded');
      }
      controller.enqueue(part.value);
    },
    cancel() { return reader.cancel(); },
  });
  return new Response(body, { headers: {
    'Content-Type': 'audio/pcm', 'X-Max-Audio-Format': PCM_FORMAT,
    'Cache-Control': 'no-store', 'X-Accel-Buffering': 'no',
  } });
}
