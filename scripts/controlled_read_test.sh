#!/usr/bin/env bash
#
# controlled_read_test.sh - teste controlado e de BAIXO IMPACTO em disco com
# suspected falha mecanica (cliques / loop de recalibracao).
#
# Objetivo: obter o maximo de informacao com o MINIMO de leitura da midia,
# para nao gastar a chance de recuperacao profissional.
#
# O que este script faz (na ordem):
#   1. smartctl -i  -> IDENTIFY (comando de controller, NAO move a cabeca)
#   2. hdparm -I    -> IDENTIFY direto via ATA
#   3. Se o firmware inicializou: leitura minima (1 MB) com ddrescue
#   4. Se a leitura funcionou: le a tabela de particoes da imagem resultante
#
# O que este script NUNCA faz:
#   * NUNCA escreve no disco de origem
#   * NUNCA varre o disco inteiro
#   * NUNCA usa badblocks, fsck, mkfs, hdparm --repair ou qualquer escrita
#   * NUNCA monta o disco de origem
#
# Uso:
#   sudo bash scripts/controlled_read_test.sh --source /dev/sdb --dest-dir /mnt/rec
#
# Exit codes:
#   0 = teste concluido (veja o veredito impresso)
#   1 = erro de execucao
#   2 = uso invalido
#   3 = pre-condicao de seguranca nao atendida

set -euo pipefail

SOURCE=""
DEST_DIR=""
PROBE_MB=1
ASSUME_YES=0
DM_NAME=""
SECTORS=0

usage() {
    cat <<'USAGE'
Teste controlado, somente leitura, para disco com falha mecanica.

  --source <dev>      Disco de origem (somente leitura). Ex.: /dev/sdb
  --dest-dir <dir>    Onde gravar a imagem minima e o log (padrao: ./rec-tests)
  --probe-mb N        Tamanho da leitura minima em MB (padrao: 1)
  --yes               Nao pedir confirmacao
  --help              Esta ajuda

Deixe o disco JA LIGADO antes de executar. Ao final, desligue a energia
imediatamente: cada power-on e um episodio de desgaste.
USAGE
}

fatal() {
    local code="${2:-1}"
    printf '\n[ABORTADO] %s\n' "$1" >&2
    exit "$code"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --source) SOURCE="${2:-}"; shift 2 ;;
        --dest-dir) DEST_DIR="${2:-}"; shift 2 ;;
        --probe-mb) PROBE_MB="${2:-}"; shift 2 ;;
        --yes|-y) ASSUME_YES=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'ERRO: argumento desconhecido: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -n "$SOURCE" ]] || { usage >&2; fatal "--source e obrigatorio" 2; }
[[ "$SOURCE" =~ ^/dev/[a-z0-9]+$ ]] || fatal "origem invalida: $SOURCE" 2
[[ "$PROBE_MB" =~ ^[0-9]+$ ]] || fatal "--probe-mb deve ser numerico" 2
[[ -e "$SOURCE" ]] || fatal "origem inexistente: $SOURCE" 2
[[ -b "$SOURCE" ]] || fatal "origem nao e um dispositivo de bloco: $SOURCE" 2
[[ "$(id -u)" -eq 0 ]] || fatal "execute como root (sudo)" 3

DEST_DIR="${DEST_DIR:-./rec-tests}"
mkdir -p "$DEST_DIR"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT="${DEST_DIR%/}/teste-${STAMP}"
mkdir -p "$OUT"

# --- Travas ----------------------------------------------------------------
MOUNTS="$(findmnt --source "$SOURCE" --noheadings --output TARGET 2>/dev/null || true)"
[[ -z "$MOUNTS" ]] || fatal "a origem esta montada ($MOUNTS). Desmonte antes." 3
ROOT_SRC="$(findmnt --noheadings --output SOURCE / 2>/dev/null | head -n1 || true)"
[[ "$ROOT_SRC" != "$SOURCE"* ]] || fatal "a origem monta a raiz do sistema." 3

printf '\n=== TESTE CONTROLADO (somente leitura) ===\n'
printf 'Origem : %s\n' "$SOURCE"
printf 'Saida  : %s\n' "$OUT"
printf 'Alvo   : ler no maximo %s MB da midia\n' "$PROBE_MB"
printf 'IMPORTANTE: desligue a energia do disco assim que este script terminar.\n'

# --- 1) IDENTIFY (nao move a cabeca) ---------------------------------------
printf '\n--- 1) IDENTIFY (sem seek) ---\n'
if command -v smartctl >/dev/null 2>&1; then
    timeout 30 smartctl -i "$SOURCE" 2>&1 | tee "$OUT/smartctl-identify.txt" || true
else
    printf 'smartctl ausente\n' | tee "$OUT/smartctl-identify.txt"
fi
printf '\n'
if command -v hdparm >/dev/null 2>&1; then
    timeout 30 hdparm -I "$SOURCE" 2>&1 | tee "$OUT/hdparm-identify.txt" || true
else
    printf 'hdparm ausente\n' | tee "$OUT/hdparm-identify.txt"
fi

# --- 2) Veredito do IDENTIFY ------------------------------------------------
CAP_BYTES=""
CAP_LINE="$(grep -i 'User Capacity' "$OUT/smartctl-identify.txt" 2>/dev/null | head -n1 || true)"
if [[ -n "$CAP_LINE" ]]; then
    CAP_BYTES="$(printf '%s' "$CAP_LINE" | grep -oE '[0-9,]+ bytes' | tr -d ', bytes' || true)"
fi

MODEL_SEEN="$(grep -iE 'Model Family|Device Model|Model Number' "$OUT/smartctl-identify.txt" 2>/dev/null | head -n2 | tr -s ' ' || true)"
IDENTIFY_OK=0
if [[ -n "$CAP_BYTES" ]] && [[ "$CAP_BYTES" =~ ^[0-9]+$ ]] && [[ "$CAP_BYTES" -gt 0 ]]; then
    IDENTIFY_OK=1
fi

printf '\n--- 2) Veredito do IDENTIFY ---\n'
printf 'Capacidade reportada: %s\n' "${CAP_BYTES:-<nenhuma>}"
printf 'Modelo: %s\n' "${MODEL_SEEN:-<nenhum>}"

if [[ "$IDENTIFY_OK" -eq 0 ]]; then
    printf '\n============================================================\n'
    printf 'VEREDITO: firmware NAO inicializou.\n'
    printf '\nO disco nao responde ao IDENTIFY (comando de controller, sem\n'
    printf 'mover a cabeca). Nao ha como determinar a capacidade, portanto\n'
    printf 'nao ha como ler a midia de forma enderecavel.\n'
    printf '\nEste disco esta em falha mecanica terminal.\n'
    printf 'Caminhos restantes: laboratorio de recuperacao de dados ou descarte.\n'
    printf '\n=> Desligue a energia do disco agora. Nao religue.\n'
    printf '============================================================\n'
    exit 0
fi

printf '\nIDENTIFY OK: firmware inicializou nesta tentativa.\n'
printf 'Capacidade: %s bytes (%s setores)\n' "$CAP_BYTES" "$(( CAP_BYTES / 512 ))"

# --- 3) Leitura minima ------------------------------------------------------
printf '\n--- 3) Leitura minima (%s MB) ---\n' "$PROBE_MB"
command -v ddrescue >/dev/null 2>&1 || fatal "ddrescue nao instalado (apt install gddrescue)" 1
ddrescue --version 2>&1 | head -1 | grep -qi "gnu ddrescue" \
    || fatal "ddrescue nao e o GNU ddrescue" 1

# O kernel ve 0 setores: expor a capacidade real via device-mapper linear.
CLONE_SOURCE="$SOURCE"
if [[ "$(blockdev --getsize64 "$SOURCE" 2>/dev/null || echo 0)" -le 0 ]]; then
    SECTORS=$(( CAP_BYTES / 512 ))
    DM_NAME="controlled-$(basename "$SOURCE")"
    command -v dmsetup >/dev/null 2>&1 || fatal "dmsetup nao instalado" 1
    dmsetup remove "$DM_NAME" >/dev/null 2>&1 || true
    printf 'Expondo capacidade real via device-mapper: 0 %s linear %s 0\n' "$SECTORS" "$SOURCE"
    dmsetup create "$DM_NAME" --table "0 $SECTORS linear $SOURCE 0" \
        || fatal "falha ao criar o device-mapper linear" 1
    CLONE_SOURCE="/dev/mapper/${DM_NAME}"
    cleanup_dm() { dmsetup remove "$DM_NAME" >/dev/null 2>&1 || true; }
    trap cleanup_dm EXIT
fi

PROBE_SIZE=$(( PROBE_MB * 1024 * 1024 ))
IMG="${OUT%/}/probe${PROBE_MB}MB.img"
MAP="${OUT%/}/probe${PROBE_MB}MB.map"

set +e
timeout 600 ddrescue -f -b 512 -i 0 -s "$PROBE_SIZE" -o 0 \
    --extend-outfile="$PROBE_SIZE" "$CLONE_SOURCE" "$IMG" "$MAP" 2>&1 \
    | tee "$OUT/ddrescue-probe.log"
RC="${PIPESTATUS[0]}"
set -e
printf '\nddrescue terminou com codigo %s\n' "$RC"

# --- 4) Resultado ------------------------------------------------------------
RESCUED="$(grep -E 'rescued:' "$OUT/ddrescue-probe.log" 2>/dev/null | tail -n1 || true)"
BAD="$(grep -E 'bad-sector:' "$OUT/ddrescue-probe.log" 2>/dev/null | tail -n1 || true)"

printf '\n--- 4) Resultado ---\n'
printf '%s\n' "${RESCUED:-resgatado: desconhecido}"
printf '%s\n' "${BAD:-bad-sector: desconhecido}"

if [[ -s "$IMG" ]]; then
    printf '\nTabela de particoes lida da imagem minima:\n'
    parted -s "$IMG" print 2>&1 | tee "$OUT/parted-probe.txt" || true
    printf '\nAssinaturas detectadas:\n'
    wipefs -n "$IMG" 2>&1 | tee "$OUT/wipefs-probe.txt" || true
fi

printf '\n============================================================\n'
if [[ -s "$IMG" ]] && grep -qE 'rescued:.*[1-9]' "$OUT/ddrescue-probe.log" 2>/dev/null; then
    printf 'VEREDITO: a midia LEVE pelo menos parte do conteudo.\n'
    printf '\n proximo passo: identificar a particao NTFS e clonar SO ela:\n'
    printf '  bash scripts/make_partition_clone_args.sh %s\n' "$IMG"
    printf ' e entao clonar com --input-position-bytes/--size-bytes.\n'
    printf '\n=> Desligue a energia e conecte um disco externo (espaco real).\n'
else
    printf 'VEREDITO: a midia NAO devolveu dados.\n'
    printf '\nO firmware inicializou, mas a superficie nao entregou um unico\n'
    printf 'setor legivel no inicio do disco. A midia esta comprometida.\n'
    printf 'Caminhos restantes: laboratorio de recuperacao de dados ou descarte.\n'
    printf '\n=> Desligue a energia do disco agora. Nao religue.\n'
fi
printf '============================================================\n'
printf '\nEvidencias em: %s\n' "$OUT"
