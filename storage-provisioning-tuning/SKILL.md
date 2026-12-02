---
name: storage-provisioning-tuning
description: "Provisionamento e tuning de armazenamento em Linux e Windows: particionamento GPT alinhado (512e e 4Kn), LVM, mdadm, ZFS e Btrfs, choice de filesystem (ext4, XFS, NTFS), montagem resiliente por UUID no fstab com nofail, fstrim.timer, schedulers de I/O e udev rules. Use para configurar disco novo, corrigir alinhamento, criar arrays, expandir volumes, ajustar TRIM/discard ou montar discos de dados sem travar o boot. Palavras-chave: formatar HD, particionar, LVM, RAID, fstab, alinhar particiao, trim, SSD, NVMe, provisionar storage."
---

# Storage Provisioning and Tuning

Desenho e aplicacao de layouts de armazenamento limpos, alinhados e resilientes. Todas as acoes destrutivas exigem **plano completo + autorizacao explicita**, com identificacao do alvo por serial.

## Quando usar

- Inicializar, particionar, formatar ou montar disco novo (ou repropositado).
- Corrigir alinhamento de particoes, criar PV/VG/LV, montar array mdadm.
- Configurar `fstab`, `fstrim.timer`, scheduler de I/O, udev rules.
- Expandir ou (com cuidado) reduzir particoes, LVs e filesystems.
- Preparar ambiente de armazenamento para servidor, NAS ou estacao de trabalho.

## Gate de autorizacao

Nenhuma acao destrutiva sem:

1. **Layout completo** mostrado ao usuario (tabela de particoes, offsets, filesystem, opcoes de montagem, rollback).
2. **Identificacao do alvo** por caminho + modelo + serial + capacidade.
3. **Pergunta explicita**: "Autoriza a execucao do passo N no disco SERIAL X?"

```text
Alvo: /dev/sdb (ST500LM030-2E717, serial XXXX, 500 GB)
Verificacao: sim, em /dev/disk/by-id/ata-ST500LM030-2E717_XXXX
Impacto: APAGA TODO o conteudo do disco
Autoriza? (sim/nao)
```

Backup da tabela existente (antes de mexer) - e barato e evita perder o layout:

```bash
sudo sgdisk --backup=/root/gpt-sdb-$(date +%F).bin /dev/sdb
sudo sfdisk -d /dev/sdb > /root/sfdisk-sdb-$(date +%F).txt
```

---

## Fase 1 - Geometria e alinhamento

```bash
# Setor fisico e logico
sudo blockdev --getpbsz --getss /dev/sdb
# /dev/sdb: 4096 512   -> 512e (setor logico 512, fisico 4096)
# /dev/sdb: 4096 4096  -> 4Kn nativo

sudo lsblk -o NAME,MODEL,SERIAL,SIZE,PHY-SEC,LOG-SEC,ROTA,TRAN

# Alinhamento atual (leitura)
sudo parted -s /dev/sdb print
```

Regras de alinhamento:

| Tipo | Sector logico | Inicio recomendado |
| --- | --- | --- |
| 512e (4K fisico / 512 logico) | 512 | 2048 setores = **1 MiB** |
| 4Kn nativo | 4096 | 256 setores = **1 MiB** (ou 2048 setores = 8 MiB) |
| USB/flash (1K fisico) | 512 | 2048 setores = 1 MiB |

O padrao de 1 MiB vale para qualquer midia e e o unico que evita penalidade de leitura e escrita desalinhadas em SSD, NAND e SMR. `parted -a optimal` escolhe isso automaticamente; `sgdisk` usa 2048 setores por padrao, o que ja e 1 MiB em 512e e 8 MiB em 4Kn.

Verificacao pos-formatacao:

```bash
sudo parted -s /dev/sdb align-check optimal 1
```

## Fase 2 - Tabela de particoes GPT

```bash
# Comandos que gravam (exigem autorizacao)
sudo parted -a optimal /dev/sdb mklabel gpt
sudo parted -a optimal /dev/sdb mkpart primary ext4 1MiB 100%
sudo parted -s /dev/sdb print
sudo parted -s /dev/sdb align-check optimal 1
```

Equivalente com sgdisk (mais scriptavel):

```bash
sudo sgdisk --zap-all /dev/sdb            # APAGA a tabela
sudo sgdisk -n 1:0:0 -t 1:8300 -c 1:"DATA" /dev/sdb
sudo sgdisk -v /dev/sdb
```

Alternativa nao interativa com fdisk/sfdisk:

```bash
sudo sfdisk /dev/sdb <<'EOF'
label: gpt
,500G
EOF
```

**LMDE / Hibrido**: em maquinas com UEFI e Windows, prefira GPT + partition UEFI (tipo EF00) de 512 MiB + MSR (tipo 0C01). Em BIOS legado, use tipo 0x83 e, se necessario, uma particao `bios_grub` de 1 MiB.

**Label MBR**: so use `mbr` se precisar de compatibilidade com sistema legado que nao leia GPT.

## Fase 3 - Filesystem

| Filesystem | Use quando | Observacoes |
| --- | --- | --- |
| **ext4** | Padrao Linux, journaling, uso geral | `mkfs.ext4 -m 1` em discos de dados grandes (reserva de 5% e desperdicio) |
| **XFS** | Bancos, arquivos grandes, alta concorrencia | Nao encolhe; exige `xfs_repair` antes de reduzir LV |
| **Btrfs** | Snapshots, checksums, subvolumes | `btrfs balance` e `scrub` gravam; `scrub -r` e somente leitura |
| **ZFS** | Integridade, snapshots, pools | Precisa de ~1 GB de RAM por TiB para ARC minimo |
| **NTFS** | Interoperabilidade Windows | `ntfs-3g` no Linux; `chkdsk` so no Windows |

```bash
# ext4 em disco de dados (grande)
sudo mkfs.ext4 -m 1 -L DATA /dev/sdb1

# XFS
sudo mkfs.xfs -f -L DATA /dev/sdb1

# Btrfs
sudo mkfs.btrfs -f -L DATA /dev/sdb1

# Verificacao pos-formatacao
sudo tune2fs -l /dev/sdb1 | head -20
sudo blkid /dev/sdb1
```

> `mkfs` **apaga tudo** no dispositivo. Nunca aponte para o dispositivo errado: o padrao `mkfs.ext4 /dev/sdb` sem sufixo apaga o disco inteiro, nao a particao.

## Fase 4 - LVM

```bash
# 1) PV (grava metadados na particao)
sudo pvcreate /dev/sdb1
sudo pvs
sudo pvdisplay /dev/sdb1

# 2) VG
sudo vgcreate vg_data /dev/sdb1
sudo vgs
sudo vgdisplay vg_data

# 3) LV (use 100%FREE ou um valor absoluto)
sudo lvcreate -l 100%FREE -n lv_data vg_data
sudo lvs
sudo lvdisplay vg_data

# 4) Filesystem
sudo mkfs.ext4 -m 1 -L DATA /dev/vg_data/lv_data

# Seguranca: espaco reservado para expansao
sudo lvcreate -L 200G -n lv_reserva vg_data
```

Checklist LVM:

- Deixar espaco livre no VG (extensibilidade) e no LV (para snapshots).
- `sudo vgcfgbackup vg_data` antes de operacoes de risco; recuperar com `vgcfgbackup -f vg_data /backup/vg_data.conf`.
- Metadados em disco separado: `pvcreate --metadatasize 1M` ajuda quando o disco tem muitos bad blocks.
- Snapshot LVM: `lvcreate -L 10G -s -n snap_lv /dev/vg_data/lv_data` (requere espaco livre no VG).

## Fase 5 - RAID por software (mdadm)

```bash
# 2 discos, RAID1 (espelho)
sudo mdadm --create /dev/md0 --level=1 --raid-devices=2 /dev/sdb1 /dev/sdc1
cat /proc/mdstat
sudo mdadm --detail /dev/md0

# 3 discos, RAID5
sudo mdadm --create /dev/md0 --level=5 --raid-devices=3 /dev/sdb1 /dev/sdc1 /dev/sdd1

# 4 discos, RAID10
sudo mdadm --create /dev/md0 --level=10 --raid-devices=4 /dev/sdb1 /dev/sdc1 /dev/sdd1 /dev/sde1

# Persistencia no boot
sudo update-initramfs -u
cat /etc/mdadm/mdadm.conf
```

Regras:

- **Nunca** `mdadm --create` em array existente ou degradado. Para remontar: `mdadm --assemble --scan`.
- Espelhe (`--level=1`) e a escolha segura para recuperacao: no RAID5/6 a reconstrucao de um disco morto causa leitura pesada dos demais.
- Grave a tabela de particoes de cada membro identica (`sfdisk -d` de um e aplique nos outros), senao o mdadm recusa.
- `mdadm --monitor --scan` + notify por e-mail, ou `mdadm --incremental`.

## Fase 6 - Montagem resiliente (/etc/fstab)

Sempre por **UUID**, nunca por `/dev/sdX` (o nome muda entre boots).

```bash
sudo blkid /dev/sdb1
# UUID="6f3a1c2e-...." TYPE="ext4"
```

```fstab
# Disco de dados local: nao pode travar o boot se faltar
UUID=6f3a1c2e-0000-0000-0000-000000000000  /mnt/data  ext4  defaults,noatime,nofail,x-systemd.device-timeout=10s  0  2

# Raiz: nunca use nofail aqui
UUID=11111111-2222-3333-4444-555555555555  /  ext4  defaults  0  1

# Swap
UUID=66666666-7777-8888-9999-000000000000  none  swap  sw  0  0
```

Opcoes uteis:

| Opcao | Quando |
| --- | --- |
| `nofail` | Disco de dados: o boot nao trava se ausente |
| `x-systemd.device-timeout=10s` | Evita 90 s de espera no boot |
| `noatime` | Reduz metadados em disco/SSD (leve ganho, quase sempre irrelevante hoje) |
| `discard` | **Evite** em SSDs baratos: TRIM sincrono a cada delete causa stalls. Prefira `fstrim.timer` |
| `x-systemd.automount` | Monta sob demanda, util em midia removivel |
| `x-systemd.device-bound` | Vincula a montagem ao device e nao a UUID (evita montar o disco errado se o UUID for clonado) |
| `commit=600` | Reduz fsync em ext4 (custo de integridade) |
| `barrier=0` / `nobarrier` | **Evite** em discos com cache sem bateria: risco de corrupcao em queda de energia |

Validacao **antes** de reiniciar:

```bash
sudo findmnt --verify --verbose
sudo mount -a
findmnt /mnt/data
```

Se `findmnt --verify` acusar erro, **nao reinicie**. Corrija a linha antes.

## Fase 7 - Tuning de I/O

```bash
# Scheduler disponiveis
cat /sys/block/sdb/queue/scheduler
cat /sys/block/sdb/queue/rotational
cat /sys/block/nvme0n1/queue/scheduler

# Aplicar em tempo de execucao
echo none | sudo tee /sys/block/nvme0n1/queue/scheduler
```

| Dispositivo | Scheduler recomendado |
| --- | --- |
| NVMe | `none` (ou `mq-deadline`) |
| SATA SSD | `mq-deadline` ou `none` |
| HDD rotacional | `mq-deadline` ou `bfq` (se disponivel) |
| SD/USB flash | `none` ou `mq-deadline` |

Persistir com udev (aplica por evento, nao por boot):

```bash
sudo tee /etc/udev/rules.d/60-ioschedulers.rules >/dev/null <<'EOF'
ACTION=="add|change", KERNEL=="nvme[0-9]n[0-9]", ATTR{queue/scheduler}="none"
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="0", ATTR{queue/scheduler}="mq-deadline"
ACTION=="add|change", KERNEL=="sd[a-z]", ATTR{queue/rotational}=="1", ATTR{queue/scheduler}="mq-deadline"
EOF
sudo udevadm control --reload-rules && sudo udevadm trigger
```

### TRIM

```bash
# Verificar suporte
sudo fstrim -v /                    # ou: sudo fstrim -v /mnt/data
systemctl list-timers | grep fstrim

# Agendar (padrao semanal em varias distros)
sudo systemctl enable --now fstrim.timer
systemctl cat fstrim.timer
```

### Parametros de I/O

```bash
cat /sys/block/sdb/queue/scheduler
cat /sys/block/sdb/queue/nr_requests
cat /sys/block/sdb/queue/rotational
cat /sys/block/sdb/queue/max_sectors_kb
```

Alterar `nr_requests` e `scheduler` a quente ajuda em testes, mas e revertido no reboot. Use udev ou tuning do sistema operacional (systemd `systemd.io` em `/etc/systemd/system.control`).

## Fase 8 - Expansao (com backup antes)

### Expandir

```bash
# 1) Expandir a particiao (parted/growpart)
sudo parted -s /dev/sdb resizepart 1 100%
sudo growpart /dev/sdb 1        # cloud-utils / cloud-guest-utils

# 2) Expandir o LV (se houver LVM)
sudo pvresize /dev/sdb1
sudo lvextend -l +100%FREE /dev/vg_data/lv_data

# 3) Expandir o filesystem
sudo resize2fs /dev/vg_data/lv_data          # ext4 online
sudo xfs_growfs /mnt/data                    # XFS online
sudo btrfs filesystem resize max /mnt/data   # Btrfs
```

### Reduzir (ordem obrigatoria)

```bash
# 1) Reduzir o filesystem PRIMEIRO (desmontado)
sudo umount /mnt/data
sudo e2fsck -f /dev/vg_data/lv_data
sudo resize2fs -M /dev/vg_data/lv_data       # encolhe ao minimo

# 2) Reduzir o LV
sudo lvreduce -L 200G /dev/vg_data/lv_data

# 3) Reduzir a particao
sudo parted -s /dev/sdb resizepart 1 300GiB

# 4) Se o filesystem ainda nao occupies todo o LV, agora encolha o FS
sudo e2fsck -f /dev/vg_data/lv_data
sudo resize2fs /dev/vg_data/lv_data
```

Reducir na ordem errada (reduzir particao antes do filesystem) **trunca** o filesystem e destroi os dados.

## Fase 9 - Windows (referencia)

```powershell
Get-PhysicalDisk | Select-Object DeviceId,FriendlyName,MediaType,BusType,HealthStatus,OperationalStatus,Size
Get-Disk | Select-Object Number,FriendlyName,PartitionStyle,OperationalStatus,IsReadOnly,Size

# Inicializar (APAGA)
Initialize-Disk -Number 2 -PartitionStyle GPT
New-Partition -DiskNumber 2 -UseMaximumSize -AssignDriveLetter | Format-Volume -FileSystem NTFS -AllocationUnitSize 4096 -NewFileSystemLabel "DATA"

# Particao ESP para UEFI
New-Partition -DiskNumber 2 -Size 512MB -GptType "{c12a7328-f81f-11d2-ba4b-00a0c93ec93b}" -Noerr -ErrorAction Stop
```

Regras Windows:

- `AllocationUnitSize 4096` alinha com o Setor fisico de 4 KiB; `32768` faz sentido para SSDs grandes e arquivos muito grandes.
- `chkdsk /r` e equivalente ao `fsck`: **nao** rode em disco com falha fisica sem backup.
- Para reparar NTFS em disco com problema, prefira trabalhar sobre uma **VHD/VHDX** criada a partir da imagem.

## Fase 10 - Verificacao final

```bash
lsblk -o NAME,MODEL,SERIAL,SIZE,PHY-SEC,LOG-SEC,FSTYPE,MOUNTPOINTS,UUID
sudo parted -s /dev/sdb print
sudo parted -s /dev/sdb align-check optimal 1
sudo blkid
sudo findmnt --verify --verbose
findmnt
sudo mount -a && echo "fstab OK"
sudo systemctl --failed
sudo dmesg -T | tail -n 30
cat /etc/fstab
```

## Armadilhas classicas

1. **`nofail` em `/`**: o sistema pode subir sem a raiz. `nofail` e para discos de dados.
2. **`discard` em fstab**: TRIM sincrono em SSDs baratos causa stalls graves. Use `fstrim.timer`.
3. **`mkfs.ext4 /dev/sdb`** sem sufixo de particao apaga o disco inteiro.
4. **Particao starting em 63 setores** (padrao antigo do fdisk): desalinhada, causa penalidade em SSD/NAND.
5. **RAID5/6 para dados criticos** sem backup: a reconstrucao le o disco inteiro e pode matar o segundo disco.
6. **LVM sobre RAID, RAID sobre LVM** sem plano: escolha a ordem e documente.
7. **XFS nao encolhe**: reduza LV e reparticione antes de tentar encolher o FS.
8. **`fstab` com `/dev/sdX`**: o nome muda e o boot monta o disco errado.
9. **`fstrim` em disco montado com `discard`**: trabalho duplicado.
10. **Remover disco USB com o FS montado**: o kernel pode tentar reescrever no dispositivo removido; sempre `umount` antes.
11. **`chattr +i` em `/etc/fstab`** como trava: em vez disso, valide com `findmnt --verify` e mantenha o hook pre-commit deste repositorio.

## Dependencias

```bash
sudo apt install parted gdisk util-linux lvm2 mdadm e2fsprogs xfsprogs btrfs-progs fstrim
```

## Skills relacionadas

- Antes de formatar: `disk-diagnostics-health` (confirmar que o disco e mesmo o alvo e nao esta com falha fisica).
- Se o disco esta com falha: `data-recovery-forensics` (imagem antes de qualquer formatacao).
- Para definir o destino do backup: `backup-contingency-planning`.
