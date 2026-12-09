# Dados do estudo de caso

Tabelas CSV (separador `;`, UTF-8) do período de 03/11 a 04/12/2026, com a versão 1.0 da ferramenta. Estão anonimizadas: não há nomes de arquivo, caminhos, número de série nem horário do dia (só datas; nos testes de escrita, "manha" ou "tarde").

## Registros da vigia e do Windows

Gerados por `ferramentas/gerar_dados.ps1` a partir dos arquivos de controle da vigia e do log de eventos.

| Arquivo | Conteúdo |
|---|---|
| `eventos_por_dia.csv` | resets do controlador (stornvme, evento 129) e operações de E/S acima de 30 s no volume do sistema, por dia; dia sem linha = zero eventos |
| `saude_vigia.csv` | cada verificação: modo, tamanho da amostra, % de arquivos antigos lentos, medianas de leitura e volume renovado |
| `vigia_rajadas.csv` | cada rajada da vigia: arquivos trocados, arquivos na fila, GB trocados e gravados, motivo do fim |
| `vigia_renovado_por_dia.csv` | rajadas, arquivos e GB renovados por dia |
| `vigia_amostras_lentas.csv` | arquivos lentos de cada amostra: velocidade, data de gravação, categoria e extensão |
| `vigia_pulos_registrados.csv` | arquivos pulados pela vigia, por tipo de pulo e categoria |
| `renovacoes_por_dia_historico.csv` | arquivos registrados por dia no histórico de renovação |

## Diagnóstico manual

Tabelas `relatorio_*.csv`, transcritas do relatório de diagnóstico, que não é publicado porque contém dados pessoais. A primeira linha de cada uma diz a seção e a data de origem.

| Arquivo | Conteúdo |
|---|---|
| `relatorio_leitura_por_idade.csv` | leitura sem cache de 181 arquivos grandes, pelo mês em que o dado foi gravado |
| `relatorio_antes_depois_fase2.csv` | os mesmos arquivos antes e depois da troca por cópia |
| `relatorio_fases_renovacao.csv` | as fases da renovação manual, antes da vigia |
| `relatorio_medicao_final_13nov.csv` | medição de controle depois da renovação manual |
| `relatorio_durabilidade_19nov.csv` | leitura dos arquivos renovados uma semana depois |
| `relatorio_escrita_diagnostico.csv` | testes de escrita do início do diagnóstico |
| `relatorio_smart.csv` | leituras do SMART/Health do NVMe |

Os gráficos saem de `ferramentas/gerar_figuras.py` (só biblioteca padrão do Python), que grava os SVGs em `docs/figuras/`.
