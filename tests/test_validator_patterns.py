"""Testes de regressao do linter de comandos perigosos."""

import importlib.util
import sys
from pathlib import Path

spec = importlib.util.spec_from_file_location(
    "validatorskills", Path(__file__).resolve().parent.parent / "scripts" / "validate_skills.py"
)
mod = importlib.util.module_from_spec(spec)
sys.modules["validatorskills"] = mod
spec.loader.exec_module(mod)

CASES = [
    # (linha, deve_ser_apertada)
    ('    wipefs -n "$IMG" 2>&1 | tee "$OUT/wipefs-probe.txt" || true', False),
    ('sudo wipefs -n /dev/sdb', False),
    ('sudo wipefs /dev/sdb', True),
    ('wipefs -n /dev/sdb1', False),
    ('sudo mkfs.ext4 -m 1 -L DATA /dev/sdb1', True),
    ('sudo badblocks -sv /dev/sdb', False),
    ('sudo badblocks -w /dev/sdb', True),
    ('sudo fsck -y /dev/sdb1', True),
    ('sudo e2fsck -f -y /dev/loop0p1', True),
    ('sudo xfs_repair /dev/loop0p1', True),
    ('sudo dd if=/dev/sdb of=/dev/null bs=1M', False),
    ('sudo dd if=/dev/sdb of=/dev/sdc bs=1M', True),
    ('sudo ddrescue -f -b 4096 /dev/sdb out.img out.map', False),
    ('sudo sgdisk --zap-all /dev/sdb', True),
    ('sudo sgdisk -p /dev/sdb', False),
    ('sudo parted -s /dev/sdb print', False),
    ('sudo parted -a optimal /dev/sdb mklabel gpt', True),
    ('sudo mdadm --examine --scan', False),
    ('sudo mdadm --create /dev/md0 --level=1 --raid-devices=2 /dev/sdb1 /dev/sdc1', True),
    ('sudo hdparm -N /dev/sdb', False),
    ('sudo hdparm --repair-sector 1234 /dev/sdb', True),
    ('# NUNCA usa "ddrescue -w" (escrita direta no destino)', False),
    ('echo "wipefs" >> notas.txt', False),
]

falhas = 0
for linha, esperado in CASES:
    hits = mod.scan_patterns(linha, mod.DEVICE_WRITE_PATTERNS)
    obtido = bool(hits)
    status = "OK  " if obtido == esperado else "FALHA"
    if obtido != esperado:
        falhas += 1
    print(f"[{status}] esperado={esperado!s:5} obtido={obtido!s:5} | {linha.strip()[:72]}")

print(f"\n{len(CASES) - falhas}/{len(CASES)} casos corretos")
sys.exit(1 if falhas else 0)
