#!/usr/bin/env bash
# Funções compartilhadas pelos scripts do repositório. Deve ser *sourced*;
# `set -euo pipefail` fica a cargo dos scripts chamadores.

# Cores apenas se stdout for um terminal (evita lixo em logs de CI).
if [ -t 1 ]; then
  C_RED=$'\033[31m'; C_GRN=$'\033[32m'; C_YLW=$'\033[33m'; C_BLU=$'\033[34m'; C_RST=$'\033[0m'
else
  C_RED=""; C_GRN=""; C_YLW=""; C_BLU=""; C_RST=""
fi

PASS=0
FAIL=0
SKIP=0
QUIET="${QUIET:-0}"
RESULTS=()   # linhas "STATUS|mensagem" para a tabela final

log_info() { [ "$QUIET" = "1" ] || printf '%s[INFO]%s %s\n' "$C_BLU" "$C_RST" "$*"; }
log_ok()   { PASS=$((PASS + 1)); RESULTS+=("PASS|$*"); [ "$QUIET" = "1" ] || printf '%s[ OK ]%s %s\n' "$C_GRN" "$C_RST" "$*"; }
log_fail() { FAIL=$((FAIL + 1)); RESULTS+=("FAIL|$*"); printf '%s[FAIL]%s %s\n' "$C_RED" "$C_RST" "$*" >&2; }
log_skip() { SKIP=$((SKIP + 1)); RESULTS+=("SKIP|$*"); [ "$QUIET" = "1" ] || printf '%s[SKIP]%s %s\n' "$C_YLW" "$C_RST" "$*"; }

# require_cmd <cmd>: aborta o script se o comando não existir.
require_cmd() {
  command -v "$1" >/dev/null 2>&1 || { log_fail "comando obrigatório ausente: $1"; exit 1; }
}

# have_cmd <cmd>: versão sem abortar, para decidir entre rodar e SKIP.
have_cmd() { command -v "$1" >/dev/null 2>&1; }

# repo_root: raiz do repositório (pai de scripts/), independente do cwd.
repo_root() {
  local here
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  (cd "$here/../.." && pwd)
}

# wait_http <url> <timeout_s> [esperado_regex]: espera a URL responder (curl -fsS).
# Se um regex for dado, o corpo da resposta também precisa casar.
wait_http() {
  local url="$1" timeout="${2:-60}" expected="${3:-}" deadline body
  deadline=$((SECONDS + timeout))
  while [ "$SECONDS" -lt "$deadline" ]; do
    if body="$(curl -fsS --max-time 5 "$url" 2>/dev/null)"; then
      if [ -z "$expected" ] || printf '%s' "$body" | grep -Eq "$expected"; then
        return 0
      fi
    fi
    sleep 2
  done
  return 1
}

# img <serviço>: imagem pinada de um serviço, lida do compose (fonte única das versões).
# Usa --profile '*' para enxergar também os serviços com perfil.
img() {
  local root
  root="$(repo_root)"
  docker compose -f "$root/compose.yaml" --profile '*' config --format json 2>/dev/null \
    | jq -er --arg s "$1" '.services[$s].image'
}

# summary_and_exit: tabela final PASS/FAIL/SKIP; exit 1 se houve qualquer FAIL.
summary_and_exit() {
  local line status msg color
  printf '\n%-6s %s\n' "STATUS" "ITEM"
  printf '%-6s %s\n' "------" "----"
  for line in "${RESULTS[@]+"${RESULTS[@]}"}"; do
    status="${line%%|*}"; msg="${line#*|}"
    case "$status" in PASS) color="$C_GRN" ;; FAIL) color="$C_RED" ;; *) color="$C_YLW" ;; esac
    printf '%s%-6s%s %s\n' "$color" "$status" "$C_RST" "$msg"
  done
  printf '\nPASS=%d FAIL=%d SKIP=%d\n' "$PASS" "$FAIL" "$SKIP"
  [ "$FAIL" -eq 0 ] || exit 1
  exit 0
}
