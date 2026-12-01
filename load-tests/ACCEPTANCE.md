# Critério de aceitação do teste de carga (TEMPLATE)

> Preencher e aprovar ANTES da primeira execução oficial (spec §8.5).
> Valores marcados "SUGESTÃO — revisar" são apenas ponto de partida.

## Hipótese
_A definir._ Ex.: adicionar instâncias do `atelie-worker` reduz o tempo de drenagem da fila de forma aproximadamente proporcional.

## Cenário
- Endpoint: _a definir_ (`K6_TARGET_URL`, `K6_METHOD`, `K6_BODY_FILE`)
- Cenário k6: _smoke | load | stress_; `RATE` e `DURATION`: _a definir_
- Instâncias comparadas: 1 vs N (N = _a definir_)

## Limites
| Métrica | Limite | Observação |
|---|---|---|
| Latência p95 (`ACCEPT_P95_MS`) | 500 ms | SUGESTÃO — revisar |
| Taxa de erro (`ACCEPT_ERROR_RATE`) | < 1% | SUGESTÃO — revisar |
| Vazão mínima | 10 req/s | SUGESTÃO — revisar |
| Tempo máximo de drenagem da fila | 120 s | SUGESTÃO — revisar |
| Ganho esperado N vs 1 instâncias | >= 1,5x na vazão de processamento | SUGESTÃO — revisar |

## Metadados
- Ambiente: _a definir_
- Data de definição: _a definir_
- Responsável: _a definir_

## Registro de execuções
| testid | instâncias | p95 | erro | vazão | drenagem | CPU/mem | aprovado? |
|---|---|---|---|---|---|---|---|
