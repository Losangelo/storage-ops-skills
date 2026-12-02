#!/usr/bin/env bash
#
# install-hooks.sh - instala o hook pre-commit deste repositorio.
#
# Define core.hooksPath=.githooks, de modo que o git use .githooks/pre-commit
# em vez de .git/hooks/pre-commit. Reversivel com:
#   git config --unset core.hooksPath
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
HOOK="$ROOT/.githooks/pre-commit"

[[ -f "$HOOK" ]] || { printf 'ERRO: hook nao encontrado em %s\n' "$HOOK" >&2; exit 1; }
chmod +x "$HOOK"

cd "$ROOT"

if ! git rev-parse --git-dir >/dev/null 2>&1; then
    printf 'AVISO: %s nao e um repositorio git. Nada foi configurado.\n' "$ROOT"
    printf 'Para iniciar: git init -b main\n'
    exit 0
fi

git config core.hooksPath .githooks
printf 'Hook instalado: core.hooksPath = %s\n' "$(git config core.hooksPath)"
printf 'O validador sera executado em cada commit.\n'
printf 'Para desativar: git config --unset core.hooksPath\n'
