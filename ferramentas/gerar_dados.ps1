# Gera os dados anonimizados do artigo a partir dos registros do projeto.
# So LE os arquivos do projeto (pasta acima de artigo\) e so GRAVA dentro de artigo\02_evidencias\dados.
# Nenhum caminho pessoal, nome de usuario, numero de serie ou nome de documento sai daqui:
# caminhos viram categoria + extensao.
#   powershell -ExecutionPolicy Bypass -File gerar_dados.ps1 [-Projeto <pasta com rotina_log.txt e saude_ssd.csv>] [-Saida <pasta>]
# Sem -Projeto, sobe a partir desta pasta ate achar a pasta de controle da vigia (a que tem saude_ssd.csv).
param([string]$Projeto = '', [string]$Saida = '')
$ErrorActionPreference = 'Stop'
$proj = $Projeto
if (-not $proj) {
  $d = $PSScriptRoot
  while ($d -and -not (Test-Path -LiteralPath (Join-Path $d 'saude_ssd.csv'))) { $d = Split-Path -Parent $d }
  if (-not $d) { throw 'Nao achei saude_ssd.csv acima desta pasta; informe -Projeto.' }
  $proj = $d
}
$out = if ($Saida) { $Saida } elseif ((Split-Path -Leaf $PSScriptRoot) -eq 'ferramentas') { Join-Path (Split-Path -Parent $PSScriptRoot) 'dados' } else { Join-Path $PSScriptRoot 'dados' }
New-Item -ItemType Directory -Force -Path $out | Out-Null
$inv = [Globalization.CultureInfo]::InvariantCulture
$utf8 = New-Object Text.UTF8Encoding($false)
function Salva($nome, [string[]]$linhas) { [IO.File]::WriteAllLines((Join-Path $out $nome), $linhas, $utf8); "  $nome ($($linhas.Count - 1) linhas)" }

# categoria de um caminho, sem nada que identifique a pessoa
function Categoria([string]$p) {
  $q = $p.ToLowerInvariant()
  if ($q -like '*\program files\windowsapps\*') { return 'programas-windowsapps (protegido)' }
  if ($q -like '*\uv\cache\*' -or $q -like '*\.venv\*' -or $q -like '*\site-packages\*') { return 'bibliotecas-python (uv/venv)' }
  if ($q -like 'c:\program files*' -or $q -like 'c:\programdata\*') { return 'programas' }
  if ($q -like 'c:\windows\*') { return 'windows' }
  if ($q -like '*\appdata\*') { return 'dados-de-aplicativos (appdata)' }
  if ($q -like '*\desktop\*' -or $q -like '*\documents\*' -or $q -like '*\downloads\*' -or $q -like '*\pictures\*' -or $q -like '*\videos\*') { return 'dados-do-usuario' }
  return 'outros'
}
function Ext([string]$p) { $e = [IO.Path]::GetExtension($p).ToLowerInvariant(); if (-not $e -or $e.Length -gt 8) { return '(sem)' }; return $e }

"Gerando em $out"

# 1) saude medida pela vigia (o CSV original nao tem caminhos)
$s = @(Get-Content -LiteralPath (Join-Path $proj 'saude_ssd.csv') -Encoding UTF8)
Salva 'saude_vigia.csv' $s

# 2) renovacoes por dia (contagem de trocas registradas no historico)
$c = @{}
foreach ($l in [IO.File]::ReadLines((Join-Path $proj 'historico_renovacao.tsv'))) { if ($l.Length -ge 10) { $d = $l.Substring(0, 10); if ($c.ContainsKey($d)) { $c[$d]++ } else { $c[$d] = 1 } } }
Salva 'renovacoes_por_dia_historico.csv' (@('data;arquivos_registrados') + @($c.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1}' -f $_.Name, $_.Value }))

# 3) rajadas da vigia: data, arquivos trocados, fila da rajada, GB, motivo de parada
$log = @(Get-Content -LiteralPath (Join-Path $proj 'rotina_log.txt') -Encoding UTF8)
$raj = New-Object System.Collections.Generic.List[string]; $raj.Add('data;hora;trocados;na_fila;gb_trocados;gb_gravados;motivo')
$porDia = @{}
foreach ($l in $log) {
  if ($l -match '^(\d\d)/(\d\d) (\d\d:\d\d:\d\d) Vigia: rajada com (\d+) de (\d+) arquivos trocados, ([\d.]+) GB \(gravados ([\d.]+) GB\)\.(.*)$') {
    $g = @($Matches[0..8])   # copia antes do proximo -match, que sobrescreve $Matches
    $data = '2026-{0}-{1}' -f $g[2], $g[1]
    $mot = if ($g[8] -match 'Motivo do fim: (.*)$') { $Matches[1] -replace ';', ',' } else { 'fila ou lote concluido' }
    if ($mot -match '([A-Za-z]:\\.+)$') { $cam = $Matches[1]; $mot = $mot.Replace($cam, ('<arquivo em {0}, {1}>' -f (Categoria $cam), (Ext $cam))) }   # sem caminho pessoal
    $raj.Add(('{0};{1};{2};{3};{4};{5};{6}' -f $data, $g[3], $g[4], $g[5], $g[6], $g[7], $mot))
    if (-not $porDia[$data]) { $porDia[$data] = @(0, 0, 0.0) }
    $porDia[$data][0]++; $porDia[$data][1] += [int]$g[4]; $porDia[$data][2] += [double]::Parse($g[6], $inv)
  }
}
Salva 'vigia_rajadas.csv' $raj.ToArray()
Salva 'vigia_renovado_por_dia.csv' (@('data;rajadas;arquivos_trocados;gb_trocados') + @($porDia.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1};{2};{3}' -f $_.Name, $_.Value[0], $_.Value[1], ([double]$_.Value[2]).ToString('0.00', $inv) }))

# 4) amostras lentas registradas pela vigia: categoria + extensao, sem caminho
$am = New-Object System.Collections.Generic.List[string]; $am.Add('verificacao;mb_s;gravado_em;categoria;extensao')
$ver = ''
foreach ($l in $log) {
  if ($l -match '^(\d\d)/(\d\d) (\d\d:\d\d):\d\d Amostra de arquivos velhos') { $ver = '2026-{0}-{1} {2}' -f $Matches[2], $Matches[1], $Matches[3] }
  elseif ($l -match '^\d\d/\d\d \d\d:\d\d:\d\d\s+lento:\s+([\d,.]+) MB/s\s+(\d{4}-\d\d-\d\d)\s+(.+)$') {
    $g = @($Matches[0..3])
    $am.Add(('{0};{1};{2};{3};{4}' -f $ver, ($g[1] -replace ',', ''), $g[2], (Categoria $g[3]), (Ext $g[3])))
  }
}
Salva 'vigia_amostras_lentas.csv' $am.ToArray()

# 5) eventos de pulo (tipo e categoria), para a discussao de limites
$pu = @{}
foreach ($l in $log) {
  if ($l -match 'pulado: outro programa segurou o arquivo na hora da troca; original intacto: (.+?) \(') { $k = 'corrida-na-troca (ReplaceFile 1175);' + (Categoria $Matches[1]) }
  elseif ($l -match 'pulado: (.+?) -> .*being used by another process') { $k = 'em-uso;' + (Categoria $Matches[1]) }
  elseif ($l -match 'pulado: (.+?) -> ') { $k = 'excecao;' + (Categoria $Matches[1]) }
  else { continue }
  if ($pu.ContainsKey($k)) { $pu[$k]++ } else { $pu[$k] = 1 }
}
Salva 'vigia_pulos_registrados.csv' (@('tipo;categoria;ocorrencias') + @($pu.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1}' -f $_.Name, $_.Value }))

# 6) eventos do Windows por dia (resets NVMe e I/O > 30 s no volume do sistema), se disponiveis
try {
  $ev = @(Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'stornvme'; Id = 129} -ErrorAction Stop)
} catch { $ev = @() }
try {
  $nt = @(Get-WinEvent -FilterHashtable @{LogName = 'Microsoft-Windows-Ntfs/Operational'; Id = 147} -ErrorAction Stop | Where-Object { $_.Message -match 'Is boot volume: true' })
} catch { $nt = @() }
$dias = @{}
foreach ($e in $ev) { $k = $e.TimeCreated.ToString('yyyy-MM-dd'); if (-not $dias[$k]) { $dias[$k] = @(0, 0) }; $dias[$k][0]++ }
foreach ($e in $nt) { $k = $e.TimeCreated.ToString('yyyy-MM-dd'); if (-not $dias[$k]) { $dias[$k] = @(0, 0) }; $dias[$k][1]++ }
if ($dias.Count) {
  $ini = (Get-WinEvent -LogName System -MaxEvents 1 -Oldest).TimeCreated.ToString('yyyy-MM-dd')
  Salva 'eventos_por_dia.csv' (@("# log System disponivel desde $ini; dias sem linha = zero eventos", 'data;resets_stornvme_129;io_acima_30s_volume_sistema') + @($dias.GetEnumerator() | Sort-Object Name | ForEach-Object { '{0};{1};{2}' -f $_.Name, $_.Value[0], $_.Value[1] }))
}
'Pronto.'
