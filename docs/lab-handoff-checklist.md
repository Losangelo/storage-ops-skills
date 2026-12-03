# Handoff para laboratorio de recuperacao de dados

Roteiro para quando o diagnostico local ja encerrou em "falha terminal" e o
valor dos dados justifica um servico profissional. Use este documento para:
1. nao perder informacao na conversa com o laboratorio;
2. evitar que o drive sofra tentativas desnecessarias antes da avaliacao.

## 1. Identificacao do drive (preencha antes de ligar)

| Campo | Valor | Como obter |
| --- | --- | --- |
| Fabricante | Seagate | rotulo |
| Familia | Barracuda 500GB | rotulo |
| Modelo | ST500DM002 | rotulo |
| Codigo de firmware | | `smartctl -i` (se responder) ou rotulo |
| Serial | | rotulo (ex.: Z2E71V5Q) |
| Capacidade | 500 GB (976.773.168 setores de 512 B) | rotulo |
| Formato | 2.5" SATA, 5400 rpm | rotulo |
| Origem do dado | Windows 7 (NTFS) | historico do dono |

**Foto do rotulo**: tire 2 fotos (frente e verso) com o serial legivel. O
laboratorio usa o serial para identificar o lote de firmware.

## 2. Sintomas observados (transcreva isto)

```
Ao ligar: 2 cliques seguidos de movimento continuo do braco de leitura,
          que cessa sozinho apos alguns segundos (loop de recalibracao).

smartctl -i /dev/sdb  -> "Smartctl open device failed: INQUIRY failed"
hdparm -I /dev/sdb    -> sem retorno (vazio)
hdparm -g /dev/sdb    -> geometry = 0/255/63, sectors = 0, start = 0
smartctl -x /dev/sdb  -> sem telemetria SMART

Kernel (dmesg/journalctl):
  sd 1:0:0:0: [sdb] Read Capacity(16) failed: hostbyte=DID_BAD_TARGET  Sense not available
  sd 1:0:0:0: [sdb] Read Capacity(10) failed: hostbyte=DID_BAD_TARGET  Sense not available
  sd 1:0:0:0: [sdb] 0 512-byte logical blocks: (0 B/0 B)
  sd 1:0:0:0: [sdb] detected capacity change from 18014398509481983 to 0
  I/O error, dev sdb, sector 0 op 0x0:(READ)   (+ setores 1, 4, 5)
  Dev sdb: unable to read RDB block 0
  sdb: unable to read partition table

Identificacao inconsistente lida pelo sistema:
  lsblk MODEL                  -> ST500LM030-2E717 (Seagate)
  /sys/block/sdb/device/vpd_pg80 -> WDEPN8KD (Western Digital)
  rotulo                        -> ST500DM002 (Seagate)
```

O mesmo device devolveu **tres identificacoes diferentes** em campos
distintos do mesmo IDENTIFY: indicio de ROM / service area corrompida.

## 3. O que JÁ foi feito (e o que NAO foi)

| Feito | Nao feito (importante para o laboratorio) |
| --- | --- |
| ~3 power-ons | **Nao** foi aberto o drive |
| Leituras de IDENTIFY (sem seek) | **Nao** houve nenhuma escrita no disco |
| Probe nao chegou a ser executado | **Nao** rodou badblocks, fsck, mkfs, hdparm --repair |
| Diagnostico 100% via comandos de controller | **Nao** rodou nenhum scanner de superficie |
| Evidencias salvas em arquivo | **Nao** usou spray congelante / calor |
| Drive **removido fisicamente** e guardado desligado | **Nao** tentou formatar, particionar ou "ajustar capacidade" |

Esta informacao e valiosa: o laboratorio sabe que a midia **nao** foi
contaminada por tentativas caseiras e que o desgaste e minimo.

## 4. Antes de contratar: buscar copias existentes

O laboratorio so se justifica se o dado nao existir em outro lugar. Esta busca
e **read-only** e pode ser feita em qualquer disco, notebook ou servidor -
**antes** de religar o drive falho e antes de pedir orcamento.

Regra de ouro: **cada power-on do drive falho e desgaste real**. O tempo nao
esta correndo contra voce enquanto o disco estiver desligado e guardado.

### 4.1 Onde procurar (checklist)

- [ ] **Outros discos desta maquina** (HDs internos, externos, pendrive).
- [ ] **Outras maquinas do escritorio** e notebooks que uso no trabalho.
- [ ] **Servidor / NAS / rede da firma**: pasta compartilhada, backup, snapshot.
- [ ] **Nuvem**: OneDrive, Google Drive, Dropbox, Nextcloud, Mega, pCloud.
- [ ] **E-mail**: anexos enviados e recebidos. Busque pelo **nome do cliente**,
      **numero do processo** e **tipo de documento**, nao so por "peticao".
- [ ] **Mensagens**: WhatsApp, Telegram, grupos de trabalho com anexos.
- [ ] **Backup do Windows 7 original**: shadow copies (VSS), Windows Backup,
      imagem de sistema. Se o PC original ainda liga, bootsafe-lo e verifique.
- [ ] **Pendrive / cartao SD** usado em cartorio, audiencia ou cliente.
- [ ] **Planilha de controle de processos** (Excel/CSV) - se existir, ela
      mesma lista o que era esperado estar no disco.

### 4.2 Como buscar nos outros discos (somente leitura)

Linux:

```bash
# Por nome: PET, RECURSO, APOSENTADORIA, BENEFICIO, CNIS, etc.
sudo find /media /mnt -xdev \( -iname '*peti*' -o -iname '*recurso*' \
  -o -iname '*aposentadoria*' -o -iname '*beneficio*' -o -iname '*cnis*' \
  -o -iname '*tpa*' -o -iname '*procura*' \) -print 2>/dev/null | head -100

# Por conteudo textual (em PDF/DOCX/ODT use pdftotext/unzip antes)
rg -il --hidden --no-messages 'INSS|aposentadoria por idade|auxilio por-doenca' /media /mnt 2>/dev/null | head -50
```

Windows:

```cmd
REM Everything (Everythingsearch.com) - indexa por nome, e o mais rapido
REM Alternativa nativa, sem indice:
dir C:\*beneficio* /s /b
dir C:\*.pdf /s /b | findstr /i cliente
```

### 4.3 Criterio de decisao

| Resultado da busca | Decisao |
| --- | --- |
| Copia **integral** encontrada | Encerrar: nenhuma contratacao. Destrave o drive em e-waste. |
| Copia **parcial** (falta ex.: calculo de revisao, anexos, procuração) | Laboratorio **somente** se a parte faltante for insubstituivel. Diga ao laboratorio o que já existe - assim o orcamento cobre so o que falta. |
| **Nenhuma** copia | Laboratorio e o unico caminho. Insista em "sem recuperacao, sem cobranca". |

### 4.4 O que catalogar do conteudo perdido

Antes de ligar para o laboratorio, liste o que o disco continha, mesmo de
memoria. Ajuda a priorizar setores e a estimar o escopo:

- Nome de cada **cliente** (pastas) e o tipo de servico (peticao inicial,
  recurso, revisao de calculo, pedido de beneficio).
- Volume aproximado: "X clientes, Y peticoes, Z planilhas".
- Formatos: `.doc/.docx`, `.xls/.xlsx`, `.pdf`, pastas com anexos digitalizados.
- Se havia **software de calculo** (planilha com formulas proprietary) - diga
  qual, porque o laboratorio pode precisar reconstruir o formato.
- Se havia **assinatura digital** ou arquivos `.p7s` (perder a chave e perder
  o arquivo: avise antes).

## 5. Perguntas obrigatorias ao laboratorio

1. **Qual o diagnostico tecnico de voces?** (esperado: falha de head stack
   associada a ROM/service area corrompida - identifique se confirmam).
2. **O procedimento sera head stack swap, reflash de ROM, ou ambos?**
   - Head stack swap exige **disco doador com o mesmo modelo E mesma revisao
     de firmware**. O doador precisa estar 100% saudavel.
   - Reflash de ROM exige a imagem exata de firmware. Se a ROM do drive
     falhou, pode ser necessario extrai-la do doador.
3. **Qual a chance realista de recuperar os dados do perfil do usuario**
   (`Documents`, `Desktop`, `Downloads`) e **quanto tempo** leva?
4. **Quanto custa, e a politica de cobranca?** Insista em
   **"sem recuperacao, sem cobranca"**. Pergunte se o preco do doador e
   incluido e se o doador e devolvido.
5. **Que dados sao irrecuperaveis?** Peca um relatorio do que foi
   recuperado e do que nao foi (faixas de setores irrecuperaveis).
6. **Os arquivos recuperados sao entregues como estao?** Pergunte se ha
   opcao de **imagem de disco** (particao NTFS completa) em vez de apenas
   os arquivos soltos. A imagem e o que permite montar, repairing e
   extrair de forma mais flexivel.
7. **Existe prazo/condicao de devolução se eu nao quiser prosseguir?**
8. **Quanto tempo o drive fica com voces?** Se nao houver recuperacao,
   **exija a devolucao do drive** - nao aceite "doacao" nem "destruicao".

### Custo realista (ordem de grandeza, Brasil, 2025/2026)

| Servico | Faixa tipica |
| --- | --- |
| Diagnostico inicial | R$ 150 a R$ 400 (as vezes gratuito/free se nao houver recuperacao) |
| Head stack swap em 2.5" de consumo | R$ 900 a R$ 2.500+ |
| Reflash de ROM | R$ 400 a R$ 1.200 |
| Disco doador (peca) | R$ 150 a R$ 600 |

⚠️ **Muitos laboratorios nao trabalham 2.5" de consumo** - concentram-se em
3.5" enterprise. Se recusarem, procure quem faca **head transplant** ou
consulte servicos de **refurbish de HDD**.

⚠️ **Calcule o criterio de decisao antes de ligar**: se os arquivos nao sao
irreplicaveis (estao no OneDrive/Google Drive, ou sao movies que voce tem
outro lugar), o custo do laboratorio provavelmente excede o valor dos dados.
Nesse caso, aceite a perda e compre um disco novo.

## 6. O que NAO autorizar

| Nao autorize | Por que |
| --- | --- |
| "Teste de superficie" / "scan completo" antes do orcamento | gasta desgaste com o drive ainda nao aberto |
| Formatacao, particionamento, "ajustar capacidade" | destroi a unica chance de dados |
| Head parking / "reset da posicao da cabeca" a cada tentativa | cada tentativa e desgaste real |
| Doacao ou destruicao do drive em caso de fracasso | voce pode querer a recuperacao depois |
| Envio do doador sem backup do doador | se o seu drive falhar, o doador vira o unico recurso |

## 7. Checklist de transporte

- [ ] Embale em bolsa anti-estatica ou, na falta, em papel metalico com o
      drive envolvido em papel (evita ESD).
- [ ] Nao congele e nao esquente para transporte.
- [ ] Proteja contra impacto: nunca transporte solto dentro da mochila.
- [ ] Anote data, hora e quem esta transportando.
- [ ] Guarde as fotos do rotulo e as evidencias (`smartctl-identify.txt`,
      `hdparm-identify.txt`, log do kernel) junto do drive.

## 8. Se houver recuperacao parcial

Quando os dados voltarem:

```bash
# 1) Trabalhe SEMPRE sobre copia, nunca no original devolvido
sudo cp --sparse=always /mnt/lab/disco.img /mnt/rec/work.img

# 2) Se for imagem de particao NTFS, monte somente leitura
sudo mkdir -p /mnt/rec/win
sudo mount -o ro /mnt/rec/work.img /mnt/rec/win

# 3) Extraia o perfil do usuario
rsync -a --no-perms "/mnt/rec/win/Users/USUARIO/Documents/" ~/recuperado/Documents/
rsync -a --no-perms "/mnt/rec/win/Users/USUARIO/Desktop/"   ~/recuperado/Desktop/
rsync -a --no-perms "/mnt/rec/win/Users/USUARIO/Downloads/" ~/recuperado/Downloads/

# 4) Valide
cd ~/recuperado && find . -type f -exec sha256sum {} + > ../hashes.sha256
sha256sum -c ../hashes.sha256 | grep -v ": OK" || echo "todos os hashes conferem"
```

Se o laboratorio entregar **apenas arquivos soltos**, exija o **relatorio de
setores irrecuperaveis** para saber o que pode faltar.

## 9. Encerramento sem recuperacao

Se nao houver recuperacao:

- Exija a **devolucao do drive** (nao aceite doacao).
- Descarte em **e-waste** / coleta de lixo eletronico da sua cidade
  (Prefeitura/Logistica Reversa). Nao descarte em lixo comum.
- Registre o incidente em `docs/incident-runbook.md` (preenchido localmente,
  fora do Git) e, se quiser, a **versao generica** do caso no runbook publico
  `docs/runbook-sdb-recuperacao-pastas.md`.
