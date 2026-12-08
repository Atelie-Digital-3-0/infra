#!/usr/bin/env bash
# Lint de queries dos dashboards provisionados.
# Com a stack de pé, extrai cada query (PromQL/LogQL/TraceQL) dos JSONs em
# config/grafana/provisioning/dashboards/json, troca macros/variáveis do Grafana
# por valores curinga e valida a sintaxe no backend real (parse), além de barrar
# labels de alta cardinalidade proibidos pelo spec §6.2.
#
# Uso:
#   scripts/lint-dashboards.sh [--file <dashboard.json>]
#   scripts/lint-dashboards.sh --self-test    # testa só as substituições (sem stack)
#
# Variáveis: PROM_URL, LOKI_URL, TEMPO_URL (defaults 127.0.0.1 nas portas de dev).
# Saída: OK / ERRO (mensagem) / SEM DADOS (informativo, vira SKIP). Exit 1 se houver ERRO.
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

PROM_URL="${PROM_URL:-http://127.0.0.1:9090}"
LOKI_URL="${LOKI_URL:-http://127.0.0.1:3100}"
TEMPO_URL="${TEMPO_URL:-http://127.0.0.1:3200}"

# Labels de alta cardinalidade proibidos em métricas (spec §6.2 e §6.3).
FORBIDDEN='user_id|actor_id|keycloak_id|account_id|store_id|product_id|checkout_id|order_id|payment_id|webhook_event_id|cpf|email|ip|job_id|report_id'

# subst_vars: lê a query no stdin e escreve a query com macros/variáveis resolvidas.
# - $__rate_interval/$__interval/$__range -> 5m (e variantes _ms/_s em número)
# - variável em matcher de igualdade vira regex: =  -> =~ ".*"  e  != -> !~ ".*"
#   (igualdade com valor curinga nunca casaria nada útil e mascararia erros de parse)
# - variável restante dentro de aspas -> .*; fora de aspas (ex.: topk($n,...)) -> 1
subst_vars() {
  perl -0777 -pe '
    my $tok = qr/\$\{\w+(?::[^}]*)?\}|\$\w+|\[\[\w+(?::\w+)?\]\]/;
    s/\$\{?__interval_ms\}?/300000/g;
    s/\$\{?__range_s\}?/300/g;
    s/\$\{?__(?:rate_interval|interval|range|auto)\}?/5m/g;
    # matcher de igualdade com variável (inclui prefixo/sufixo literal na string)
    s/(?<![=!~<>])(!?)=(\s*)"([^"]*?(?:$tok)[^"]*)"/
      my ($n,$sp,$v)=($1,$2,$3); $v =~ s{$tok}{.*}g; ($n ? "!~" : "=~") . "$sp\"$v\""/ge;
    # restante: dentro de aspas -> .*, fora -> 1
    s/($tok)/ my $before = substr($_, 0, $-[0]); (($before =~ tr{"}{}) % 2) ? ".*" : "1" /ge;
  '
}

# forbidden_labels <tipo> : lê a query no stdin; imprime labels proibidos achados.
# tipo = prometheus|loki. Em prometheus checa também matchers; em loki só by/without
# (campos de log como order_id podem aparecer em filtros, mas nunca virar dimensão).
forbidden_labels() {
  KIND="$1" FORBIDDEN="$FORBIDDEN" perl -0777 -ne '
    my %f; my $re = $ENV{FORBIDDEN};
    while (/\b(?:by|without)\s*\(([^)]*)\)/g) {
      for my $l (split /\s*,\s*/, $1) { $l =~ s/^\s+|\s+$//g; $f{$l} = 1 if $l =~ /^(?:$re)$/; }
    }
    if ($ENV{KIND} eq "prometheus") {
      while (/\b($re)\s*(?:=~|!~|!=|=)\s*"/g) { $f{$1} = 1; }
    }
    print join(",", sort keys %f);
  '
}

# self_test: confere subst_vars e forbidden_labels com exemplos embutidos.
self_test() {
  local in want got n=0
  # shellcheck disable=SC2016  # $ literal nos exemplos é intencional
  local -a cases=(
    'rate(x{job="$job"}[$__rate_interval])|rate(x{job=~".*"}[5m])'
    'sum by (a) (x{job=~"$service",i!="${instance}"})|sum by (a) (x{job=~".*",i!~".*"})'
    'histogram_quantile(0.95, sum(rate(x[$__interval])) by (le))|histogram_quantile(0.95, sum(rate(x[5m])) by (le))'
    'topk($n, x{a="[[b]]"})|topk(1, x{a=~".*"})'
    'x{a="$__all",b=~"pre_${v:regex}"}|x{a=~".*",b=~"pre_.*"}'
    'increase(x[$__range]) / ($__interval_ms / 1000)|increase(x[5m]) / (300000 / 1000)'
  )
  for c in "${cases[@]}"; do
    in="${c%%|*}"; want="${c#*|}"; n=$((n + 1))
    got="$(printf '%s' "$in" | subst_vars)"
    if [ "$got" = "$want" ]; then log_ok "self-test $n: $in"
    else log_fail "self-test $n: esperado [$want] obtido [$got]"; fi
  done
  # Checagem de labels proibidos: 3 casos (positivo por by, positivo por matcher, negativo).
  got="$(printf '%s' 'sum by (job, order_id) (x)' | forbidden_labels prometheus)"
  if [ "$got" = "order_id" ]; then log_ok "self-test 7: by (order_id) detectado"; else log_fail "self-test 7: obtido [$got]"; fi
  got="$(printf '%s' 'x{checkout_id="a"}' | forbidden_labels prometheus)"
  if [ "$got" = "checkout_id" ]; then log_ok "self-test 8: matcher checkout_id detectado"; else log_fail "self-test 8: obtido [$got]"; fi
  got="$(printf '%s' 'sum by (job, outcome) (x{ip_family="v4"})' | forbidden_labels prometheus)"
  if [ -z "$got" ]; then log_ok "self-test 9: labels permitidos passam"; else log_fail "self-test 9: obtido [$got]"; fi
  summary_and_exit
}

# extract_queries <json>: uma linha por target: dash<TAB>painel<TAB>refId<TAB>tipo<TAB>base64(query)
# tipo vem do datasource.uid do target (ou do painel); sem uid usa o formato do campo.
extract_queries() {
  jq -r '
    (.title // "?") as $d
    | [ .. | objects | select(has("targets") and (.targets | type == "array")) ] | .[]
    | . as $p
    | $p.targets[]
    | ((.datasource.uid // $p.datasource.uid // "") | tostring) as $uid
    | ((.datasource.type // $p.datasource.type // "") | tostring) as $dt
    | (if ($uid == "prometheus" or $dt == "prometheus") then "prometheus"
       elif ($uid == "loki" or $dt == "loki") then "loki"
       elif ($uid == "tempo" or $dt == "tempo") then "tempo"
       elif has("expr") then "prometheus"
       else "" end) as $k
    | (if $k == "tempo" then (.query // "") else (.expr // "") end) as $q
    | select($k != "" and $q != "")
    | [$d, ($p.title // "(sem título)"), (.refId // "?"), $k, ($q | @base64)] | @tsv
  ' "$1"
}

# check_query <tipo> <query>: imprime "OK", "NODATA" ou "ERRO: msg" (sempre exit 0).
check_query() {
  local kind="$1" q="$2" body code now
  now="$(date +%s)"
  case "$kind" in
    prometheus)
      body="$(curl -sS --max-time 20 -G "$PROM_URL/api/v1/query" --data-urlencode "query=$q" 2>&1)" \
        || { echo "ERRO: falha de conexão com $PROM_URL"; return 0; }
      if [ "$(printf '%s' "$body" | jq -r '.status // "?"' 2>/dev/null)" = "success" ]; then
        [ "$(printf '%s' "$body" | jq -r '.data.result | length')" -gt 0 ] && echo OK || echo NODATA
      else
        echo "ERRO: $(printf '%s' "$body" | jq -r '(.errorType // "?") + ": " + (.error // .)' 2>/dev/null | head -c 300)"
      fi ;;
    loki)
      body="$(curl -sS --max-time 20 -w '\n%{http_code}' -G "$LOKI_URL/loki/api/v1/query_range" \
        --data-urlencode "query=$q" --data-urlencode "limit=1" \
        --data-urlencode "start=$(( now - 300 ))000000000" --data-urlencode "end=${now}000000000" 2>&1)" \
        || { echo "ERRO: falha de conexão com $LOKI_URL"; return 0; }
      code="${body##*$'\n'}"; body="${body%$'\n'*}"
      if [ "$code" = "200" ]; then
        [ "$(printf '%s' "$body" | jq -r '.data.result | length' 2>/dev/null || echo 0)" -gt 0 ] && echo OK || echo NODATA
      else
        echo "ERRO: HTTP $code $(printf '%s' "$body" | head -c 300 | tr '\n' ' ')"
      fi ;;
    tempo)
      body="$(curl -sS --max-time 20 -w '\n%{http_code}' -G "$TEMPO_URL/api/search" \
        --data-urlencode "q=$q" --data-urlencode "limit=1" \
        --data-urlencode "start=$((now - 300))" --data-urlencode "end=$now" 2>&1)" \
        || { echo "ERRO: falha de conexão com $TEMPO_URL"; return 0; }
      code="${body##*$'\n'}"; body="${body%$'\n'*}"
      if [ "$code" = "200" ]; then
        [ "$(printf '%s' "$body" | jq -r '.traces | length' 2>/dev/null || echo 0)" -gt 0 ] && echo OK || echo NODATA
      else
        echo "ERRO: HTTP $code $(printf '%s' "$body" | head -c 300 | tr '\n' ' ')"
      fi ;;
  esac
}

lint_file() {
  local f="$1" dash panel ref kind b64 raw q bad res label
  log_info "dashboard: $f"
  if ! jq -e . "$f" >/dev/null 2>&1; then log_fail "$f: JSON inválido"; return 0; fi
  while IFS=$'\t' read -r dash panel ref kind b64; do
    [ -n "$b64" ] || continue
    raw="$(printf '%s' "$b64" | base64 -d)"
    q="$(printf '%s' "$raw" | subst_vars)"
    label="$dash | $panel [$ref] ($kind)"
    if [ "$kind" != "tempo" ]; then
      bad="$(printf '%s' "$q" | forbidden_labels "$kind")"
      if [ -n "$bad" ]; then log_fail "$label — ERRO label proibido (spec §6.2): $bad"; continue; fi
    fi
    res="$(check_query "$kind" "$q")"
    case "$res" in
      OK) log_ok "$label — OK" ;;
      NODATA) log_skip "$label — SEM DADOS" ;;
      *) log_fail "$label — $res" ;;
    esac
  done < <(extract_queries "$f")
}

main() {
  local file="" dir
  while [ $# -gt 0 ]; do
    case "$1" in
      --self-test) self_test ;;
      --file) file="${2:?--file exige um caminho}"; shift ;;
      -h|--help) sed -n '2,13p' "${BASH_SOURCE[0]}"; exit 0 ;;
      *) echo "argumento desconhecido: $1" >&2; exit 2 ;;
    esac
    shift
  done
  require_cmd jq; require_cmd curl; require_cmd perl; require_cmd base64
  dir="$(repo_root)/config/grafana/provisioning/dashboards/json"
  # Pré-checagem: backends precisam estar de pé (readiness), senão tudo viraria ERRO ruidoso.
  wait_http "$PROM_URL/-/ready" 10 || { log_fail "Prometheus indisponível em $PROM_URL (suba a stack)"; summary_and_exit; }
  wait_http "$LOKI_URL/ready" 10 || { log_fail "Loki indisponível em $LOKI_URL (suba a stack)"; summary_and_exit; }
  wait_http "$TEMPO_URL/ready" 10 || { log_fail "Tempo indisponível em $TEMPO_URL (suba a stack)"; summary_and_exit; }
  if [ -n "$file" ]; then
    lint_file "$file"
  else
    local f
    for f in "$dir"/*.json; do lint_file "$f"; done
  fi
  summary_and_exit
}

main "$@"
