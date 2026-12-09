# ssd-refresh-por-copia

**Renovação de dados por cópia, no espaço do usuário, para um SSD que perde velocidade de leitura nos dados antigos. Inclui o diagnóstico, a ferramenta e os dados de campo de cerca de quatro semanas de uso (03/11 a 04/12/2026).**

*English summary below. A edição completa em inglês está em [ssd-copy-refresh](https://github.com/grandinoenzo-tech/ssd-copy-refresh).*

> ⚠️ **Use por sua conta e risco.** A rotina regrava arquivos seus. Faça *backup* completo e conferido antes e leia o [guia](docs/guia_da_vigia.md). Nunca rode testes de escrita num SSD que já está travando.

## O problema

Um SSD NVMe de consumo sem DRAM (KLEVV CRAS C910G 1 TB, controlador Realtek RTS5772DL, firmware VF201C82), usado como disco do sistema no Windows 11, passou a travar o computador. Foram 61 resets do controlador e 353 operações de E/S acima de 30 s em 30 dias, além de telas azuis. O SMART dizia "saudável", com 0 erros e 1% de desgaste. Não havia firmware novo, nem canal de garantia no país do usuário, nem resposta do suporte, e o drive precisou continuar em uso.

A causa: **dados gravados há mais de 5–10 semanas eram lidos a 7–40 MB/s**, com cauda de latência típica de *read-retry*, enquanto uma cópia nova dos mesmos bytes lia a 4,2 GB/s. A coleta de lixo do drive precisa reler esses dados lentos, e a escrita desaba até o Windows desistir e resetar o controlador.

## A solução

1. **Regravar no mesmo lugar não resolveu.** Copiar o arquivo para um arquivo novo e trocar o original resolveu: os mesmos arquivos, com o mesmo conteúdo (SHA-256 igual), passaram de 22–49 MB/s para 2 683–2 764 MB/s.
2. **Troca segura** (`scripts/substituir_por_copia.ps1`): cópia, conferência SHA-256 sem cache, *flush* a cada 128 MB, `ReplaceFile`, guardas de FileId, ChangeTime, EA e *hardlink*, datas restauradas, *backup* apagado só no ciclo seguinte e recuperação de interrupções.
3. **Vigia** (`scripts/rotina_ssd.ps1 -Modo Vigia`, instalada por `scripts/instalar_rotina.ps1`):
   - trabalha só com o PC ocioso;
   - mede uma amostra por dia e renova só se ≥ 5% dos arquivos antigos lerem abaixo de 300 MB/s;
   - faz rajadas de até 1,5 GB ou 4 000 arquivos, com até 13 min de descanso entre elas;
   - para sozinha diante de reset do controlador.

## Resultados (03/11 a 04/12/2026, versão 1.0)

| Medida | Antes | Depois |
|---|---|---|
| Leitura de arquivos antigos | 22–300 MB/s, p99 de 4 KB em 3,2 ms | 2 247–3 241 MB/s, p99 de 0,12–0,24 ms |
| Arquivos antigos lentos na amostra | 35% | 10,3% (antes da onda seguinte de envelhecimento) |
| Resets do controlador | 252 em 96 dias (2,6 por dia) | 2 em 23 dias (0,09 por dia) |
| E/S acima de 30 s | 353 em 29 dias | 20 em 23 dias |
| Arquivos renovados | — | ~353 mil (226 GB, ~4,4% da escrita do período), nenhum perdido |

As tabelas com esses dados estão em [`dados/`](dados/LEIA-ME.md). O estudo de caso completo, com método, limitações e ameaças à validade, será publicado aqui mais tarde.

O defeito **continua**: isto contorna, não conserta. A troca do drive segue sendo a solução definitiva.

## Relação com outras ferramentas

A ideia de *refresh* não é nova:
- ***refresh* periódico no firmware:** caso Samsung 840 EVO, 2014–2015;
- **regravação por setor:** DiskFresh, SpinRite 6.1;
- **renovação por cópia de arquivos guiada pela velocidade:** [ColDataRefresh](https://github.com/infrost/ColDataRefresh), 2024.

O que este projeto acrescenta é a segurança da troca com o sistema em uso (`ReplaceFile`, SHA-256 relido do disco sem cache, guardas de identidade, *backup* adiado, recuperação de interrupções) e a operação contínua, que respeita o tempo ocioso e o ritmo de um controlador instável.

## Como usar

Requisitos:
- Windows 10 ou 11 com PowerShell 5.1;
- volume NTFS;
- *backup* completo;
- pelo menos 30 GB livres.

```powershell
# 1) diagnóstico, só leitura: conta resets e lê o SMART/Health do NVMe
powershell -ExecutionPolicy Bypass -File .\scripts\diagnostico\contar_resets_nvme.ps1
powershell -ExecutionPolicy Bypass -File .\scripts\diagnostico\ler_smart_nvme.ps1

# 2) verificação, só leitura: mede arquivos antigos e recentes e grava saude_ssd.csv
powershell -ExecutionPolicy Bypass -File .\scripts\rotina_ssd.ps1 -Modo Verificar

# 3) simulação: mostra o que seria renovado, sem gravar nada
powershell -ExecutionPolicy Bypass -File .\scripts\rotina_ssd.ps1 -Modo Renovar -Simular

# 4) instalar a vigia (PowerShell como administrador)
powershell -ExecutionPolicy Bypass -File .\scripts\instalar_rotina.ps1
```

Acompanhe pelo `rotina_status.txt` na pasta do repositório. Passo a passo e significado dos avisos: [docs/guia_da_vigia.md](docs/guia_da_vigia.md). Para desinstalar: `instalar_rotina.ps1 -Remover`.

## Versões

- **1.1** (09/12/2026): descanso cheio depois de rajadas com muitos arquivos ou demoradas, rajadas de no máximo 4 000 arquivos e limpeza do *backup* de arquivos ocultos.
- **1.0** (04/12/2026): a versão usada no estudo de caso.

Detalhes em [CHANGELOG.md](CHANGELOG.md).

## Estrutura

| Pasta | Conteúdo |
|---|---|
| `scripts/` | troca segura, vigia, instalador, limpeza de sobras do `ReplaceFile` |
| `scripts/diagnostico/` | leitura por idade, detalhe de um arquivo, resets, SMART (todos só leitura) |
| `docs/` | guia da vigia |
| `dados/` | dados anonimizados (CSV) do estudo de caso, só com datas |
| `ferramentas/` | geração dos dados e dos gráficos (`gerar_dados.ps1`, `gerar_figuras.py`, só biblioteca padrão) |

## Como citar

Veja [CITATION.cff](CITATION.cff). O DOI do Zenodo será acrescentado numa *release* futura.

## Licença

Código: [MIT](LICENSE). Texto e dados: [CC BY 4.0](LICENSE-docs.md).

---

## English summary

A DRAM-less consumer NVMe SSD (Realtek RTS5772DL, firmware VF201C82) used as a Windows system drive froze the machine repeatedly. Data older than 5–10 weeks read at 7–40 MB/s, with a read-retry latency tail, while a fresh copy of the same bytes read at 4.2 GB/s. SMART reported nothing. No firmware fix, regional warranty channel or vendor reply was available.

Rewriting files in place did not help. Copying them to new files and atomically replacing the originals did. This repository contains:
- the safe file-level replacement tool (SHA-256 verification without cache, `ReplaceFile`, identity guards, deferred backup deletion, interruption recovery);
- an idle-time "watchdog" that samples old files daily and refreshes data only when slowness is detected;
- anonymized field data from about four weeks of use.

Over 24 days (manual pass, then the watchdog) about 353k files (226 GB) were refreshed with no data loss. Controller resets dropped from 2.6 to 0.09 per day and 30-second I/O stalls became 14× rarer. Use at your own risk, and only with a verified backup. The scripts here are in Portuguese; the English edition of the whole project is [ssd-copy-refresh](https://github.com/grandinoenzo-tech/ssd-copy-refresh).
