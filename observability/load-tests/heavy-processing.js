// Teste de carga do processamento assíncrono (spec §8.5). k6 1.0, módulo ES.
// Dry-run: sem K6_TARGET_URL, bate no health do Grafana só para validar a infra.
import http from 'k6/http';
import { check, sleep } from 'k6';
import { randomBytes } from 'k6/crypto';

const TARGET = __ENV.K6_TARGET_URL || 'http://grafana:3000/api/health';
const METHOD = (__ENV.K6_METHOD || 'GET').toUpperCase();
const SCENARIO = __ENV.SCENARIO || 'smoke';
const DURATION = __ENV.DURATION || '2m';
const RATE = parseInt(__ENV.RATE || '10', 10);
const TESTID = __ENV.TESTID;
// Espelham load-tests/ACCEPTANCE.md; defaults são SUGESTÃO até o critério ser aprovado.
const ACCEPT_P95_MS = __ENV.ACCEPT_P95_MS || '500';
const ACCEPT_ERROR_RATE = __ENV.ACCEPT_ERROR_RATE || '0.01';

if (!TESTID) {
  throw new Error('TESTID é obrigatório (ex.: -e TESTID=load-1inst-20260101-1200)');
}

// Corpo lido uma vez no init (open só funciona nesta fase).
const BODY = __ENV.K6_BODY_FILE ? open(__ENV.K6_BODY_FILE) : null;

const scenarios = {
  smoke: {
    executor: 'constant-vus',
    vus: 1,
    duration: '30s',
  },
  load: {
    executor: 'ramping-arrival-rate',
    startRate: 1,
    timeUnit: '1s',
    preAllocatedVUs: Math.max(10, RATE * 2),
    maxVUs: Math.max(50, RATE * 10),
    stages: [
      { target: RATE, duration: '30s' },
      { target: RATE, duration: DURATION },
      { target: 0, duration: '10s' },
    ],
  },
  stress: {
    executor: 'ramping-arrival-rate',
    startRate: RATE,
    timeUnit: '1s',
    preAllocatedVUs: Math.max(20, RATE * 4),
    maxVUs: Math.max(100, RATE * 20),
    // Degraus acima de RATE para achar o ponto de saturação.
    stages: [
      { target: RATE, duration: '1m' },
      { target: RATE * 2, duration: '1m' },
      { target: RATE * 4, duration: '1m' },
      { target: RATE * 8, duration: '1m' },
      { target: 0, duration: '30s' },
    ],
  },
};

if (!scenarios[SCENARIO]) {
  throw new Error(`SCENARIO inválido: ${SCENARIO} (smoke|load|stress)`);
}

export const options = {
  scenarios: { [SCENARIO]: scenarios[SCENARIO] },
  tags: { testid: TESTID, scenario: SCENARIO },
  thresholds: {
    http_req_failed: [`rate<${ACCEPT_ERROR_RATE}`],
    http_req_duration: [`p(95)<${ACCEPT_P95_MS}`],
  },
};

// traceparent W3C aleatório por requisição, para correlacionar com traces do backend.
function traceparent() {
  const traceId = Array.from(new Uint8Array(randomBytes(16)))
    .map((b) => b.toString(16).padStart(2, '0')).join('');
  const spanId = Array.from(new Uint8Array(randomBytes(8)))
    .map((b) => b.toString(16).padStart(2, '0')).join('');
  return `00-${traceId}-${spanId}-01`;
}

export default function () {
  const headers = { traceparent: traceparent() };
  if (BODY) headers['Content-Type'] = 'application/json';
  // Token nunca é logado; só vai no header.
  if (__ENV.K6_AUTH_TOKEN) headers.Authorization = `Bearer ${__ENV.K6_AUTH_TOKEN}`;

  const res = http.request(METHOD, TARGET, METHOD === 'GET' ? null : BODY, { headers });
  check(res, {
    'status 2xx/202': (r) => r.status >= 200 && r.status < 300,
  });
  // smoke usa VU em laço (constant-vus): sem pausa vira martelada de milhares de req/s.
  // Os cenários de arrival-rate controlam a taxa pelo executor e não precisam de sleep.
  if (SCENARIO === 'smoke') sleep(1);
}

// Grava o resumo em /scripts/results/<testid>.json. O diretório é montado :ro no
// dry-run; para gravar, monte load-tests/results com rw. Falhas de escrita não derrubam o teste.
export function handleSummary(data) {
  const json = JSON.stringify(data, null, 2);
  return {
    stdout: `\nResumo k6 testid=${TESTID} cenário=${SCENARIO}\n` +
      `  p95=${(data.metrics.http_req_duration?.values['p(95)'] ?? NaN).toFixed(1)}ms ` +
      `erro=${((data.metrics.http_req_failed?.values.rate ?? NaN) * 100).toFixed(2)}% ` +
      `vazão=${(data.metrics.http_reqs?.values.rate ?? NaN).toFixed(1)} req/s\n`,
    [`/scripts/results/${TESTID}.json`]: json,
  };
}
