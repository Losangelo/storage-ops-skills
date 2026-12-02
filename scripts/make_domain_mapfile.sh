#!/usr/bin/env bash
#
# make_domain_mapfile.sh - gera um domain mapfile do GNU ddrescue a partir da
# tabela de particoes de uma imagem (tipicamente a imagem-probe de 64 MB).
#
# O objetivo e clonar APENAS a regiao do disco que contem os dados, em vez do
# disco inteiro. O formato do domain mapfile do ddrescue e:
#
#     <setor-inicial> <setor-final>
#
# (um setor = 512 bytes; o final e inclusivo).
#
# Uso:
#   bash scripts/make_domain_mapfile.sh <imagem> [numero-da-particao]
#
#   Sem numero: gera umdominio por particao, com comentarios.
#   Com numero: gera o dominio de UMA particao (util para o --domain-mapfile).
#
# Exemplos:
#   bash scripts/make_domain_mapfile.sh /mnt/rec/sdb-probe64MB-*.img
#   bash scripts/make_domain_mapfile.sh /mnt/rec/sdb-probe64MB-*.img 1 > /mnt/rec/dom.map
#
# Saida: o domain mapfile no stdout (redirecione para um arquivo).

set -euo pipefail

IMAGE="${1:-}"
WANTED_PART="${2:-}"

if [[ -z "$IMAGE" ]]; then
    printf 'uso: %s <imagem> [particao]\n' "$0" >&2
    exit 2
fi
[[ -f "$IMAGE" ]] || { printf 'ERRO: imagem nao encontrada: %s\n' "$IMAGE" >&2; exit 1; }
command -v parted >/dev/null 2>&1 || { printf 'ERRO: parted nao instalado\n' >&2; exit 1; }

# parted em unidades de setor de 512 bytes, com saida legivel por maquina.
RAW="$(parted -s -m "$IMAGE" unit s print 2>/dev/null || true)"
if [[ -z "$RAW" ]]; then
    printf 'ERRO: nao foi possivel ler a tabela de particoes de %s\n' "$IMAGE" >&2
    printf 'Se a probe nao tiver 64 MB, o MBR/GPT pode estar fora da imagem.\n' >&2
    exit 1
fi

printf '# domain mapfile gerado por make_domain_mapfile.sh\n'
printf '# imagem: %s\n' "$IMAGE"
printf '# formato: <setor-inicial> <setor-final> (512 bytes por setor, final inclusivo)\n'

FOUND=0
PART_INDEX=0
while IFS= read -r line; do
    [[ "$line" == Partition:* ]] || continue
    PART_INDEX=$(( PART_INDEX + 1 ))
    # Exemplo: Partition:1:1:2048:488386815:ntfs:;
    START="$(printf '%s' "$line" | cut -d: -f4)"
    END="$(printf '%s' "$line" | cut -d: -f5)"
    FSTYPE="$(printf '%s' "$line" | cut -d: -f6)"
    [[ "$START" =~ ^[0-9]+$ && "$END" =~ ^[0-9]+$ ]] || continue
    FOUND=1

    if [[ -z "$WANTED_PART" ]]; then
        printf '# particao %s: %s setores (%.2f GB), fs=%s\n' \
            "$PART_INDEX" "$START" \
            "$(awk "BEGIN{printf \"%.2f\", (${END}-${START}+1)*512/1000000000}")" \
            "${FSTYPE:-desconhecido}"
    fi
    if [[ -z "$WANTED_PART" || "$PART_INDEX" == "$WANTED_PART" ]]; then
        printf '%s %s\n' "$START" "$END"
    fi
done <<< "$RAW"

if [[ "$FOUND" -eq 0 ]]; then
    printf '# Nenhuma particao reconhecida em %s\n' "$IMAGE" >&2
    printf '# Possiveis causas: MBR no LBA 0 inacessivel, GPT sem header, ou imagem pequena demais.\n' >&2
    printf '# Tente uma probe maior (ex.: --probe-mb 256) ou use testdisk na imagem.\n' >&2
    exit 1
fi
