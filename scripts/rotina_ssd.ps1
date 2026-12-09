# Rotina de manutencao do SSD KLEVV C910G. Defeito: dado gravado ha algumas semanas passa a ler devagar
# (firmware nao renova as celulas); copiar o arquivo para um lugar novo do SSD o deixa rapido de novo.
# Ver docs/guia_da_vigia.md.
#
# Modos:
#   Verificar  SO LEITURA. Mede uma amostra de arquivos "velhos" e de arquivos recentes, conta resets do SSD,
#              calcula quanto dado esta velho e registra em saude_ssd.csv.
#   Renovar    Troca por copia nova (substituir_por_copia.ps1) os arquivos com idade efetiva acima de
#              -IdadeDias, os mais velhos primeiro, em rajadas com descanso, ate -OrcamentoGB ou -JanelaHoras.
#   Auto       Verificar e, se a amostra mostrar degradacao (>= -LimiteLentosPct dos velhos abaixo de
#              -LentoMBs), Renovar.
#   Vigia      Fica rodando em segundo plano. So trabalha quando o PC esta parado (sem teclado/mouse ha
#              -OciosoMin minutos, sem jogo/tela cheia/video pedindo tela ligada, disco calmo). Verifica a cada
#              -VerificarCadaHoras e, se houver degradacao, renova uma rajada por vez com descanso, ate
#              -LimiteDiaGB gravados por dia (0 = sem limite, o padrao). Precisa rodar na sessao do usuario.
#   Limpar     So termina o que ficou pendente (copias temporarias, .bak de trocas, trocas interrompidas).
# Idade efetiva = data mais recente entre criacao, modificacao e ultima renovacao (historico_renovacao.tsv),
# porque a troca preserva as datas originais do arquivo.
# Sem administrador cobre so o perfil do usuario; como administrador inclui Program Files e ProgramData.
# Paradas de seguranca: se existir rotina_PARADA.txt na pasta base, nada e renovado ate alguem apaga-lo
# (criado em erro de conferencia, troca que falhou, reset do SSD durante uma rajada ou 3 paradas seguidas).
param(
  [ValidateSet('Verificar', 'Renovar', 'Auto', 'Vigia', 'Limpar')][string]$Modo = 'Verificar',
  [string[]]$Raizes = @(),
  [int]$IdadeDias = 30,
  [double]$OrcamentoGB = 20,
  [double]$JanelaHoras = 5,
  [double]$RajadaGB = 1.5,
  [int]$RajadaArquivos = 4000,
  [double]$MaxArquivoGB = 4,
  [double]$MargemLivreGB = 30,
  [int]$DescansoSeg = 780,
  [int]$Amostra = 40,
  [int]$LeituraMB = 32,
  [int]$LentoMBs = 300,
  [double]$LimiteLentosPct = 5,
  [int]$OciosoMin = 20,
  [int]$ParaSeUsadoSeg = 60,
  [double]$LimiteDiaGB = 0,   # 0 = sem limite por dia (pedido do usuario em 20/11); o ritmo seguro vem das rajadas com descanso
  [double]$VerificarCadaHoras = 24,
  [int]$AvisoDias = 3,
  [int]$ChecarSeg = 300,
  [int]$MaxCiclos = 0,
  [string[]]$IgnorarPedidosTela = @(),
  [switch]$Simular,
  [string]$Base = ''   # pasta de controle (logs, historico, travas); padrao: a pasta acima de scripts\
)
if (-not $Base) { $Base = Split-Path -Parent $PSScriptRoot }
$ErrorActionPreference = 'Stop'
$inicio = Get-Date
$hist = Join-Path $Base 'historico_renovacao.tsv'
$saude = Join-Path $Base 'saude_ssd.csv'
$estado = Join-Path $Base 'rotina_estado.txt'
$estadoVigia = Join-Path $Base 'rotina_vigia_estado.txt'
$log = Join-Path $Base 'rotina_log.txt'
$statusF = Join-Path $Base 'rotina_status.txt'
$andamento = Join-Path $Base 'rotina_rajada_em_andamento.txt'
$sobrasF = Join-Path $Base 'rotina_sobras_pendentes.txt'
$pendF = Join-Path $Base 'rotina_pendencias.txt'
$paradaF = Join-Path $Base 'rotina_PARADA.txt'
$pararF = Join-Path $Base 'rotina_PARAR.txt'
$atencaoF = Join-Path $Base 'rotina_ATENCAO.txt'
$grandesF = Join-Path $Base 'rotina_arquivos_grandes.txt'
$pidF = Join-Path $Base 'rotina_vigia.pid'   # identifica o processo da vigia para o instalador (a linha de comando nem sempre e legivel)
if ($Simular) { $estadoVigia = Join-Path $Base 'rotina_vigia_estado_SIMULACAO.txt'; $statusF = Join-Path $Base 'rotina_status_SIMULACAO.txt' }
$inv = [Globalization.CultureInfo]::InvariantCulture
$utf8 = New-Object Text.UTF8Encoding($false)
$SUF = '.~refresh.tmp'; $BAK = '.~refresh.bak'

# o log vai para a tela e para o arquivo, nunca para a saida das funcoes
function Diz($m) {
  $l = "{0:dd/MM HH:mm:ss} {1}" -f (Get-Date), $m
  Write-Host $l
  try {
    if ((Test-Path -LiteralPath $log) -and (Get-Item -LiteralPath $log).Length -gt 20MB) { Move-Item -LiteralPath $log -Destination ($log + '.anterior') -Force }
    Add-Content -LiteralPath $log -Value $l -Encoding UTF8
  } catch { }
}
# resets do SSD (stornvme 129); se o log de eventos nao puder ser lido, devolve um numero alto (na duvida, nao grava)
function Resets($desde) {
  try { return @(Get-WinEvent -FilterHashtable @{LogName = 'System'; ProviderName = 'stornvme'; Id = 129; StartTime = $desde } -ErrorAction Stop).Count }
  catch { if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return 0 }; return 999 }
}
# grava um arquivo pequeno sem nunca deixa-lo pela metade
function GravaSeguro($arq, [string[]]$linhas) {
  $tmp = $arq + '.novo'
  $fs = New-Object IO.FileStream($tmp, [IO.FileMode]::Create, [IO.FileAccess]::Write, [IO.FileShare]::None)
  try { $b = $utf8.GetBytes(($linhas -join "`r`n") + "`r`n"); $fs.Write($b, 0, $b.Length); $fs.Flush($true) } finally { $fs.Close() }
  if ([IO.File]::Exists($arq)) { [IO.File]::Replace($tmp, $arq, $arq + '.bak'); try { [IO.File]::Delete($arq + '.bak') } catch { } } else { [IO.File]::Move($tmp, $arq) }
}
function LeLinhas($arq) {
  # le com compartilhamento total: um arquivo aberto no Excel ou no Bloco de Notas nao derruba a rotina
  $fs = New-Object IO.FileStream($arq, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
  $sr = New-Object IO.StreamReader($fs, $utf8)
  $l = New-Object System.Collections.Generic.List[string]
  try { while ($null -ne ($x = $sr.ReadLine())) { $l.Add($x) } } finally { $sr.Close() }
  return $l.ToArray()   # SEM virgula: devolve linha por linha (quem precisa de lista usa @(LeLinhas ...))
}
function Pendencia($texto) {
  Diz ("ATENCAO: " + $texto)
  try {
    if ((Test-Path -LiteralPath $pendF) -and ((LeLinhas $pendF) -join "`n").Contains($texto)) { return }   # ja registrado
    Add-Content -LiteralPath $pendF -Value ("{0:yyyy-MM-dd HH:mm} {1}" -f (Get-Date), $texto) -Encoding UTF8
  } catch { }
}
function Parada($motivo) {
  try { [IO.File]::WriteAllText($paradaF, ("{0:yyyy-MM-dd HH:mm:ss} {1}`r`nA renovacao automatica esta parada ate alguem conferir. Veja rotina_log.txt. Para liberar, apague este arquivo.`r`n" -f (Get-Date), $motivo)) } catch { }
  Diz ("PARADA DE SEGURANCA: " + $motivo)
}
function HashArq($p) {
  $fs = New-Object IO.FileStream($p, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete))
  try { return [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($fs)) } finally { $fs.Close() }
}

$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($Raizes.Count -eq 0) {
  $Raizes = @($env:USERPROFILE)
  if ($admin) { $Raizes += 'C:\ProgramData', 'C:\Program Files (x86)', 'C:\Program Files' }
}

# --- uma rotina por vez (a vigia e uma execucao manual nao podem gravar ao mesmo tempo)
$trava = $null; $tem = $false
if ($Modo -ne 'Verificar') {
  try { $trava = New-Object Threading.Mutex($false, 'Local\RotinaSSD_KLEVV'); try { $tem = $trava.WaitOne(0) } catch [Threading.AbandonedMutexException] { $tem = $true } } catch { $tem = $false }
  if (-not $tem) { Diz "Outra execucao da rotina ja esta rodando; saindo sem fazer nada."; exit 0 }
}
try {

Diz ("===== Rotina SSD, modo {0}{1}, {2}; raizes: {3}" -f $Modo, $(if ($Simular) { ' (SIMULACAO, nada sera gravado)' } else { '' }), $(if ($admin) { 'administrador' } else { 'usuario comum' }), ($Raizes -join ', '))

# --- historico de renovacao (caminho -> data da ultima troca); semeado com as trocas de 11-12/11/2026
$renov = New-Object 'System.Collections.Generic.Dictionary[string,datetime]' ([StringComparer]::OrdinalIgnoreCase)
function AnotaRenovados([string[]]$caminhos, [datetime]$quando) {
  if (-not $caminhos -or $caminhos.Count -eq 0) { return $true }
  foreach ($c in $caminhos) { $script:renov[$c] = $quando.Date }
  $d = $quando.ToString('yyyy-MM-dd')
  try { [IO.File]::AppendAllLines($hist, [string[]]($caminhos | ForEach-Object { "$d`t$_" }), $utf8); return $true }
  catch { Diz ("Nao consegui gravar o historico ({0}); fica para depois." -f $_.Exception.Message); return $false }
}
# -SoLeitura (modo Verificar, sem a trava): nao move, nao cria e nao compacta nada
function CarregaHistorico([switch]$SoLeitura) {
  $script:renov.Clear()
  $fonte = $hist; $linhas = $null
  if (-not [IO.File]::Exists($hist)) {
    $alt = @(($hist + '.novo'), ($hist + '.bak')) | Where-Object { [IO.File]::Exists($_) } | Select-Object -First 1
    if ($alt) { if ($SoLeitura) { $fonte = $alt } else { [IO.File]::Move($alt, $hist); Diz ("Historico restaurado de " + $alt) } }
  }
  if (-not [IO.File]::Exists($fonte)) {
    $semente = Join-Path $Base 'regravacao_copias_feitas.txt'
    if (-not [IO.File]::Exists($semente)) { return }
    $linhas = @(LeLinhas $semente | Where-Object { $_ -and $_ -notmatch '~RF[0-9a-f]+\.TMP' } | ForEach-Object { "2026-11-12`t$_" })
    if (-not $SoLeitura) { GravaSeguro $hist $linhas; Diz ("Historico criado a partir das trocas de 11-12/11: {0} arquivos." -f $linhas.Count) }
  } else { $linhas = @(LeLinhas $fonte) }
  $n = 0
  foreach ($l in $linhas) {
    $n++; $p = $l.Split("`t", 2); if ($p.Count -lt 2) { continue }
    $d = [datetime]::MinValue
    if (-not [datetime]::TryParseExact($p[0], 'yyyy-MM-dd', $inv, [Globalization.DateTimeStyles]::None, [ref]$d)) { continue }
    if (-not $script:renov.ContainsKey($p[1]) -or $script:renov[$p[1]] -lt $d) { $script:renov[$p[1]] = $d }
  }
  # compacta quando o arquivo tem muitas linhas repetidas (cada renovacao acrescenta uma linha)
  if (-not $SoLeitura -and $n -gt (2 * $script:renov.Count + 10000)) {
    try { GravaSeguro $hist ([string[]]($script:renov.GetEnumerator() | ForEach-Object { $_.Value.ToString('yyyy-MM-dd') + "`t" + $_.Key })); Diz ("Historico compactado: {0} linhas -> {1}." -f $n, $script:renov.Count) }
    catch { Diz ("Nao consegui compactar o historico: " + $_.Exception.Message) }
  }
}

# --- fluxos alternativos (ADS): abertos pela API do Windows, porque o .NET Framework nao aceita "arquivo:fluxo"
if (-not ('FluxoADS' -as [type])) {
Add-Type -TypeDefinition @'
using System; using System.IO; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles;
public static class FluxoADS {
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
  public static FileStream Abre(string pathComFluxo) {
    SafeFileHandle h = CreateFileW(pathComFluxo, 0x80000000 | 0x40000000, 0x7, IntPtr.Zero, 3, 0, IntPtr.Zero);
    if (h.IsInvalid) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
    return new FileStream(h, FileAccess.ReadWrite);
  }
}
'@
}
function HashFluxo($pathComFluxo, [switch]$Grava) {
  $fs = [FluxoADS]::Abre($pathComFluxo)
  try { $h = [BitConverter]::ToString([System.Security.Cryptography.SHA256]::Create().ComputeHash($fs)); if ($Grava) { $fs.Flush($true) }; return $h } finally { $fs.Close() }
}
function SemPermissao($err) { $x = $err.Exception; while ($x) { if ($x -is [UnauthorizedAccessException]) { return $true }; $x = $x.InnerException }; return $false }

# --- fecha um .bak de troca concluida: so apaga se o arquivo no lugar e mesmo a copia do original
# $wtTicks = data de modificacao original (quando conhecida). Devolve 'ok', 'espera' (tentar de novo) ou 'problema'.
function FechaBak($p, $b, $wtTicks) {
  if (-not [IO.File]::Exists($b)) { return 'ok' }
  if ([IO.File]::Exists($p + $SUF)) { Pendencia "$p existe, mas ha $b e $p$SUF juntos (troca interrompida e arquivo recriado?); nada foi apagado"; return 'problema' }
  try {
    $fp = New-Object IO.FileInfo($p); $fb = New-Object IO.FileInfo($b)
    $conferirFluxos = $true
    if ($null -ne $wtTicks -and $fp.LastWriteTimeUtc.Ticks -eq $wtTicks -and $fp.Length -eq $fb.Length) { }   # troca concluida e intacta
    elseif ($null -ne $wtTicks -and $fp.LastWriteTimeUtc.Ticks -gt $wtTicks -and $fp.LastWriteTimeUtc -gt $fb.LastWriteTimeUtc.AddSeconds(1)) { $conferirFluxos = $false }   # editado depois da troca: o .bak e so a versao antiga
    else {
      # caso raro (troca interrompida antes de restaurar a data, ou data nao restaurada): compara o conteudo e devolve as datas
      if ((HashArq $p) -ne (HashArq $b)) { Pendencia "conteudo de $p difere de $b; o .bak foi mantido (confira e apague o .bak se estiver tudo certo)"; return 'problema' }
      if ($fp.LastWriteTimeUtc -ne $fb.LastWriteTimeUtc) { [IO.File]::SetLastWriteTimeUtc($p, $fb.LastWriteTimeUtc) }
      if ($fp.CreationTimeUtc -ne $fb.CreationTimeUtc) { [IO.File]::SetCreationTimeUtc($p, $fb.CreationTimeUtc) }
    }
    if ($conferirFluxos) {
      # o ReplaceFile copiou os fluxos alternativos para o arquivo novo com cache; antes de apagar o .bak (a unica
      # copia garantida deles), confere que sao iguais e manda grava-los de vez. -Force: o .bak de um arquivo
      # oculto tambem e oculto, e sem -Force o Get-Item nao o acha (o .bak ficava esperando para sempre)
      foreach ($nome in @(Get-Item -LiteralPath $b -Stream * -Force -ErrorAction Stop | Where-Object { $_.Stream -ne ':$DATA' } | ForEach-Object Stream)) {
        if ((HashFluxo ($b + ':' + $nome)) -ne (HashFluxo ($p + ':' + $nome) -Grava)) { Pendencia "fluxo $nome de $p difere do de $b (queda de energia logo depois da troca?); o .bak foi mantido"; return 'problema' }
      }
    }
    if ($fb.Attributes -band ([IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Hidden -bor [IO.FileAttributes]::System)) { [IO.File]::SetAttributes($b, [IO.FileAttributes]::Normal) }
    [IO.File]::Delete($b)
    return 'ok'
  } catch {
    if (SemPermissao $_) { Pendencia "sem permissao para finalizar a troca de $p (o .bak, com a data original, foi mantido em $b)"; return 'problema' }
    return 'espera'   # arquivo em uso agora: tenta no proximo ciclo
  }
}

# --- limpeza do que uma execucao interrompida (PC desligado, tarefa encerrada) pode ter deixado
# Com rotina_PARADA.txt presente, so desfaz trocas interrompidas: nao apaga .bak (ficam para conferencia).
function LimpaInterrompido {
  foreach ($r in @(Get-ChildItem -LiteralPath $Base -Filter 'rotina_rajada_2*.txt' -File -ErrorAction SilentlyContinue)) {
    $ok = @(LeLinhas $r.FullName | Where-Object { $_ })
    if (AnotaRenovados $ok $r.LastWriteTime) { if ($ok.Count) { Diz ("Recuperadas {0} trocas de uma rajada interrompida." -f $ok.Count) }; Remove-Item -LiteralPath $r.FullName -Force }
  }
  if (Test-Path -LiteralPath $andamento) {
    $segura = Test-Path -LiteralPath $paradaF
    $linhas = @(LeLinhas $andamento | Where-Object { $_ })
    $ruins = @($linhas | Where-Object { $_ -match "`0" -or $_ -notmatch '^[A-Za-z]:\\' })
    if ($ruins.Count) {
      Pendencia "rotina_rajada_em_andamento.txt ilegivel (provavel queda de energia no meio de uma rajada): procurar arquivos *.~refresh.bak sem o arquivo original ao lado"
      Parada 'lista da rajada interrompida ilegivel'
      Move-Item -LiteralPath $andamento -Destination ($andamento + '.ilegivel') -Force
    } else {
      $nTmp = 0; $nProb = 0
      foreach ($p in $linhas) {
        $t = $p + $SUF; $b = $p + $BAK
        if ([IO.File]::Exists($p)) {
          if ([IO.File]::Exists($b)) {
            if ($segura) { Add-Content -LiteralPath $sobrasF -Value $b -Encoding UTF8 }
            elseif ((FechaBak $p $b $null) -eq 'problema') { $nProb++ }
            elseif ([IO.File]::Exists($b)) { Add-Content -LiteralPath $sobrasF -Value $b -Encoding UTF8 }
          }
          elseif ([IO.File]::Exists($t)) { try { [IO.File]::Delete($t); $nTmp++ } catch { } }   # interrompido na copia: o original nunca saiu do lugar
        } elseif ([IO.File]::Exists($b)) {
          # interrompido no meio da troca: o original esta no .bak e volta para o lugar
          try { [IO.File]::Move($b, $p); if ([IO.File]::Exists($t)) { [IO.File]::Delete($t) }; Diz ("Troca interrompida desfeita: original devolvido a " + $p) }
          catch { Pendencia ("nao consegui devolver $b para $p : " + $_.Exception.Message); $nProb++ }
        } elseif ([IO.File]::Exists($t)) {
          Pendencia "$p nao existe; ha uma copia em $t (pode estar incompleta, nao foi movida)"; $nProb++
        }
      }
      Remove-Item -LiteralPath $andamento -Force
      if ($nTmp) { Diz ("Apagadas {0} copias temporarias de uma rajada interrompida." -f $nTmp) }
      if ($nProb) { Parada ("rajada interrompida deixou {0} caso(s) para conferir em rotina_pendencias.txt" -f $nProb) }
    }
  }
  if (Test-Path -LiteralPath $sobrasF) {
    $segura = Test-Path -LiteralPath $paradaF
    $fica = New-Object System.Collections.Generic.List[string]; $n = 0
    # uma queda de energia pode emendar linhas com bytes nulos: cada pedaco vira uma entrada
    $entradas = @(foreach ($l0 in @(LeLinhas $sobrasF | Where-Object { $_ })) { $l0.Split([char]0) | Where-Object { $_ } })
    $minTicks = ([datetime]'2000-01-01').Ticks; $maxTicks = [datetime]::UtcNow.AddDays(1).Ticks
    foreach ($linha in @($entradas | Select-Object -Unique)) {
      try {
        $c = $linha.Split("`t"); $s = $c[0]; $wt = $null; $x = 0L; $visto = $null
        if ($c.Count -ge 2 -and [int64]::TryParse($c[1], [Globalization.NumberStyles]::None, $inv, [ref]$x) -and $x -gt $minTicks -and $x -lt $maxTicks) { $wt = $x }
        if ($c.Count -ge 3) { $dv = [datetime]::MinValue; if ([datetime]::TryParseExact($c[2], 'yyyy-MM-dd', $inv, [Globalization.DateTimeStyles]::None, [ref]$dv)) { $visto = $dv } }
        if (-not [IO.File]::Exists($s)) { continue }   # ja resolvido
        if ($s.EndsWith($BAK)) {
          $basef = $s.Substring(0, $s.Length - $BAK.Length)
          if (-not [IO.File]::Exists($basef)) {
            if ([IO.File]::Exists($basef + $SUF)) { try { [IO.File]::Move($s, $basef); [IO.File]::Delete($basef + $SUF); Diz ("Troca interrompida desfeita: original devolvido a " + $basef) } catch { $fica.Add($linha) } }
            elseif ($null -ne $wt -and -not $segura) {
              # troca concluida e conferida; depois o proprio programa apagou ou moveu o arquivo (comum em caches).
              # O .bak e so uma duplicata do que foi apagado: espera 7 dias e apaga.
              if ($null -eq $visto) { $fica.Add(("{0}`t{1}`t{2:yyyy-MM-dd}" -f $s, $wt, (Get-Date))) }
              elseif (((Get-Date) - $visto).TotalDays -lt 7) { $fica.Add($linha) }
              else { try { [IO.File]::SetAttributes($s, [IO.FileAttributes]::Normal); [IO.File]::Delete($s); $n++ } catch { $fica.Add($linha) } }
            }
            elseif ($segura) { $fica.Add($linha) }
            else { Pendencia "$s existe, mas $basef sumiu (apagado ou movido pelo usuario?); o .bak foi mantido" }
            continue
          }
          if ($segura) { $fica.Add($linha); continue }
          switch (FechaBak $basef $s $wt) { 'ok' { $n++ } 'espera' { $fica.Add($linha) } default { } }
        } else {
          # sobra antiga do Windows (~RF) de troca concluida: apaga se o arquivo de verdade esta ao lado
          $basef = $s -replace '(~RF[0-9a-f]+\.TMP)+$', ''
          if ($segura -or $basef -eq $s -or -not [IO.File]::Exists($basef)) { $fica.Add($linha); continue }
          try { [IO.File]::SetAttributes($s, [IO.FileAttributes]::Normal); [IO.File]::Delete($s); $n++ } catch { $fica.Add($linha) }
        }
      } catch { $fica.Add($linha) }
    }
    try { if ($fica.Count) { GravaSeguro $sobrasF ([string[]]$fica) } else { Remove-Item -LiteralPath $sobrasF -Force } } catch { }
    if ($n) { Diz ("Finalizadas {0} trocas (copias de seguranca apagadas); {1} aguardando." -f $n, $fica.Count) }
  }
}
# .bak encontrados na varredura que nenhuma lista conhece (de qualquer origem): registra para tratamento
function TrataBaksOrfaos($baks) {
  if (-not $baks -or $baks.Count -eq 0) { return }
  $conhecidos = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  if (Test-Path -LiteralPath $sobrasF) { foreach ($l in (LeLinhas $sobrasF)) { [void]$conhecidos.Add($l.Split("`t")[0]) } }
  $jaAvisados = ''; if (Test-Path -LiteralPath $pendF) { $jaAvisados = (LeLinhas $pendF) -join "`n" }
  foreach ($b in $baks) {
    if ($conhecidos.Contains($b)) { continue }
    if ($b.EndsWith($SUF)) {
      # copia temporaria esquecida: com o original no lugar e sem troca pela metade, e so lixo que bloquearia a renovacao
      $basef = $b.Substring(0, $b.Length - $SUF.Length)
      if ([IO.File]::Exists($basef) -and -not [IO.File]::Exists($basef + $BAK)) { try { [IO.File]::Delete($b); Diz ("Apagada copia temporaria esquecida: " + $b) } catch { } }
      elseif (-not [IO.File]::Exists($basef) -and -not [IO.File]::Exists($basef + $BAK) -and -not $jaAvisados.Contains($b)) { Pendencia "$b existe sem o arquivo $basef (pode ser copia incompleta); conferir" }
      continue
    }
    $basef = $b.Substring(0, $b.Length - $BAK.Length)
    if ([IO.File]::Exists($basef) -or [IO.File]::Exists($basef + $SUF)) { try { Add-Content -LiteralPath $sobrasF -Value $b -Encoding UTF8 } catch { } }
    elseif (-not $jaAvisados.Contains($b)) { Pendencia "$b existe sem o arquivo $basef; conferir" }
  }
}

# --- varredura: idade efetiva de cada arquivo
$skipAttr = [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Compressed -bor [IO.FileAttributes]::SparseFile -bor [IO.FileAttributes]::Encrypted -bor [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline -bor [IO.FileAttributes]::System
function Varre {
  $agora = Get-Date; $corte = $agora.AddDays(-$IdadeDias)
  $velhos = New-Object System.Collections.Generic.List[object]
  $recentes = New-Object System.Collections.Generic.List[string]
  $baks = New-Object System.Collections.Generic.List[string]
  $bytes = 0L
  $vis = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $st = New-Object System.Collections.Generic.Stack[string]
  foreach ($r in $Raizes) { $st.Push($r) }
  while ($st.Count) {
    $d = $st.Pop()
    try {
      $di = New-Object IO.DirectoryInfo($d)
      if (-not $vis.Add($di.FullName.TrimEnd('\'))) { continue }
      if ($di.FullName -match '\\AppData\\Local\\Temp(\\|$)|\\\$Recycle\.Bin(\\|$)') { continue }   # temporarios: nao vale renovar
      foreach ($s in $di.GetDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s.FullName) } }
      foreach ($f in $di.GetFiles()) {
        if ($f.Name.EndsWith($BAK) -or $f.Name.EndsWith($SUF)) { $baks.Add($f.FullName); continue }
        if ($f.Length -lt 4KB -or ($f.Attributes -band $skipAttr) -or $f.Name -match '~RF[0-9a-f]+\.TMP$' -or $f.Name.EndsWith($SUF)) { continue }
        $ef = if ($f.CreationTime -gt $f.LastWriteTime) { $f.CreationTime } else { $f.LastWriteTime }
        $rd = [datetime]::MinValue
        if ($script:renov.TryGetValue($f.FullName, [ref]$rd) -and $rd -gt $ef) { $ef = $rd }
        if ($ef -lt $corte) { $velhos.Add([pscustomobject]@{ p = $f.FullName; n = $f.Length; ef = $ef }); $bytes += $f.Length }
        elseif ($f.Length -ge 8MB -and $ef -lt $agora.AddDays(-2)) { $recentes.Add($f.FullName) }
      }
    } catch { }
  }
  Diz ("Dado com mais de {0} dias sem renovacao: {1:N1} GB em {2} arquivos." -f $IdadeDias, ($bytes / 1GB), $velhos.Count)
  return [pscustomobject]@{ velhos = $velhos; recentes = $recentes; bytes = $bytes; baks = $baks }
}

# --- medicao (so leitura, sem cache do Windows)
$NB = [IO.FileOptions]0x20000000
$bufM = New-Object byte[] (8MB)
function MedeMBs($path) {
  $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete), 4096, $NB)
  try {
    $lim = [int64]$LeituraMB * 1MB; $lido = 0L; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($lido -lt $lim) { $n = $s.Read($script:bufM, 0, $script:bufM.Length); if ($n -le 0) { break }; $lido += $n }
    $sw.Stop(); if ($lido -lt 1MB) { return $null }
    return ($lido / 1MB) / [Math]::Max(0.001, $sw.Elapsed.TotalSeconds)
  } finally { $s.Close() }
}
function Mediana($l) { if ($l.Count -eq 0) { return 0 }; $o = @($l | Sort-Object); return $o[[int][Math]::Floor($o.Count / 2)] }
# gravacao no disco do C: em MB/s; -1 se nao der para ler (tratado como "nao sei" = nao trabalhar)
function GravacaoDiscoMBs {
  try {
    $am = (Get-Counter '\PhysicalDisk(*)\Disk Write Bytes/sec' -SampleInterval 3 -MaxSamples 1).CounterSamples
    $c = @($am | Where-Object { $_.InstanceName -match '(^|\s)c:(\s|$)' })
    if ($c.Count -eq 0) { $c = @($am | Where-Object { $_.InstanceName -eq '_total' }) }
    if ($c.Count -eq 0) { return -1 }
    return $c[0].CookedValue / 1MB
  } catch { return -1 }
}
function Mede($v) {
  $rnd = New-Object Random
  $w = GravacaoDiscoMBs; $ocupado = ($w -gt 50 -or $w -lt 0)
  # leitura de aquecimento: a primeira leitura depois de um tempo parado sai mais lenta e distorceria a amostra
  foreach ($p in @($v.recentes | Select-Object -First 2)) { try { [void](MedeMBs $p) } catch { } }
  $amV = @($v.velhos | Where-Object { $_.n -ge 8MB } | Sort-Object { $rnd.Next() } | Select-Object -First $Amostra)
  $medV = New-Object System.Collections.Generic.List[double]; $lentos = New-Object System.Collections.Generic.List[string]
  foreach ($a in $amV) { try { $x = MedeMBs $a.p; if ($null -ne $x) { $medV.Add($x); if ($x -lt $LentoMBs) { $lentos.Add(("{0,6:N0} MB/s  {1:yyyy-MM-dd}  {2}" -f $x, $a.ef, $a.p)) } } } catch { } }
  $medR = New-Object System.Collections.Generic.List[double]
  foreach ($p in @($v.recentes | Sort-Object { $rnd.Next() } | Select-Object -First 10)) { try { $x = MedeMBs $p; if ($null -ne $x) { $medR.Add($x) } } catch { } }
  $pct = if ($medV.Count) { 100.0 * $lentos.Count / $medV.Count } else { 0 }
  Diz ("Amostra de arquivos velhos: {0} medidos, {1} lentos (< {2} MB/s) = {3:N1}%, mediana {4:N0} MB/s. Referencia recentes: mediana {5:N0} MB/s ({6} arquivos).{7}" -f $medV.Count, $lentos.Count, $LentoMBs, $pct, (Mediana $medV), (Mediana $medR), $medR.Count, $(if ($ocupado) { ' ATENCAO: disco ocupado durante a medicao.' } else { '' }))
  foreach ($l in ($lentos | Select-Object -First 10)) { Diz ("   lento: " + $l) }
  return [pscustomobject]@{ medidos = $medV.Count; lentos = $lentos.Count; pct = $pct; medV = (Mediana $medV); medR = (Mediana $medR); ocupado = $ocupado
    degradado = ($medV.Count -ge 10 -and $pct -ge $LimiteLentosPct) }
}
function RegistraSaude($modo, $resetsN, $v, $m, $renGB, $renArq, $resultado) {
  if ($Simular) { return }
  try {
    if (-not (Test-Path -LiteralPath $saude)) { Add-Content -LiteralPath $saude -Encoding UTF8 -Value 'data;modo;admin;resets_desde_ultima;velhos_GB;velhos_arquivos;medidos;lentos;lentos_pct;mediana_velhos_MBs;mediana_recentes_MBs;disco_ocupado;renovado_GB;renovado_arquivos;resultado' }
    Add-Content -LiteralPath $saude -Encoding UTF8 -Value ((@((Get-Date).ToString('yyyy-MM-dd HH:mm'), $modo, $admin, $resetsN, ($v.bytes / 1GB).ToString('0.0', $inv), $v.velhos.Count, $m.medidos, $m.lentos, ([double]$m.pct).ToString('0.0', $inv), [int]$m.medV, [int]$m.medR, $m.ocupado, ([double]$renGB).ToString('0.00', $inv), $renArq, $resultado)) -join ';')
  } catch { Diz ("Nao consegui gravar saude_ssd.csv ({0}); a linha ficou so no log." -f $_.Exception.Message) }
}

# --- uma rajada: troca por copia um lote de arquivos
function Rajada([string[]]$lote, [switch]$ParaSeUsar) {
  if ($Simular) {
    $gb = 0.0; foreach ($p in $lote) { try { $gb += (New-Object IO.FileInfo($p)).Length / 1GB } catch { } }
    Diz ("SIMULACAO: trocaria {0} arquivos, {1:N2} GB." -f $lote.Count, $gb)
    return [pscustomobject]@{ ok = $lote.Count; gb = $gb; gravGB = $gb; parado = $false; erro = $false; motivo = 'simulacao' }
  }
  GravaSeguro $andamento $lote   # gravado de vez antes de qualquer troca: e o que permite desfazer uma troca interrompida
  $tmp = Join-Path $Base ("rotina_rajada_{0:yyyyMMdd_HHmmss}.txt" -f (Get-Date))
  $out = @(& "$PSScriptRoot\substituir_por_copia.ps1" -Arquivos $lote -LimiteGB 1000 -MargemLivreGB $MargemLivreGB -Registro $tmp -Log $log -Sobras $sobrasF -Pendencias $pendF -Trava $paradaF -ParaSeUsar:$ParaSeUsar -UsoSeg $ParaSeUsadoSeg)
  $res = @($out | Where-Object { "$_" -like 'RESULTADO;*' }) | Select-Object -Last 1
  $ok = @(); if (Test-Path -LiteralPath $tmp) { $ok = @(LeLinhas $tmp | Where-Object { $_ }) }
  if (AnotaRenovados $ok (Get-Date)) { if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Force } }   # se nao gravou, o arquivo fica para LimpaInterrompido recuperar
  Remove-Item -LiteralPath $andamento -Force -ErrorAction SilentlyContinue
  if (-not $res) { return [pscustomobject]@{ ok = $ok.Count; gb = 0.0; gravGB = 0.0; parado = $true; erro = $true; motivo = 'ERRO: substituir_por_copia nao devolveu resultado' } }
  $c = "$res".Split(';', 5)
  $mot = $c[4]
  return [pscustomobject]@{ ok = [int]$c[1]; gb = ([double]$c[2] / 1GB); gravGB = ([double]$c[3] / 1GB); motivo = $mot
    parado = ($mot -like 'PARADO*' -or $mot -like 'ERRO*' -or $mot -like 'BLOQUEADO*'); erro = ($mot -like 'ERRO*') }
}
$grandes = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
function MontaLote($fila, [ref]$i) {
  $lote = New-Object System.Collections.Generic.List[string]; $lb = 0L
  $teto = [int64]($RajadaGB * 1GB); $tetoArq = [int64]($MaxArquivoGB * 1GB)
  while ($i.Value -lt $fila.Count -and $lote.Count -lt $RajadaArquivos) {
    $fi = New-Object IO.FileInfo($fila[$i.Value].p)
    if (-not $fi.Exists) { $i.Value++; continue }
    # ja renovado depois da varredura (rajada anterior interrompida e retomada): nao copia de novo
    $rd = [datetime]::MinValue
    if ($script:renov.TryGetValue($fi.FullName, [ref]$rd) -and $rd -ge (Get-Date).Date.AddDays(-$IdadeDias)) { $i.Value++; continue }
    $n = $fi.Length
    if ($n -gt $tetoArq) {
      # arquivo muito grande para uma rajada segura: fica listado para decisao manual
      if ($script:grandes.Add($fi.FullName)) { try { Add-Content -LiteralPath $grandesF -Value ("{0:N1} GB`t{1}" -f ($n / 1GB), $fi.FullName) -Encoding UTF8 } catch { } }
      $i.Value++; continue
    }
    # um arquivo entre RajadaGB e MaxArquivoGB vai sozinho na sua rajada
    if ($lote.Count -gt 0 -and ($lb + $n) -gt $teto) { break }
    $lote.Add($fi.FullName); $lb += $n; $i.Value++
    if ($lb -ge $teto) { break }
  }
  return , $lote.ToArray()
}
# descanso proporcional ao que a rajada gravou: 13 min para uma rajada cheia (1,5 GB), no minimo 1 min, nenhum ate 0,1 GB.
# Mantem o mesmo ritmo medio de gravacao que o SSD aguenta, sem esperar 13 min depois de rajadas pequenas.
# Rajada com muitos arquivos (2 000 ou mais trocados) ou demorada (5 min ou mais) ganha o descanso cheio, mesmo
# gravando pouco: milhares de arquivos pequenos cansam o controlador mais do que o volume indica. 0 = sem descanso.
function DescansoPara([double]$gravGB, [int]$arquivos, [double]$minutos) {
  if ($arquivos -ge 2000 -or $minutos -ge 5) { return [int]$DescansoSeg }
  if ($gravGB -le 0.1) { return 0 }
  return [int][Math]::Max(60, [Math]::Min($DescansoSeg, $DescansoSeg * $gravGB / $RajadaGB))
}
function EspacoLivreGB { try { return (New-Object IO.DriveInfo('C')).AvailableFreeSpace / 1GB } catch { return 0 } }

if ($Modo -eq 'Vigia') {
  # na vigia, uma falha aqui nao derruba nada: o laco tenta de novo antes de qualquer gravacao
  try { CarregaHistorico; LimpaInterrompido } catch { Diz ("Vigia: limpeza inicial falhou ({0}); tenta de novo no laco." -f $_.Exception.Message) }
} else {
  CarregaHistorico -SoLeitura:(-not $tem)
  if ($tem) { LimpaInterrompido }
}
if (Test-Path -LiteralPath $grandesF) { try { foreach ($l in (LeLinhas $grandesF)) { $x = $l.Split("`t", 2); if ($x.Count -eq 2) { [void]$grandes.Add($x[1]) } } } catch { } }
if ($Modo -eq 'Limpar') { Diz "Limpeza concluida."; exit 0 }

# =====================================================================================================
if ($Modo -ne 'Vigia') {
  $v = Varre
  if ($tem) { TrataBaksOrfaos $v.baks }
  $ultima = $inicio.AddDays(-7)
  if (Test-Path -LiteralPath $estado) { try { $ultima = [datetime]::ParseExact((Get-Content -LiteralPath $estado -TotalCount 1), 'yyyy-MM-dd HH:mm:ss', $inv) } catch { } }
  $nResets = Resets $ultima
  Diz ("Resets do SSD desde {0:dd/MM HH:mm}: {1}." -f $ultima, $(if ($nResets -ge 999) { 'nao consegui ler o log de eventos' } else { $nResets }))
  $m = Mede $v
  $renovar = ($Modo -eq 'Renovar') -or ($Modo -eq 'Auto' -and $m.degradado)
  if ($Modo -eq 'Auto') { Diz $(if ($renovar) { "Degradacao detectada ({0:N1}% >= {1}%): renovando." -f $m.pct, $LimiteLentosPct } else { "Sem degradacao relevante ({0:N1}% < {1}%): nada a renovar." -f $m.pct, $LimiteLentosPct }) }
  if ($renovar -and (Test-Path -LiteralPath $paradaF)) { Diz ("Renovacao bloqueada: existe {0}. Confira o motivo e apague o arquivo para liberar." -f $paradaF); $renovar = $false }
  $renGB = 0.0; $renArq = 0; $resultado = $(if (Test-Path -LiteralPath $paradaF) { 'bloqueado por rotina_PARADA.txt' } else { 'so verificacao' })
  if ($renovar) {
    $resultado = 'orcamento ou fila concluida'
    $fila = @($v.velhos | Sort-Object ef)
    $orc = [int64]($OrcamentoGB * 1GB); $prazo = $inicio.AddHours($JanelaHoras)
    $i = 0; $n = 0; $gravGB = 0.0
    while ($i -lt $fila.Count -and ($gravGB * 1GB) -lt $orc) {
      if ((Get-Date) -gt $prazo) { $resultado = "janela de $JanelaHoras h encerrada"; break }
      $lote = MontaLote $fila ([ref]$i); if ($lote.Count -eq 0) { continue }
      $n++; $iniRaj = Get-Date
      $r = Rajada $lote
      $renGB += $r.gb; $renArq += $r.ok; $gravGB += $r.gravGB
      Diz ("Rajada {0}: {1} de {2} arquivos trocados, {3:N2} GB (gravados {4:N2} GB). Total: {5:N2} GB." -f $n, $r.ok, $lote.Count, $r.gb, $r.gravGB, $renGB)
      if (-not $Simular -and (Resets $iniRaj) -gt 0) { Parada "reset do SSD durante a rajada $n"; $resultado = 'parado: reset do SSD'; break }
      if ($r.erro) { Parada $r.motivo; $resultado = $r.motivo; break }
      if ($r.parado) { $resultado = "parado pela protecao do script: " + $r.motivo; break }
      # so descansa se a rajada gravou algo ou cansou o SSD; se o descanso nao cabe na janela, encerra (nada de rajadas coladas)
      $desc = $(if ($Simular) { 0 } else { DescansoPara $r.gravGB $r.ok ((Get-Date) - $iniRaj).TotalMinutes })
      if ($desc -gt 0 -and $i -lt $fila.Count -and ($gravGB * 1GB) -lt $orc) {
        if ((Get-Date).AddSeconds($desc) -ge $prazo) { $resultado = "janela de $JanelaHoras h encerrada"; break }
        Start-Sleep -Seconds $desc
        LimpaInterrompido   # finaliza as trocas da rajada anterior (apaga os .bak) antes da proxima
      }
    }
    if (-not $Simular) { LimpaInterrompido }
    Diz ("Renovacao: {0} arquivos, {1:N2} GB ({2})." -f $renArq, $renGB, $resultado)
  }
  RegistraSaude $Modo $nResets $v $m $renGB $renArq $resultado
  if (-not $Simular) { try { Set-Content -LiteralPath $estado -Value $inicio.ToString('yyyy-MM-dd HH:mm:ss', $inv) -Encoding ASCII } catch { } }
  Diz ("Fim da rotina em {0:N0} min." -f ((Get-Date) - $inicio).TotalMinutes)
  exit 0
}

# =====================================================================================================
# MODO VIGIA
if (-not ('OcioPC' -as [type])) {
Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class OcioPC {
  [StructLayout(LayoutKind.Sequential)] struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
  [DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO p);
  [DllImport("kernel32.dll")] static extern uint GetTickCount();
  [DllImport("shell32.dll")] static extern int SHQueryUserNotificationState(out int state);
  [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
  [DllImport("kernel32.dll")] static extern bool SetPriorityClass(IntPtr h, uint c);
  public static double SegundosSemUso() {
    LASTINPUTINFO l = new LASTINPUTINFO(); l.cbSize = (uint)Marshal.SizeOf(typeof(LASTINPUTINFO));
    if (!GetLastInputInfo(ref l)) return -1;
    return unchecked(GetTickCount() - l.dwTime) / 1000.0;
  }
  public static int Notificacao() { int s; return SHQueryUserNotificationState(out s) == 0 ? s : -1; }
  // BELOW_NORMAL: cede CPU a quem estiver usando o PC. Nao usa o "modo de fundo" (0x00100000), que poe a leitura
  // de disco no fim da fila e faz a medicao achar arquivos rapidos "lentos" quando outro programa le o disco.
  public static bool ModoFundo() { return SetPriorityClass(GetCurrentProcess(), 0x00004000); }
}
'@
}
if ([Diagnostics.Process]::GetCurrentProcess().SessionId -eq 0) { Diz "A vigia precisa rodar na sessao do usuario para saber se o PC esta em uso; saindo."; exit 1 }
$euProc = [Diagnostics.Process]::GetCurrentProcess()
if (-not $Simular) { try { [IO.File]::WriteAllText($pidF, ("{0}`t{1}" -f $euProc.Id, $euProc.StartTime.ToUniversalTime().Ticks)) } catch { } }
[void][OcioPC]::ModoFundo()   # CPU abaixo do normal: se alguem usar o PC, a vigia cede

# programas pedindo "manter a tela ligada" (video tocando, jogo): so da para ler como administrador
function PedidosTela {
  if (-not $admin) { return }
  try {
    $l = @(& "$env:windir\System32\powercfg.exe" /requests 2>$null); if ($LASTEXITCODE -ne 0) { return }
    $sec = -1; $quem = New-Object System.Collections.Generic.List[string]
    foreach ($y in $l) { $x = "$y".Trim(); if ($x -cmatch '^\p{Lu}+:$') { $sec++; continue }
      if ($sec -eq 0 -and $x.StartsWith('[')) { $nome = ($x -replace '^.*\\', ''); if (-not ($IgnorarPedidosTela | Where-Object { $nome -like $_ })) { $quem.Add($nome) } } }
    return $quem.ToArray()   # sem a virgula: com @() no chamador, lista vazia tem Count 0
  } catch { return }
}
function Ocioso {
  $seg = [OcioPC]::SegundosSemUso(); $ns = [OcioPC]::Notificacao()
  $motivo = $null
  if ($seg -lt 0) { $motivo = 'nao consegui ler o tempo sem uso' }
  elseif ($seg -lt $OciosoMin * 60) { $motivo = ("PC em uso (ultima interacao ha {0:N0} min)" -f ($seg / 60)) }
  elseif ($ns -eq 2 -or $ns -eq 3 -or $ns -eq 4 -or $ns -eq 7) { $motivo = 'jogo, tela cheia, apresentacao ou app em primeiro plano' }
  else {
    $tela = @(PedidosTela)
    if ($tela.Count) { $motivo = ('video ou jogo pedindo tela ligada: ' + (($tela | Select-Object -Unique) -join ', ')) }
    else { $w = GravacaoDiscoMBs; if ($w -lt 0) { $motivo = 'nao consegui ler a atividade do disco' } elseif ($w -gt 30) { $motivo = ("disco ocupado ({0:N0} MB/s gravando)" -f $w) } }
  }
  return [pscustomobject]@{ ok = ($null -eq $motivo); motivo = $motivo }
}
$inicioVigia = Get-Date
$sv = @{ verif = [datetime]::MinValue; pct = $null; degradado = $false; dia = (Get-Date).Date; gbHoje = 0.0; arqHoje = 0; pausaAte = [datetime]::MinValue
  fila = @(); i = 0; ultimoMotivo = ''; desdeVerifGB = 0.0; desdeVerifArq = 0; paradosSeguidos = 0; ultimaVerifOk = $inicioVigia; vivoEm = $inicioVigia }
# o que precisa sobreviver a um reinicio: dia, quanto ja gravou hoje, ate quando descansar, paradas seguidas e
# a data da ultima verificacao (para avisar se a vigia passar dias sem conseguir verificar)
if (Test-Path -LiteralPath $estadoVigia) {
  try {
    foreach ($l in (LeLinhas $estadoVigia)) { $kv = $l.Split('=', 2); if ($kv.Count -ne 2) { continue }
      switch ($kv[0]) { 'dia' { $sv.dia = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd', $inv) } 'gbHoje' { $sv.gbHoje = [double]::Parse($kv[1], $inv) } 'arqHoje' { $sv.arqHoje = [int]$kv[1] }
        'pausaAte' { $sv.pausaAte = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd HH:mm:ss', $inv) } 'paradosSeguidos' { $sv.paradosSeguidos = [int]$kv[1] }
        'ultimaVerifOk' { $sv.ultimaVerifOk = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd HH:mm:ss', $inv) }
        'vivoEm' { $sv.vivoEm = [datetime]::ParseExact($kv[1], 'yyyy-MM-dd HH:mm:ss', $inv) } } }
  } catch { $sv.pausaAte = (Get-Date).AddMinutes(60); Diz "Estado da vigia ilegivel; por seguranca descansa 60 min." }
}
function SalvaEstado {
  try { GravaSeguro $estadoVigia @(('dia=' + $sv.dia.ToString('yyyy-MM-dd')), ('gbHoje=' + $sv.gbHoje.ToString('0.000', $inv)), ('arqHoje=' + $sv.arqHoje),
      ('pausaAte=' + $sv.pausaAte.ToString('yyyy-MM-dd HH:mm:ss', $inv)), ('paradosSeguidos=' + $sv.paradosSeguidos), ('ultimaVerifOk=' + $sv.ultimaVerifOk.ToString('yyyy-MM-dd HH:mm:ss', $inv)), ('vivoEm=' + (Get-Date).ToString('yyyy-MM-dd HH:mm:ss', $inv))) } catch { }
}
function Status($estadoTxt) {
  try {
    $restGB = 0.0; for ($k = $sv.i; $k -lt $sv.fila.Count; $k++) { $restGB += $sv.fila[$k].n / 1GB }
    $txt = New-Object System.Collections.Generic.List[string]
    $txt.Add(("Rotina do SSD (vigia){0} - atualizado em {1:dd/MM/yyyy HH:mm}" -f $(if ($Simular) { ' SIMULACAO' } else { '' }), (Get-Date)))
    if (Test-Path -LiteralPath $paradaF) { $txt.Add('*** PARADA DE SEGURANCA: veja rotina_PARADA.txt e rotina_log.txt. Nada sera renovado ate o arquivo ser apagado. ***') }
    if (Test-Path -LiteralPath $atencaoF) { $txt.Add('*** ATENCAO: ' + ((LeLinhas $atencaoF) -join ' ') + ' ***') }
    if (Test-Path -LiteralPath $pendF) { $txt.Add('*** Ha casos para conferir em rotina_pendencias.txt ***') }
    $txt.Add("Estado agora: $estadoTxt")
    $txt.Add($(if ($sv.verif -gt [datetime]::MinValue) { "Ultima verificacao: {0:dd/MM HH:mm} - {1:N0}% dos arquivos velhos lentos ({2})" -f $sv.verif, $sv.pct, $(if ($sv.degradado) { 'renovando' } else { 'sem necessidade de renovar' }) } else { 'Ultima verificacao: ainda nao feita nesta sessao (espera o PC ficar parado)' }))
    $txt.Add(("Gravado hoje: {0:N1} GB{1} ({2} arquivos trocados)" -f $sv.gbHoje, $(if ($LimiteDiaGB -gt 0) { " de no maximo $LimiteDiaGB GB" } else { ' (sem limite por dia)' }), $sv.arqHoje))
    $txt.Add(("Falta na fila atual: {0:N1} GB" -f $restGB))
    $rv = Resets $inicioVigia
    $txt.Add(("Resets do SSD desde que a vigia comecou ({0:dd/MM HH:mm}): {1}" -f $inicioVigia, $(if ($rv -ge 999) { 'nao consegui ler o log de eventos' } else { $rv })))
    if ($script:grandes.Count) { $txt.Add(("Arquivos grandes demais para a renovacao automatica: {0} (lista em rotina_arquivos_grandes.txt)" -f $script:grandes.Count)) }
    $txt.Add('Historico detalhado: rotina_log.txt e saude_ssd.csv')
    GravaSeguro $statusF $txt.ToArray()
  } catch { }
}
function Espera($estadoTxt) {
  if ($estadoTxt -ne $sv.ultimoMotivo) { Diz ("Vigia: " + $estadoTxt); $sv.ultimoMotivo = $estadoTxt }
  # passou dias sem conseguir verificar (algo sempre "ocupando" o PC): deixa um aviso visivel
  if (((Get-Date) - $sv.ultimaVerifOk).TotalDays -ge $AvisoDias -and -not (Test-Path -LiteralPath $atencaoF)) {
    try { GravaSeguro $atencaoF @(("Ha {0:N0} dias a vigia nao consegue verificar o SSD. Motivo mais recente: {1}" -f ((Get-Date) - $sv.ultimaVerifOk).TotalDays, $estadoTxt)) } catch { }
  }
  Status $estadoTxt
  Start-Sleep -Seconds $ChecarSeg
}

Diz ("Vigia iniciada: trabalha so com o PC parado ha {0} min, {1}, verifica a cada {2} h." -f $OciosoMin, $(if ($LimiteDiaGB -gt 0) { "ate $LimiteDiaGB GB gravados por dia" } else { 'sem limite por dia' }), $VerificarCadaHoras)
$ciclos = 0
while ($true) {
  $ciclos++; if ($MaxCiclos -gt 0 -and $ciclos -gt $MaxCiclos) { Diz "Vigia: limite de ciclos de teste atingido."; break }
  if (Test-Path -LiteralPath $pararF) { Remove-Item -LiteralPath $pararF -Force -ErrorAction SilentlyContinue; Diz "Vigia: pedido de parada recebido; encerrando."; Status 'encerrada a pedido'; break }
  try {
    $agora = Get-Date
    # PC desligado ou suspenso (mais de 1 h sem a vigia rodar) nao conta como "dias sem conseguir verificar"
    $folga = $agora - $sv.vivoEm
    if ($folga.TotalHours -gt 1) { $sv.ultimaVerifOk = $sv.ultimaVerifOk + $folga; if ($sv.ultimaVerifOk -gt $agora) { $sv.ultimaVerifOk = $agora } }
    $sv.vivoEm = $agora
    if ($agora.Date -ne $sv.dia) { $sv.dia = $agora.Date; $sv.gbHoje = 0.0; $sv.arqHoje = 0; SalvaEstado }
    if (Test-Path -LiteralPath $paradaF) { Espera 'PARADA DE SEGURANCA (veja rotina_PARADA.txt)'; continue }
    if ($agora -lt $sv.pausaAte) { Espera ("descansando ate {0:dd/MM HH:mm}" -f $sv.pausaAte); continue }
    $o = Ocioso
    if (-not $o.ok) { Espera ("aguardando: " + $o.motivo); continue }
    LimpaInterrompido
    if (Test-Path -LiteralPath $paradaF) { continue }

    if (($agora - $sv.verif).TotalHours -ge $VerificarCadaHoras) {
      Status 'verificando o SSD'
      if ($sv.verif -gt [datetime]::MinValue -and $script:ultimaV) { RegistraSaude 'Vigia' (Resets $sv.verif) $script:ultimaV $script:ultimaM $sv.desdeVerifGB $sv.desdeVerifArq 'resumo desde a verificacao anterior' }
      CarregaHistorico
      $script:ultimaV = Varre; TrataBaksOrfaos $script:ultimaV.baks; $script:ultimaM = Mede $script:ultimaV
      $sv.verif = Get-Date; $sv.ultimaVerifOk = $sv.verif; $sv.pct = $script:ultimaM.pct; $sv.degradado = $script:ultimaM.degradado; $sv.desdeVerifGB = 0.0; $sv.desdeVerifArq = 0
      Remove-Item -LiteralPath $atencaoF -Force -ErrorAction SilentlyContinue
      if ($sv.degradado) { $sv.fila = @($script:ultimaV.velhos | Sort-Object ef); $sv.i = 0; Diz ("Vigia: degradacao detectada ({0:N1}%); fila de {1} arquivos." -f $sv.pct, $sv.fila.Count) }
      else { $sv.fila = @(); $sv.i = 0; Diz ("Vigia: sem degradacao relevante ({0:N1}%); proxima verificacao em {1} h." -f $sv.pct, $VerificarCadaHoras) }
      RegistraSaude 'Vigia-verificacao' (Resets $inicioVigia) $script:ultimaV $script:ultimaM 0 0 $(if ($sv.degradado) { 'vai renovar' } else { 'nada a renovar' })
      SalvaEstado
      continue   # a verificacao leva alguns minutos: confere de novo se o PC continua parado antes de gravar
    }
    if (-not $sv.degradado -or $sv.i -ge $sv.fila.Count) { Espera ("nada a renovar ate a proxima verificacao ({0:dd/MM HH:mm})" -f $sv.verif.AddHours($VerificarCadaHoras)); continue }
    if ($LimiteDiaGB -gt 0 -and $sv.gbHoje -ge $LimiteDiaGB) { Espera ("limite do dia atingido ({0:N1} GB gravados); continua amanha" -f $sv.gbHoje); continue }
    if ((Resets $agora.AddHours(-6)) -gt 0) { Espera 'o SSD teve reset nas ultimas 6 h (ou o log de eventos nao pode ser lido); aguardando sem gravar'; continue }
    if ((EspacoLivreGB) -lt ($MargemLivreGB + $MaxArquivoGB)) { Espera ("pouco espaco livre no C: ({0:N0} GB); aguardando liberar espaco" -f (EspacoLivreGB)); continue }

    $iAntes = $sv.i
    $i = $sv.i; $lote = MontaLote $sv.fila ([ref]$i); $sv.i = $i
    if ($lote.Count -eq 0) { continue }
    Status ("renovando uma rajada de {0} arquivos" -f $lote.Count)
    $iniRaj = Get-Date
    $r = Rajada $lote -ParaSeUsar
    $sv.gbHoje += $r.gravGB; $sv.arqHoje += $r.ok; $sv.desdeVerifGB += $r.gb; $sv.desdeVerifArq += $r.ok
    Diz ("Vigia: rajada com {0} de {1} arquivos trocados, {2:N2} GB (gravados {3:N2} GB). Hoje: {4:N1} GB.{5}" -f $r.ok, $lote.Count, $r.gb, $r.gravGB, $sv.gbHoje, $(if ($r.motivo -and $r.motivo -ne 'fila concluida') { ' Motivo do fim: ' + $r.motivo } else { '' }))
    # o usuario voltou ou a protecao parou sem erro: o resto do lote volta para a fila (o que ja foi trocado e pulado pelo historico)
    if ($r.motivo -eq 'o PC voltou a ser usado' -or ($r.parado -and -not $r.erro)) { $sv.i = $iAntes }
    if (-not $Simular -and (Resets $iniRaj) -gt 0) { Parada 'reset do SSD durante uma rajada' }
    elseif ($r.erro) { Parada $r.motivo }
    elseif ($r.motivo -like 'PARADO*') {
      $sv.paradosSeguidos++
      if ($sv.paradosSeguidos -ge 3) { $sv.paradosSeguidos = 0; Parada ("a protecao parou 3 rajadas seguidas; ultima: " + $r.motivo) }
      else { $sv.pausaAte = (Get-Date).AddMinutes(30); Diz ("Vigia: protecao parou a rajada ({0}); pausa de 30 min." -f $r.motivo) }
    }
    else {
      if ($r.ok -gt 0) { $sv.paradosSeguidos = 0 }
      if (-not $Simular) { $desc = DescansoPara $r.gravGB $r.ok ((Get-Date) - $iniRaj).TotalMinutes; if ($desc -gt 0) { $sv.pausaAte = (Get-Date).AddSeconds($desc) } }
    }
    SalvaEstado
  } catch {
    Diz ("Vigia: erro inesperado ({0}); tenta de novo em {1} s." -f $_.Exception.Message, $ChecarSeg)
    Start-Sleep -Seconds $ChecarSeg
  }
}

} finally {
  if ($Modo -eq 'Vigia' -and -not $Simular) { try { if ([IO.File]::Exists($pidF) -and ([IO.File]::ReadAllText($pidF) -split "`t")[0] -eq "$PID") { [IO.File]::Delete($pidF) } } catch { } }
  if ($tem) { try { $trava.ReleaseMutex() } catch { } }
  if ($trava) { $trava.Dispose() }
}
