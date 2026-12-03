#!/usr/bin/env bash
#
# find_copies.sh - busca SOMENTE LEITURA por copias de conteudo em outros
# discos, antes de contratar servico de recuperacao de dados.
#
# Por que existe: quando um disco falha mecanicamente, a primeira pergunta
# antes de gastar dinheiro com laboratorio e "esse dado existe em outro
# lugar?". Esta script responde isso sem tocar (leitura) em nada.
#
# Garantias:
#   * NUNCA escreve em nenhum dispositivo (monta sempre com -o ro)
#   * NUNCA monta o disco falho (--exclude, default /dev/sdb)
#   * NUNCA monta dispositivo com 0 setores (o sintoma de firmware quebrado)
#   * Desmonta apenas o que ele mesmo montou
#   * Nao faz remount de ponto ja montado; apenas leitura
#
# Uso:
#   sudo bash scripts/find_copies.sh --list
#   sudo bash scripts/find_copies.sh --device /dev/sdc3
#   sudo bash scripts/find_copies.sh --device /dev/sdc3 --content \
#        --keywords "INSS,aposentadoria,fulano, silva"
#
# Exit codes:
#   0 = concluida (veja relatorio)
#   1 = erro de execucao
#   2 = uso invalido
#   3 = nenhum dispositivo candidato

set -euo pipefail

DEVICES=()
EXCLUDES=("/dev/sdb")
KEYWORDS=("inss" "aposentadoria" "pension" "beneficio" "peti" "recurso"
          "cnis" "tpa" "calculo" "laudo" "pericia" "vitima" "procura"
          "memoria" "tratador" "justica" "jv" "execucao" "sepses")
MOUNT_ROOT="/mnt/busca-copias"
MAX_DEPTH=8
DO_CONTENT=0
MAX_CONTENT_FILES=2000
MAX_FILE_MB=50
LIST_ONLY=0
ASSUME_YES=0

usage() {
    cat <<'USAGE'
Busca somente-leitura por copias do conteudo em outros discos.

  --device DEV        Dispositivo a vasculhar (repetivel). Ex.: /dev/sdc3
  --exclude DEV       Dispositivo a NEVER tocar (repetivel). Default: /dev/sdb
  --keywords "a,b,c"  Termos a procurar (separados por virgula)
  --content           Tambem procura DENTRO dos arquivos (mais lento)
  --max-content-files N   Limite de arquivos analisados no modo --content (default 2000)
  --max-file-mb N         Ignora arquivos maiores que N MB no modo --content (default 50)
  --max-depth N           Profundidade maxima da busca por nome (default 8)
  --mount-root DIR        Onde montar temporariamente (default /mnt/busca-copias)
  --list                 Apenas lista os candidatos e sai (nao monta nada)
  --yes                  Nao pedir confirmacao
  --help                 Esta ajuda

Dica: comece sempre com --list para ver o que existe, depois aponte os
dispositivos. Use nomes de CLIENTE nos --keywords: acham mais que termos
genericos como "peticao".
USAGE
}

fatal() {
    local code="${2:-1}"
    printf '\n[ERRO] %s\n' "$1" >&2
    exit "$code"
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --device) DEVICES+=("${2:-}"); shift 2 ;;
        --exclude) EXCLUDES+=("${2:-}"); shift 2 ;;
        --keywords)
            IFS=',' read -r -a KEYWORDS <<< "${2:-}"
            shift 2 ;;
        --content) DO_CONTENT=1; shift ;;
        --max-content-files) MAX_CONTENT_FILES="${2:-}"; shift 2 ;;
        --max-file-mb) MAX_FILE_MB="${2:-}"; shift 2 ;;
        --max-depth) MAX_DEPTH="${2:-}"; shift 2 ;;
        --mount-root) MOUNT_ROOT="${2:-}"; shift 2 ;;
        --list) LIST_ONLY=1; shift ;;
        --yes|-y) ASSUME_YES=1; shift ;;
        --help|-h) usage; exit 0 ;;
        *) printf 'ERRO: argumento desconhecido: %s\n' "$1" >&2; usage >&2; exit 2 ;;
    esac
done

[[ "${#KEYWORDS[@]}" -gt 0 ]] || fatal "--keywords nao pode ficar vazio" 2
[[ "$(id -u)" -eq 0 ]] || fatal "execute como root (sudo): a montagem exige privilegio" 3

# --- Helpers ----------------------------------------------------------------

is_excluded() {
    local dev="$1" ex
    for ex in "${EXCLUDES[@]}"; do
        [[ "$dev" == "$ex" ]] && return 0
    done
    return 1
}

# Retorna 1 se o dispositivo nao tem tamanho (firmware quebrado / sem midia).
device_has_media() {
    local dev="$1" size
    size="$(blockdev --getsize64 "$dev" 2>/dev/null || echo 0)"
    [[ "$size" -gt 0 ]]
}

mnt_of() {
    findmnt --source "$1" --noheadings --output TARGET 2>/dev/null | head -n1
}

# Monta somente leitura; ecoa o ponto de montagem. Nao monta se ja estiver montado.
mount_ro() {
    local dev="$1" fstype="$2" target

    if target="$(mnt_of "$dev")" && [[ -n "$target" ]]; then
        printf '%s' "$target"
        return 0
    fi

    mkdir -p "$MOUNT_ROOT"
    target="${MOUNT_ROOT%/}/$(basename "$dev")"

    case "$fstype" in
        ntfs3|ntfs)
            # ntfs3 (kernel) e ntfs-3g (userspace) aceitam -o ro sem replay
            if ! mount -t ntfs3 -o ro "$dev" "$target" 2>/dev/null; then
                command -v ntfs-3g >/dev/null 2>&1 \
                    || fatal "sem suporte NTFS (instale ntfs-3g)" 1
                mount -t ntfs -o ro "$dev" "$target" \
                    || fatal "falha ao montar $dev em somente leitura" 1
            fi
            ;;
        vfat|exfat|msdos)
            mount -t "$fstype" -o ro "$dev" "$target" \
                || fatal "falha ao montar $dev em somente leitura" 1
            ;;
        ext4|ext3|ext2)
            # norecovery: impede replay de journal (que ESCREVE)
            mount -t ext4 -o ro,norecovery "$dev" "$target" \
                || fatal "falha ao montar $dev em somente leitura" 1
            ;;
        xfs)
            mount -t xfs -o ro,norecovery "$dev" "$target" \
                || fatal "falha ao montar $dev em somente leitura" 1
            ;;
        *)
            fatal "tipo de sistema de arquivos nao suportado para leitura segura: $fstype" 1
            ;;
    esac

    printf '%s' "$target"
}

declare -a NAME_FILTER=()
build_name_filter() {
    local kw first=1
    NAME_FILTER=("(")
    for kw in "${KEYWORDS[@]}"; do
        [[ -n "$kw" ]] || continue
        if [[ $first -eq 1 ]]; then first=0; else NAME_FILTER+=("-o"); fi
        NAME_FILTER+=(-iname "*${kw}*")
    done
    NAME_FILTER+=(")")
}

# Extrai texto legivel de um arquivo (best effort).
extract_text() {
    local f="$1" ext
    ext="${f,,}"
    case "$ext" in
        *.pdf)
            command -v pdftotext >/dev/null 2>&1 && { pdftotext -q "$f" - 2>/dev/null; return; }
            ;;
        *.docx|*.odt|*.docm)
            unzip -p "$f" word/document.xml 2>/dev/null \
                | sed -e 's/<[^>]*>/ /g' -e 's/&/\&/g'
            return
            ;;
        *.rtf)
            tr -cd '\11\12\15\40-\176' < "$f" 2>/dev/null
            return
            ;;
        *.txt|*.md|*.csv|*.html|*.htm|*.xml|*.json)
            cat "$f" 2>/dev/null
            return
            ;;
    esac
    # fallback: strings do binario
    strings -n 6 "$f" 2>/dev/null | head -n 400
}

# --- Candidatos -------------------------------------------------------------

declare -a CAND_DEV=() CAND_FS=() CAND_SIZE=()

collect_candidates() {
    if [[ "${#DEVICES[@]}" -gt 0 ]]; then
        local dev fs size
        for dev in "${DEVICES[@]}"; do
            [[ -b "$dev" ]] || { printf 'IGNORADO (nao e bloco): %s\n' "$dev"; continue; }
            if is_excluded "$dev"; then
                printf 'IGNORADO (excluido por --exclude): %s\n' "$dev"
                continue
            fi
            if ! device_has_media "$dev"; then
                printf 'IGNORADO (0 setores - firmware sem midia): %s\n' "$dev"
                continue
            fi
            fs="$(blkid -o value -s TYPE "$dev" 2>/dev/null || true)"
            size="$(blockdev --getsize64 "$dev" 2>/dev/null || echo 0)"
            CAND_DEV+=("$dev"); CAND_FS+=("$fs"); CAND_SIZE+=("$size")
        done
        return
    fi

    # Auto-detecta: particoes com filesystem suportado, nao montadas, com midia
    local name path size fstype mountpoint
    while read -r name path size fstype mountpoint; do
        [[ "$path" == /dev/* ]] || continue
        [[ "$path" =~ ^/dev/(loop|ram|zram|md|dm-) ]] && continue
        [[ -n "$fstype" ]] || continue
        # apenas filesystems que sabemos montar com seguranca read-only
        [[ "$fstype" =~ ^(ntfs3|ntfs|vfat|exfat|msdos|ext4|ext3|ext2|xfs)$ ]] || continue
        is_excluded "$path" && continue
        [[ -n "$mountpoint" ]] && continue
        device_has_media "$path" || continue
        CAND_DEV+=("$path"); CAND_FS+=("$fstype"); CAND_SIZE+=("$size")
    done < <(lsblk -P -o NAME,PATH,SIZE,FSTYPE,MOUNTPOINT 2>/dev/null | tr -d '"')
}

# --- Relatorio --------------------------------------------------------------

printf '\n=== BUSCA DE COPIAS (somente leitura) ===\n'
printf 'Palavras-chave: %s\n' "${KEYWORDS[*]}"
printf 'Conteudo interno: %s\n' "$([[ $DO_CONTENT -eq 1 ]] && echo SIM || echo NAO)"
printf 'Profundidade maxima: %s\n' "$MAX_DEPTH"

collect_candidates

if [[ "${#CAND_DEV[@]}" -eq 0 ]]; then
    printf '\n[AVISO] Nenhum dispositivo candidato encontrado.\n'
    printf 'Se o que voce procura esta em outro PC, conecte o disco/pendrive\n'
    printf 'neste Linux ou rode a mesma script la. Use --device /dev/sdX.\n'
    exit 3
fi

printf '\n--- Candidatos ---\n'
for i in "${!CAND_DEV[@]}"; do
    printf '  %-14s %-8s %10s bytes  %s\n' \
        "${CAND_DEV[$i]}" "${CAND_FS[$i]}" "${CAND_SIZE[$i]}" "$(mnt_of "${CAND_DEV[$i]}" || echo '(nao montado)')"
done

if [[ $LIST_ONLY -eq 1 ]]; then
    printf '\n(--list: nada foi montado)\n'
    exit 0
fi

if [[ $ASSUME_YES -eq 0 ]]; then
    printf '\nOs dispositivos acima serao montados em SOMENTE LEITURA e desmontados ao final.\n'
    printf 'Nenhum comando de escrita sera executado. Continuar? (sim/nao) '
    read -r resp || resp=""
    [[ "${resp,,}" =~ ^(s|sim|y|yes)$ ]] || { printf '\nCancelado.\n'; exit 0; }
fi

MNT_POINTS=()
MOUNTED_BY_US=()
TOTAL_HITS=0

cleanup() {
    local m
    for m in "${MOUNTED_BY_US[@]:-}"; do
        [[ -n "$m" ]] && umount "$m" 2>/dev/null || true
    done
}
trap cleanup EXIT

for i in "${!CAND_DEV[@]}"; do
    dev="${CAND_DEV[$i]}"; fstype="${CAND_FS[$i]}"
    printf '\n--- Vasculhando %s (%s) ---\n' "$dev" "$fstype"

    build_name_filter

    already="$(mnt_of "$dev")"
    if [[ -n "$already" ]]; then
        target="$already"
        printf '(ja montado em %s - apenas leitura)\n' "$target"
    else
        target="$(mount_ro "$dev" "$fstype")"
        MNT_POINTS+=("$target")
        MOUNTED_BY_US+=("$target")
        printf '(montado em %s, somente leitura)\n' "$target"
    fi

    hits=0
    while IFS= read -r line; do
        [[ -n "$line" ]] || continue
        hits=$((hits + 1))
        printf '%s\n' "$line"
    done < <(find "$target" -xdev -maxdepth "$MAX_DEPTH" -type f \
        "${NAME_FILTER[@]}" -printf '%10s  %TY-%Tm-%Td  %p\n' 2>/dev/null | sort -k3 | head -n 2000)

    printf '  >> nomes encontrados: %s\n' "$hits"
    TOTAL_HITS=$((TOTAL_HITS + hits))

    # --- por CONTEUDO ---
    if [[ $DO_CONTENT -eq 1 ]]; then
        scanned=0
        chits=0
        while IFS= read -r f; do
            [[ -n "$f" ]] || continue
            sz="$(stat -c %s "$f" 2>/dev/null || echo 0)"
            (( sz <= MAX_FILE_MB * 1024 * 1024 )) || continue
            scanned=$((scanned + 1))
            (( scanned <= MAX_CONTENT_FILES )) || break
            if extract_text "$f" 2>/dev/null | grep -qiE "$(IFS='|'; echo "${KEYWORDS[*]}")"; then
                chits=$((chits + 1))
                printf 'CONTEUDO: %s\n' "$f"
            fi
        done < <(find "$target" -xdev -maxdepth "$MAX_DEPTH" -type f \
            \( -iname '*.pdf' -o -iname '*.doc' -o -iname '*.docx' -o -iname '*.odt' \
               -o -iname '*.rtf' -o -iname '*.txt' -o -iname '*.xls' -o -iname '*.xlsx' \) \
            -print 2>/dev/null | head -n "$MAX_CONTENT_FILES")

        printf '  >> conteudo: %s arquivo(s) analisado(s), %s com correspondencia\n' "$scanned" "$chits"
        TOTAL_HITS=$((TOTAL_HITS + chits))
    fi
done

printf '\n============================================================\n'
printf 'TOTAL de ocorrencias: %s\n' "$TOTAL_HITS"
printf '\nINTERPRETACAO:\n'
printf '  - 0 ocorrencias  => nao achou copia por estes termos. Tente outros:\n'
printf '    nomes de CLIENTE, numero de processo, nomes de arquivo do projeto.\n'
printf '  - ocorrencias     => copie os arquivos para um destino seguro e\n'
printf '    compare com o que faltava. Copia parcial ja muda o orcamento\n'
printf '    do laboratorio (so o que falta precisa ser recuperado).\n'
printf '\nNada foi alterado: os discos foram desmontados ao fim.\n'
printf '============================================================\n'
