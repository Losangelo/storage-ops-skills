#!/usr/bin/env bash
#
# clone_disk_image.sh - clonagem forense de um disco para imagem, com travas.
#
# Regras inviolaveis implementadas:
#   * NUNCA escreve no disco de origem
#   * NUNCA aceita origem e destino no mesmo disco fisico
#   * NUNCA aceita destino com espaco insuficiente
#   * NUNCA aceita destino que seja a origem
#   * NUNCA usa 'ddrescue -w' (fill mode / escrita direta no destino)
#   * Recusa rodar em disco montado ou que contenha a raiz do sistema
#   * Exige GNU ddrescue (o 'ddrescue' do macOS e outro programa)
#
# Uso tipico:
#   sudo bash scripts/clone_disk_image.sh \
#       --source /dev/sdb --dest-dir /mnt/rec --tag sdb
#
# Disco que reporta 0 setores (falha de Read Capacity):
#   sudo bash scripts/clone_disk_image.sh --source /dev/sdb --dest-dir /mnt/rec \
#       --tag sdb --use-dm --source-size-bytes 500107862016 --probe-mb 64
#
# Somente uma particao (usa -i / -s / --extend-outfile):
#   sudo bash scripts/clone_disk_image.sh --source /dev/sdb --dest-dir /mnt/rec \
#       --tag sdb-part1 --use-dm --source-size-bytes 500107862016 \
#       --input-position-bytes 1048576 --size-bytes 499000000000
#
# Exit codes:
#   0 = clonagem concluida
#   1 = erro de execucao
#   2 = uso invalido
#   3 = pre-condicao de seguranca nao atendida

set -euo pipefail

SOURCE=""
DEST_DIR=""
TAG=""
SOURCE_SIZE_BYTES=""
USE_DM=0
ASSUME_YES=0
DO_ANALYZE=0
DO_HASH=0
MAX_PASSES=3
PROBE_MB=""
INPUT_POSITION_BYTES=0
SIZE_BYTES=""
EXTEND_OUTFILE_BYTES=""
SECTOR_SIZE=512

DM_NAME=""
SECTORS=0

usage() {
    cat <<'USAGE'
Clonagem forense de disco para imagem, com travas de seguranca.

  --source <dev>            Disco de origem (somente leitura). Ex.: /dev/sdb
  --dest-dir <dir>          Diretorio montado onde a imagem sera escrita
  --tag <nome>              Prefixo dos arquivos (padrao: nome do dispositivo)
  --source-size-bytes N     Capacidade real da origem, quando o kernel reporta 0
  --use-dm                  Cria device-mapper linear para expor a capacidade real
  --passes N                Numero de passadas do ddrescue (1-3, padrao 3)
  --probe-mb N              Clona SO os primeiros N MB (recuperar tabela de particao)
  --input-position-bytes N  Inicio do dominio na origem (ddrescue -i)
  --size-bytes N            Tamanho do dominio na origem (ddrescue -s)
  --extend-outfile-bytes N  Tamanho final da imagem (ddrescue --extend-outfile)
  --sector-size N           Tamanho do setor logico da origem (padrao 512)
  --analyze                 Ao final, anexa a imagem em loop somente leitura
  --hash                    Ao final, gera sha256 da imagem (lento em discos grandes)
  --yes                     Nao pedir confirmacao interativa
  --help                    Esta ajuda

Fluxo para recuperar apenas as pastas de usuario:
  1) Probe barato (64 MB) para recuperar a tabela de particoes
     sudo bash scripts/clone_disk_image.sh --source /dev/sdb --dest-dir /mnt/rec \
         --tag sdb --use-dm --source-size-bytes 500107862016 --probe-mb 64
  2) Descobrir o inicio/tamanho da particao de dados
     bash scripts/make_partition_clone_args.sh /mnt/rec/sdb-probe64MB-*.img 1
  3) Clonar so a particao, com os argumentos gerados no passo 2
USAGE
}

fatal() {
    local code="${2:-1}"
    printf '\n[ABORTADO] %s\n' "$1" >&2
    exit "$code"
}

confirm() {
    [[ "$ASSUME_YES" -eq 1 ]] && return 0
    printf '\n%s\n' "$1"
    printf 'Confirme digitando SIM: '
    local answer
    read -r answer
    [[ "$answer" == "SIM" ]] || fatal "confirmacao negada"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --source) SOURCE="${2:-}"; shift 2 ;;
        --dest-dir) DEST_DIR="${2:-}"; shift 2 ;;
        --tag) TAG="${2:-}"; shift 2 ;;
        --source-size-bytes) SOURCE_SIZE_BYTES="${2:-}"; shift 2 ;;
        --use-dm) USE_DM=1; shift ;;
        --passes) MAX_PASSES="${2:-}"; shift 2 ;;
        --probe-mb) PROBE_MB="${2:-}"; shift 2 ;;
        --input-position-bytes) INPUT_POSITION_BYTES="${2:-}"; shift 2 ;;
        --size-bytes) SIZE_BYTES="${2:-}"; shift 2 ;;
        --extend-outfile-bytes) EXTEND_OUTFILE_BYTES="${2:-}"; shift 2 ;;
        --sector-size) SECTOR_SIZE="${2:-}"; shift 2 ;;
        --analyze) DO_ANALYZE=1; shift ;;
        --hash) DO_HASH=1; shift ;;
        --yes|-y) ASSUME_YES=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'ERRO: argumento desconhecido: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ -n "$SOURCE" ]] || { usage >&2; fatal "--source e obrigatorio" 2; }
[[ -n "$DEST_DIR" ]] || { usage >&2; fatal "--dest-dir e obrigatorio" 2; }
[[ "$SOURCE" =~ ^/dev/[a-z0-9]+$ ]] || fatal "origem invalida: $SOURCE" 2
[[ "$MAX_PASSES" =~ ^[1-3]$ ]] || fatal "--passes deve ser 1, 2 ou 3" 2
[[ -z "$PROBE_MB" || "$PROBE_MB" =~ ^[0-9]+$ ]] || fatal "--probe-mb deve ser numerico" 2
[[ "$INPUT_POSITION_BYTES" =~ ^[0-9]+$ ]] || fatal "--input-position-bytes deve ser numerico" 2
[[ -z "$SIZE_BYTES" || "$SIZE_BYTES" =~ ^[0-9]+$ ]] || fatal "--size-bytes deve ser numerico" 2
[[ -z "$EXTEND_OUTFILE_BYTES" || "$EXTEND_OUTFILE_BYTES" =~ ^[0-9]+$ ]] \
    || fatal "--extend-outfile-bytes deve ser numerico" 2
[[ "$SECTOR_SIZE" =~ ^[0-9]+$ ]] || fatal "--sector-size deve ser numerico" 2
[[ -e "$SOURCE" ]] || fatal "origem inexistente: $SOURCE" 2
[[ -b "$SOURCE" ]] || fatal "origem nao e um dispositivo de bloco: $SOURCE" 2
if [[ ! -d "$DEST_DIR" ]]; then
    printf 'Destino inexistente; criando %s\n' "$DEST_DIR"
    mkdir -p "$DEST_DIR" || fatal "nao foi possivel criar o destino: $DEST_DIR" 3
fi

[[ "$(id -u)" -eq 0 ]] || fatal "execute como root (sudo): leitura de disco e device-mapper exigem privilegio" 3

# --- GNU ddrescue ----------------------------------------------------------
if ! command -v ddrescue >/dev/null 2>&1; then
    fatal "ddrescue nao instalado. No Ubuntu/Debian: sudo apt install gddrescue" 1
fi
if ! ddrescue --version 2>&1 | head -1 | grep -qi "gnu ddrescue"; then
    fatal "este nao e o GNU ddrescue. No Ubuntu/Debian instale o pacote 'gddrescue'" 1
fi

TAG="${TAG:-$(basename "$SOURCE")}"
STAMP="$(date +%Y%m%d-%H%M%S)"
PROBE_SUFFIX=""
if [[ -n "$PROBE_MB" ]]; then
    PROBE_SUFFIX="-probe${PROBE_MB}MB"
fi
IMG="${DEST_DIR%/}/${TAG}${PROBE_SUFFIX}-${STAMP}.img"
MAP="${DEST_DIR%/}/${TAG}${PROBE_SUFFIX}-${STAMP}.map"
LOG="${DEST_DIR%/}/${TAG}${PROBE_SUFFIX}-${STAMP}.log"

# --- Origem: nao pode estar montada nem conter a raiz ----------------------
MOUNTS="$(findmnt --source "$SOURCE" --noheadings --output TARGET 2>/dev/null || true)"
[[ -z "$MOUNTS" ]] || fatal "a origem esta montada ($MOUNTS). Desmonte antes: umount $MOUNTS" 3

ROOT_SRC="$(findmnt --noheadings --output SOURCE / 2>/dev/null | head -n1 || true)"
[[ "$ROOT_SRC" != "$SOURCE"* ]] || fatal "a origem monta a raiz do sistema. Abortado" 3

SRC_PARENT_NAME="$(lsblk -no PKNAME "$SOURCE" 2>/dev/null | head -n1 || true)"
SRC_PARENT="/dev/${SRC_PARENT_NAME:-$(basename "$SOURCE")}"
SRC_SERIAL="$(lsblk -dno SERIAL "$SRC_PARENT" 2>/dev/null | tr -d '[:space:]' || true)"

# --- Destino: precisa estar montado, ser outro disco e ter espaco -----------
DEST_MNT="$(findmnt -no TARGET --target "$DEST_DIR" 2>/dev/null | head -n1 || true)"
[[ -n "$DEST_MNT" ]] || fatal "o destino nao esta em um sistema de arquivos montado: $DEST_DIR" 3

DEST_BACKING="$(findmnt -no SOURCE --target "$DEST_DIR" 2>/dev/null | head -n1 || true)"
DEST_PARENT_NAME="$(lsblk -no PKNAME "$DEST_BACKING" 2>/dev/null | head -n1 || true)"
DEST_PARENT="/dev/${DEST_PARENT_NAME:-$(basename "$DEST_BACKING")}"
DEST_SERIAL="$(lsblk -dno SERIAL "$DEST_PARENT" 2>/dev/null | tr -d '[:space:]' || true)"

if [[ "$SRC_PARENT" == "$DEST_PARENT" ]]; then
    fatal "origem e destino sao o mesmo disco fisico ($SRC_PARENT). A imagem sobrescreveria a origem" 3
fi
if [[ -n "$SRC_SERIAL" && -n "$DEST_SERIAL" && "$SRC_SERIAL" == "$DEST_SERIAL" ]]; then
    fatal "origem e destino tem o mesmo serial ($SRC_SERIAL). Sao o mesmo dispositivo" 3
fi
if [[ "$(stat -c %t:%T "$SOURCE")" == "$(stat -c %t:%T "$DEST_BACKING" 2>/dev/null || echo x)" ]]; then
    fatal "origem e destino apontam para o mesmo device node. Abortado" 3
fi

AVAIL_BYTES="$(df -B1 --output=avail "$DEST_DIR" 2>/dev/null | tail -n1 | tr -d '[:space:]')"

# --- Dominio da clonagem ---------------------------------------------------
if [[ -n "$PROBE_MB" ]]; then
    SIZE_BYTES=$(( PROBE_MB * 1024 * 1024 ))
    INPUT_POSITION_BYTES=0
fi

# --- Resolucao da capacidade real da origem --------------------------------
DEVICE_BYTES="$(blockdev --getsize64 "$SOURCE" 2>/dev/null || echo 0)"
if [[ "$DEVICE_BYTES" =~ ^[0-9]+$ && "$DEVICE_BYTES" -gt 0 ]]; then
    RESOLVED_BYTES="$DEVICE_BYTES"
    SIZE_SOURCE="blockdev"
elif [[ -n "$SOURCE_SIZE_BYTES" ]]; then
    RESOLVED_BYTES="$SOURCE_SIZE_BYTES"
    SIZE_SOURCE="parametro --source-size-bytes"
else
    SMART_CAP="$(smartctl -i "$SOURCE" 2>/dev/null | grep -i 'User Capacity' | grep -oE '[0-9,]+ bytes' | tr -d ', bytes' || true)"
    if [[ -n "$SMART_CAP" ]]; then
        RESOLVED_BYTES="$SMART_CAP"
        SIZE_SOURCE="smartctl -i"
    else
        RESOLVED_BYTES=0
        SIZE_SOURCE="indisponivel"
    fi
fi

if [[ "$RESOLVED_BYTES" -le 0 ]]; then
    fatal "nao foi possivel determinar a capacidade da origem (Read Capacity falha).
  O ddrescue le o tamanho do device via stat(): um disco que reporta 0 setores
  seria clonado como arquivo vazio.
  Informe a capacidade real com --source-size-bytes e use --use-dm para expor
  a capacidade correta atraves de um device-mapper linear.
  ST500LM002/ST500LM030 = 976773168 setores = 500107862016 bytes" 3
fi

# Dominio completo = do inicio ate o fim do disco.
DOMAIN_START="$INPUT_POSITION_BYTES"
DOMAIN_END="$RESOLVED_BYTES"
if [[ -n "$SIZE_BYTES" ]]; then
    DOMAIN_END=$(( INPUT_POSITION_BYTES + SIZE_BYTES ))
    [[ "$DOMAIN_END" -le "$RESOLVED_BYTES" ]] || fatal "o dominio solicitado ultrapassa a capacidade da origem" 3
fi

NEEDED_BYTES=$(( DOMAIN_END - DOMAIN_START ))
[[ "$AVAIL_BYTES" -ge "$NEEDED_BYTES" ]] || fatal "espaco insuficiente no destino.
  necessario: ${NEEDED_BYTES} bytes
  disponivel: ${AVAIL_BYTES} bytes
  Destino resolvido para: ${DEST_MNT} (${DEST_BACKING})
  Dica: monte um disco externo e use --dest-dir /mnt/<ponto-de-montagem>" 3

# A imagem sai com o mesmo tamanho do dominio, para poder ser montada direto.
if [[ -z "$EXTEND_OUTFILE_BYTES" ]]; then
    EXTEND_OUTFILE_BYTES="$NEEDED_BYTES"
fi

# --- Device-mapper para discos que reportam 0 setores ----------------------
CLONE_SOURCE="$SOURCE"
if [[ "$USE_DM" -eq 1 ]]; then
    SECTORS=$(( RESOLVED_BYTES / SECTOR_SIZE ))
    DM_NAME="${TAG}-clone"
    command -v dmsetup >/dev/null 2>&1 || fatal "dmsetup nao instalado (pacote dmsetup)" 1
    dmsetup remove "$DM_NAME" >/dev/null 2>&1 || true
    printf 'Criando device-mapper linear %s: 0 %s linear %s 0\n' "$DM_NAME" "$SECTORS" "$SOURCE"
    dmsetup create "$DM_NAME" --table "0 $SECTORS linear $SOURCE 0" \
        || fatal "falha ao criar o device-mapper linear" 1
    CLONE_SOURCE="/dev/mapper/${DM_NAME}"
    cleanup_dm() {
        dmsetup remove "$DM_NAME" >/dev/null 2>&1 || true
    }
    trap cleanup_dm EXIT
fi

# --- Plano ------------------------------------------------------------------
printf '\n=== PLANO DE CLONAGEM ===\n'
printf 'Origem (somente leitura) : %s\n' "$CLONE_SOURCE"
[[ "$USE_DM" -eq 1 ]] && printf '  (device-mapper linear sobre %s, capacidade real exposta)\n' "$SOURCE"
printf 'Disco fisico de origem   : %s  serial: %s\n' "$SRC_PARENT" "${SRC_SERIAL:-desconhecido}"
printf 'Capacidade da origem     : %s bytes (via %s)\n' "$RESOLVED_BYTES" "$SIZE_SOURCE"
printf 'Dominio                  : offset %s bytes, tamanho %s bytes\n' "$DOMAIN_START" "$NEEDED_BYTES"
printf 'Destino da imagem        : %s\n' "$IMG"
printf 'Mapfile                  : %s\n' "$MAP"
printf 'Log                      : %s\n' "$LOG"
printf 'Filesystem de destino    : %s (em %s)\n' "$DEST_BACKING" "$DEST_MNT"
printf 'Espaco disponivel        : %s bytes\n' "$AVAIL_BYTES"
printf 'Passadas                 : %s\n' "$MAX_PASSES"
printf '\nATENCAO: a origem NAO sera modificada. Sera apenas lida.\n'
printf 'ATENCAO: se a origem falhar no LBA 0, a imagem tera esse bloco como ruim.\n'

confirm "Autoriza a clonagem da origem $SOURCE para $IMG?"

# --- Execucao ---------------------------------------------------------------
run_pass() {
    local label="$1"; shift
    printf '\n--- %s ---\n' "$label"
    printf 'comando: ddrescue %s\n' "$*"
    set +e
    ddrescue "$@" 2>&1 | tee -a "$LOG"
    local rc="${PIPESTATUS[0]}"
    set -e
    if [[ "$rc" -ne 0 ]]; then
        printf '[AVISO] a passada %s terminou com codigo %s. Revise o log.\n' "$label" "$rc"
        return 1
    fi
    return 0
}

: > "$LOG"
printf '# clone %s -> %s\n# inicio: %s\n' "$CLONE_SOURCE" "$IMG" "$(date -Is)" >> "$LOG"

# -b e o tamanho do SETOR LOGICO da origem (512 em discos 512e/4Kn com LBA 512).
# -i/-s delimitam o dominio; -o 0 grava o dominio no inicio da imagem, para que
# a imagem possa ser montada diretamente como sistema de arquivos.
COMMON_ARGS=(
    -f
    -b "$SECTOR_SIZE"
    -i "$DOMAIN_START"
    -s "$NEEDED_BYTES"
    -o 0
    --extend-outfile="$EXTEND_OUTFILE_BYTES"
)

run_pass "Passada 1 - copia das areas boas (pula setores ruins)" \
    "${COMMON_ARGS[@]}" "$CLONE_SOURCE" "$IMG" "$MAP" || true

if [[ "$MAX_PASSES" -ge 2 ]]; then
    run_pass "Passada 2 - I/O direto, 3 retentativas por bloco" \
        -d -f -b "$SECTOR_SIZE" -i "$DOMAIN_START" -s "$NEEDED_BYTES" -o 0 \
        --extend-outfile="$EXTEND_OUTFILE_BYTES" \
        "$CLONE_SOURCE" "$IMG" "$MAP" || true
fi

if [[ "$MAX_PASSES" -ge 3 ]]; then
    run_pass "Passada 3 - granularidade de 1 setor nas areas teimosas" \
        -d -f -b "$SECTOR_SIZE" -c 1 -r 1 -i "$DOMAIN_START" -s "$NEEDED_BYTES" -o 0 \
        --extend-outfile="$EXTEND_OUTFILE_BYTES" \
        "$CLONE_SOURCE" "$IMG" "$MAP" || true
fi

# --- Relatorio --------------------------------------------------------------
printf '\n=== RESULTADO ===\n'
ls -lh "$IMG" 2>/dev/null || true
printf '\nProgresso e areas com erro:\n'
ddrescuelog -t "$MAP" 2>/dev/null | tail -n 30 || true

if [[ "$DO_HASH" -eq 1 ]]; then
    printf '\nGerando sha256 (pode demorar em imagens grandes)...\n'
    sha256sum "$IMG" | tee "${IMG}.sha256"
fi

if [[ "$DO_ANALYZE" -eq 1 ]]; then
    printf '\nAnexando a imagem em loop somente leitura...\n'
    LOOP="$(losetup --find --show --read-only --partscan "$IMG" || true)"
    if [[ -n "$LOOP" ]]; then
        printf 'loop: %s\n' "$LOOP"
        wipefs -n "$LOOP" 2>/dev/null || true
        parted -s "$LOOP" print 2>/dev/null || true
        blkid "$LOOP" 2>/dev/null || true
        printf '\nDesmonte com: sudo losetup -d %s\n' "$LOOP"
    else
        printf '[AVISO] nao foi possivel anexar a imagem em loop.\n'
    fi
fi

printf '\nConcluido. Artefatos em %s\n' "$DEST_DIR"
printf 'NUNCA execute fsck/mkfs/parted sobre a origem. Qualquer reparo e feito na imagem.\n'
