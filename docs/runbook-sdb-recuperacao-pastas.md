# Runbook: recuperacao de pastas de usuario em `/dev/sdb` (Seagate 500 GB)

Caso concreto: disco Seagate 2.5" de 500 GB, previamente com Windows 7.
Objetivo do operador: recuperar `Documents`, `Desktop` e `Downloads` do perfil
do usuario, **sem** clonar o disco inteiro.

## 0. O que ja esta estabelecido (evidencia coletada)

```
sd 1:0:0:0: [sdb] Read Capacity(16) failed: hostbyte=DID_BAD_TARGET  Sense not available
sd 1:0:0:0: [sdb] Read Capacity(10) failed: hostbyte=DID_BAD_TARGET  Sense not available
sd 1:0:0:0: [sdb] 0 512-byte logical blocks: (0 B/0 B)
sd 1:0:0:0: [sdb] detected capacity change from 18014398509481983 to 0
I/O error, dev sdb, sector 0 op 0x0:(READ)          (+ setores 1, 4, 5)
Dev sdb: unable to read RDB block 0
sdb: unable to read partition table
```

| Fonte | Valor | Significado |
| --- | --- | --- |
| `lsblk` MODEL | `ST500LM030-2E717` (Seagate) | Contradiz o rotulo `ST500DM002` |
| `/sys/block/sdb/device/vpd_pg80` | `WDEPN8KD` (Western Digital) | **Terceiro** modelo, de outro fabricante |
| `sysfs size` | `0` | Capacidade zero para o kernel |
| `blockdev --getpbsz/--getss` | falha | Sem geometria exposta |
| Smartctl | `Permission denied` (sem root) | Falta a telemetria |

Conclusao provisoria: **Classe D** - o disco nao entrega leitura confiavel nem
capacidade. A hipotese "geometria errada a ser ajustada" e uma das tres
hipoteses a testar (ver Fase 1), mas nao a unica, e nao a mais provavel.

---

## Fase 1 - Geometria e capacidade: os tres cenarios

Rode com root. Todos os comandos abaixo sao de **leitura**, exceto o do Cenario A.

```bash
sudo smartctl -x /dev/sdb       # telemetria completa + "User Capacity"
sudo hdparm -I /dev/sdb         # identificacao ATA (firmware, modelo,Features)
sudo hdparm -N /dev/sdb         # estado do HPA: max sectors / current sectors
sudo blockdev --getpbsz --getss /dev/sdb
```

### Cenario A - HPA ativa com current sectors errado (CAPACIDADE FIXAVEL)

```
* max sectors    = 976773168/976773168
* current sectors = 122097152/976773168      <- HPA estrangulando o disco
```

Isto explica "o Windows ve um tamanho errado" **e** e corrigivel:

```bash
# ESCREVE nos registradores de capacidade do firmware (nao toca na area de dados)
sudo hdparm -N p976773168 /dev/sdb
sudo hdparm -N /dev/sdb          # confere: current sectors deve ser 976773168
```

Risco: baixo para os dados (e um comando de *features*, nao de escrita de
midia), mas so e seguro com o disco em conexao estavel e apos descartar
cabo/porta. Com firmware corrompido, pode nao ter efeito.

Observacao importante: HPA/DCO **so podem reduzir** a capacidade. Um HPA que
"mostrasse 7 TB" seria fisicamente impossivel num drive de 500 GB. Portanto, se
o Windows mostra 7 TB, **nao e HPA** - e leitura corrompida de firmware.

### Cenario B - Capacidade correta mas disco ainda falha no LBA 0 (DADOS RECUPERAVEIS)

```
User Capacity: 500,107,862,016 bytes [500 GB]
hdparm -I: reporta ST500DM002 corretamente, sem erros
```

Entao o problema e midia (setores ruins no comeco), nao geometria. Caminho:
Fase 2 (montar read-only) e, se nao montar, Fase 3 (clone direcionado).

### Cenario C - IDENTIFY corrompido (SEM CORRECAO POR SOFTWARE)

```
smartctl -x: "Smartctl open device: /dev/sdb failed" OU
hdparm -I: modelo/serial invalidos OU
smartctl: user capacity = 0 bytes
```

Aqui a ROM/service area do firmware esta danificada. Nao existe comando de
usuario que "configure" a capacidade: o firmware e quem mente, e nao ha
reflash de firmware para disco de consumo Seagate. O caminho e Fase 3
(clonagem do que ainda ler) e o disco vai para descarte.

---

## Fase 2 - Capacidade voltou: copia direta das pastas (caminho mais barato)

Se `hdparm -N` / `smartctl` mostrarem a geometria correta **e** o MBR/GPT
responder, o disco pode ser montado **somente leitura** e voce copia apenas o
que quer - sem imagem de 500 GB.

```bash
# 1) Verificar particoes (leitura)
sudo parted -s /dev/sdb print
sudo blkid /dev/sdb /dev/sdb1 /dev/sdb2

# 2) Montar somente leitura, sem replay de journal
sudo mkdir -p /mnt/win
sudo mount -o ro /dev/sdb1 /mnt/win         # NTFS via ntfs3/ntfs-3g

# 3) Localizar o perfil do usuario
ls /mnt/win/Users/

# 4) Copiar em uma unica passagem (disco falhando: evite releer)
mkdir -p ~/recuperado
rsync -a --no-perms --info=progress2 \
      "/mnt/win/Users/USUARIO/Documents/" ~/recuperado/Documents/
rsync -a --no-perms --info=progress2 \
      "/mnt/win/Users/USUARIO/Desktop/"   ~/recuperado/Desktop/
rsync -a --no-perms --info=progress2 \
      "/mnt/win/Users/USUARIO/Downloads/" ~/recuperado/Downloads/

# 5) Desmontar e validar
sudo umount /mnt/win
cd ~/recuperado && find . -type f -exec sha256sum {} + > ../hashes.sha256
```

Se o Windows 7 estava em particao "Recovery"/"System Reserved", a particao de
dados costuma ser a 2 (`/dev/sdb2`). Confira com `parted print` antes.

---

## Fase 3 - Capacidade continua quebrada: clone DIRECIONADO (so a regiao de dados)

Voce nao consegue escolher "pastas" no nivel de setores: a localizacao dos
arquivos depende da tabela de particoes e do MFT do NTFS. O que da para fazer
e **clonar so a regiao do disco que contem a particao de dados**, em vez dos
500 GB inteiros.

### 3.1 Probe de 64 MB (barato, recupera a tabela de particoes)

```bash
# O disco reporta 0 setores: o ddrescue leria um arquivo de 0 bytes.
# --use-dm expoe a capacidade real (976773168 setores) via device-mapper linear.
sudo bash scripts/clone_disk_image.sh \
    --source /dev/sdb \
    --dest-dir /mnt/rec \
    --tag sdb \
    --use-dm \
    --source-size-bytes 500107862016 \
    --probe-mb 64
```

### 3.2 Descobrir onde comeca a particao de dados

```bash
# A probe contem o MBR/GPT. Inspecione:
sudo parted -s /mnt/rec/sdb-probe64MB-*.img print
sudo testdisk /mnt/rec/sdb-probe64MB-*.img      # opcional, interativo
```

### 3.3 Clonar so a particao de dados

```bash
# Descobrir o inicio/tamanho da particao (le a tabela da imagem-probe)
bash scripts/make_partition_clone_args.sh /mnt/rec/sdb-probe64MB-*.img 1
# saida: --input-position-bytes 1048576 --size-bytes 499000000000 \
#         --extend-outfile-bytes 499000000000

# Clone restrito a esse trecho, com os argumentos acima
sudo bash scripts/clone_disk_image.sh \
    --source /dev/sdb \
    --dest-dir /mnt/rec \
    --tag sdb-dados \
    --use-dm \
    --source-size-bytes 500107862016 \
    --input-position-bytes 1048576 \
    --size-bytes 499000000000 \
    --extend-outfile-bytes 499000000000 \
    --analyze
```

O script recusa automaticamente: origem montada, origem=destino, mesmo serial,
espaco insuficiente, `ddrescue` nao-GNU e `-w` (fill mode).

Por que `-i`/`-s` e nao `--domain-mapfile`: o `--domain-mapfile` do ddrescue
exige um arquivo no **formato de mapfile** (linha de status + lista de blocos
marcados como `finished`), que nao e trivial de gerar a mao. As opcoes `-i`
(input-position), `-s` (size), `-o 0` (output-position) e `--extend-outfile`
fazem o mesmo de forma nativa, e sao o metodo recomendado pelo manual do
GNU ddrescue. Com `-o 0`, a particao e gravada no inicio da imagem, que fica
pronta para ser montada diretamente como sistema de arquivos.

### 3.4 Extrair as pastas da imagem

```bash
# A imagem ja e a particao: monte direto, sem loop/partition scan
sudo mkdir -p /mnt/rec/win
sudo mount -o ro /mnt/rec/sdb-dados-*.img /mnt/rec/win

ls /mnt/rec/win/Users/

rsync -a --no-perms --info=progress2 \
      "/mnt/rec/win/Users/USUARIO/Documents/" ~/recuperado/Documents/
rsync -a --no-perms --info=progress2 \
      "/mnt/rec/win/Users/USUARIO/Desktop/"   ~/recuperado/Desktop/
rsync -a --no-perms --info=progress2 \
      "/mnt/rec/win/Users/USUARIO/Downloads/" ~/recuperado/Downloads/

sudo umount /mnt/rec/win
```

Se a imagem for do disco inteiro (sem `-i`/`-s`), use o loop com `--partscan`:

```bash
sudo losetup --find --show --read-only --partscan /mnt/rec/sdb-dados-*.img
sudo blkid /dev/loop0p1
sudo mount -o ro /dev/loop0p1 /mnt/rec/win
# ...mesmos rsync do caso acima...
sudo umount /mnt/rec/win && sudo losetup -d /dev/loop0p1
```
Alternativa sem montar (util se o NTFS estiver inconsistente):

```bash
sudo ntfsfix -n /dev/loop0p1        # '-n' = diagnostico, sem escrever
sudo ntfsls   /dev/loop0p1 /Users/USUARIO/Documents
sudo ntfscp   /dev/loop0p1 /Users/USUARIO/Documents ~/recuperado/Documents
```

### 3.5 Se a particao de dados for quase o disco inteiro

Em Windows 7 o "C:" costuma ocupar quase tudo. A economia pode ser pequena
(450 GB em vez de 500 GB). Nesse caso, **clone o disco inteiro** - e o plano
mais simples e mais seguro, porque a imagem permite repetir quantas vezes
quiser.

---

## Fase 4 - Verificacao

```bash
cd ~/recuperado
find . -type f | wc -l
find . -type f -exec sha256sum {} + > ../hashes.sha256
sha256sum -c ../hashes.sha256 | grep -c "OK"
sha256sum -c ../hashes.sha256 | grep -v "OK" || echo "todos os hashes conferem"
```

Compare a contagem com o que o usuario lembra ter guardado. Reporte as
lacunas explicitamente em vez de dizer "recuperado com sucesso".

---

## O que NAO fazer (neste caso)

- **Nao** formatar, particionar, `mkfs`, `parted mklabel` ou `sgdisk --zap-all`
  antes de tentar a leitura - o MBR esta no LBA 0, justamente onde a leitura falha.
- **Nao** rodar `fsck`/`e2fsck`/`xfs_repair`/`ntfsfix` (com escrita) na origem.
- **Nao** usar `hdparm --makeodr-ready` ou `--repair-sector` (acelerador de
  quedas) - ambos **escrevem** na midia.
- **Nao** instalar hdparm de repositorio PPA antigo: o `hdparm --makeodr-ready`
  de versoes antigas tem um bug conhecido que pode gravar em setores aleatorios.
- **Nao** confiar em `smartctl` "PASSED" - SMART nao ve o que o firmware esconde.
- **Nao** clonar para um disco USB no mesmo adaptador/bridge da origem.
- **Nao** repetir a leitura do disco falho varias vezes: cada releitura forca
  a midia. Uma passagem com log de erros e melhor que tres passagens com copia
  parcial.

---

## Resumo do caminho

```text
Fase 0  Trocar cabo SATA e porta; confirmar spin-up        [custo zero]
          |
Fase 1  smartctl -x + hdparm -I + hdparm -N                [leitura]
          |
    +-----+-----------------------------------------+
    |                                           |
 Cenario A (HPA real)                    Cenario B/C
    |                                           |
 hdparm -N p976773168                   Fase 2: montar read-only
 (ajusta capacidade)                     e copiar as pastas direto
    |                                           |
    +------------> verificar leitura <-----------+
                        |
             falhou?  |  funcionou
                       |
             Fase 3: probe + clone direcionado
```

---

## Registro do incidente

Preencha `docs/incident-runbook.md` com os comandos executados, os resultados
brutos e a autorizacao de cada etapa.
