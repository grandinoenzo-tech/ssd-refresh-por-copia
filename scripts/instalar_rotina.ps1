# Instala a "vigia" do SSD no Agendador de Tarefas do Windows.
# Rodar em PowerShell ABERTO COMO ADMINISTRADOR:
#   powershell -ExecutionPolicy Bypass -File "<pasta-do-repositorio>\scripts\instalar_rotina.ps1"
# Para remover (tambem como administrador):
#   powershell -ExecutionPolicy Bypass -File "<pasta-do-repositorio>\scripts\instalar_rotina.ps1" -Remover
# Rodar de novo com a vigia ativa (por exemplo, depois de atualizar os scripts) para a vigia antiga com calma e
# inicia a nova.
#
# O que fica instalado: uma tarefa que inicia rotina_ssd.ps1 -Modo Vigia quando voce entra no Windows e confere
# de hora em hora se ela continua rodando, sem janela. A vigia fica em segundo plano e so trabalha com o PC parado
# ha 20 min, sem jogo, video ou tela cheia e com o disco calmo. Uma vez por dia mede uma amostra; se achar arquivos
# velhos lentos, renova em rajadas de ate 1,5 GB com 13 min de descanso, sem limite por dia.
# Para sozinha em reset do SSD ou erro. Situacao atual em "rotina_status.txt".
param([switch]$Remover)
$nome = 'Manutencao SSD KLEVV'
$base = Split-Path -Parent $PSScriptRoot
$pararF = Join-Path $base 'rotina_PARAR.txt'
$script = Join-Path $PSScriptRoot 'rotina_ssd.ps1'
$adm = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $adm) { 'Abra o PowerShell como administrador e rode de novo.'; exit 1 }
$pidF = Join-Path $base 'rotina_vigia.pid'
$logF = Join-Path $base 'rotina_log.txt'
# a vigia e reconhecida por tres caminhos, porque a linha de comando do processo nem sempre e legivel
# (com conhost --headless, por exemplo): pela linha de comando, pelo arquivo rotina_vigia.pid e pelo Agendador
function IdsVigia {
  $ids = New-Object System.Collections.Generic.List[int]
  foreach ($p in @(Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" | Where-Object { $_.CommandLine -match 'rotina_ssd\.ps1' -and $_.CommandLine -match '-Modo\s+Vigia' })) { $ids.Add([int]$p.ProcessId) }
  if (Test-Path -LiteralPath $pidF) {
    try {
      $x = (Get-Content -LiteralPath $pidF -TotalCount 1).Split("`t"); $pr = Get-Process -Id ([int]$x[0]) -ErrorAction Stop
      if ($pr.ProcessName -eq 'powershell' -and [Math]::Abs($pr.StartTime.ToUniversalTime().Ticks - [int64]$x[1]) -lt 50000000 -and -not $ids.Contains($pr.Id)) { $ids.Add($pr.Id) }
    } catch { }
  }
  return $ids.ToArray()
}
function TarefaRodando { $t = Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue; return [bool]($t -and $t.State -eq 'Running') }
function VigiaAtiva { return ((@(IdsVigia).Count -gt 0) -or (TarefaRodando)) }
# pede para a vigia parar entre uma rajada e outra, sem interromper uma troca no meio. Devolve $true se parou.
function ParaVigia([int]$minutos, [switch]$ForcarNoFim) {
  if (VigiaAtiva) {
    Set-Content -LiteralPath $pararF -Value (Get-Date) -Encoding ASCII
    Write-Host 'Pedindo para a vigia em execucao parar (pode levar alguns minutos se ela estiver no meio de uma rajada)...'
    $limite = (Get-Date).AddMinutes($minutos)
    while ((VigiaAtiva) -and (Get-Date) -lt $limite) { Start-Sleep -Seconds 10 }
    if (VigiaAtiva) {
      if (-not $ForcarNoFim) { Remove-Item -LiteralPath $pararF -Force -ErrorAction SilentlyContinue; return $false }
      Write-Host "A vigia nao parou em $minutos min; encerrando o processo (a limpeza abaixo confere o que ficou pela metade)."
      foreach ($id in @(IdsVigia)) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
      Stop-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue
      Start-Sleep -Seconds 3
    }
    Start-Sleep -Seconds 3   # deixa o conhost da instancia antiga terminar
  }
  Remove-Item -LiteralPath $pararF -Force -ErrorAction SilentlyContinue   # um pedido que sobrou faria a proxima vigia sair na hora
  return $true
}
# confirma que a vigia nova comecou: processo reconhecido, ou tarefa em execucao com "Vigia iniciada" no log depois de $desde
function VigiaComecou($desde) {
  if (@(IdsVigia).Count) { return $true }
  if (-not (TarefaRodando) -or -not (Test-Path -LiteralPath $logF)) { return $false }
  foreach ($l in @(Get-Content -LiteralPath $logF -Tail 40)) {
    if ($l -match '^(\d\d/\d\d \d\d:\d\d:\d\d) .*Vigia iniciada') {
      $quando = [datetime]::MinValue
      if ([datetime]::TryParseExact($Matches[1], 'dd/MM HH:mm:ss', [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::None, [ref]$quando) -and $quando -ge $desde.AddSeconds(-5)) { return $true }
    }
  }
  return $false
}

if ($Remover) {
  [void](ParaVigia 15 -ForcarNoFim)
  # termina o que a vigia deixou pendente (copias de seguranca das ultimas trocas, troca interrompida)
  if (Test-Path -LiteralPath $script) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Modo Limpar | Out-Null }
  try { Unregister-ScheduledTask -TaskName $nome -Confirm:$false -ErrorAction Stop; 'Tarefa removida. Nenhum arquivo seu foi apagado.' }
  catch { if (Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue) { 'Falhou ao remover a tarefa: ' + $_.Exception.Message; exit 1 } else { 'Nao havia tarefa instalada.' } }
  exit 0
}

if (-not (Test-Path -LiteralPath $script)) { "Nao encontrei $script"; exit 1 }
if (-not (ParaVigia 20)) { 'A vigia que ja estava rodando nao parou em 20 min. NADA foi alterado. Tente de novo mais tarde.'; exit 1 }
$usuario = "{0}\{1}" -f $env:USERDOMAIN, $env:USERNAME
# conhost --headless: roda sem nenhuma janela (o -WindowStyle Hidden nao esconde quando o Windows Terminal e o padrao)
$acao = New-ScheduledTaskAction -Execute "$env:SystemRoot\System32\conhost.exe" -Argument ('--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File "{0}" -Modo Vigia' -f $script) -WorkingDirectory $PSScriptRoot
$gatilhos = @(
  (New-ScheduledTaskTrigger -AtLogOn -User $usuario),
  # de hora em hora: se a vigia parou por qualquer motivo, volta (se ja estiver rodando, o Agendador ignora)
  (New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Hours 1))
)
# Interactive = roda na sua sessao (precisa disso para saber se o PC esta em uso); Highest = cobre Program Files
$quem = New-ScheduledTaskPrincipal -UserId $usuario -LogonType Interactive -RunLevel Highest
$conf = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
try {
  Register-ScheduledTask -TaskName $nome -Description 'Vigia do SSD KLEVV C910G: com o PC parado, detecta dado envelhecido e renova por copia (scripts\rotina_ssd.ps1).' -Action $acao -Trigger $gatilhos -Principal $quem -Settings $conf -Force -ErrorAction Stop | Out-Null
} catch { 'Falhou ao registrar a tarefa: ' + $_.Exception.Message; exit 1 }
if (-not (Get-ScheduledTask -TaskName $nome -ErrorAction SilentlyContinue)) { 'A tarefa nao aparece no Agendador depois do registro. Nada foi instalado.'; exit 1 }
$desde = Get-Date
try { Start-ScheduledTask -TaskName $nome -ErrorAction Stop } catch { 'Tarefa registrada, mas nao iniciou agora (vai iniciar em ate 1 hora ou no proximo logon): ' + $_.Exception.Message; exit 1 }
$ok = $false
for ($k = 0; $k -lt 12 -and -not $ok; $k++) { Start-Sleep -Seconds 5; $ok = VigiaComecou $desde }
if ($ok) { 'Tudo certo: a vigia esta instalada e rodando.' } else { 'A tarefa foi registrada, mas nao consegui confirmar que a vigia comecou. Veja o fim de rotina_log.txt e rotina_status.txt.' }
'Acompanhe em: ' + (Join-Path $base 'rotina_status.txt')
