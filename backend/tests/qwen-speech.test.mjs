import assert from 'node:assert/strict';
import test from 'node:test';
import { createCompanionAPI } from '../companion-api.mjs';
import { PCM_FORMAT, QWEN_VOICE, qwenWorker, streamQwen } from '../qwen-speech.mjs';

const env = {
  SUPABASE_URL: 'https://auth.example', SUPABASE_ANON_KEY: 'public-test-key',
  MAX_QWEN_WORKER_URL: 'https://voice.example', MAX_QWEN_WORKER_TOKEN: 'q'.repeat(40),
};
const headers = { 'Content-Type': 'audio/pcm', 'X-Max-Audio-Format': PCM_FORMAT };

function request(consent=true) {
  return new Request('https://max.example/v1/speech', {
    method: 'POST', headers: { 'Content-Type':'application/json', Authorization:'Bearer user-test',
      'X-Max-Transaction':'purchase-test', 'X-Max-OpenAI-Consent':consent ? '1' : '' },
    body:JSON.stringify({text:'Hello Max.',voice:QWEN_VOICE}),
  });
}

function fixture({ authenticated=true, quota=true, config=env } = {}) {
  const calls = [];
  const handler = createCompanionAPI({ env:config, verifyPaid:async () => ({active:true}),
    fetchImpl:async (url, options) => {
      calls.push({url,options});
      if (url.endsWith('/auth/v1/user')) return authenticated ?
        Response.json({id:'test-user',is_anonymous:false}) : new Response(null,{status:401});
      if (url.endsWith('/rpc/consume_max_voice')) return Response.json(quota);
      assert.equal(url,'https://voice.example/v1/speech');
      assert.deepEqual(Object.keys(options.headers).sort(),['Authorization','Content-Type']);
      assert.equal(options.headers.Authorization,'Bearer '+env.MAX_QWEN_WORKER_TOKEN);
      assert.deepEqual(JSON.parse(options.body),{text:'Hello Max.'});
      assert.equal(options.redirect,'error');
      return new Response(Uint8Array.of(0,0,1,0),{headers});
    },
    speak:() => assert.fail('Qwen must never switch to the production speaker'),
  });
  return {handler,calls};
}

test('signature voice passes Supabase authentication, consent and quota before streaming private PCM', async () => {
  const {handler,calls} = fixture();
  const result = await handler(request());
  assert.equal(result.status,200);
  assert.equal(result.headers.get('cache-control'),'no-store');
  assert.equal(result.headers.get('x-max-audio-format'),PCM_FORMAT);
  assert.equal((await result.arrayBuffer()).byteLength,4);
  assert.equal(calls.length,3);
});

test('signature voice never contacts the worker for an unverified user, denied consent or exhausted quota', async () => {
  for (const [options,consent,status] of [[{authenticated:false},true,401],[{},false,403],[{quota:false},true,429]]) {
    const {handler,calls} = fixture(options);
    assert.equal((await handler(request(consent))).status,status);
    assert.ok(calls.every(({url}) => url.startsWith('https://auth.example/')));
  }
});

test('worker configuration rejects plain remote transport, embedded credentials and short keys', () => {
  for (const url of ['http://voice.example','https://user@voice.example','https://voice.example/?key=x']) {
    assert.equal(qwenWorker({...env,MAX_QWEN_WORKER_URL:url}),null);
  }
  assert.equal(qwenWorker({...env,MAX_QWEN_WORKER_TOKEN:'short'}),null);
  assert.ok(qwenWorker({...env,MAX_QWEN_WORKER_URL:'http://127.0.0.1:8790'}));
});

test('client cancellation stops the upstream body and an incomplete sample fails playback', async () => {
  let cancelled=false;
  const worker=qwenWorker(env);
  const incoming=new ReadableStream({cancel() { cancelled=true; }});
  const r=await streamQwen({worker,text:'test',fetchImpl:async()=>new Response(incoming,{headers})});
  await r.body.cancel();
  assert.equal(cancelled,true);
  const partial=await streamQwen({worker,text:'test',fetchImpl:async()=>new Response(Uint8Array.of(1),{headers})});
  await assert.rejects(partial.arrayBuffer(),/Incomplete PCM/);
});
