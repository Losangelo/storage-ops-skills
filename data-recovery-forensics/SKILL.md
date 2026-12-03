---
name: data-recovery-forensics
description: "Recuperacao forense de dados com GNU ddrescue e mapfile em multiplas passadas, montagem read-only de imagem via losetup, copia de trabalho isolada, reconstrucao de particoes com testdisk, carving com photorec e reparo de metadados apenas sobre a copia. Use quando o disco tiver setores ruins, tabela de particoes corrompida, sistema de arquivos RAW, exclusao acidental, formatacao acidental ou quando disk-diagnostics-health classificou a falha como degradação fisica. Palavras-chave: recuperar dados, ddrescue, imagem de disco, disco RAW, testdisk, photorec, forense."
---

# Data Recovery and Forensics

Recuperacao de dados com disciplina forense: **a origem nunca e escrita**. Toda operacao destrutiva acontece sobre a imagem clonada ou uma copia de trabalho.

## Quando usar

- `disk-diagnostics-health` classificou a falha como **Classe C** (midia degradada) ou **Classe D** (capacidade `0 B`, controladora instavel).
- Particoes sumiram, aparecem como RAW, ou o GPT/MBR esta corrompido.
- Exclusao ou formatacao acidental em HDD, SSD, NVMe, RAID ou midia flash.
- O usuario tem dado que nao pode perder e a urgencia justifica a clonagem imediata.

## Regras inviolaveis

1. **Nunca escrever na origem.** Nenhum `fsck`, `e2fsck`, `xfs_repair`, `ntfsfix`, `parted mklabel`, `sgdisk`, `mkfs` ou `dd of=/dev/<origem>` na fonte.
2. **Clonar primeiro, inspecionar depois.** Cada segundo com o disco com defeito ligado e risco de colapso total ou travamento da controladora.
3. **Nao montar a origem em escrita.** Nem que o sistema "só precise montar" para o usuario abrir um arquivo.
4. **Destino >= tamanho da origem.** E de preferencia local e rapido.
5. **Gate de autorizacao por fase.** Aprovacao para a Fase 1 (isolamento) nao cobre a Fase 2 (clonagem) nem a Fase 4 (reparo).
6. **Registrar tudo.** Cada comando, horario, hash e resultado vao para o log do incidente.

### Armadilhas que destroem dados

| Erro | Consequencia |
| --- | --- |
| `dd if=origem of=destino` com os paths trocados | Apaga a origem com zeros |
| `ddrescue -n` na primeira passada | `-n` = "nao pular setores ruins": martela a area defeituosa em vez de evita-la |
| Montar ext4 em escrita | Replay do journal **escreve** no superblock |
| `xfs_repair` no original | Reescreve metadados no meio corrompido |
| `mdadm --create` em array degradado | Cria um array novo e apaga a assinatura do antigo |
| `wipefs` sem `-n` | Apaga a assinatura da tabela de particoes |

---

## Gate de autorizacao

Formato obrigatorio antes de qualquer execucao:

```text
FASE 2 - Clone bit a bit (escrita no DESTINO, leitura na ORIGEM)
Origem : /dev/sdb  (ST500LM030-2E717, serial XXXX, 500 GB)
Destino: /mnt/backup/disk-sdb.img  (FS com 520 GB livres em /dev/sdc2)
Espaco : precisa de >= 500 GB
Risco  : a origem sera lida intensivamente (pode aquecer e degradar);
         o destino recebe ~500 GB de imagem bruta
Impacto: nenhuma escrita no disco de origem; ~500 GB consumidos no destino
Autoriza? (sim/nao)
```

---

## Fase 0 - Snapshot da falha (antes de qualquer coisa)

```bash
# Estado do sistema no momento da falha
uname -a
cat /etc/os-release | head -3
lsblk -o NAME,MODEL,SERIAL,SIZE,ROTA,TRAN,PHY-SEC,LOG-SEC,FSTYPE,MOUNTPOINTS

# Evidencia do dispositivo (use a skill disk-diagnostics-health)
sudo smartctl -x /dev/sdb
sudo journalctl -k -b --no-pager | tail -n 200
sudo wipefs -n /dev/sdb
sudo parted -s /dev/sdb print
```

Guarde a saida em arquivo, junto com o incidente:

```bash
mkdir -p incident-$(date +%Y%m%d-%H%M%S)
sudo smartctl -x /dev/sdb | tee incident-*/smart-antes.txt
sudo journalctl -k -b --no-pager | tee incident-*/kernel-antes.txt >/dev/null
```

## Fase 1 - Isolamento da origem

```bash
# Desmontar qualquer particao montada
sudo umount /dev/sdb1 2>/dev/null || true
sudo umount /dev/sdb2 2>/dev/null || true
findmnt --source /dev/sdb   # confirmar que nada ficou montado

# Impedir automount futuro da origem durante a operacao
sudo systemctl mask dev-sdb1.device dev-sdb2.device 2>/dev/null || true
```

Se o disco for NVMe:

```bash
sudo umount /dev/nvme0n1
sudo systemctl mask dev-nvme0n1.device
```

Verifique o destino (espaco real, sistema de arquivos, suporte a arquivo grande):

```bash
df -hT /mnt/backup
df -i /mnt/backup                       # inodes: alguns FS limitam arquivos grandes
sudo tune2fs -l /dev/sdc2 | grep -i "block size"   # em ext4
```

Requisito: **espaco livre maior que a capacidade da origem**. Reserve o espaco antes da clonagem para evitar falha no meio:

```bash
truncate -s 500G /mnt/backup/disk-sdb.img
```

**Nao** use a mesma controladora USB que contem a origem para o destino. Leitura e escrita simultaneas na mesma bridge podem corromper a clonagem.

## Fase 2 - Clone bit a bit com GNU ddrescue

Confirme que e o **GNU ddrescue** (o `ddrescue` do macOS e outro programa):

```bash
ddrescue --version
```

### Passada 1 - copiar as areas boas, pulando as ruins

```bash
sudo ddrescue -f -b 4096 /dev/sdb /mnt/backup/disk-sdb.img /mnt/backup/disk-sdb.map
```

- `-f` sobrescreve a saida existente.
- `-b 4096` le em blocos de 4 KiB. Em disco **512e**, use `-b 512` se quiser granulos finos perto de setores ruins; 4096 tambem e valido (multiplo do setor logico).
- Sem `-n`: o ddrescue **pula** setores que falham e segue. E exatamente o comportamento desejado aqui.
- O arquivo de mapfile permite retomar do ponto exato.

Acompanhe o progresso (log textual ao lado do mapfile):

```bash
tail -f /mnt/backup/disk-sdb.map.log 2>/dev/null || tail -f /mnt/backup/disk-sdb.log
```

### Passada 2 - I/O direto, re-tentativa das areas ruins

```bash
sudo ddrescue -d -f -r 3 /dev/sdb /mnt/backup/disk-sdb.img /mnt/backup/disk-sdb.map
```

- `-d` usa I/O direto (ignora cache), reduz false positives em midia instavel.
- `-r 3` tenta cada bloco ruim 3 vezes antes de desistir.

### Passada 3 - granularidade fina para areas teimosas (opcional, destrutiva no mapa)

```bash
sudo ddrescue -d -f -c 1 -r 1 /dev/sdb /mnt/backup/disk-sdb.img /mnt/backup/disk-sdb.map
```

- `-c 1` le 1 setor por tentativa, o que destrava controladoras USB/flash que travam em leitura multi-setor.
- Custa muito mais tempo e pode aumentar o desgaste.

### Passada 4 - trim (somente se a area nao interessa)

```bash
sudo ddrescue -d -f -c 1 -t /dev/sdb /mnt/backup/disk-sdb.img /mnt/backup/disk-sdb.map
```

- `-t` pula blocos de 1 MiB que contem erro, deixando buracos.
- Use **somente** quando ja extraiu o que importa e o restante nao tem valor.

### Resume

```bash
sudo ddrescue -f /dev/sdb /mnt/backup/disk-sdb.img /mnt/backup/disk-sdb.map
```

Sempre com o **mesmo** mapfile. Ele guarda o historico de todas as passadas.

### Verificacao do clone

```bash
ls -lh /mnt/backup/disk-sdb.img
sudo ddrescuelog -l /mnt/backup/disk-sdb.map          # resumo do progresso
sudo ddrescuelog -t /mnt/backup/disk-sdb.map | tail -n 40   # areas com erro
sudo cmp -n 1M /dev/sdb /mnt/backup/disk-sdb.img && echo "primeiro MiB identico"
```

## Fase 3 - Analise da imagem (somente leitura)

```bash
# Loop device somente leitura, com varredura de particoes
sudo losetup --find --show --read-only --partscan /mnt/backup/disk-sdb.img
# -> /dev/loop0

sudo blkid /dev/loop0
sudo wipefs -n /dev/loop0
sudo parted -s /dev/loop0 print
sudo fdisk -l /dev/loop0
```

### Montagem estritamente read-only

```bash
# ext4: norecovery impede o replay do journal (que ESCREVE)
sudo mkdir -p /mnt/rec
sudo mount -o ro,norecovery /dev/loop0p1 /mnt/rec

# XFS: norecovery tambem evita replay de log
sudo mount -o ro,norecovery /dev/loop0p1 /mnt/rec

# NTFS via ntfs-3g: leitura somente
sudo mount -t ntfs3 -o ro /dev/loop0p1 /mnt/rec

# Desmontar
sudo umount /mnt/rec
```

Nao use `mount -o ro` sozinho em ext4: o kernel ainda pode replayar o journal no momento da montagem.

### Listagem de arquivos sem montar (opcional, maxima seguranca)

```bash
sudo debugfs -R "ls -l /" /dev/loop0p1     # ext4, somente leitura
sudo dumpe2fs -h /dev/loop0p1 2>/dev/null | head -30
sudo xfs_info /dev/loop0p1
sudo ntfsinfo -m /dev/loop0p1
```

### Reconstrucao de particoes (na imagem, nunca na origem)

```bash
sudo testdisk /mnt/backup/disk-sdb.img        # interface interativa
# ou a partir do backup do GPT:
sudo sgdisk --load=/caminho/gpt-backup.bin /dev/loop0   # grava na imagem
```

Alternativa nao interativa para GPT destruido:

```bash
sudo sgdisk -p /mnt/backup/disk-sdb.img
sudo sgdisk -z /mnt/backup/disk-sdb.img        # zera apenas na IMAGEM
```

## Fase 4 - Copia de trabalho e reparo

O reparo so pode ocorrer em uma copia. Escolha a estrategia:

```bash
# a) Copia simples (consome o dobro do espaco)
sudo cp --sparse=always /mnt/backup/disk-sdb.img /mnt/backup/disk-sdb-work.img

# b) Overlay copy-on-write (btrfs no destino)
sudo btrfs subvolume create /mnt/backup/work
sudo btrfs subvolume snapshot /mnt/backup/disk-sdb.img /mnt/backup/work/snapshot

# c) Overlay qcow2 + NBD (nao duplica os dados)
sudo qemu-img create -f qcow2 -F raw -b /mnt/backup/disk-sdb.img /mnt/backup/overlay.qcow2
sudo qemu-nbd --connect=/dev/nbd0 /mnt/backup/overlay.qcow2
sudo losetup --find --show --partscan /dev/nbd0
```

### ext4

```bash
# Checagem sem alterar nada
sudo e2fsck -fn /dev/loop0p1

# Reparo (apenas na copia de trabalho)
sudo e2fsck -f -y /dev/loop0p1
```

### XFS

```bash
# Diagnostico
sudo xfs_repair -n /dev/loop0p1

# Reparo (na copia)
sudo xfs_repair /dev/loop0p1
```

### NTFS

```bash
# ntfsfix faz apenas reparo superficial (nao recupera arquivos)
sudo ntfsfix /dev/loop0p1
sudo ntfs-3g -o ro /dev/loop0p1 /mnt/rec

# Recuperacao de arquivos apagados (ntfs-3g)
sudo ntfsundelete /dev/loop0p1
```

### Carving quando os metadados nao servem

```bash
sudo mkdir -p /mnt/rec/carved
sudo photorec /d /mnt/rec/carved /dev/loop0p1
# ou a partir da imagem completa:
sudo photorec /d /mnt/rec/carved /mnt/backup/disk-sdb.img
```

Photorec recupera por assinatura de arquivo; ignora a arvore de diretorios e as permissoes. Use `testdisk` primeiro: e mais rapido e preserva a estrutura.

## Fase 5 - Extracao e validacao

```bash
# Copiar os arquivos recuperados para fora da imagem
sudo cp -a /mnt/rec/. /mnt/backup/extraidos/

# Verificacao de integridade
cd /mnt/backup/extraidos
find . -type f -exec sha256sum {} + > ../hashes-extraidos.sha256
sha256sum -c ../hashes-extraidos.sha256
```

Compare a lista de arquivos com o que o usuario espera. Reporte lacunas explicitamente.

## Fase 6 - Relatorio

```markdown
# Recuperacao: /dev/sdb

## Origem
- /dev/sdb - ST500LM030-2E717 - serial XXXX - 500 GB - HDD 512e
- Evidencia inicial: [resumo SMART + kernel]

## Destino
- /mnt/backup/disk-sdb.img em /dev/sdc2 (520 GB livres)
- Mapfile: /mnt/backup/disk-sdb.map

## Progresso da clonagem
- Bytes copiados: 498.2 GB / 500 GB (99.6%)
- Setores irrecuperaveis: 1.842 (0,0004%) - areas [faixas]
- Passadas executadas: 1, 2, 3

## Analise na imagem
- Tabela particoes: reconstruida a partir de [metodo]
- Particoes: 1 (NTFS, 465 GB) montada read-only em /mnt/rec
- Arquivos visiveis: 128.402 | Recuperados: 128.377 | Percentes: 25

## Acoes que exigiram autorizacao
- [passo] - [autorizado por quem/ quando]

## Pendencias
- [ ] Testar a integridade dos arquivos com hash
- [ ] Copiar os dados para um destino final (nuvem/NAS)
- [ ] Substituir o disco (Nao reaproveitar em producao)
```

---

## Casos especiais

### Falha mecanica terminal - o firmware nao inicializa

Sintoma tipico: ao ligar, **2 cliques** seguidos de movimento continuo do braco
de leitura que **cessa sozinho**; `smartctl -i` devolve `INQUIRY failed`;
`hdparm -I` vem vazio; o kernel reporta `Read Capacity failed` e `0 sectors`;
`/sys/block/<dev>/size` = 0. O IDENTIFY devolvendo identificacao contraditoria
(ex.: `lsblk` diz Seagate e `vpd_pg80` diz Western Digital) indica ROM / service
area corrompida.

**Nao ha clonagem possivel: sem o IDENTIFY nao existe capacidade enderecavel
para o kernel.** A saida correta nao e tentar com mais forca, e **parar**.

```bash
# Teste unico e de baixo impacto (IDENTIFY nao move a cabeca; 1 MB no maximo)
sudo bash scripts/controlled_read_test.sh --source /dev/sdb --dest-dir /mnt/rec
```

O script aborta antes de qualquer acesso a midia se o IDENTIFY nao responder.

Protocolo:

1. **Desligue a energia** apos o teste e **nao religue**. Cada power-on com a
   cabeca sem pista e desgaste real e reduz a janela de recuperacao.
2. **Nao** rode `badblocks`, `ddrescue`, `fsck`, `hdparm --repair`, spray
   congelante, calor, nem "ajuste de capacidade".
3. Se o dado for **irreplicavel**, primeiro **procure copias existentes** em
   outros discos, notebooks, nuvem, e-mail e NAS. A busca e somente leitura e
   nao gasta o drive falho:
   ```bash
   sudo bash scripts/find_copies.sh --list
   sudo bash scripts/find_copies.sh --device /dev/sdc3 --content \
       --keywords "INSS,aposentadoria,<nome do cliente>"
   ```
   Copia **integral** encerra o caso (destrave o drive em e-waste). Copia
   **parcial** reduz o escopo do laboratorio ao que falta.
4. Se o dado for **irreplicavel** e nao houver copias, encaminhe para
   **laboratorio de recuperacao** (head stack swap exige doador com mesmo
   modelo e firmware; reflash de ROM exige a imagem exata). Roteiro completo de
   handoff, perguntas obrigatorias ao laboratorio e faixas de custo:
   `docs/lab-handoff-checklist.md`.
5. Se o dado for **substituivel**, aceite a perda e destrave o e-waste. Nao
   reutilize o drive: um disco que clica nao e confiavel nem como rascunho.

### SSD / NVMe com TRIM ativo

Arquivo apagado com `discard` ativo pode ja ter virado zeros no NAND ou foi descartado pelo garbage collector. **Nao ha recuperacao por software.** Se o dispositivo ainda esta montado, a primeira acao e **desmontar ou desligar**, antes de qualquer investigacao. Vale o mesmo para NVMe: `nvme smart-log` pode mostrar `media_errors` mas o dado original nao existe mais.

### SMR (Seagate SMR / WD Blue SMR)

A reordenacao interna de blocos torna a leitura nao sequencial muito mais lenta e pode causar travamentos. Use `-c 1` no ddrescue se a clonagem travar e considere `ddrescue` em `-b 512`.

### RAID por software (mdadm)

```bash
#LER, nunca recriar
sudo mdadm --examine --scan --verbose
sudo mdadm --assemble --readonly --scan
cat /proc/mdstat
sudo mdadm --detail /dev/md127
```

Em caso de array degradado, `mdadm --create` **apaga** a assinatura dos membros e destroi as chances de remontagem. Se a remontagem falhar, clone os **membros** individualmente e use `mdadm --assemble --readonly` sobre as imagens.

### ZFS

```bash
sudo zpool import
sudo zpool import -R /mnt/zfs -o readonly=on <pool>   # importa somente leitura
sudo zfs list -t snapshot
```

### Btrfs

```bash
sudo btrfs device show /dev/sdb1
sudo btrfs scrub start -r /mnt/rec            # -r = somente leitura (sem reparo)
sudo btrfs restore /mnt/rec /dev/sdb1        # restaura metadados
```

Cuidado: `btrfs scrub start` **sem** `-r` repara e escreve. `btrfs restore` escreve no destino, o que e aceitavel porque o destino e a copia.

### Cartao SD / pendrive

Controladora flash often fails in blocks larger than one sector and may hang:

```bash
sudo ddrescue -d -f -c 1 -r 1 /dev/sdb /mnt/backup/flash.img /mnt/backup/flash.map
```

Nao use `flashboot`/`flashrom` para "recuperar" cartao: ambos gravam no dispositivo e podem formatar a midia. Flashrom so deve ser usado para leitura de firmware de controlador, em opcao de fabrica.

### iSCSI / NFS / NAS

Nao e midia local: a falha e de rede, target ou backend. Use `storage-provisioning-tuning` para a parte de armazenamento do backend e as ferramentas do proprio software (ZFS/Btrfs/mdadm no servidor). Nao tente `ddrescue` sobre um alvo de rede.

---

## Checklist de espaco e hardware

```bash
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS
df -hT /mnt/backup
sudo smartctl -i /dev/sdc                # destino tambem precisa estar saudavel
```

- Destino: >= capacidade da origem (+ 10% de folga para a copia de trabalho).
- Imagem de 500 GB em ext4 com block size 4 KiB: confirme o suporte a arquivo grande (`df -T`).
- Velocidade: USB 3.0 entrega ~100-150 MB/s; um HDD de 500 GB leva de 1 a 2 horas. Em rede, o gargalo e a rede.
- Energia: disco USB sem alimentacao externa e a causa mais comum de queda no meio da clonagem.

## Checklist de autorizacao

Antes de cada fase que escreva, apresente:

1. Origem identificada por **caminho + modelo + serial + capacidade**.
2. Destino identificado por **caminho + filesystem + espaco livre**.
3. Volume de dados e o tempo estimado.
4. O que acontece se a clonagem falhar no meio (retomada via mapfile).
5. Pergunta explicita de autorizacao, com a opcao de cancelar.

## Dependencias

```bash
sudo apt install gddrescue testdisk e2fsprogs xfsprogs ntfs-3g util-linux qemu-utils
```

## Skills relacionadas

- Antes de recuperar: `disk-diagnostics-health` (classificar a falha).
- Para o destino do backup: `backup-contingency-planning`.
- Depois de recuperar: `storage-provisioning-tuning` para montar o destino de forma resiliente.
