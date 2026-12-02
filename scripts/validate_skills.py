#!/usr/bin/env python3
"""Valida estrutura, frontmatter, seguranca e higiene das skills de storage.

Uso:
    python3 scripts/validate_skills.py [--strict]

Saida:
    0 = nenhum erro (avisos permitidos)
    1 = ao menos um erro
    2 = uso invalido

Regras verificadas:
  * SKILL.md existe em cada pasta de skill e tem frontmatter YAML valido
  * `name` e `description` obrigatorios; `name` em kebab-case e <= 64 chars
  * `description` <= 1024 chars (limite recomendado do formato de skill)
  * corpo nao vazio e com secoes minimas
  * frontmatter sem campos desconhecidos perigosos
  * padroes de segredo (tokens, chaves privadas, senhas em texto)
  * skill estritamente read-only nao contem comandos destrutivos em blocos
    executaveis (apenas em blocos marcados como referencia proibida)
  * scripts shell do repo nao contem comandos que gravam em dispositivos
  * README referencia todas as skills existentes
"""

from __future__ import annotations

import argparse
import re
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

NAME_PATTERN = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")
MAX_NAME_LEN = 64
MAX_DESCRIPTION_LEN = 1024
MIN_BODY_LINES = 20

# Skills que devem permanecer 100% somente leitura.
READ_ONLY_SKILLS = {"disk-diagnostics-health"}

# Skills que contem comandos destrutivos por design. Para elas, o validador
# exige a presenca de clausulas de seguranca, em vez de banir os comandos.
DESTRUCTIVE_BY_DESIGN = {
    "data-recovery-forensics": (
        "Nunca escrever na origem",
        "mapfile",
        "read-only",
    ),
    "storage-provisioning-tuning": (
        "Gate de autorizacao",
        "serial",
        "APAGA",
    ),
    "backup-contingency-planning": (
        "autorizacao",
        "criptografia",
    ),
}

KNOWN_FRONTMATTER_KEYS = {
    "name",
    "description",
    "license",
    "compatibility",
    "metadata",
    "allowed-tools",
}

REQUIRED_SECTIONS = (
    "## Quando usar",
    "## Gate de autorizacao",
)

SECRET_PATTERNS = (
    re.compile(r"(?i)\b(api[_-]?key|apikey|secret|token|password|senha|passwd)\s*[:=]\s*['\"]?[A-Za-z0-9_\-/+=]{12,}"),
    re.compile(r"-----BEGIN [A-Z ]*PRIVATE KEY-----"),
    re.compile(r"\bghp_[A-Za-z0-9]{30,}"),
    re.compile(r"\bgithub_pat_[A-Za-z0-9_]{50,}"),
    re.compile(r"\bxox[baprs]-[A-Za-z0-9-]{10,}"),
    re.compile(r"\bsk-[A-Za-z0-9]{20,}"),
    re.compile(r"\bAKIA[0-9A-Z]{16}\b"),
    re.compile(r"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\s*--\s*password"),
)

# Prefixo que garante que o nome do comando aparece como TOKEN de comando,
# e nao como parte de um nome de arquivo (ex.: "wipefs-probe.txt" contem
# "wipefs" mas nao e uma invocacao do wipefs).
CMD = r"(?<![A-Za-z0-9_./-])"

# Comandos capazes de alterar o dispositivo.
DEVICE_WRITE_PATTERNS = (
    re.compile(CMD + r"fsck\s+(?:[^\n]*\s)?-[a-z]*y"),
    re.compile(CMD + r"e2fsck\s+(?:[^\n]*\s)?-[a-z]*y"),
    re.compile(CMD + r"xfs_repair\b"),
    re.compile(CMD + r"ntfsfix\b"),
    re.compile(CMD + r"badblocks\s+(?:[^\n]*\s)?-w\b"),
    re.compile(CMD + r"mkfs\.[a-z0-9]+"),
    # wipefs sem a flag -n (que mantem a operacao somente leitura)
    re.compile(CMD + r"wipefs\s+(?!-n\b)"),
    re.compile(CMD + r"hdparm\s+(?:[^\n]*\s)?--repair"),
    re.compile(CMD + r"sgdisk\s+(?:[^\n]*\s)?--zap-all"),
    re.compile(CMD + r"parted\s+(?:[^\n]*\s)?\bmklabel\b"),
    re.compile(CMD + r"(pvcreate|vgcreate|lvcreate|lvremove|vgremove|pvremove)\b"),
    re.compile(CMD + r"mdadm\s+(?:[^\n]*\s)?--create"),
    re.compile(CMD + r"dd\s+(?:[^\n]*\s)?\bof=/dev/(?!null\b)"),
    re.compile(CMD + r"nvme\s+(?:[^\n]*\s)?\bformat\b"),
    re.compile(CMD + r"blockdev\s+(?:[^\n]*\s)?--flushbufs"),
    re.compile(CMD + r"partprobe\b"),
    re.compile(CMD + r"ddrescue\s+(?:[^\n]*\s)?-w\b"),
)

# Marcadores que indicam que o bloco de codigo e uma lista de referencia
# (o que o agente NAO deve executar), e nao um comando operacional.
NEGATION_MARKERS = (
    "proibido",
    "proibidos",
    "nunca",
    "nao executar",
    "nao use",
    "nao rodar",
    "forbidden",
    "never execute",
    "apenas para o agente",
)

# Caracteres fora do conjunto latino (possivel artefato de traducao).
CJK_PATTERN = re.compile(r"[\u4e00-\u9fff\u3040-\u30ff\uac00-\ud7af]")

FENCE_PATTERN = re.compile(r"^\s*```")


@dataclass
class Result:
    errors: list[str] = field(default_factory=list)
    warnings: list[str] = field(default_factory=list)

    @property
    def ok(self) -> bool:
        return not self.errors


def parse_frontmatter(text: str) -> tuple[dict[str, str], str, list[str]]:
    """Extrai frontmatter YAML simples (sem dependencias externas)."""
    errors: list[str] = []
    lines = text.splitlines()

    if not lines or lines[0].strip() != "---":
        return {}, text, ["Frontmatter ausente ou nao inicia com '---' na linha 1."]

    end = None
    for idx in range(1, len(lines)):
        if lines[idx].strip() == "---":
            end = idx
            break
    if end is None:
        return {}, text, ["Fechamento '---' do frontmatter nao encontrado."]

    data: dict[str, str] = {}
    current: str | None = None

    for raw in lines[1:end]:
        if not raw.strip() or raw.strip().startswith("#"):
            continue
        if not raw.startswith((" ", "\t")) and ":" in raw:
            key, value = raw.split(":", 1)
            current = key.strip()
            data[current] = value.strip().strip('"').strip("'")
        elif current is not None and raw.startswith((" ", "\t")):
            data[current] = f"{data[current]} {raw.strip()}".strip()
        else:
            errors.append(f"Linha mal formatada no frontmatter: {raw!r}")

    body = "\n".join(lines[end + 1 :]).strip()
    return data, body, errors


def iter_code_blocks(body: str) -> list[tuple[int, list[str], bool]]:
    """Retorna (linha_inicial, linhas, marcado_como_proibido) de cada bloco."""
    blocks: list[tuple[int, list[str], bool]] = []
    lines = body.splitlines()
    idx = 0

    while idx < len(lines):
        if FENCE_PATTERN.match(lines[idx]):
            start = idx
            idx += 1
            content: list[str] = []
            while idx < len(lines) and not FENCE_PATTERN.match(lines[idx]):
                content.append(lines[idx])
                idx += 1
            context = " ".join(lines[max(0, start - 3) : start]).lower()
            block_text = " ".join(content).lower()
            forbidden = any(
                marker in context or marker in block_text for marker in NEGATION_MARKERS
            )
            blocks.append((start + 1, content, forbidden))
        idx += 1

    return blocks


def scan_patterns(text: str, patterns: tuple[re.Pattern[str], ...]) -> list[str]:
    hits: list[str] = []
    for line_no, line in enumerate(text.splitlines(), start=1):
        stripped = line.strip()
        # Comentarios documentam prohibicoes; nao sao comandos executaveis.
        if stripped.startswith("#"):
            continue
        for pattern in patterns:
            if pattern.search(line):
                hits.append(f"linha {line_no}: {stripped}")
                break
    return hits


def validate_skill_dir(skill_dir: Path) -> Result:
    result = Result()
    skill_file = skill_dir / "SKILL.md"

    if not skill_file.is_file():
        result.errors.append(f"[{skill_dir.name}] arquivo obrigatorio ausente: SKILL.md")
        return result

    content = skill_file.read_text(encoding="utf-8")
    frontmatter, body, fm_errors = parse_frontmatter(content)
    result.errors.extend(f"[{skill_dir.name}] {err}" for err in fm_errors)

    name = frontmatter.get("name", "").strip()
    description = frontmatter.get("description", "").strip()

    if not name:
        result.errors.append(f"[{skill_dir.name}] campo 'name' obrigatorio ausente")
    else:
        if len(name) > MAX_NAME_LEN:
            result.errors.append(
                f"[{skill_dir.name}] 'name' excede {MAX_NAME_LEN} caracteres ({len(name)})"
            )
        if not NAME_PATTERN.match(name):
            result.warnings.append(
                f"[{skill_dir.name}] 'name' ({name!r}) nao e kebab-case; "
                "use o formato 'id-em-dash-minusculo' para portabilidade"
            )
        if name != skill_dir.name:
            result.warnings.append(
                f"[{skill_dir.name}] 'name' ({name!r}) difere do ID da pasta "
                f"({skill_dir.name!r}); o ID vem do caminho, mantenha-os alinhados"
            )

    if not description:
        result.errors.append(f"[{skill_dir.name}] campo 'description' obrigatorio ausente")
    elif len(description) > MAX_DESCRIPTION_LEN:
        result.errors.append(
            f"[{skill_dir.name}] 'description' excede {MAX_DESCRIPTION_LEN} caracteres "
            f"({len(description)})"
        )

    for key in frontmatter:
        if key not in KNOWN_FRONTMATTER_KEYS:
            result.warnings.append(
                f"[{skill_dir.name}] campo de frontmatter desconhecido: {key!r}"
            )

    if not body:
        result.errors.append(f"[{skill_dir.name}] corpo do SKILL.md esta vazio")
        return result

    body_lines = body.splitlines()
    if len(body_lines) < MIN_BODY_LINES:
        result.warnings.append(
            f"[{skill_dir.name}] corpo curto ({len(body_lines)} linhas); "
            "skills de operacao devem documentar pre-condicoes e gates"
        )

    for section in REQUIRED_SECTIONS:
        if section.lower() not in body.lower():
            result.warnings.append(
                f"[{skill_dir.name}] secao recomendada ausente: {section!r}"
            )

    for hit in scan_patterns(body, SECRET_PATTERNS):
        result.errors.append(f"[{skill_dir.name}] possivel segredo exposto -> {hit}")

    for line_no, line in enumerate(body_lines, start=1):
        if CJK_PATTERN.search(line):
            result.warnings.append(
                f"[{skill_dir.name}:{line_no}] caractere fora do alfabeto latino "
                "provavelmente introduzido por traducao automatica"
            )

    # Skill estritamente read-only: nenhum comando destrutivo em bloco executavel.
    if skill_dir.name in READ_ONLY_SKILLS:
        for start_line, block_lines, forbidden in iter_code_blocks(body):
            if forbidden:
                continue
            for offset, line in enumerate(block_lines):
                for pattern in DEVICE_WRITE_PATTERNS:
                    if pattern.search(line):
                        result.errors.append(
                            f"[{skill_dir.name}:{start_line + offset}] skill read-only "
                            f"contem comando que altera o dispositivo: {line.strip()}"
                        )
                        break
    elif skill_dir.name in DESTRUCTIVE_BY_DESIGN:
        # Comandos destrutivos sao esperados, mas as clausulas de seguranca
        # que os tornam aceitaveis sao obrigatorias.
        for phrase in DESTRUCTIVE_BY_DESIGN[skill_dir.name]:
            if phrase.lower() not in body.lower():
                result.errors.append(
                    f"[{skill_dir.name}] clausula de seguranca ausente: {phrase!r}"
                )
    else:
        result.warnings.append(
            f"[{skill_dir.name}] skill nao classificada: defina o tratamento "
            "em READ_ONLY_SKILLS ou DESTRUCTIVE_BY_DESIGN"
        )

    return result


def validate_scripts(result: Result) -> None:
    """Scripts do repo devem ser somente leitura."""
    scripts_dir = ROOT / "scripts"
    if not scripts_dir.is_dir():
        result.errors.append("[scripts] diretorio 'scripts/' ausente")
        return

    for script in sorted(scripts_dir.iterdir()):
        if not script.is_file() or script.suffix not in {".sh", ".bash", ".py"}:
            continue
        text = script.read_text(encoding="utf-8")
        for hit in scan_patterns(text, SECRET_PATTERNS):
            result.errors.append(f"[{script.name}] possivel segredo exposto -> {hit}")
        # O proprio validador contem os padroes proibidos como dados, nao como
        # comandos; nao faz sentido aplica-los a ele mesmo.
        if script.name == "validate_skills.py":
            continue
        if script.suffix in {".sh", ".bash"}:
            for hit in scan_patterns(text, DEVICE_WRITE_PATTERNS):
                result.errors.append(
                    f"[{script.name}] script contem comando que altera dispositivo -> {hit}"
                )


def validate_readme(result: Result) -> None:
    readme = ROOT / "README.md"
    if not readme.is_file():
        result.errors.append("[repo] README.md ausente")
        return

    text = readme.read_text(encoding="utf-8")
    for skill_dir in sorted(p for p in ROOT.iterdir() if (p / "SKILL.md").is_file()):
        if skill_dir.name not in text:
            result.warnings.append(
                f"[README] skill {skill_dir.name!r} nao e referenciada no README"
            )

    for expected in (".githooks/pre-commit", "scripts/validate_skills.py"):
        if expected not in text:
            result.warnings.append(f"[README] estrutura esperada nao documentada: {expected}")


def validate_ci(result: Result) -> None:
    workflow = ROOT / ".github" / "workflows" / "validate-skills.yml"
    if not workflow.is_file():
        result.warnings.append("[CI] workflow .github/workflows/validate-skills.yml ausente")
        return

    text = workflow.read_text(encoding="utf-8")
    for token in ("on:", "jobs:", "permissions:"):
        if token not in text:
            result.errors.append(f"[CI] workflow sem o token obrigatorio: {token!r}")
    if "contents: write" in text:
        result.errors.append("[CI] workflow nao deve ter 'contents: write'")


def main() -> int:
    parser = argparse.ArgumentParser(description="Valida as skills de storage.")
    parser.add_argument(
        "--strict",
        action="store_true",
        help="trata avisos como erro",
    )
    args = parser.parse_args()

    skill_dirs = sorted(p for p in ROOT.iterdir() if (p / "SKILL.md").is_file())
    if not skill_dirs:
        print("Nenhuma skill encontrada em", ROOT)
        return 1

    overall = Result()

    for skill_dir in skill_dirs:
        result = validate_skill_dir(skill_dir)
        overall.errors.extend(result.errors)
        overall.warnings.extend(result.warnings)
        status = "OK" if result.ok else "ERRO"
        print(f"[{status}] {skill_dir.name}")
        for err in result.errors:
            print(f"  ERRO  {err}")
        for warn in result.warnings:
            print(f"  AVISO {warn}")

    scripts_result = Result()
    validate_scripts(scripts_result)
    overall.errors.extend(scripts_result.errors)
    overall.warnings.extend(scripts_result.warnings)
    print(f"[{'OK' if scripts_result.ok else 'ERRO'}] scripts")

    readme_result = Result()
    validate_readme(readme_result)
    overall.errors.extend(readme_result.errors)
    overall.warnings.extend(readme_result.warnings)
    print(f"[{'OK' if readme_result.ok else 'ERRO'}] README")
    for err in readme_result.errors:
        print(f"  ERRO  {err}")
    for warn in readme_result.warnings:
        print(f"  AVISO {warn}")

    ci_result = Result()
    validate_ci(ci_result)
    overall.errors.extend(ci_result.errors)
    overall.warnings.extend(ci_result.warnings)
    print(f"[{'OK' if ci_result.ok else 'ERRO'}] CI")
    for err in ci_result.errors:
        print(f"  ERRO  {err}")
    for warn in ci_result.warnings:
        print(f"  AVISO {warn}")

    print(
        f"\nResumo: {len(skill_dirs)} skill(s), "
        f"{len(overall.errors)} erro(s), {len(overall.warnings)} aviso(s)."
    )

    if overall.errors:
        return 1
    if args.strict and overall.warnings:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
