#!/usr/bin/env bash
# Validador estático único do repositório (usado localmente e no CI).
# Nunca sobe a stack: só `docker compose config` e containers descartáveis.
# Uso: scripts/validate.sh [--only <item>] [--quiet]
# Itens: compose otel-collector prometheus loki tempo pyroscope alloy blackbox
#        grafana shellcheck lgpd secrets
# shellcheck disable=SC2329 # funções check_* são chamadas indiretamente via fn_for
set -euo pipefail

# shellcheck source=lib/common.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib/common.sh"

ONLY=""
while [ $# -gt 0 ]; do
  case "$1" in
    --only) ONLY="${2:?--only exige um item}"; shift 2 ;;
    --quiet) QUIET=1; shift ;;
    -h|--help) sed -n '2,6p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "argumento desconhecido: $1" >&2; exit 2 ;;
  esac
done

ROOT="$(repo_root)"
cd "$ROOT"

DOCKER_OK=0
if have_cmd docker && docker info >/dev/null 2>&1; then DOCKER_OK=1; fi

# Imagens vêm do compose (fonte única); sem compose válido, o item correspondente vira SKIP.
# Docker indisponível => SKIP com aviso. Retorna 0 se pode prosseguir.
need_docker() {
  if [ "$DOCKER_OK" -ne 1 ]; then log_skip "$1 (docker indisponível)"; return 1; fi
}

# need_img <item> <serviço>: define IMAGE ou faz SKIP.
need_img() {
  IMAGE="$(img "$2" 2>/dev/null || true)"
  if [ -z "$IMAGE" ]; then log_skip "$1 (imagem de '$2' não encontrada no compose)"; return 1; fi
}

# Arquivos alvo (glob) existem? has_files <glob>...
has_files() { local f; for f in "$@"; do [ -e "$f" ] && return 0; done; return 1; }

# Envs dummy para o collector validar `${env:VAR}` sem segredos reais.
OTEL_ENVS=(-e OBS_ENV=dev -e OTELCOL_MEMORY_LIMIT_MIB=200 -e FARO_API_KEY=change-me
           -e ATELIE_WEB_ORIGIN=http://localhost:5173 -e GRAFANA_ADMIN_PASSWORD=change-me)

# ---------- 1. compose ----------
check_compose() {
  [ -f compose.yaml ] || { log_skip "compose (compose.yaml ausente)"; return; }
  need_docker compose || return 0
  local ok=1 args label
  # label|argumentos de `docker compose`
  local cases=(
    "base|"
    "profile full|--profile full"
    "profile loadtest|--profile loadtest"
    "prod|-f compose.yaml -f compose.prod.yaml"
    "prod-lite|-f compose.yaml -f compose.prod-lite.yaml"
  )
  local c
  for c in "${cases[@]}"; do
    label="${c%%|*}"; args="${c#*|}"
    if [[ "$args" == *compose.prod.yaml* && ! -f compose.prod.yaml ]] ||
       [[ "$args" == *compose.prod-lite.yaml* && ! -f compose.prod-lite.yaml ]]; then
      log_skip "compose [$label] (override ausente)"; continue
    fi
    # Em prod o compose exige GRAFANA_OIDC_CLIENT_SECRET (${VAR:?}); aqui só validamos a sintaxe,
    # então usamos um valor fictício apenas nesses casos.
    local extra_env=(OBS_VALIDATE=1)
    [[ "$args" == *compose.prod* ]] && extra_env=(GRAFANA_OIDC_CLIENT_SECRET=dummy-ci-secret)
    # shellcheck disable=SC2086 # $args é lista de flags separadas por espaço, de propósito
    if out="$(env "${extra_env[@]}" docker compose $args config -q 2>&1)"; then
      log_ok "compose [$label]"
    else
      log_fail "compose [$label]: $out"; ok=0
    fi
  done
  # Portas publicadas sem host_ip, ou em 0.0.0.0, nos perfis base e full.
  local prof bad
  for prof in "" "--profile full"; do
    # shellcheck disable=SC2086
    bad="$(docker compose $prof config --format json 2>/dev/null \
      | jq -r '.services | to_entries[] | .key as $s | (.value.ports // [])[]
               | select((.host_ip // "") == "" or .host_ip == "0.0.0.0" or .host_ip == "::")
               | "\($s):\(.published // "?")->\(.target)"' 2>/dev/null || true)"
    if [ -n "$bad" ]; then
      log_fail "compose portas sem bind restrito [${prof:-base}]: $(echo "$bad" | tr '\n' ' ')"; ok=0
    fi
  done
  [ "$ok" -eq 1 ] && log_ok "compose portas publicadas somente em host_ip restrito"
  return 0
}

# ---------- 2. otel-collector ----------
check_otel() {
  has_files config/otel-collector/*.yaml || { log_skip "otel-collector (sem config/otel-collector/*.yaml)"; return 0; }
  need_docker otel-collector || return 0
  need_img otel-collector otel-collector || return 0
  local f
  for f in config/otel-collector/*.yaml; do
    if out="$(docker run --rm "${OTEL_ENVS[@]}" -v "$ROOT/config/otel-collector:/cfg:ro" "$IMAGE" \
              validate --config="/cfg/$(basename "$f")" 2>&1)"; then
      log_ok "otel-collector $(basename "$f")"
    else
      log_fail "otel-collector $(basename "$f"): $(echo "$out" | tail -5)"
    fi
  done
}

# ---------- 3. prometheus ----------
check_prometheus() {
  need_docker prometheus || return 0
  need_img prometheus prometheus || return 0
  local run=(docker run --rm --entrypoint promtool -v "$ROOT/config/prometheus:/etc/prometheus:ro" -w /etc/prometheus "$IMAGE")
  if [ -f config/prometheus/prometheus.yml ]; then
    if out="$("${run[@]}" check config /etc/prometheus/prometheus.yml 2>&1)"; then
      log_ok "prometheus check config"
    else log_fail "prometheus check config: $(echo "$out" | tail -8)"; fi
  else log_skip "prometheus check config (prometheus.yml ausente)"; fi
  # O glob expande no host: mapeia cada arquivo para o caminho dentro do container.
  local f rule_files=() test_files=()
  for f in config/prometheus/rules/*.yml; do [ -f "$f" ] && rule_files+=("/etc/prometheus/${f#config/prometheus/}"); done
  for f in config/prometheus/tests/*.yml; do [ -f "$f" ] && test_files+=("/etc/prometheus/${f#config/prometheus/}"); done
  if has_files config/prometheus/rules/*.yml; then
    if out="$("${run[@]}" check rules "${rule_files[@]}" 2>&1)"; then
      log_ok "prometheus check rules"
    else log_fail "prometheus check rules: $(echo "$out" | tail -8)"; fi
  else log_skip "prometheus check rules (sem rules/*.yml)"; fi
  if has_files config/prometheus/tests/*.yml; then
    # Os testes referenciam as rules por caminho relativo ao próprio arquivo.
    if out="$("${run[@]}" test rules "${test_files[@]}" 2>&1)"; then
      log_ok "prometheus test rules"
    else log_fail "prometheus test rules: $(echo "$out" | tail -8)"; fi
  else log_skip "prometheus test rules (sem tests/*.yml)"; fi
}

# ---------- 4. loki ----------
check_loki() {
  [ -f config/loki/loki-config.yaml ] || { log_skip "loki (config/loki/loki-config.yaml ausente)"; return 0; }
  need_docker loki || return 0
  need_img loki loki || return 0
  if out="$(docker run --rm "${OTEL_ENVS[@]}" -v "$ROOT/config/loki:/etc/loki:ro" "$IMAGE" \
            -config.file=/etc/loki/loki-config.yaml -config.expand-env=true -verify-config 2>&1)"; then
    log_ok "loki -verify-config"
  else log_fail "loki -verify-config: $(echo "$out" | tail -8)"; fi
}

# smoke_boot <item> <imagem> <dir_config> <montagem_container> <args...>
# Fallback quando não há flag de verificação: sobe o container por 10s na bridge
# padrão, sem portas publicadas, e checa que continua rodando. Não usa
# --network none: o ring do Pyroscope exige uma interface (eth0) com IP.
smoke_boot() {
  local item="$1" image="$2" dir="$3" mnt="$4"; shift 4
  local name="obs-validate-$item-$$" running
  docker run -d --name "$name" -v "$dir:$mnt:ro" "$image" "$@" >/dev/null 2>&1 || {
    log_fail "$item (container não iniciou)"; return 0; }
  sleep 10
  running="$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null || echo false)"
  if [ "$running" = "true" ]; then
    log_ok "$item smoke boot 10s (sem flag de verificação)"
  else
    log_fail "$item smoke boot: container saiu: $(docker logs "$name" 2>&1 | tail -8)"
  fi
  docker rm -f "$name" >/dev/null 2>&1 || true
}

# ---------- 5. tempo ----------
check_tempo() {
  [ -f config/tempo/tempo-config.yaml ] || { log_skip "tempo (config/tempo/tempo-config.yaml ausente)"; return 0; }
  need_docker tempo || return 0
  need_img tempo tempo || return 0
  local mount=(-v "$ROOT/config/tempo:/etc/tempo:ro")
  # Prefere -config.verify se a versão suportar; senão cai no smoke boot.
  help_output=$(docker run --rm "$IMAGE" -help 2>&1 || true)
  if grep -q -- '-config.verify' <<<"$help_output"; then
    if out="$(docker run --rm "${mount[@]}" "$IMAGE" -config.file=/etc/tempo/tempo-config.yaml \
              -config.expand-env=true -config.verify=true 2>&1)"; then
      log_ok "tempo -config.verify"
    else log_fail "tempo -config.verify: $(echo "$out" | tail -8)"; fi
  else
    smoke_boot tempo "$IMAGE" "$ROOT/config/tempo" /etc/tempo -config.file=/etc/tempo/tempo-config.yaml -config.expand-env=true
  fi
}

# ---------- 6. pyroscope ----------
check_pyroscope() {
  [ -f config/pyroscope/pyroscope-config.yaml ] || { log_skip "pyroscope (config/pyroscope/pyroscope-config.yaml ausente)"; return 0; }
  need_docker pyroscope || return 0
  need_img pyroscope pyroscope || return 0
  local help flag=""
  help="$(docker run --rm "$IMAGE" -help 2>&1 || true)"
  if grep -q -- '-config.verify' <<<"$help"; then flag="-config.verify"
  elif grep -q -- '-verify-config' <<<"$help"; then flag="-verify-config"; fi
  if [ -n "$flag" ]; then
    if out="$(docker run --rm -v "$ROOT/config/pyroscope:/etc/pyroscope:ro" "$IMAGE" \
              -config.file=/etc/pyroscope/pyroscope-config.yaml -config.expand-env=true "$flag" 2>&1)"; then
      log_ok "pyroscope $flag"
    else log_fail "pyroscope $flag: $(echo "$out" | tail -8)"; fi
  else
    smoke_boot pyroscope "$IMAGE" "$ROOT/config/pyroscope" /etc/pyroscope -config.file=/etc/pyroscope/pyroscope-config.yaml -config.expand-env=true
  fi
}

# ---------- 7. alloy ----------
check_alloy() {
  [ -f config/alloy/config.alloy ] || { log_skip "alloy (config/alloy/config.alloy ausente)"; return 0; }
  need_docker alloy || return 0
  need_img alloy alloy || return 0
  # `alloy fmt` valida apenas a sintaxe, não a semântica dos componentes.
  if out="$(docker run --rm -v "$ROOT/config/alloy:/etc/alloy:ro" "$IMAGE" fmt /etc/alloy/config.alloy 2>&1 >/dev/null)"; then
    log_ok "alloy fmt"
  else log_fail "alloy fmt: $(echo "$out" | tail -8)"; fi
}

# ---------- 8. blackbox ----------
check_blackbox() {
  has_files config/blackbox/*.yml config/blackbox/*.yaml || { log_skip "blackbox (sem config/blackbox/*.yml)"; return 0; }
  need_docker blackbox || return 0
  need_img blackbox blackbox-exporter || return 0
  local f
  for f in config/blackbox/*.yml config/blackbox/*.yaml; do
    [ -e "$f" ] || continue
    if out="$(docker run --rm -v "$ROOT/config/blackbox:/cfg:ro" "$IMAGE" \
              --config.check --config.file="/cfg/$(basename "$f")" 2>&1)"; then
      log_ok "blackbox --config.check $(basename "$f")"
    else log_fail "blackbox $(basename "$f"): $(echo "$out" | tail -8)"; fi
  done
}

# ---------- 9. grafana ----------
check_grafana() {
  local dash_dir=config/grafana/provisioning/dashboards/json prov=config/grafana/provisioning
  if has_files "$dash_dir"/*.json "$dash_dir"/*/*.json; then
    have_cmd jq || { log_skip "grafana dashboards (jq ausente)"; } 
    if have_cmd jq; then
      local f bad=0 files=()
      while IFS= read -r f; do files+=("$f"); done < <(find "$dash_dir" -name '*.json' | sort)
      for f in "${files[@]}"; do
        if ! jq empty "$f" 2>/dev/null; then log_fail "grafana JSON inválido: $f"; bad=1; continue; fi
        # uid atelie-*, title presente, id nulo/ausente (o Grafana atribui o id).
        if ! jq -e '(.uid // "" | startswith("atelie-")) and ((.title // "") != "")
                    and ((.id // null) == null)' "$f" >/dev/null; then
          log_fail "grafana dashboard fora do contrato (uid atelie-*, title, id null): $f"; bad=1
        fi
      done
      local dups
      dups="$(jq -r '.uid' "${files[@]}" | sort | uniq -d | tr '\n' ' ')"
      if [ -n "$dups" ]; then log_fail "grafana UIDs duplicados: $dups"; bad=1; fi
      [ "$bad" -eq 0 ] && log_ok "grafana dashboards (${#files[@]} JSON válidos, uids únicos)"
    fi
  else log_skip "grafana dashboards (sem JSON em $dash_dir)"; fi

  local ymls=()
  if [ -d "$prov" ]; then while IFS= read -r f; do ymls+=("$f"); done < <(find "$prov" \( -name '*.yml' -o -name '*.yaml' \) | sort); fi
  if [ "${#ymls[@]}" -gt 0 ]; then
    if need_docker "grafana yaml"; then
      if out="$(docker run --rm -v "$ROOT:/w:ro" -w /w mikefarah/yq e 'true' "${ymls[@]}" 2>&1 >/dev/null)"; then
        log_ok "grafana provisioning YAML (${#ymls[@]} arquivos parseáveis)"
      else log_fail "grafana provisioning YAML: $(echo "$out" | tail -5)"; fi
    fi
  else log_skip "grafana provisioning YAML (nenhum arquivo)"; fi
}

# ---------- 10. shellcheck ----------
check_shellcheck() {
  has_files scripts/*.sh scripts/lib/*.sh || { log_skip "shellcheck (sem scripts)"; return 0; }
  need_docker shellcheck || return 0
  # -x segue os `source`; -P define o caminho base dos includes.
  if out="$(docker run --rm -v "$ROOT:/mnt:ro" -w /mnt koalaman/shellcheck:stable -x -P scripts \
            scripts/*.sh scripts/lib/*.sh 2>&1)"; then
    log_ok "shellcheck scripts/"
  else log_fail "shellcheck: $(echo "$out" | head -20)"; fi
}

# Lista de arquivos versionados (ou candidatos a versionar), sem binários/volumáteis.
tracked_files() {
  if git rev-parse --git-dir >/dev/null 2>&1; then
    git ls-files -co --exclude-standard
  else
    find . -type f -not -path './.git/*' | sed 's|^\./||'
  fi | grep -Ev '^(\.claude/|docs/|\.DS_Store$)|/\.DS_Store$|\.(png|jpg|jpeg|gif|ico|woff2?|ttf|pdf)$' || true
}

# ---------- 11. LGPD estático ----------
check_lgpd() {
  local files=() f hits=""
  while IFS= read -r f; do [ -f "$f" ] && files+=("$f"); done < <(tracked_files)
  [ "${#files[@]}" -gt 0 ] || { log_skip "lgpd (sem arquivos)"; return 0; }
  # CPF fora o fictício 123.456.789-09.
  hits+="$(grep -EHn '[0-9]{3}\.[0-9]{3}\.[0-9]{3}-[0-9]{2}' "${files[@]}" 2>/dev/null | grep -v '123\.456\.789-09' | sed 's/^/CPF: /' || true)"$'\n'
  # E-mails fora de @example.com/.org/.net.
  hits+="$(grep -EHno '[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}' "${files[@]}" 2>/dev/null \
           | grep -Ev '@example\.(com|org|net)$' | sed 's/^/EMAIL: /' || true)"$'\n'
  # JWT real (três segmentos base64url começando com eyJ). O fictício usa eyFAKE.
  hits+="$(grep -EHn 'eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]*' "${files[@]}" 2>/dev/null | sed 's/^/JWT: /' || true)"
  hits="$(printf '%s' "$hits" | sed '/^$/d')"
  if [ -n "$hits" ]; then log_fail "lgpd possível PII: $(echo "$hits" | head -10 | tr '\n' ';')"
  else log_ok "lgpd sem CPF/e-mail/JWT reais (${#files[@]} arquivos)"; fi
}

# ---------- 12. segredos ----------
check_secrets() {
  local bad=0
  if git rev-parse --git-dir >/dev/null 2>&1 && git ls-files --error-unmatch .env >/dev/null 2>&1; then
    log_fail "segredos: .env está rastreado pelo git"; bad=1
  fi
  if [ -f .env.example ]; then
    local offenders
    offenders="$(grep -E '^[A-Za-z0-9_]*(SECRET|PASSWORD|TOKEN)[A-Za-z0-9_]*=' .env.example \
                 | awk -F= '{k=$1; v=substr($0, index($0,"=")+1); gsub(/^["'\'']|["'\'']$/, "", v); if (v != "" && v != "change-me") print k}' || true)"
    if [ -n "$offenders" ]; then log_fail "segredos: valores não placeholder em .env.example: $(echo "$offenders" | tr '\n' ' ')"; bad=1; fi
  else
    log_skip "segredos .env.example (arquivo ausente)"
  fi
  [ "$bad" -eq 0 ] && log_ok "segredos (.env não rastreado; placeholders em .env.example)"
  return 0
}

ITEMS=(compose otel-collector prometheus loki tempo pyroscope alloy blackbox grafana shellcheck lgpd secrets)
fn_for() {
  case "$1" in
    compose) echo check_compose ;; otel-collector) echo check_otel ;; prometheus) echo check_prometheus ;;
    loki) echo check_loki ;; tempo) echo check_tempo ;; pyroscope) echo check_pyroscope ;;
    alloy) echo check_alloy ;; blackbox) echo check_blackbox ;; grafana) echo check_grafana ;;
    shellcheck) echo check_shellcheck ;; lgpd) echo check_lgpd ;; secrets) echo check_secrets ;;
    *) return 1 ;;
  esac
}

if [ -n "$ONLY" ]; then
  fn_for "$ONLY" >/dev/null || { echo "item desconhecido: $ONLY (válidos: ${ITEMS[*]})" >&2; exit 2; }
  ITEMS=("$ONLY")
fi
[ "$DOCKER_OK" -eq 1 ] || echo "AVISO: docker indisponível; itens dependentes de imagem serão SKIP" >&2

for item in "${ITEMS[@]}"; do
  log_info "== $item =="
  "$(fn_for "$item")"
done

summary_and_exit
