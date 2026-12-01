// atelie-web: Grafana Faro (spec §8.2). beforeSend remove PII antes do envio.
import { initializeFaro, getWebInstrumentations } from '@grafana/faro-web-sdk';
import { TracingInstrumentation } from '@grafana/faro-web-tracing';

const API_BASE_URL = import.meta.env.VITE_API_BASE_URL;
const CPF = /\b\d{3}\.?\d{3}\.?\d{3}-?\d{2}\b/g;
const EMAIL = /[\w.+-]+@[\w-]+\.[\w.-]+/g;
const BEARER = /bearer\s+[A-Za-z0-9\-._~+/]+=*/gi;
const JWT = /eyJ[\w-]+\.[\w-]+\.[\w-]*/g;

const scrub = (s: string) =>
  s.replace(BEARER, 'Bearer [redacted]').replace(JWT, '[jwt]').replace(CPF, '[cpf]').replace(EMAIL, '[email]');

initializeFaro({
  url: import.meta.env.VITE_OBS_FARO_URL, // dev: http://127.0.0.1:12347/collect
  // O faro.receiver do Alloy exige api_key (FARO_API_KEY do .env da stack); sem ela responde 401.
  // Não é segredo forte (vai no bundle do browser): serve só para filtrar ruído.
  apiKey: import.meta.env.VITE_OBS_FARO_API_KEY,
  app: { name: 'atelie-web', version: import.meta.env.VITE_APP_VERSION, environment: import.meta.env.MODE },
  instrumentations: [
    ...getWebInstrumentations(),
    new TracingInstrumentation({
      instrumentationOptions: { propagateTraceHeaderCorsUrls: [new RegExp(API_BASE_URL)] },
    }),
  ],
  beforeSend: (item) => {
    const json = scrub(JSON.stringify(item)).replace(/([?&](token|key|code)=)[^&"]+/gi, '$1[redacted]');
    return JSON.parse(json);
  },
});
