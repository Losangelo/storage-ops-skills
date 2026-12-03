# storage-ops-skills

Playbooks operacionais para **diagnóstico de saúde**, **recuperação forense**, **provisionamento/tuning** e **contingência de backup** em discos HDD, SSD, NVMe, mídias USB/SD, arrays RAID, LVM, ZFS e Btrfs.

O objetivo é obter um **diagnóstico preciso antes da operação**, para que qualquer ação destrutiva seja a última etapa, e não a primeira.

---

## Skills disponíveis

| Skill | ID | Natureza | Escrita no dispositivo? |
| --- | --- | --- | --- |
| [disk-diagnostics-health](disk-diagnostics-health/SKILL.md) | `disk-diagnostics-health` | Triagem física e lógica | **Nunca** (read-only estrito) |
| [data-recovery-forensics](data-recovery-forensics/SKILL.md) | `data-recovery-forensics` | Clonagem e recuperação | **Nunca na origem**; só na imagem/cópia |
| [storage-provisioning-tuning](storage-provisioning-tuning/SKILL.md) | `storage-provisioning-tuning` | Partição, format, LVM, RAID, fstab, tuning | Sim, e só com autorização explícita |
| [backup-contingency-planning](backup-contingency-planning/SKILL.md) | `backup-contingency-planning` | Arquitetura de backup e contingência | Não (opcional: upload de backup) |

### Por que separadas e não uma única

Uma skill única mistura domínios com riscos opostos. O caso clássico: rodar `fsck`/`chkdsk /r` em um disco com falha física pode destruir definitivamente os dados que ainda eram recuperáveis. A separação garante que:

- carregar `disk-diagnostics-health` nunca exponha comandos de escrita ao agente;
- `data-recovery-forensics` só seja acionada após a triagem classificar a falha;
- `storage-provisioning-tuning` só seja acionada quando existe um destino novo/vazio ou backup verificado.

---

## Modelo de segurança (3 camadas)

1. **Read-only por padrão** - as fases de diagnóstico nunca escrevem no dispositivo. SMART, `nvme-cli`, `dmesg`, `journalctl`, `blkid`, `wipefs -n`, `parted print` e `badblocks -s` são seguros.
2. **Gate de autorização** - cada skill termina as fases passivas com uma lista numerada de comandos propostos, o risco de cada um e uma pergunta explícita de autorização. Nenhum comando que altere dados é executado antes da resposta do operador.
3. **Prova de alvo** - antes de qualquer operação, o agente confirma `MODELO`, `SERIAL` e `CAPACIDADE` do dispositivo e o repete para o usuário. `lsblk` resolve `/dev/sdb` para `/dev/disk/by-id/...`; a identidade serializada é o que impede desastre no disco errado.

### Regras que valem para todas as skills

- Nunca execute escrita em `/dev/sdX`, `/dev/nvmeXnY`, `/dev/mmcblkX` durante diagnóstico.
- Nunca rode `fsck -y`, `e2fsck -y`, `xfs_repair`, `ntfsfix`, `badblocks -w`, `mkfs.*`, `wipefs` (sem `-n`), `sgdisk --zap-all`, `mdadm --create`, `pvcreate`, `lvcreate` sem autorização explícita **e** sem confirmar o serial do alvo.
- Nunca use `dd if=... of=/dev/...` para "testar" um disco: o `of=` para o dispositivo apaga o alvo. destination e source invertidos é o erro que destrói o paciente.
- Reparo de filesystem só acontece sobre **imagem clonada** ou **cópia de trabalho**, nunca no original que ainda tem chance de ser recuperado.
- Saída de comandos que possa conter dado sensível (smartctl, logs, `lsblk` com labels) deve ser revisada antes de ser enviada a terceiros.

---

## Estrutura do repositório

```text
storage-ops-skills/
├── README.md
├── .gitignore
├── .pre-commit-config.yaml
├── .githooks/
│   └── pre-commit              # hook nativo do git (chama o validador)
├── .github/workflows/
│   └── validate-skills.yml     # CI: validação + lint + varredura de segredos
├── disk-diagnostics-health/
│   └── SKILL.md
├── data-recovery-forensics/
│   └── SKILL.md
├── storage-provisioning-tuning/
│   └── SKILL.md
├── backup-contingency-planning/
│   └── SKILL.md
├── docs/
│   ├── incident-runbook.md     # modelo de registro de incidente
│   ├── lab-handoff-checklist.md  # handoff para laboratorio de recuperacao de dados
│   └── runbook-sdb-recuperacao-pastas.md  # caso real: recuperar so as pastas de usuario
└── scripts/
    ├── validate_skills.py      # valida estrutura/frontmatter/segredos/padrões perigosos
    ├── collect_disk_snapshot.sh # coleta read-only de evidências do dispositivo
    ├── clone_disk_image.sh      # clonagem forense com travas (ddrescue + device-mapper)
    ├── make_partition_clone_args.sh  # argumentos ddrescue (-i/-s) por partição
    ├── controlled_read_test.sh  # teste de baixo impacto em disco com falha mecânica
    ├── find_copies.sh         # busca read-only por cópias do conteúdo em outros discos
    └── install-hooks.sh        # instala o hook pre-commit (core.hooksPath)
└── tests/
    └── test_validator_patterns.py  # regressão do linter de comandos perigosos
```

---

## Ativação no OpenCode

O OpenCode lê skills de `~/.config/opencode/skills`, `~/.claude/skills`, `~/.agents/skills`, `.opencode/skills` e de pastas declaradas no array `skills` do `opencode.json`.

**Opção A (recomendada, repo como fonte única):** adicione o caminho do repo em `~/.config/opencode/opencode.json`:

```jsonc
{
  "$schema": "https://opencode.ai/config.json",
  "skills": [
    "/home/losangelo/Downloads/skills/storage-ops-skills"
  ]
}
```

Com isso, `disk-diagnostics-health/SKILL.md` é descoberto com ID `disk-diagnostics-health` (o ID vem do caminho, não do frontmatter).

**Opção B (symlink por skill):**

```bash
mkdir -p ~/.config/opencode/skills
for s in disk-diagnostics-health data-recovery-forensics storage-provisioning-tuning backup-contingency-planning; do
  ln -sfn "/home/losangelo/Downloads/skills/storage-ops-skills/$s" "$HOME/.config/opencode/skills/$s"
done
```

Depois de qualquer alteração, use `/reload` no OpenCode (as mudanças são recarregadas ao vivo, sem reiniciar o servidor).

### Ativação no Claude Code

```bash
mkdir -p ~/.claude/skills
for s in disk-diagnostics-health data-recovery-forensics storage-provisioning-tuning backup-contingency-planning; do
  ln -sfn "/home/losangelo/Downloads/skills/storage-ops-skills/$s" "$HOME/.claude/skills/$s"
done
```

### Teste rápido de ativação

```
Use a skill @disk-diagnostics-health para avaliar o /dev/sdb, somente leitura.
```

---

## Validação local

```bash
python3 scripts/validate_skills.py          # estrutura, frontmatter, segredos, padrões perigosos
bash scripts/collect_disk_snapshot.sh --help # coletor read-only
```

O validador falha (exit 1) se encontrar erro estrutural; avisos não quebram o build.

### Hook pre-commit

O hook nativo vive em `.githooks/pre-commit` e roda o validador antes de cada commit.

```bash
bash scripts/install-hooks.sh   # define core.hooksPath=.githooks
```

Alternativa com o framework `pre-commit`:

```bash
pipx install pre-commit && pre-commit install
```

### CI (GitHub Actions)

O workflow em `.github/workflows/validate-skills.yml` roda em cada push e PR:

- validação estrutural das skills;
- `python -m compileall` nos scripts;
- testes de regressão do linter de comandos perigosos;
- `shellcheck` nos scripts shell e no hook;
- varredura de segredos com gitleaks;
- verificação de que a árvore de skills está sincronizada com o README.

---

## Recuperação direcionada (só o que interessa)

Para recuperar apenas pastas de usuário em vez de clonar o disco inteiro:

```bash
# 1) Probe barato (64 MB) para recuperar a tabela de partições
sudo bash scripts/clone_disk_image.sh --source /dev/sdb --dest-dir /mnt/rec \
  --tag sdb --use-dm --source-size-bytes 500107862016 --probe-mb 64

# 2) Descobrir o início/tamanho da partição de dados
bash scripts/make_partition_clone_args.sh /mnt/rec/sdb-probe64MB-*.img 1

# 3) Clonar só a partição de dados (use os argumentos gerados no passo 2)
sudo bash scripts/clone_disk_image.sh --source /dev/sdb --dest-dir /mnt/rec \
  --tag sdb-dados --use-dm --source-size-bytes 500107862016 \
  --input-position-bytes 1048576 --size-bytes 499000000000 \
  --extend-outfile-bytes 499000000000 --analyze
```

O `--use-dm` existe porque um disco que falha em `Read Capacity` reporta
**0 setores** para o kernel: sem o device-mapper linear, o `ddrescue` clonaria
um arquivo de 0 bytes. O `-i`/`-s`/`-o 0` delimitam o domínio e gravam a
partição no início da imagem, que fica pronta para ser montada diretamente.
Veja `docs/runbook-sdb-recuperacao-pastas.md` para o runbook completo,
incluindo os três cenários de capacidade (HPA corrigível, mídia degradada,
firmware corrompido).

### Quando a clonagem não é possível (falha mecânica terminal)

Se o disco **não responde ao IDENTIFY** (`smartctl -i` → `INQUIRY failed`,
`hdparm -I` vazio, kernel reportando `0 sectors`) e apresenta cliques ao ligar,
**não há clonagem possível** — sem capacidade enderecável não existe leitura
dirigida. O caminho correto é parar o desgaste:

```bash
# Teste único e de baixo impacto (IDENTIFY não move a cabeça; no máximo 1 MB)
sudo bash scripts/controlled_read_test.sh --source /dev/sdb --dest-dir /mnt/rec
```

O roteiro de handoff para laboratório (identificação do drive, sintomas
transcritos, perguntas obrigatórias, o que não autorizar, faixas de custo e
checklist de transporte) está em **`docs/lab-handoff-checklist.md`**.

### Antes de contratar o laboratório: procurar cópias

O custo do laboratório só se justifica se o dado não existir em outro lugar.
A busca é **somente leitura** e pode ser feita em qualquer disco:

```bash
# 1) ver os candidatos (não monta nada)
sudo bash scripts/find_copies.sh --list

# 2) vasculhar um disco específico
sudo bash scripts/find_copies.sh --device /dev/sdc3

# 3) incluir busca DENTRO dos arquivos (pdf/docx/xls) e nomes de cliente
sudo bash scripts/find_copies.sh --device /dev/sdc3 --content \
  --keywords "INSS,aposentadoria,fulano,silva,beneficio por idade"
```

O script monta tudo com `-o ro`, **nunca** monta o disco falho (`--exclude`,
default `/dev/sdb`), ignora dispositivos com 0 setores e desmonta no final.

---

## Publicação

O repositorio ja esta publicado em
`https://github.com/Losangelo/storage-ops-skills` (branch `main`, remoto publico).
O remote local usa SSH com a chave dedicada `~/.ssh/id_storage_ops_skills`.

```bash
cd /home/losangelo/Downloads/skills/storage-ops-skills
git remote -v          # origin -> git@github.com:Losangelo/storage-ops-skills.git
git log --oneline
```

### Opcao A - SSH (ativa)

A chave `~/.ssh/id_storage_ops_skills` esta registrada em GitHub > Settings >
SSH keys da conta `Losangelo`. Para novos pushes:

```bash
cd /home/losangelo/Downloads/skills/storage-ops-skills
git -c core.sshCommand="ssh -i ~/.ssh/id_storage_ops_skills -o IdentitiesOnly=yes" push
```

Para tornar isso permanente no clone local:

```bash
git config core.sshCommand "ssh -i ~/.ssh/id_storage_ops_skills -o IdentitiesOnly=yes"
```

### Opcao B - HTTPS com Personal Access Token

```bash
git remote set-url origin https://github.com/Losangelo/storage-ops-skills.git
git push -u origin main
# Username: Losangelo
# Password: <Personal Access Token com escopo 'repo'>
```

O repositorio remoto e publico, entao o push de `main` nao exige force nem merge.

### Apos o push

```bash
git status
git log --oneline --decorate
```

O workflow `.github/workflows/validate-skills.yml` roda automaticamente a cada
push (validacao das skills, testes de regressao, shellcheck, gitleaks).

---

## Dependências recomendadas (Debian/Ubuntu)

```bash
sudo apt install smartmontools nvme-cli gddrescue e2fsprogs xfsprogs ntfs-3g \
                 testdisk parted gdisk lvm2 mdadm util-linux
```

| Comando | Pacote | Finalidade |
| --- | --- | --- |
| `smartctl` | smartmontools | Telemetria SMART |
| `nvme` | nvme-cli | Logs e saúde NVMe |
| `ddrescue` | gddrescue | Clonagem com mapfile (GNU ddrescue, não o `ddrescue` do macOS) |
| `badblocks` | e2fsprogs | Varredura read-only (`-s`) |
| `testdisk`, `photorec` | testdisk | Reconstrução de partição e carving |
| `xfs_repair` | xfsprogs | Reparo de XFS (apenas em cópia) |
| `ntfsfix` | ntfs-3g | Reparo superficial de NTFS (apenas em cópia) |
| `parted`, `sgdisk` | parted, gdisk | Layout GPT e verificação de alinhamento |
| `pvcreate`, `lvcreate` | lvm2 | Volumes LVM |
| `mdadm` | mdadm | Arrays RAID por software |
| `rclone`, `borg`, `restic` | rclone, borgbackup, restic | Backup e contingência |

---

## Aviso legal

Ferramentas de diagnóstico e recuperação operam sob a responsabilidade do operador. Este material não substitui procedimento de fabricante, não garante recuperação de dados e não deve ser usado em equipamentos sem autorização do proprietário. Em incidente de dados (LGPD/GDPR), preserve a cadeia de custódia e documente cada comando executado.
