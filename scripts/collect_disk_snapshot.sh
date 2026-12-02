#!/usr/bin/env bash
#
# collect_disk_snapshot.sh
#
# Coleta de evidencias SOMENTE LEITURA sobre um dispositivo de bloco.
# Nenhum comando deste script escreve no dispositivo, monta, testa ou repara.
#
# Uso:
#   bash scripts/collect_disk_snapshot.sh --device /dev/sdb
#   bash scripts/collect_disk_snapshot.sh --device /dev/nvme0n1 --output /var/tmp/snaps
#
# Saida:
#   snapshots/<dev>-<timestamp>/*.txt  +  summary.txt
#
# Exit codes:
#   0 = coleta concluida
#   1 = erro de uso ou pre-condicao nao atendida
#   2 = dispositivo invalido

set -euo pipefail

DEVICE=""
OUTPUT_ROOT="${SNAPSHOT_DIR:-./snapshots}"
ALLOW_MOUNTED=0
TIMEOUT_SECONDS="${SNAPSHOT_TIMEOUT:-30}"
KERNEL_LOG_LINES="${SNAPSHOT_LOG_LINES:-300}"

usage() {
    cat <<'USAGE'
Coleta de diagnostico somente leitura de um dispositivo de bloco.

  --device <dev>    Dispositivo alvo (ex.: /dev/sdb, /dev/nvme0n1, /dev/mmcblk0)
  --output <dir>    Directorio base das evidencias (padrao: ./snapshots)
  --allow-mounted   Nao abortar se o dispositivo/particao estiver montada
  --timeout <seg>   Timeout por comando (padrao: 30)
  --help            Esta ajuda

O script NUNCA escreve no dispositivo. Ele recusa dispositivos montados,
a raiz do sistema e dispositivos que nao sejam de bloco.
USAGE
}

die() {
    local code="${2:-1}"
    printf 'ERRO: %s\n' "$1" >&2
    exit "$code"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --device|-d)
            [[ $# -ge 2 ]] || die "--device exige um valor"
            DEVICE="$2"
            shift 2
            ;;
        --output|-o)
            [[ $# -ge 2 ]] || die "--output exige um valor"
            OUTPUT_ROOT="$2"
            shift 2
            ;;
        --allow-mounted)
            ALLOW_MOUNTED=1
            shift
            ;;
        --timeout)
            [[ $# -ge 2 ]] || die "--timeout exige um valor"
            TIMEOUT_SECONDS="$2"
            shift 2
            ;;
        --help|-h)
            usage
            exit 0
            ;;
        *)
            printf 'ERRO: argumento desconhecido: %s\n' "$1" >&2
            usage >&2
            exit 2
            ;;
    esac
done

[[ -n "$DEVICE" ]] || { usage >&2; die "--device e obrigatorio" 1; }
[[ "$DEVICE" =~ ^/dev/(sd[a-z]|hd[a-z]|vd[a-z]+|nvme[0-9]+n[0-9]+|mmcblk[0-9]+|xvd[a-z]|md[0-9]+)$ ]] \
    || die "dispositivo fora do padrao esperado: $DEVICE" 2
[[ -b "$DEVICE" ]] || die "nao e um dispositivo de bloco: $DEVICE" 2
[[ "$TIMEOUT_SECONDS" =~ ^[0-9]+$ ]] || die "--timeout deve ser numerico" 1

SUDO=""
if [[ "$(id -u)" -ne 0 ]]; then
    if command -v sudo >/dev/null 2>&1; then
        SUDO="sudo -n"
    else
        die "execute como root ou instale sudo para coletar SMART e logs"
    fi
fi

DEV_NAME="$(basename "$DEVICE")"
STAMP="$(date +%Y%m%d-%H%M%S)"
OUT_DIR="${OUTPUT_ROOT%/}/${DEV_NAME}-${STAMP}"
mkdir -p "$OUT_DIR"

# --- Pre-condicoes de seguranca -------------------------------------------
MOUNTS="$(findmnt --source "$DEVICE" --noheadings --output TARGET 2>/dev/null || true)"
if [[ -n "$MOUNTS" && "$ALLOW_MOUNTED" -eq 0 ]]; then
    printf 'Dispositivo montado em:\n%s\n' "$MOUNTS" >&2
    die "use --allow-mounted para coletar mesmo assim (a coleta continua read-only)"
fi

ROOT_SRC="$(findmnt --noheadings --output SOURCE / 2>/dev/null | head -n1 || true)"
if [[ -n "$ROOT_SRC" && "$ROOT_SRC" == "$DEVICE"* ]]; then
    die "recusando coletar no dispositivo que monta a raiz ($ROOT_SRC)"
fi

capture() {
    local file="$1"
    shift
    {
        printf '# comando: %s\n' "$*"
        printf '# data: %s\n\n' "$(date -Is)"
    } > "$file"
    set +e
    if [[ -n "$SUDO" ]]; then
        timeout "$TIMEOUT_SECONDS" $SUDO "$@" >> "$file" 2>&1
    else
        timeout "$TIMEOUT_SECONDS" "$@" >> "$file" 2>&1
    fi
    local rc=$?
    set -e
    printf '\n[exit=%s]\n' "$rc" >> "$file"
}

capture_sh() {
    local file="$1"
    local cmd="$2"
    {
        printf '# shell: %s\n' "$cmd"
        printf '# data: %s\n\n' "$(date -Is)"
    } > "$file"
    set +e
    if [[ -n "$SUDO" ]]; then
        timeout "$TIMEOUT_SECONDS" $SUDO bash -c "$cmd" >> "$file" 2>&1
    else
        timeout "$TIMEOUT_SECONDS" bash -c "$cmd" >> "$file" 2>&1
    fi
    local rc=$?
    set -e
    printf '\n[exit=%s]\n' "$rc" >> "$file"
}

printf 'Coletando evidencias somente leitura de %s\n' "$DEVICE"
printf 'Destino: %s\n\n' "$OUT_DIR"

# --- 1. Identificacao e topologia -----------------------------------------
capture "$OUT_DIR/00-identidade.txt" lsblk -O "$DEVICE"
capture "$OUT_DIR/01-lsblk-resumo.txt" lsblk -o NAME,MODEL,SERIAL,SIZE,ROTA,TRAN,PHY-SEC,LOG-SEC,FSTYPE,MOUNTPOINTS
capture "$OUT_DIR/02-udev.txt" udevadm info --query=property --name="$DEVICE"
capture "$OUT_DIR/03-by-id.txt" ls -l /dev/disk/by-id

# --- 2. Geometria ----------------------------------------------------------
capture_sh "$OUT_DIR/04-geometria.txt" "
    echo \"tamanho_bytes=\$(blockdev --getsize64 $DEVICE 2>/dev/null)\"
    echo \"setor_logico=\$(blockdev --getss $DEVICE 2>/dev/null)\"
    echo \"setor_fisico=\$(blockdev --getpbsz $DEVICE 2>/dev/null)\"
    echo \"somente_leitura=\$(blockdev --getro $DEVICE 2>/dev/null)\"
    for f in rotational scheduler nr_requests max_sectors_kb logical_block_size physical_block_size minimum_io_size optimal_io_size; do
        [ -r /sys/block/${DEV_NAME}/queue/\$f ] && echo \"queue.\$f=\$(cat /sys/block/${DEV_NAME}/queue/\$f)\"
    done
"

# --- 3. Estrutura logica (leitura pura) ------------------------------------
capture "$OUT_DIR/05-wipefs-n.txt" wipefs -n "$DEVICE"
capture "$OUT_DIR/06-parted-print.txt" parted -s "$DEVICE" print
capture "$OUT_DIR/07-sfdisk-dump.txt" sfdisk -d "$DEVICE"
capture "$OUT_DIR/08-blkid.txt" blkid
capture "$OUT_DIR/09-findmnt.txt" findmnt
capture "$OUT_DIR/10-usage.txt" fuser -vm "$DEVICE"

# --- 4. SMART / NVMe -------------------------------------------------------
if command -v smartctl >/dev/null 2>&1; then
    capture "$OUT_DIR/11-smart-x.txt" smartctl -x "$DEVICE"
    capture "$OUT_DIR/12-smart-a.txt" smartctl -a "$DEVICE"
else
    printf 'smartctl ausente: telemetria SMART nao coletada\n' > "$OUT_DIR/11-smart-x.txt"
fi

# hdparm -I (identificacao ATA) e -N (HPA/DCO): leitura pura, essenciais para
# investigar capacidade reportada incorreta (ex.: disco aparece com 7 TB).
if command -v hdparm >/dev/null 2>&1; then
    capture "$OUT_DIR/11b-hdparm-identify.txt" hdparm -I "$DEVICE"
    capture "$OUT_DIR/11c-hdparm-hpa.txt" hdparm -N "$DEVICE"
else
    printf 'hdparm ausente: verificacao de HPA nao realizada\n' > "$OUT_DIR/11c-hdparm-hpa.txt"
fi

if [[ "$DEVICE" == /dev/nvme* ]] && command -v nvme >/dev/null 2>&1; then
    capture "$OUT_DIR/13-nvme-smart.txt" nvme smart-log "$DEVICE"
    capture "$OUT_DIR/14-nvme-error.txt" nvme error-log "$DEVICE"
    capture "$OUT_DIR/15-nvme-id-ctrl.txt" nvme id-ctrl "$DEVICE"
fi

# --- 5. Logs do kernel -----------------------------------------------------
capture_sh "$OUT_DIR/16-kernel-recent.txt" "dmesg -T | tail -n ${KERNEL_LOG_LINES}"
capture_sh "$OUT_DIR/17-kernel-errors.txt" \
    "journalctl -k -b --no-pager 2>/dev/null | grep -iE 'ata|sd[a-z]|nvme|scsi|usb|mmc|i/o error|blk_update|reset|uncorrect|medium error|uas|md' | tail -n ${KERNEL_LOG_LINES}"
capture_sh "$OUT_DIR/18-kernel-24h.txt" \
    "journalctl -k --since '-24h' --no-pager 2>/dev/null | grep -icE 'i/o error|blk_update_request|medium error|reset link|UNC'"

# --- 6. Arrays -------------------------------------------------------------
if [[ -r /proc/mdstat ]]; then
    capture "$OUT_DIR/19-mdstat.txt" cat /proc/mdstat
fi

# --- 7. Resumo -------------------------------------------------------------
{
    printf '# Resumo da coleta\n'
    printf '# dispositivo: %s\n' "$DEVICE"
    printf '# data: %s\n' "$(date -Is)"
    printf '# host: %s\n' "$(uname -srm)"
    printf '# arquivos: %s\n\n' "$OUT_DIR"
    printf '## Identificacao\n'
    lsblk -o NAME,MODEL,SERIAL,SIZE,ROTA,TRAN,PHY-SEC,LOG-SEC,FSTYPE,MOUNTPOINTS "$DEVICE" 2>/dev/null || true
    printf '\n## Geometria\n'
    printf 'setor_logico=%s setor_fisico=%s bytes=%s ro=%s\n' \
        "$(blockdev --getss "$DEVICE" 2>/dev/null || echo n/d)" \
        "$(blockdev --getpbsz "$DEVICE" 2>/dev/null || echo n/d)" \
        "$(blockdev --getsize64 "$DEVICE" 2>/dev/null || echo n/d)" \
        "$(blockdev --getro "$DEVICE" 2>/dev/null || echo n/d)"
    printf '\n## Particoes visiveis\n'
    lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS "$DEVICE" 2>/dev/null || true
    printf '\n## SMART (resumo de atributos, se disponivel)\n'
    if command -v smartctl >/dev/null 2>&1; then
        smartctl -A "$DEVICE" 2>/dev/null | sed -n '1,40p' || true
    else
        printf 'smartctl ausente\n'
    fi
    printf '\n## Erros de I/O no kernel (ultimas 24h)\n'
    journalctl -k --since '-24h' --no-pager 2>/dev/null \
        | grep -icE 'i/o error|blk_update_request|medium error|reset link|UNC' || printf '0\n'
} > "$OUT_DIR/summary.txt"

printf '\nColeta concluida.\n'
printf 'Resumo: %s/summary.txt\n' "$OUT_DIR"
printf 'Revise o conteudo antes de compartilhar: pode conter serial, label e nomes de arquivo.\n'
