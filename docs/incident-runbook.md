# Modelo de runbook de incidente de armazenamento

Preencha um por incidente. Guarde em local privado: pode conter serial, label, nome de arquivo e dados do cliente.

---

## 1. Identificacao

| Campo | Valor |
| --- | --- |
| Data/hora | |
| Operador | |
| Host | |
| Dispositivo (`/dev/...`) | |
| ID estavel (`/dev/disk/by-id/...`) | |
| Modelo | |
| Serial | |
| Capacidade | |
| Tipo (HDD/SSD/NVMe/USB/SD) | |
| Setor logico / fisico | |
| Rotacional | |
| Transmissao | |
| Montado em | |

## 2. Sintoma relatado

> Descricao literal do usuario, sem interpretacao.

## 3. Evidencia passiva (read-only)

Coletada com `scripts/collect_disk_snapshot.sh --device <dev>`:

| Fonte | Achado |
| --- | --- |
| `lsblk` (capacidade, rotacional, transporte) | |
| `wipefs -n` (assinaturas) | |
| `parted print` (tabela de particoes) | |
| SMART `Reallocated_Sector_Ct` | |
| SMART `Current_Pending_Sector` | |
| SMART `Reported_Uncorrect` | |
| SMART `Offline_Uncorrectable` | |
| SMART `UDMA_CRC_Error_Count` | |
| SMART `Command_Timeout` | |
| NVMe `media_errors` / `critical_warning` / `percentage_used` | |
| Erros de I/O no kernel (24h) | |
| Reset de link / UAS abort | |
| Capacidade reportada `0 B` | |

## 4. Classificacao

| Classe | Descricao | Marcada |
| --- | --- | --- |
| A | Midia saudavel, problema logico | [ ] |
| B | Cabo, porta, energia ou bridge USB | [ ] |
| C | Degradacao fisica de midia | [ ] |
| D | Dispositivo indisponivel (capacidade 0 B / timeout) | [ ] |

**Justificativa:** _(evidencia que sustenta a classe)_

**Risco de perda de dados:** alto / medio / baixo - _(motivo)_

## 5. Acoes executadas (todas)

| # | Comando exato | Autorizado por | Resultado |
| --- | --- | --- | --- |
| 1 | | | |

Regra: nada entra nesta tabela sem estar marcado como autorizado.

## 6. Acoes proibidas neste incidente

- [ ] `fsck`/`e2fsck`/`xfs_repair`/`ntfsfix` no dispositivo original
- [ ] `mkfs.*`, `wipefs` sem `-n`, `parted mklabel`, `sgdisk --zap-all`
- [ ] `mdadm --create` em array existente
- [ ] `dd if=origem of=destino` com paths trocados
- [ ] Montagem em escrita do dispositivo com falha

## 7. Plano de recuperacao

| Fase | Acao | Destino | Autorizado |
| --- | --- | --- | --- |
| 0 | Snapshot da falha | | [ ] |
| 1 | Isolamento (umount / device mask) | | [ ] |
| 2 | Clone ddrescue (passadas 1-3) | | [ ] |
| 3 | Analise read-only da imagem | | [ ] |
| 4 | Copia de trabalho + reparo | | [ ] |
| 5 | Extracao e validacao por hash | | [ ] |

**Espaco necessario:** >= capacidade da origem (+10% para a copia de trabalho)

**Destino:** _(caminho, filesystem, espaco livre, saude do disco de destino)_

## 8. Resultado

| Item | Valor |
| --- | --- |
| Setores irrecuperaveis | |
| Percentual copiado | |
| Arquivos recuperados | |
| Arquivos verificados por hash | |
| Lacunas conhecidas | |

## 9. Pendencias

- [ ] Backup verificado em destino externo
- [ ] Substituicao do disco (nao reaproveitar em producao)
- [ ] Alerta de proximidade do SMART configurado
- [ ] Revisao daspoliticas de backup (ver `backup-contingency-planning`)
- [ ] Relatorio final entregue ao solicitante
