// Fixture servers for universal overlay tests. No third-party packages, no real engines.
// Usage: node tests/mock-engines.mjs <mode> <port>
import http from 'node:http';

const mode = process.argv[2] || 'openai';
const port = Number(process.argv[3] || 0);
const GB = 1024 ** 3;
let authSeen = false;
let slotsCalls = 0;
let prefillCalls = 0;

const ollamaPs = {
  models: [{
    name: 'qwen3-embedding:0.6b', model: 'qwen3-embedding:0.6b', size: 2370652077, size_vram: 2370652077,
    digest: 'ac6da0dfba84a81fdbfbaf330198c33cd77c4cdfc53e8bc50eb581914a15621d',
    details: { parent_model: '', format: 'gguf', family: 'qwen3', families: ['qwen3'], parameter_size: '595.78M', quantization_level: 'Q8_0' },
    expires_at: '2099-12-25T23:59:00+03:00', context_length: 4096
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
  if (mode === 'hang') { return; }
  if (req.headers.authorization) authSeen = true;
  const json = (code, body) => {
    res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify(body));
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
