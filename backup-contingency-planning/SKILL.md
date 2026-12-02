---
name: backup-contingency-planning
description: "Arquitetura de backup e contingencia: destino local para imagens brutas, nuvem com criptografia no cliente (rclone crypt), backups incrementais com borg ou restic, verificacao de integridade, politica 3-2-1 e Telegram apenas como canal de alerta. Use para decidir onde guardar backup de disco, dumps e imagens, avaliar TeraBox ou Telegram como destino, ou montar rotina de backup verificavel. Palavras-chave: backup em nuvem, rclone, TeraBox, Telegram, borg, restic, 3-2-1, contingencia, offsite."
---

# Backup Contingency Planning

Decisao de **onde** guardar os dados, com criterio de custo, velocidade, privacidade e recuperabilidade. Esta skill planeja; a execucao de upload so ocorre com autorizacao.

## Quando usar

- Definir **onde** guardar backup de arquivos, dumps, imagens de disco e logs.
- Comparar destinos: disco externo, NAS, nuvem (com `rclone crypt`), TeraBox, Telegram.
- Montar rotina de backup incremental **verificavel** (borg, restic, rclone).
- Definir politica de retencao, 3-2-1 e teste de restauracao.
- Planejar a contingencia de um incidente de disco (destino da imagem de recuperacao).

## Gate de autorizacao

Esta skill e majoritariamente de **planejamento**: nada e enviado a terceiros sem confirmacao.

- Leitura de configuracao existente (`rclone config show`, `borg list`, `restic snapshots`) pode ser executada direto.
- **Criar** remoto, **inicializar** repositorio (`rclone config`, `borg init`, `restic init`) e **enviar** dados exigem autorizacao previa.
- Qualquer operacao que **apague** no destino (`--delete`, `rclone purge`, `borg delete`, `restic forget --prune`) exige autorizacao explicita e listagem do que sera removido.
- Nunca envie dados sensiveis sem cifrar no cliente antes (ver `rclone crypt`).
- Antes de qualquer upload, confirme: origem, tamanho, destino, cifragem e retencao.

Formato do pedido:

```text
Vou enviar 18,4 GB de /home/user/dados para crypt-backup:backup/dados.
Destino: clouddrive (criptografado com rclone crypt, senha fora do repo).
Comando: rclone copy /home/user/dados crypt-backup:backup/dados --stats 30s
Nao sera usado --delete, portanto nada e removido no destino.
Autoriza? (sim/nao)
```

## Pergunta central


O que o backup precisa ser?

| Tipo | Exemplo | Destino adequado |
| --- | --- | --- |
| Imagem bruta de disco (500 GB) | `disk-sdb.img` | **Local rapido** (disco externo/NAS). Nuvem so como copia secundaria |
| Backup incremental de arquivos | Documents, fotos, repos | Nuvem com `rclone crypt` + `borg`/`restic` |
| Dump de banco | `pg_dump`, `mysqldump` | Nuvem (com criptografia) e local |
| Log/relatorio de incidente | SMART, dmesg | Local e, se preciso, Telegram |
| Alerta de falha | "clone terminou com 3 erros" | Telegram (webhook do bot) |

Misturar esses casos e o erro mais comum: tentar enviar uma imagem de 500 GB para um servico de mensagens ou um drive consumidor com throttling agressivo.

---

## Resposta direta sobre TeraBox e Telegram

### TeraBox

- **Nao ha backend oficial do rclone para TeraBox.** A afirmacao de que "dados podem ser enviados via rclone para o TeraBox" e incorreta sem um wrapper nao suportado e instavel. Verifique `rclone listremotes` e a documentacao atual antes de assumir suporte.
- Plano gratuito tem throttling, limite de transferencia e risco de bloqueio de conta. Nao e confiavel para backup verificavel.
- **Pode** servir como armazenamento opaco e manual de arquivos que voce ja cifra localmente, desde que voce aceite nao ter verificacao automatica e nao poder depender da disponibilidade.
- Nunca envie dados sensivos sem cifrar antes (ver `rclone crypt` abaixo).

### Telegram

- **Nao e storage de blocos nem filesystem.** Tem limite de tamanho por arquivo (tipicamente 50 MB na API de bot, 2 GB no upload manual) e limite de taxa.
- Bots e contas usadas como storage massivo sao barrados. O risco real e **perder o acesso aos dados**, nao o tamanho.
- Excelente para: alerta, resumo de relatorio, arquivo de log pequeno, hash de verificacao.
- Ruim para: imagem de disco, backup incremental, qualquer coisa de onde voce dependa de restaurar.

### Recomendacao

```text
Camada 1 (obrigatoria, local)  -> disco externo / NAS local, espaco >= origem
Camada 2 (offsite, automatica) -> nuvem com rclone crypt + rclone check
Camada 3 (opcional, barata)    -> TeraBox manual, so para material cifrado e nao critico
Alertas (sempre)               -> Telegram bot / script de saida
```

---

## Arquitetura recomendada

```text
   [Origem]
      |  (borg/restic/rclone, incremental, cifrado)
      v
 [Local espelho] ----> [Nuvem cifrada] ----> [Verificacao + alerta]
   rapido, grande        backup offsite         rclone check + Telegram
```

### Politica 3-2-1 ajustada

- **3** copias dos dados (original + 2 backups).
- **2** medios distintos (disco local + nuvem; nao dois discos do mesmo modelo no mesmo gabinete).
- **1** copia offsite (nuvem, nao no mesmo rack).
- Complemento: **1** copia testada periodicamente (restore de teste trimestral).

### Cifragem no cliente (obrigatoria antes de sair da maquina)

```bash
# Instalar
sudo apt install rclone

# Configurar remoto cifrado (criptografa em transito e em repouso)
rclone config
# N) New remote
# Name: crypt-backup
# Storage: crypt
# Remote: (o remoto de nuvem, ex.: b2, drive, onedrive, s3, webdav)
# Password / obscured password: <senha forte, guardada no gerenciador de senhas>
# Password 2: <senha de ofuscacao>
```

Checklist de cifragem:

- A senha do `rclone crypt` **nao** fica no repo e nao vai para o GitHub. Use o gerenciador de senhas do sistema (`pass`, `keepassxc`, `1Password`, `Bitwarden`).
- `rclone config` cria `rclone.conf` com senhas **ofuscadas** (nao criptografadas). Proteja com `chmod 600` e, melhor, mantenha a config fora do repositorio (`RCLONE_CONFIG` apontando para `~/.config/rclone/rclone.conf`).
- Perder a senha do `crypt` significa perder **todos** os dados da nuvem. Guarde-a em dois lugares.
- Alternativa com criptografia por chave publica: `age` + `rclone crypt` nao se misturam; use `rclone crypt` + `rclone config password` ou `age` isolado.

### Comandos de uso (somente leitura no destino e escrita na nuvem)

```bash
# Sincronizar (nao apaga no destino sem --delete; com --delete apaga em DESTINO)
rclone sync /home/user/dados crypt-backup:backup/dados --stats 30s --log-file=~/rclone-sync.log

# Checagem de integridade (compara origem e destino, sem alterar nada)
rclone check crypt-backup:backup/dados --one-way --stats 30s

# Listar o que existe na nuvem
rclone lsf crypt-backup:backup/dados --recursive | head -50
rclone size crypt-backup:backup/dados
```

Cuidado com `--delete`: em `rclone sync`, apaga o que foi removido **no destino**. Teste sempre com `--dry-run` antes:

```bash
rclone sync /home/user/dados crypt-backup:backup/dados --dry-run
```

### Backups incrementais (melhor que sincronizar tudo)

```bash
# Borg (deduplicado, comprime, criptografado por padrao)
sudo apt install borgbackup
borg init --encryption=repokey-blake2 ~/.borg/dados
borg create ~/.borg/dados::{user}::{hostname}::{now} ~/dados
borg list ~/.borg/dados
borg extract ~/.borg/dados::"arquivo" --destination /tmp/restauracao
borg check ~/.borg/dados

# Restic (semelhante, bom para S3/B2/Google Drive)
sudo apt install restic
export RESTIC_REPOSITORY="s3:s3.amazonaws.com/bucket/backups"
export RESTIC_PASSWORD_FILE=~/.restic-password
restic init
restic backup ~/dados --tag dados
restic snapshots
restic check --read-data-subset=5%     # verifica integridade real de uma amostra
```

### Verificacao de integridade

Sem verificacao, backup e apenas uma copia com data no nome.

```bash
# Hash local do arquivo compactado
sha256sum backup-$(date +%F).tar.zst > backup-$(date +%F).sha256
sha256sum -c backup-$(date +%F).sha256

# Borg
borg check --repository-only ~/.borg/dados
borg check ~/.borg/dados

# Restic
restic check --read-data            # le e verifica todos os blocos (lento, faca periodicamente)

# rclone
rclone check crypt-backup:backup/dados --one-way
```

Politica minima:

| Item | Frequencia |
| --- | --- |
| `rclone check` / `borg check --repository-only` | Semanal |
| `restic check --read-data-subset` | Mensal |
| Restore de teste (extrair arquivos reais e abrir) | Trimestral |
| Copia offsite completa (full backup) | Mensal |

## Telegram como canal de alerta

### Bot de notificacao

```bash
# Criar bot via @BotFather e obter o token (guarde no gerenciador de senhas)
export TELEGRAM_BOT_TOKEN="<token>"
export TELEGRAM_CHAT_ID="<id>"
```

Script de alerta (crie em `scripts/`, nunca com token no repo):

```bash
#!/usr/bin/env bash
set -euo pipefail

MESSAGE="${1:-}"
: "${TELEGRAM_BOT_TOKEN:?token nao configurado}"
: "${TELEGRAM_CHAT_ID:?chat id nao configurado}"

curl -sS -X POST "https://api.telegram.org/bot${TELEGRAM_BOT_TOKEN}/sendMessage" \
  --data-urlencode "chat_id=${TEGRAM_CHAT_ID}" \
  --data-urlencode "text=${MESSAGE}" \
  --data-urlencode "disable_web_page_preview=true" >/dev/null
```

Exemplo de uso apos uma clonagem:

```bash
bash scripts/notify.sh "Clone de /dev/sdb concluido: 99.6% copiado, 1842 setores irrecuperaveis"
```

Alternativa sem bot: e-mail (Postfix local + `mail`), Mattermost, Slack webhook, ntfy.sh, Gotify. Para infraestrutura local, **ntfy** e uma boa opcao: sem conta, sem bot, so `curl -d "mensagem" https://ntfy.sh/topico`.

## Plano de contingencia para imagens de disco

```text
1. Clone local (ddrescue)  -> /mnt/backup/disk-sdb.img   [obrigatorio, rapido]
2. Verificacao local       -> sha256sum + teste de montagem read-only
3. Cifra local             -> age/zstd antes de qualquer upload
4. Upload (opcional)       -> rclone crypt / rclone copy para nuvem
5. Verificacao remota      -> rclone check
6. Alerta                  -> Telegram/ntfy com hash e tamanho
```

Tamanho da imagem x nuvem:

| Origem | Imagem | Envio em 20 Mbps | Observacao |
| --- | --- | --- | --- |
| HDD 500 GB | ~500 GB | ~3,5 dias | So faz sentido com link dedicado ou upload noturno |
| SSD 1 TB | ~1 TB | ~7 dias | Prefira backup incremental de arquivos, nao imagem |
| Dump de DB 20 GB | 20 GB | ~2,5 h | Cabivel com rclone crypt |

Regra pratica: **imagem de disco quase nunca deve ir para nuvem como backup primario**. O custo de tempo e de espaco nao compensa. Use a nuvem para o backup incremental dos **dados**, e o disco externo para a **imagem de recuperacao**.

## Checklist de decisao

Antes de escolher um destino, responda:

- [ ] Qual e o tamanho do conjunto de dados?
- [ ] Quanto tempo de downtime e aceitavel na restauracao?
- [ ] O dado pode sair da maquina? (LGPD, NDA, cliente)
- [ ] Qual e o custo maximo mensal aceitavel?
- [ ] A solucao e **verificavel** (checagem automatica)?
- [ ] E capaz de **restaurar** em caso de desastre do provedor?
- [ ] O provedor tem SLA e historico de incidentes?

## Armadilhas classicas

1. **Backup sem restore testado**: nao e backup, e uma hope.
2. **Cifrar no servidor**: o provedor ainda consegue ler. Cifre no cliente.
3. **`rclone sync --delete` sem `--dry-run`**: apaga versoes antigas no destino.
4. **Credencial do rclone no repo**: use variavel de ambiente ou arquivo `rclone.conf` com `chmod 600` fora do Git.
5. **Telegram como storage**: perda de acesso e o modo de falha mais comum.
6. **Confiar em "espaco ilimitado" de plano gratuito**: limites mudam sem aviso.
7. **Upload direto do dump sem cifrar**: dado sensivel exposto ao provedor e a rede.
8. **Fazer backup so do servidor, nao do workstation**: o laptop costuma sumir primeiro.
9. **Ignorar a largura de banda de upload**: um plano de 1 Gbps down costuma ter 20 Mbps up.
10. **Backup em disco do mesmo tipo do original**: dois discos do mesmo lote falham na mesma janela.

## Dependencias

```bash
sudo apt install rclone borgbackup restic age zstd
```

## Skills relacionadas

- Recuperacao a partir de uma imagem: `data-recovery-forensics`.
- Definir o destino local de imagem: `storage-provisioning-tuning`.
- Triagem do disco antes de tudo: `disk-diagnostics-health`.
