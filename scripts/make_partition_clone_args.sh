#!/usr/bin/env bash
#
# make_partition_clone_args.sh - gera os argumentos do ddrescue para clonar
# apenas UMA particao, a partir da tabela de particoes de uma imagem-probe.
#
# Por que -i/-s e nao --domain-mapfile:
#   --domain-mapfile exige um arquivo no formato de MAPFILE do ddrescue
#   (linha de status + lista de blocos marcados como 'finished'), que nao e
#   trivial de gerar a mao. As opcoes -i (input-position), -s (size),
#   -o (output-position) e --extend-outfile fazem o mesmo trabalho de forma
#   nativa e sao o metodo recomendado pelo manual do ddrescue.
#
# Uso:
#   bash scripts/make_partition_clone_args.sh <imagem> [numero-da-particao]
#
#   Sem numero: lista todas as particoes com os argumentos de cada uma.
#   Com numero: imprime somente os argumentos da particao escolhida.
#
# Exemplo:
#   bash scripts/make_partition_clone_args.sh /mnt/rec/sdb-probe64MB-*.img 1
#   # -> --input-position-bytes 1048576 --size-bytes 499000000000 \
#   #      --extend-outfile-bytes 499000000000

set -euo pipefail

IMAGE="${1:-}"
WANTED_PART="${2:-}"

if [[ -z "$IMAGE" ]]; then
    printf 'uso: %s <imagem> [particao]\n' "$0" >&2
    exit 2
fi
[[ -f "$IMAGE" ]] || { printf 'ERRO: imagem nao encontrada: %s\n' "$IMAGE" >&2; exit 1; }
command -v parted >/dev/null 2>&1 || { printf 'ERRO: parted nao instalado\n' >&2; exit 1; }

RAW="$(parted -s -m "$IMAGE" unit s print 2>/dev/null || true)"
if [[ -z "$RAW" ]]; then
    printf 'ERRO: nao foi possivel ler a tabela de particoes de %s\n' "$IMAGE" >&2
    printf 'Se a probe nao tiver 64 MB, o MBR/GPT pode estar fora da imagem.\n' >&2
    printf 'Tente uma probe maior (ex.: --probe-mb 256) ou use testdisk na imagem.\n' >&2
    exit 1
fi

PART_INDEX=0
FOUND=0
while IFS= read -r line; do
    line="${line%;}"
    # Formato machine do parted: num:start:end:size:name:flags:fs
    [[ "$line" =~ ^[0-9]+: ]] || continue
    IFS=':' read -r pnum pstart pend psize pname pflags pfstype <<< "$line"
    [[ -n "$pstart" && -n "$pend" ]] || continue

    # Remove o sufixo de unidade ('s' para setores, 'B' para bytes).
    START_S="${pstart%s}"; START_S="${START_S%B}"
    END_S="${pend%s}"; END_S="${END_S%B}"
    [[ "$START_S" =~ ^[0-9]+$ && "$END_S" =~ ^[0-9]+$ ]] || continue

    PART_INDEX=$(( PART_INDEX + 1 ))
    FOUND=1
    FSTYPE="$pfstype"

    START_B=$(( START_S * 512 ))
    LEN_S=$(( END_S - START_S + 1 ))
    SIZE_B=$(( LEN_S * 512 ))

    if [[ -z "$WANTED_PART" ]]; then
        printf '# particao %s: setores %s-%s | offset %s bytes | tamanho %s bytes (%.2f GB) | fs=%s\n' \
            "$PART_INDEX" "$START_S" "$END_S" "$START_B" "$SIZE_B" \
            "$(awk "BEGIN{printf \"%.2f\", ${SIZE_B}/1000000000}")" \
            "${FSTYPE:-desconhecido}" >&2
        printf '#   --input-position-bytes %s --size-bytes %s --extend-outfile-bytes %s\n\n' \
            "$START_B" "$SIZE_B" "$SIZE_B" >&2
    fi

    if [[ -z "$WANTED_PART" || "$PART_INDEX" == "$WANTED_PART" ]]; then
        printf -- '--input-position-bytes %s --size-bytes %s --extend-outfile-bytes %s\n' \
            "$START_B" "$SIZE_B" "$SIZE_B"
    fi
done <<< "$RAW"

if [[ "$FOUND" -eq 0 ]]; then
    printf '# Nenhuma particao reconhecida em %s\n' "$IMAGE" >&2
    printf '# Causas provaveis: MBR no LBA 0 inacessivel, GPT sem header, ou imagem pequena demais.\n' >&2
    printf '# Tente uma probe maior (ex.: --probe-mb 256) ou use testdisk na imagem.\n' >&2
    exit 1
fi
