---
name: disk-diagnostics-health
description: "Diagnostico de saude de discos HDD, SSD, NVMe, USB e SD em modo estritamente somente leitura, usando SMART (smartctl), logs NVMe (nvme-cli), journalctl/dmesg, wipefs -n e badblocks -s. Use quando o usuario relatar disco lento, erros de I/O, cliques, ruido, disco que nao monta, particao RAW, aviso SMART, desgaste, setores pendentes, perda de capacidade, ou antes de qualquer fsck, chkdsk, particionamento ou formatacao. Palavras-chave: disco com problema, HD quebrado, SMART, bad sectors, I/O error, nvme, storage diagnostics, triagem de disco."
---

# Disk Diagnostics and Health Audit

Triagem **fisica e logica, sem escrita**, para classificar a falha antes de qualquer reparo. A saida e um diagnostico com evidencia e um plano de acao com gate de autorizacao.

## Quando usar

- Suspeita de falha de disco: lentidao, erros de I/O, cliques, BIOS nao detecta, capacidade reportada como `0 B`.
- `smartctl` reporta aviso, setores pendentes, reallocados ou desgaste.
- Particao aparece RAW, o sistema nao monta, ou o `dmesg` mostra `I/O error`, `reset link`, `blk_update_request`.
- Antes de `fsck`, `chkdsk`, `parted`, `mkfs`, `mdadm --create`, `lvcreate`.
- Avaliar HDD (SATA/SAS), SSD (SATA/NVMe), cartao SD, pendrive ou enclosure USB.

## Regra de ouro

> Nesta skill **nenhuma operacao escreve no dispositivo**. Todo comando e de leitura.
> Se a triagem indicar degradacao fisica, a proxima skill e `data-recovery-forensics` - nao `fsck`.

Comandos proibidos nesta skill (aparecem aqui apenas para o agente saber nao executar):

```text
fsck -y / fsck -a          e2fsck -y / e2fsck -p    xfs_repair
ntfsfix                   badblocks -w             mkfs.*
wipefs (sem -n)           hdparm --repair-sector    sgdisk --zap-all
parted mklabel            pvcreate / vgcreate / lvcreate    mdadm --create
dd if=<origem> of=/dev/<alvo>          # inverte source/destino e apaga o alvo
```

Se o usuario pedir "arruma o disco" durante esta fase, entregue o diagnostico e o plano, e pergunte pela autorizacao da proxima fase.

## Gate de autorizacao

- **Fases 1-5 (leitura)**: podem ser executadas direto, pois nao alteram dados. Ainda assim, avise antes de comandos que conversam muito com o disco (badblocks completo, SMART self-test longo), porque eles forcam a superficie do disco e podem destabilizar um dispositivo em decomposicao.
- **Fases 6+ (escrita)**: sempre proposing comandos numerados, com risco e pergunta explicita. Nao execute antes da resposta.

Formato do pedido de autorizacao:

```text
Proponho o passo 2 (releitura do SMART com log completo).
Alvo: /dev/sdb (confirmado por serial 6VYBFMTQ, ST500LM030-2E717, 500 GB).
Risco: leitura apenas; aumenta o tempo de atividade do disco.
Autoriza executar? (sim/nao)
```

---

## Fase 1 - Enumeracao e topologia (zero escrita)

Objetivo: saber **qual** disco e **como** ele esta conectado. Rodar primeiro, sempre.

```bash
# Panorama: nome, modelo, serial, tamanho, rotational, transporte, tamanhos de setor
lsblk -o NAME,MODEL,SERIAL,SIZE,ROTA,TRAN,PHY-SEC,LOG-SEC,FSTYPE,MOUNTPOINTS

# Detalhe de um alvo especifico
lsblk -O /dev/sdb

# Caminho estavel por serial (evita confundir /dev/sdb de hoje com o de amanha)
ls -l /dev/disk/by-id/ | grep -i <MODELO_OU_SERIAL>

# Estado de montagem e uso
findmnt --source /dev/sdb
findmnt --target /dev/sdb
sudo fuser -vm /dev/sdb
```

Interprete:

- `PHY-SEC != LOG-SEC` => disco **512e** (ex.: 4096/512). Disco com `PHY-SEC=4096 LOG-SEC=4096` => **4Kn nativo**.
- `ROTA=1` => HDD; `ROTA=0` => SSD/NVMe.
- `TRAN=sata` + `ROTA=1` => disco mecânico com ponte USB: SMART costuma ficar inacessivel e os resets de link sao comuns.
- `SIZE=0B` => **falha grave de enumeracao**: a controladora nao consegue ler o capacidad. Ver Fase 6, classe D.
- Sem `MODEL`/`SERIAL` => cabo, energia ou controladora. Nao e "corrupcao de filesystem".

Energia (discos USB/SATA presos via bridge podem cair em "power state"):

```bash
cat /sys/block/sdb/device/state 2>/dev/null
cat /sys/block/sdb/device/../../state 2>/dev/null
```

## Fase 2 - Assinaturas e estrutura (leitura pura)

```bash
# Assinaturas de filesystem/tabela (a flag -n e o que mantem isso read-only)
sudo wipefs -n /dev/sdb
sudo wipefs -n /dev/sdb1

# Tabela de particoes lida pelo kernel
sudo parted -s /dev/sdb print
sudo fdisk -l /dev/sdb
sudo sfdisk -d /dev/sdb

# GPT: tabela completa e backup
sudo sgdisk -p /dev/sdb
sudo sgdisk -b /dev/sdb          # backup da GPT para .sgdisk-bak (leitura)

# Identificacao de filesystem
sudo blkid /dev/sdb /dev/sdb1
sudo file -s /dev/sdb1

# UUID e tipo de cada particao do sistema
lsblk -f
```

Observacoes:

- `wipefs -n` **apenas relata**; sem `-n` ele **apaga** a assinatura. Use sempre `-n` na triagem.
- `sgdisk -b` grava um arquivo de backup do GPT **no diretório atual**, nao no disco. Guarde-o junto do log: e a forma mais barata de reconstruir a tabela depois.
- GPT tem dois headers (inicio e fim). Mesmo com o primario corrompido, o secundario costuma estar intacto e o `sgdisk -p` pode mostrar isso.

## Fase 3 - SMART e telemetria de controladora

### HDD e SSD SATA

```bash
sudo smartctl -x /dev/sdb                 # tudo: atributos, logs, auto-teste
sudo smartctl -a /dev/sdb                 # se -x nao for suportado
sudo smartctl -H /dev/sdb                 # apenas o veredito de saude
```

Atributos que definem a triagem (valores vendor-specific; compare **delta** e **raw value**):

| ID | Atributo | Significado |
| --- | --- | --- |
| 5 | Reallocated_Sector_Ct | Setores realocados = superficie danificada |
| 187 | Reported_Uncorrect | Erros de leitura nao corrigiveis |
| 188 | Command_Timeout | Falha de energia/comando, nao necessariamente midia |
| 197 | Current_Pending_Sector | Setor instavel aguardando remapeamento |
| 198 | Offline_Uncorrectable | Dano de superficie nao recuperavel |
| 199 | UDMA_CRC_Error_Count | **Erro de cabo/porta**, nao de midia |
| 202 | Percent_Lifetime_Start | Esgotamento de reserva (via SMART mais novo) |

SSD: 177 `Wear_Leveling_Count`, 231 `SSD_Life_Left`, 233 `Media_Wearout_Indicator`, 202 `Percent_Lifetime_Start`, 183 `Runtime_Bad_Block`.

**Regras de leitura:**

- SMART "PASSED" **nao exclui** falha. Disco com SMART limpo e superficie com bad sectors continua quebrado; SMART so mede o que a controladora conhece.
- `Reallocated > 0` **e** `Pending > 0` = degradacao real -> classe C.
- `UDMA_CRC` alto com midia limpa = classe B (cabo/porta).
- `Current_Pending_Sector > 0` com `Reallocated = 0` costuma ser **setor nao lido que nao pode ser remapeado** -> disco precisa sair da producao.

### NVMe

```bash
sudo nvme smart-log /dev/nvme0
sudo nvme error-log /dev/nvme0
sudo nvme id-ctrl /dev/nvme0
sudo nvme id-ns /dev/nvme0
```

Criticos: `critical_warning` (bit 0 = spare abaixo do limite, bit 1 = temperatura, bit 2 = confiabilidade degradada), `media_errors`, `num_err_log_entries`, `percentage_used`, `available_spare` / `available_spare_threshold`, `unsafe_shutdowns`, `media_and_data_integrity_errors`.

### USB, SD e enclosures

```bash
sudo smartctl -x -d sat /dev/sdb        # USB-SATA
sudo smartctl -x -d usbjmicron /dev/sdb # JMicron
sudo smartctl -x -d sntasmedia /dev/sdb
sudo smartctl -x -d sntrealtek /dev/sdb
sudo smartctl -x -d sntjmicron /dev/sdb
```

Se a bridge bloquear SMART, o diagnostico rely em:

```bash
dmesg -T | tail -n 100
journalctl -k -b --no-pager | tail -n 200
```

Enclosure barato mascara SMART e cria timeouts falsos. Quando o disco for HDD/SSD interno, recomende **conexao direta** na porta SATA da placa, sem USB, antes de qualquer conclusao.

### SMART em RAID (SAS/HBA)

```bash
sudo smartctl -x -d megaraid,0 /dev/sdb
sudo smartctl -x -d sat+megaraid,0 /dev/sdb
ls /dev/sd* | while read d; do sudo smartctl -i "$d"; done
```

## Fase 4 - Logs do kernel e do sistema

```bash
sudo journalctl -k -b --no-pager | grep -iE "ata|sd[a-z]|nvme|scsi|usb|mmc|i/o error|blk_update|reset|uncorrect|medium error|uas|drbd|md" | tail -n 150
sudo dmesg -T | tail -n 100
journalctl -b --no-pager -p err..alert | tail -n 100
```

Padroes e significado:

| Padrao | Leitura |
| --- | --- |
| `blk_update_request: I/O error, dev sdb, sector N` | Leitura falhou no setor N |
| `ata...: error: UNC` (uncorrectable) | Setor irrecuperavel |
| `ata...: failed command: READ` | Controladora perdeu o comando |
| `link reset`, `COMRESET`, `hard resetting link` | Cabo, energia ou controlador; repete com contagem crescente = problema fisico de conexao |
| `rejecting I/O to offline device` | Dispositivo removido do bus (queda de energia) |
| `uas_eh_abort_handler` / `uas_zap_pending` | Enclosure USB SCSI sem suporte a reset: emulate dispositivo por USB-UAS |
| `medium error` / `medium error timeout` | Midia com defeito |
| `task ... blocked for more than 120 seconds` | I/O travado, possivel disco travado (head stall) |
| `EXT4-fs error`, `XFS ... I/O error` | Consequencia do hardware, nao a causa |

**Contagem temporal** importa: `journalctl -k --since "-24h"` mostra a evolucao do problema. Um unico erro e ruido; dezenas por hora sao degradacao.

## Fase 5 - Superficie e latencia (somente se a midia parecer saudavel)

> So execute se: SMART sem `Current_Pending_Sector`, sem `Offline_Uncorrectable`, sem cliques/head crash e o dispositivo nao for `/dev/sdb` com capacidade `0 B`.
> Essa fase **estressa a midia**. Em disco com duvida, prefira `ddrescue` (que faz o mesmo trabalho e ainda salva os dados).

```bash
# Auto-teste curto da controladora (le SMART log; nao escreve no usuario)
sudo smartctl -t short /dev/sdb
sudo smartctl -l selftest /dev/sdb

# Varredura read-only: -s le e escreve na saida padrao; NUNCA use -w
sudo badblocks -sv /dev/sdb
```

Ajustes por geometria:

```bash
# Em 512e, o tamanho de leitura deve ser multiplo do setor logico
sudo badblocks -sv -b 512 /dev/sdb
# Em 4Kn
sudo badblocks -sv -b 4096 /dev/sdb
```

Mediacao de latencia (sem escrita):

```bash
sudo dd if=/dev/sdb of=/dev/null bs=1M count=200 iflag=direct status=progress
```

Cuidado: `of=/dev/null` e seguro. `of=/dev/sdb` destrói o disco.

### Cartoes SD / flash USB

Mídia flash nao tem SMART nem bad sectors mapeados. Diagnostico se resume a:

```bash
sudo journalctl -k -b --no-pager | grep -iE "mmc|usb|uas|reset|I/O error"
lsusb -t                       # velocidade do link e caminho de energia
sudo usb-devices | sed -n '1,120p'
```

Sintoma tipico: controlador aceita o dispositivo e falha ao ler alguns blocos, ou "apaga" setores quando o host faz/TRIM. Leitura e o unico caminho seguro.

## Fase 6 - Classificacao e arvore de decisao

```text
                        +---------------------------+
                        | smartctl / nvme-cli       |
                        | reporta capacidade 0 B?   |
                        +---------------------------+
                          sim |            | nao
                              v            v
                    +-----------------+  +------------------+
                    | Classe D        |  | midia com erro?  |
                    | Handshake/      |  +------------------+
                    | controladora    |    sim |         | nao
                    +-----------------+        v         v
                              +---------+ +-----------+ +-----------+
                              | Classe C | | Classe C | | Classe B |
                              | Midia    | | Logica /  | | Cabo /   |
                              | degradada| | metadados | | energia  |
                              +---------+ +-----------+ +-----------+
                                    |
                                    v
                         data-recovery-forensics
                        (imagem antes de reparo)
```

| Classe | Evidencia tipica | Diagnostico | Proximo passo |
| --- | --- | --- | --- |
| **A** | SMART limpo, midia ok, particao ausente ou FS corrompido | Logico | Backup, depois `storage-provisioning-tuning` para reparar tabela ou `data-recovery-forensics` para reconstruir em imagem |
| **B** | `UDMA_CRC_Error_Count` alto, resets de link, sem setores ruins | Interface/cabo/energia | Trocar cabo, porta, teste direto; reavaliar |
| **C** | `Pending > 0`, `Reallocated > 0`, `Reported_Uncorrect > 0`, `media_errors > 0`, `Offline_Uncorrectable > 0` | Degradacao fisica | **`data-recovery-forensics` imediatamente**; remover do uso; nao rodar fsck |
| **D** | Capacidade `0 B`, ausente do `lsblk`, timeout de identify, SMART inacessivel | Controladora/cabo/energia/PCB | Testar em outra porta/directo; se persistir, tratar como midia comprometida e clonar |

**Sintoma "sem particao, sem SMART, sem erro"**: o disco pode estar com a tabela GPT corrompida. Verifique se a midia responde: `dd if=/dev/sdb of=/dev/null bs=1M count=100 iflag=direct status=progress` (leitura pura). Se ler bem e nao houver tabela, e problema logico (classe A) e o backup do GPT (Fase 2) pode resolver.

## Fase 7 - Relatorio (formato obrigatorio de saida)

```markdown
# Diagnostico: /dev/sdb

## 1. Identidade do alvo
- Caminho: /dev/sdb (estavel: /dev/disk/by-id/ata-ST500LM030-2E717_XXXX)
- Modelo: ST500LM030-2E717 | Serial: XXXX | Capacidade: 500 GB
- Tipo: HDD 2.5" SATA | Rotacional: sim | Setores: 512 logico / 4096 fisico (512e)
- Conexao: SATA direta | Montado: nao | SMART: acessivel

## 2. Evidencia coletada
- SMART: reallocated=0 pending=0 uncorrect=0 udma_crc=120 offline_uncorrect=0
- Kernel: 37x "blk_update_request: I/O error, dev sdb, sector N" nas ultimas 24h
- Assinaturas: wipefs -n nao reporta tabela; parted print nao lista particoes

## 3. Classificacao
- Classe: C (degradacao de midia) / B (interface) / A (logica) / D (indisponivel)
- Justificativa: [evidencia que sustenta a classe]
- Risco de perda: [alto/medio/baixo] - [motivo]

## 4. O que NAO fazer
- Nao executar fsck/e2fsck/xfs_repair no original
- Nao montar em escrita
- Nao usar ddrescue com source e destino invertidos

## 5. Proximos passos propostos (com risco)
1. [comando] - [risco] - [o que verifies]
2. [comando] - [risco]

## 6. Autorizacao
Autoriza o passo 1? Confirme serial: XXXX
```

## Armadilhas classicas

1. **`badblocks -w`** corrompe o conteudo do disco. Use somente `-s` (read-only). Alias classico de acidente.
2. **`wipefs` sem `-n`** apaga a assinatura da tabela. Na triagem, sempre `-n`.
3. **`fsck` em disco com bad sectors** transforma corrupcao logica em perda fisica. Montar e fazer `fsck` e o caminho mais comum de perder tudo.
4. **SMART PASSED nao e atestado**. Controladoras muito worn-out zeram contadores.
5. **`/dev/sdb` muda de nome** entre boot e reconexao. Sempre working por serial (`/dev/disk/by-id/...`).
6. **Enclosure USB mascara e cria doencas falsas**. SMART inacessivel + resets de link em HDD interno costuma ser o cabo USB, nao a midia.
7. **`dd of=/dev/null` e seguro; `dd of=/dev/sdX` apaga.** Confira o `of=` duas vezes.
8. **SMR** (`ROTA=1` + modelo SMR, ex. Seagate SMR): leitura sequencial e rapida, leitura aleatoria e lenta; badblocks longo atrasa e agrava. Trate SMR com mais cuidado.
9. **TRIM em SSD/NVMe**: arquivo deletado com TRIM ativo ja virou zeros ou foi descartado pelo garbage collector. Nao ha recuperacao por software.
10. **`smartctl -t short` em disco travado** pode demorar e travar o barramento. Use `timeout 300`.

## Dependencias

```bash
sudo apt install smartmontools nvme-cli e2fsprogs parted gdisk util-linux
```

Ferramentas ausentes reduzem a cobertura do diagnostico: sem `smartctl` voce perde a telemetria de midia; sem `nvme-cli` perde o log de erro NVMe; sem `journalctl` perde o historico de I/O.

## Script auxiliar

Para coletar tudo isso de uma vez, de forma somente leitura e com protecao contra travamento:

```bash
bash scripts/collect_disk_snapshot.sh --device /dev/sdb
```

O script nao aceita dispositivo montado, nao escreve no alvo e salva as evidencias em `snapshots/<device>-<timestamp>/`. Revise o conteudo antes de compartilhar.

## Proximas skills

- Degradacao fisica confirmada -> `data-recovery-forensics`.
- Disco saudavel, mas preciso formatar/configurar -> `storage-provisioning-tuning`.
- Definir destino de backup antes de operar -> `backup-contingency-planning`.
