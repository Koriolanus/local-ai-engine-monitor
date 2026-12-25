// Minimal PolyStrata-compatible fake server for headless overlay smoke tests.
// Usage: node tests/mock-server.mjs [port]
// Set MOCK_API_KEY to require Authorization: Bearer <key>.
import http from 'node:http';

const port = Number(process.argv[2] || 18080);
const requiredKey = process.env.MOCK_API_KEY || '';
const GB = 1024 ** 3;

const metrics = {
  engine: {
    model: 'qwen4-35b-a3b-test', version: '0.0.0-mock', context: 500000,
    expert_slots: 2317, expert_cache_mib: 3693, vram_free_mib: 0, reserve_mib: 256, drafting: 'on'
  },
  live: {
    state: 'generating', phase: 'answering', queued: 0,
    tok_s: 93.7, tok_s_mean: 74.9, prefill_tok_s_mean: 91.7,
    prompt_tokens: 2401, reused: 2282, generated: 2234, max_tokens: 16000, elapsed_s: 31.5
  },
  hardware: {
    gpu_util: 91, gpu_temp: 59, gpu_power: 163,
    gpu_mem_used: Math.round(7.1 * GB), gpu_mem_total: Math.round(8.0 * GB),
    cpu: 71, ram_used: Math.round(27.1 * GB), ram_total: Math.round(31.9 * GB)
  },
  totals: {
    requests: 47, output_tokens: 103208, prompt_tokens: 617400,
    drafts_accepted: 61453, drafts_offered: 76516
  },
  history: { tok_s: [40, 55, 70, 80, 93.7, 91, 88, 93.7] },
  requests: [{
    decode_tok_s: 82.2, prompt_tokens: 2401, reused: 2282, output_tokens: 2234,
    duration_s: 31.5, drafts_accepted: 58, drafts_offered: 73
  }]
};

const status = {
  loaded: true, uptime_s: 14 * 3600 + 27 * 60, model: 'qwen4-35b-a3b-test',
  engine: '0.0.0-mock', cache_max_tokens: 500000,
  last_timings: { predicted_per_second: 82.2, prompt_per_second: 43.0 },
  activity: { requests: 47 },
  machine: {
    gpu: { util_pct: 91, temp_c: 59, power_w: 163, used_mib: 7270, total_mib: 8192 },
    ram: { used_gib: 27.1, total_gib: 31.9 }
  }
};

const server = http.createServer((req, res) => {
  const json = (code, body) => {
    res.writeHead(code, { 'Content-Type': 'application/json; charset=utf-8' });
    res.end(JSON.stringify(body));
  };
  if (requiredKey && req.headers.authorization !== `Bearer ${requiredKey}`) {
    res.setHeader('WWW-Authenticate', 'Bearer');
    return json(401, { error: 'unauthorized' });
  }
  if (req.url === '/metrics') return json(200, metrics);
  if (req.url === '/v1/status') return json(200, status);
  return json(404, { error: 'not found' });
});
server.listen(port, '127.0.0.1', () => {
  console.log(`mock PolyStrata on http://127.0.0.1:${port}${requiredKey ? ' (auth required)' : ''}`);
});
