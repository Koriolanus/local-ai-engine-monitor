// Fixture servers for universal overlay tests. No third-party packages, no real engines.
// Usage: node tests/mock-engines.mjs <mode> <port>
import http from 'node:http';

const mode = process.argv[2] || 'openai';
const port = Number(process.argv[3] || 0);
const GB = 1024 ** 3;
let authSeen = false;
let slotsCalls = 0;
let prefillCalls = 0;
let vllmMetricCalls = 0;
let sglangLoadCalls = 0;
let unloadBodies = [];

const ollamaPs = {
  models: [{
    name: 'qwen3-embedding:0.6b', model: 'qwen3-embedding:0.6b', size: 2370652077, size_vram: 2370652077,
    digest: 'ac6da0dfba84a81fdbfbaf330198c33cd77c4cdfc53e8bc50eb581914a15621d',
    details: { parent_model: '', format: 'gguf', family: 'qwen3', families: ['qwen3'], parameter_size: '595.78M', quantization_level: 'Q8_0' },
    expires_at: '2099-12-25T23:59:00+03:00', context_length: 4096
  }]
};
const ollamaV034Ps = {
  models: [{
    name: 'reasoncritic-7b:latest', model: 'reasoncritic-7b:latest', size: 7614528223, size_vram: 6295713218,
    digest: 'df7505f245f266acf61a33aa916a78cb8dfa25fc327544c655173d086760d910',
    details: { parent_model: '', format: 'gguf', family: 'qwen3', families: ['qwen3'], parameter_size: '8.2B', quantization_level: 'Q4_K_M' },
    expires_at: '2099-12-25T23:59:00+03:00', context_length: 16384
  }]
};
const comfyStats = {
  system: { os: 'win32', ram_total: Math.round(31.9 * GB), ram_free: Math.round(18.5 * GB), comfyui_version: '0.48.0-mock', python_version: '3.11.18 | packaged', pytorch_version: '2.14.1+cu126' },
  devices: [{ name: 'cuda:0 NVIDIA GeForce RTX 3070 : cudaMallocAsync', type: 'cuda', index: 0, vram_total: Math.round(8.0 * GB), vram_free: Math.round(6.9 * GB), torch_vram_total: 0, torch_vram_free: 0 }]
};
const llamaProps = {
  model_path: 'C:\\models\\Qwen3-Demo-Q4_K_M.gguf', model_alias: 'Qwen3-Demo-Q4_K_M.gguf', model_ftype: 'Q4_K_M',
  total_slots: 2, n_ctx: 8192, default_generation_settings: { n_ctx: 8192 }
};
function llamaSlots() {
  slotsCalls++;
  return [
    { id: 0, n_ctx: 8192, is_processing: true, id_task: slotsCalls, n_prompt_tokens: 512, n_prompt_tokens_processed: 512, n_prompt_tokens_cache: 256, next_token: { has_next_token: true, has_new_line: false, n_remain: 100, n_decoded: 256 + slotsCalls * 32 } },
    { id: 1, n_ctx: 8192, is_processing: false, id_task: 0, n_prompt_tokens: 0, n_prompt_tokens_processed: 0, n_prompt_tokens_cache: 0, next_token: { has_next_token: false, has_new_line: false, n_remain: -1, n_decoded: 0 } }
  ];
}
const lmStudioV1 = {
  models: [
    { type: 'llm', publisher: 'mock', key: 'qwen3-8b-instruct', display_name: 'Qwen3 8B Instruct', architecture: 'qwen3', quantization: { name: 'Q4_K_M', bits_per_weight: 4.5 }, size_bytes: 5200000000, params_string: '8B', loaded_instances: [{ id: 'inst-1', config: { context_length: 8192, parallel: 1 } }], max_context_length: 32768, format: 'gguf' },
    { type: 'embedding', publisher: 'mock', key: 'embed-small', display_name: 'Embed Small', architecture: 'bert', quantization: { name: 'Q8_0' }, loaded_instances: [], max_context_length: 512, format: 'gguf' }
  ]
};
const lmStudioV0 = {
  data: [{ id: 'legacy-model', object: 'model', type: 'llm', publisher: 'mock', arch: 'llama', compatibility_type: 'gguf', quantization: 'Q4_K_M', state: 'loaded', max_context_length: 8192, loaded_context_length: 4096, size_bytes: 123 }]
};
const openaiModels = {
  object: 'list',
  data: [
    { id: 'mock/qwen3-8b', object: 'model', owned_by: 'mock-vllm', context_length: 32768 },
    { id: 'mock/embed-small', object: 'model', owned_by: 'mock-vllm', max_model_len: 4096 }
  ]
};

const server = http.createServer((req, res) => {
  const path = new URL(req.url, 'http://127.0.0.1').pathname;
  if (path === '/__seen') {
    res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
    return res.end(JSON.stringify({ authSeen }));
  }
  if (mode === 'ollama-unload' && req.method === 'GET' && path === '/__unloads') {
    res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
    return res.end(JSON.stringify(unloadBodies));
  }
  if (mode === 'hang') { return; }
  if (req.headers.authorization) authSeen = true;
  const json = (code, body) => {
    res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify(body));
  };
  const text = (code, body) => {
    res.writeHead(code, { 'Content-Type': 'text/plain; charset=utf-8' });
    res.end(body);
  };
  if (mode === 'badjson') {
    res.writeHead(200, { 'Content-Type': 'application/json; charset=utf-8' });
    return res.end('{ definitely not JSON');
  }
  if (mode === 'ollama' || mode === 'ollama-idle') {
    if (path === '/api/version') return json(200, { version: '0.34.2-mock' });
    if (path === '/api/ps') return json(200, mode === 'ollama' ? ollamaPs : { models: [] });
  }
  if (mode === 'ollama-runner') {
    if (path === '/props') return json(200, llamaProps);
    if (path === '/slots') return json(200, llamaSlots());
  }
  if (mode === 'ollama-runner-v034') {
    if (path === '/api/version') return json(200, { version: '0.34.2-mock' });
    if (path === '/api/ps') return json(200, ollamaV034Ps);
    if (path === '/slots') {
      slotsCalls++;
      return json(200, [{ id: 0, n_ctx: 16384, speculative: false, is_processing: true, id_task: 7 + slotsCalls, n_prompt_tokens: 286, n_prompt_tokens_processed: 26, n_prompt_tokens_cache: 5, next_token: [{ has_next_token: true, has_new_line: true, n_remain: 180 - slotsCalls * 15, n_decoded: 100 + slotsCalls * 15 }] }]);
    }
  }
  if (mode === 'ollama-unload') {
    if (req.method === 'GET' && path === '/api/version') return json(200, { version: '0.34.2-mock' });
    if (req.method === 'GET' && path === '/api/ps') return json(200, { models: [{ name: 'reasoncritic-7b:latest', model: 'reasoncritic-7b:latest', size: 7614528223, size_vram: 6295713218, details: { family: 'qwen3', parameter_size: '8.2B', quantization_level: 'Q4_K_M' }, expires_at: '2099-12-25T23:59:00+03:00', context_length: 16384 }, { name: 'qwen3-embedding:0.6b', model: 'qwen3-embedding:0.6b', size: 2370652077, size_vram: 2370652077, details: { family: 'qwen3', parameter_size: '595.78M', quantization_level: 'Q8_0' }, expires_at: '2099-12-25T23:59:00+03:00', context_length: 4096 }] });
    if (req.method === 'POST' && path === '/api/generate') {
      let body = '';
      req.on('data', chunk => { body += chunk; });
      req.on('end', () => {
        let parsed = null;
        try { parsed = JSON.parse(body); } catch { }
        unloadBodies.push(parsed || { parseError: true, chars: body.length });
        json(200, { model: parsed?.model || '', created_at: '2026-12-26T00:00:00Z', done: true, done_reason: 'unload', response: '' });
      });
      return;
    }
  }
  if (mode === 'comfy-busy' || mode === 'comfy-idle') {
    if (path === '/system_stats') return json(200, comfyStats);
    if (path === '/queue') return json(200, { queue_running: mode === 'comfy-busy' ? [{ prompt_id: 'p1' }] : [], queue_pending: mode === 'comfy-busy' ? [{ prompt_id: 'p2' }, { prompt_id: 'p3' }] : [] });
  }
  if (mode === 'comfy-badqueue') {
    if (path === '/system_stats') return json(200, comfyStats);
    if (path === '/queue') return json(200, { ok: true });
  }
  if (mode === 'llama') {
    if (path === '/props') return json(200, llamaProps);
    if (path === '/slots') return json(200, llamaSlots());
  }
  if (mode === 'llama-no-decoded') {
    if (path === '/props') return json(200, llamaProps);
    if (path === '/slots') return json(200, [{ id: 0, n_ctx: 8192, is_processing: true, id_task: 1, n_prompt_tokens: 123, n_prompt_tokens_processed: 123, n_prompt_tokens_cache: 0, next_token: { has_next_token: true, has_new_line: false, n_remain: -1 } }]);
  }
  if (mode === 'llama-prefill') {
    if (path === '/props') return json(200, llamaProps);
    if (path === '/slots') {
      prefillCalls++;
      const processed = Math.min(512, prefillCalls * 96);
      return json(200, [{ id: 0, n_ctx: 8192, is_processing: true, id_task: 7, n_prompt_tokens: 512, n_prompt_tokens_processed: processed, n_prompt_tokens_cache: 128, next_token: { has_next_token: true, has_new_line: false, n_remain: 300, n_decoded: 0 } }]);
    }
  }
  if (mode === 'ollama-ps503') {
    if (path === '/api/version') return json(200, { version: '0.34.2-mock' });
    if (path === '/api/ps') return json(503, { error: 'temporarily unavailable' });
  }
  if (mode === 'vllm-decode' || mode === 'vllm-prefill') {
    if (path === '/v1/models') return json(200, { object: 'list', data: [{ id: 'Qwen/Qwen3-0.6B-Mock', object: 'model', created: 1798231000, owned_by: 'vllm', root: 'Qwen/Qwen3-0.6B-Mock', parent: null, max_model_len: 4096 }] });
    if (path === '/version') return json(200, { version: '0.11.0-mock' });
    if (path === '/metrics') {
      vllmMetricCalls++;
      const decode = mode === 'vllm-decode';
      const running = 1;
      const waiting = 2;
      const generated = decode ? 1000 + vllmMetricCalls * 256 : 1000;
      const prompt = decode ? 2048 : 2048 + vllmMetricCalls * 512;
      const cached = decode ? 512 : 0;
      const ttftCount = 3 + (vllmMetricCalls - 1);
      const ttftSum = 0.6 + (vllmMetricCalls - 1) * 0.15;
      const lines = [
        '# HELP vllm:num_requests_running Number of requests currently running.',
        '# TYPE vllm:num_requests_running gauge',
        `vllm:num_requests_running{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} ${running}.0`,
        '# HELP vllm:num_requests_waiting Number of requests waiting.',
        '# TYPE vllm:num_requests_waiting gauge',
        `vllm:num_requests_waiting{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} ${waiting}.0`,
        '# TYPE vllm:generation_tokens_total counter',
        `vllm:generation_tokens_total{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} ${generated}.0`,
        '# TYPE vllm:prompt_tokens_total counter',
        `vllm:prompt_tokens_total{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} ${prompt}.0`,
        '# TYPE vllm:prompt_tokens_cached_total counter',
        `vllm:prompt_tokens_cached_total{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} ${cached}.0`,
        '# TYPE vllm:kv_cache_usage_perc gauge',
        'vllm:kv_cache_usage_perc{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} 0.42',
        '# TYPE vllm:time_to_first_token_seconds histogram',
        `vllm:time_to_first_token_seconds_bucket{engine="0",le="+Inf"} ${ttftCount}.0`,
        `vllm:time_to_first_token_seconds_sum{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} ${ttftSum}`,
        `vllm:time_to_first_token_seconds_count{engine="0",model_name="Qwen/Qwen3-0.6B-Mock"} ${ttftCount}.0`
      ];
      return text(200, lines.join('\n') + '\n');
    }
  }
  if (mode === 'sglang-decode' || mode === 'sglang-prefill') {
    if (path === '/v1/models') return json(200, { object: 'list', data: [{ id: 'Qwen/Qwen3-0.6B-SGLang-Mock', object: 'model', created: 1798231000, owned_by: 'sglang', max_model_len: 8192 }] });
    if (path === '/server_info') return json(200, { model_path: 'Qwen/Qwen3-0.6B-SGLang-Mock', context_length: 8192, version: '0.5.6-mock' });
    if (path === '/v1/loads') {
      sglangLoadCalls++;
      const decode = mode === 'sglang-decode';
      const prefill = 3000 + (decode ? 0 : sglangLoadCalls * 700);
      const generated = 1000 + (decode ? sglangLoadCalls * 250 : 0);
      return json(200, {
        timestamp: '2026-12-26T00:00:00+00:00', version: '0.5.6-mock', accelerator: 'NVIDIA GeForce RTX 3070', num_accelerators: 1, process_start_time: 1798231000,
        loads: [{
          dp_rank: 0, num_running_reqs: 1, num_waiting_reqs: 2, num_used_tokens: 9000, num_total_tokens: 12000, max_total_num_tokens: 24000,
          token_usage: 0.375, gen_throughput: decode ? 222.2 : 0.0, cache_hit_rate: 0.35, total_prefill_uncached_tokens: prefill,
          total_prefill_busy_us: prefill * 2, decode_moments: decode || prefill === 3000 ? [10, 0, 0, 0, 0, generated] : [10, 0, 0, 0, 0, 1000],
          memory: { weight_gb: 1.25, kv_cache_gb: 2.5, graph_gb: 0.1, token_capacity: 24000 }
        }]
      });
    }
  }
  if (mode === 'vllm-owner-conflict') {
    if (path === '/v1/models') return json(200, { object: 'list', data: [{ id: 'some-model', object: 'model', owned_by: 'someone-else', max_model_len: 4096 }] });
    if (path === '/metrics') return text(200, '# TYPE vllm:num_requests_running gauge\nvllm:num_requests_running{engine="0"} 1.0\n# TYPE vllm:generation_tokens_total counter\nvllm:generation_tokens_total{engine="0"} 100.0\n');
  }
  if (mode === 'lmstudio-v1') {
    if (path === '/api/v1/models') return json(200, lmStudioV1);
  }
  if (mode === 'lmstudio-v1-unknown') {
    if (path === '/api/v1/models') return json(200, { models: [{ foo: 'not a known LM Studio shape' }] });
  }
  if (mode === 'lmstudio-v0') {
    if (path === '/api/v0/models') return json(200, lmStudioV0);
  }
  if (mode === 'openai-badshape') {
    if (path === '/v1/models') return json(200, { data: { id: 'data should be an array' } });
  }
  if (mode === 'openai' || mode === 'openai-nokey') {
    if (path === '/v1/models') return json(200, openaiModels);
  }
  return json(404, { error: 'not found in mock', mode });
});
server.listen(port, '127.0.0.1', () => {
  console.log(`mock ${mode} on http://127.0.0.1:${server.address().port}`);
});
