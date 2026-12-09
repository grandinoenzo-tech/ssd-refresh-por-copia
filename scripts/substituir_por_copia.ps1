# Renova arquivos antigos gravando-os em LUGAR NOVO do SSD: copia para "<nome>.~refresh.tmp" na mesma pasta,
# confere o SHA-256 da copia lida direto do disco (sem cache) contra o original e so entao troca o original
# pela copia com ReplaceFile do Windows, guardando o original como "<nome>.~refresh.bak"
# (mantem nome, permissoes, atributos e fluxos alternativos). Datas sao restauradas.
# Seguranca:
#  - nada e trocado sem um flush que garanta que as copias do grupo estao gravadas de vez, nem se o SSD teve
#    reset durante o grupo (as copias sao descartadas e os originais ficam);
#  - o original fica travado contra gravacao durante a conferencia e a troca; se mudou depois da copia
#    (tamanho, identificador, data de alteracao do NTFS, data de modificacao), nao troca;
#  - depois da troca confere que o .bak e mesmo o original copiado; se outro programa salvou no meio, desfaz;
#  - se a troca falhar no meio, o original (.bak) ou a copia conferida volta ao lugar e a execucao para;
#  - copia diferente do original, flush com erro ou reset do SSD gravam o arquivo -Trava e param tudo;
#  - com -Sobras, o .bak NAO e apagado na hora: fica registrado para a rotina apagar no ciclo seguinte, depois
#    de o Windows ter gravado tudo (inclusive fluxos alternativos). Sem -Sobras, e apagado logo.
# Ritmo: troca em grupos de 128 MB; pausa quando o SSD fica lento e PARA no primeiro bloco > -AbortaMs.
# Exige espaco livre de pelo menos o arquivo + -MargemLivreGB (abaixo da margem, para).
# Pula: somente-leitura, sistema, compactados, esparsos, criptografados, atalhos/juncoes, offline, arquivos com
# mais de um hardlink, com atributos estendidos (EA) e em uso. Retomada pelo -Registro.
# A ultima linha de saida antes do "Fim" e "RESULTADO;<trocados>;<bytes trocados>;<bytes gravados>;<motivo>".
param(
  [string[]]$Pastas = @(),
  [string[]]$Arquivos = @(),
  [datetime]$AntesDe = '2026-09-01',
  [double]$LimiteGB = 1,
  [int]$MinKB = 64,
  [int]$LentoMs = 1500,
  [int]$PausaSeg = 45,
  [int]$AbortaMs = 10000,
  [int]$MaxResets = 1,
  [int]$LimiteArquivos = 0,
  [double]$DescansoCadaGB = 999,
  [double]$MargemLivreGB = 30,
  [string]$Registro = '',
  [string]$Sobras = '',
  [string]$Pendencias = '',
  [string]$Trava = '',
  [switch]$ParaSeUsar,
  [int]$UsoSeg = 60,
  [string]$Log = ''
)
$ErrorActionPreference = 'Stop'
$inv = [Globalization.CultureInfo]::InvariantCulture
if (-not ('NatLinks3' -as [type])) {
Add-Type -TypeDefinition @'
using System; using System.IO; using System.Runtime.InteropServices; using Microsoft.Win32.SafeHandles;
public static class NatLinks3 {
  [StructLayout(LayoutKind.Sequential, Pack=4)] struct BHFI { public uint attr; public long c; public long a; public long w; public uint vol; public uint szHi; public uint szLo; public uint links; public uint idxHi; public uint idxLo; }
  [StructLayout(LayoutKind.Sequential)] struct FBI { public long c; public long a; public long w; public long ch; public uint attr; }
  [StructLayout(LayoutKind.Sequential)] struct IOSB { public IntPtr s; public IntPtr i; }
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetFileInformationByHandle(SafeFileHandle h, out BHFI i);
  [DllImport("kernel32.dll", SetLastError=true)] static extern bool GetFileInformationByHandleEx(SafeFileHandle h, int cls, out FBI i, uint size);
  [DllImport("ntdll.dll")] static extern int NtQueryInformationFile(SafeFileHandle h, out IOSB io, out uint info, uint len, int cls);
  [DllImport("kernel32.dll", SetLastError=true, CharSet=CharSet.Unicode)] static extern SafeFileHandle CreateFileW(string name, uint access, uint share, IntPtr sec, uint disp, uint flags, IntPtr tmpl);
  public static uint Count(string path) { using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) { BHFI i; if (!GetFileInformationByHandle(fs.SafeFileHandle, out i)) return 99; return i.links; } }
  public static ulong Id(SafeFileHandle h) { BHFI i; if (!GetFileInformationByHandle(h, out i)) throw new System.ComponentModel.Win32Exception(); return ((ulong)i.idxHi << 32) | i.idxLo; }
  public static ulong IdDe(string path) { using (var fs = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete)) { return Id(fs.SafeFileHandle); } }
  // "ChangeTime" do NTFS: muda em qualquer gravacao, mesmo que o programa devolva a data de modificacao antiga
  public static long Change(SafeFileHandle h) { FBI i; if (!GetFileInformationByHandleEx(h, 0, out i, (uint)Marshal.SizeOf(typeof(FBI)))) throw new System.ComponentModel.Win32Exception(); return i.ch; }
  // tamanho dos atributos estendidos (EA); -1 se nao der para saber (tratado como "tem EA": nao troca)
  public static long EaSize(SafeFileHandle h) { IOSB io; uint sz; int st = NtQueryInformationFile(h, out io, out sz, 4, 7); return st == 0 ? (long)sz : -1; }
  // o ReplaceFile precisa renomear o original: se outro programa o abriu sem permitir isso, nem vale copiar
  public static bool PodeTrocar(string path) {
    // DELETE | FILE_READ_ATTRIBUTES | GENERIC_WRITE: o mesmo acesso que a troca e a restauracao das datas vao precisar
    using (SafeFileHandle h = CreateFileW(path, 0x00010000 | 0x0080 | 0x40000000, 0x7, IntPtr.Zero, 3, 0, IntPtr.Zero)) { return !h.IsInvalid; }
  }
}
'@
}
$SUF = '.~refresh.tmp'; $BAK = '.~refresh.bak'
function Diz($m) { $l = "{0:HH:mm:ss} {1}" -f (Get-Date), $m; $l; if ($Log) { try { Add-Content -LiteralPath $Log -Value $l -Encoding UTF8 } catch { } } }
# resets do SSD (stornvme 129); se o log de eventos nao puder ser lido, devolve um numero alto (na duvida, para)
function Resets($desde) {
  try { return @(Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='stornvme'; Id=129; StartTime=$desde} -ErrorAction Stop).Count }
  catch { if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { return 0 }; return 999 }
}
function NossoNome($nome) { return ($nome.EndsWith($SUF) -or $nome.EndsWith($BAK) -or $nome -match '~RF[0-9a-f]+\.TMP$') }
function Anota($arq, $linha) { if ($arq) { try { [IO.File]::AppendAllText($arq, $linha + "`r`n") } catch { } } }
function Fim($ok, $feitoB, $gravB, $mot, $pul, $paus, $seg, $ini) {
  'RESULTADO;{0};{1};{2};{3}' -f $ok, $feitoB, $gravB, $mot
  Diz ([string]::Format($inv, "Fim ({0}). Regravados: {1} arquivos, {2:0.00} GB em {3:0} s ({4:0} MB/s). Gravados no total: {5:0.00} GB. Pulados (em uso, protegidos ou especiais): {6}. Pausas por lentidao: {7}. Resets: {8}.", $mot, $ok, ($feitoB / 1GB), $seg, (($feitoB / 1MB) / [Math]::Max(1, $seg)), ($gravB / 1GB), $pul, $paus, (Resets $ini)))
}
$inicio = Get-Date
if ($Trava -and (Test-Path -LiteralPath $Trava)) { Fim 0 0 0 "BLOQUEADO: existe $Trava" 0 0 0 $inicio; exit 0 }

$feitos = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
if ($Registro -and (Test-Path -LiteralPath $Registro)) { foreach ($l in [IO.File]::ReadAllLines($Registro)) { [void]$feitos.Add($l) } }
$skipAttr = [IO.FileAttributes]::ReadOnly -bor [IO.FileAttributes]::Compressed -bor [IO.FileAttributes]::SparseFile -bor [IO.FileAttributes]::Encrypted -bor [IO.FileAttributes]::ReparsePoint -bor [IO.FileAttributes]::Offline -bor [IO.FileAttributes]::System
$lista = New-Object System.Collections.Generic.List[string]; $filaBytes = 0L
$vistas = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
$st = New-Object System.Collections.Generic.Stack[string]
foreach ($a in $Arquivos) { try { $f = New-Object IO.FileInfo($a); if ($f.Exists -and -not ($f.Attributes -band $skipAttr) -and -not (NossoNome $f.Name) -and -not $feitos.Contains($f.FullName)) { $lista.Add($f.FullName); $filaBytes += $f.Length } } catch { } }
foreach ($p in $Pastas) { $st.Push($p) }
while ($st.Count) {
  $d = $st.Pop()
  try {
    $di = New-Object IO.DirectoryInfo($d)
    if (-not $vistas.Add($di.FullName.TrimEnd('\'))) { continue }
    foreach ($s in $di.GetDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s.FullName) } }
    foreach ($f in $di.GetFiles()) {
      if ($f.Name.EndsWith($BAK)) {
        # .bak sem o arquivo no lugar e com a copia ao lado: troca interrompida no meio; o original volta
        $base = $f.FullName.Substring(0, $f.FullName.Length - $BAK.Length)
        if (-not [IO.File]::Exists($base) -and -not [IO.Directory]::Exists($base)) {
          if ([IO.File]::Exists($base + $SUF)) {
            try { [IO.File]::Move($f.FullName, $base); try { [IO.File]::Delete($base + $SUF) } catch { }; Diz ("ATENCAO: troca interrompida desfeita, original devolvido a " + $base); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} troca interrompida desfeita: {1}" -f (Get-Date), $base) }
            catch { Diz ("ATENCAO: o original de {0} esta em {1}" -f $base, $f.FullName); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} original em {1} (deveria estar em {2})" -f (Get-Date), $f.FullName, $base) }
          } else { Diz ("ATENCAO: {0} existe sem o arquivo {1}; nao mexi" -f $f.FullName, $base); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} {1} existe sem o arquivo {2}; conferir" -f (Get-Date), $f.FullName, $base) }
        }
        continue
      }
      if ($f.Name.EndsWith($SUF)) {
        # copia temporaria de rodada interrompida: so apaga se o arquivo de verdade esta no lugar e nao ha troca pela metade
        $base = $f.FullName.Substring(0, $f.FullName.Length - $SUF.Length)
        if ([IO.File]::Exists($base) -and -not [IO.File]::Exists($base + $BAK)) { try { $f.Delete() } catch { } }
        continue
      }
      if (NossoNome $f.Name) { continue }
      if ($f.CreationTime -lt $AntesDe -and $f.LastWriteTime -lt $AntesDe -and $f.Length -ge ($MinKB * 1KB) -and -not ($f.Attributes -band $skipAttr) -and -not $feitos.Contains($f.FullName)) { $lista.Add($f.FullName); $filaBytes += $f.Length }
    }
  } catch { }
}
Diz ("Inicio: {0} arquivos na fila, {2:N1} GB ({1} ja feitos em rodadas anteriores)." -f $lista.Count, $feitos.Count, ($filaBytes/1GB))
$NB = [IO.FileOptions]0x20000000
$buf = New-Object byte[] (8MB); $buf2 = New-Object byte[] (8MB)
function HashSemCache($path) {
  $h = [System.Security.Cryptography.SHA256]::Create()
  $s = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite, 4096, $NB)
  try { while (($n = $s.Read($buf2, 0, $buf2.Length)) -gt 0) { [void]$h.TransformBlock($buf2, 0, $n, $null, 0) } } finally { $s.Close() }
  [void]$h.TransformFinalBlock($buf2, 0, 0); return [BitConverter]::ToString($h.Hash)
}
$feito = 0L; $gravado = 0L; $ok = 0; $pulados = 0; $semEspaco = 0; $pausas = 0; $budget = [int64]($LimiteGB * 1GB)
$proxCheque = 256MB; $resets = 0; $motivo = 'fila concluida'; $abortar = $false
$pend = New-Object System.Collections.Generic.List[object]; $pendBytes = 0L
$swT = [Diagnostics.Stopwatch]::StartNew()
$ocioTipo = 'OcioPC' -as [type]

function Descarta {
  foreach ($e in $script:pend) { try { if ([IO.File]::Exists($e.t) -and [IO.File]::Exists($e.p)) { [IO.File]::Delete($e.t) } } catch { } }
  $script:pend.Clear(); $script:pendBytes = 0L
}
function Para($m, [switch]$Travar) {
  $script:abortar = $true; $script:motivo = $m
  if ($Travar -and $Trava) { try { [IO.File]::WriteAllText($Trava, ("{0:yyyy-MM-dd HH:mm:ss} {1}`r`nA renovacao automatica esta parada ate alguem conferir. Veja rotina_log.txt. Para liberar, apague este arquivo.`r`n" -f (Get-Date), $m)) } catch { } }
}
# troca falhou: garante que o arquivo do usuario esta no lugar antes de apagar qualquer coisa
function Recupera($e, $bakE, $trocando, $msg) {
  if ([IO.File]::Exists($e.p)) {
    if (-not $trocando -or (New-Object IO.FileInfo($e.p)).Length -eq $e.len) { try { if ([IO.File]::Exists($e.t)) { [IO.File]::Delete($e.t) } } catch { } }
    # falha inofensiva (ex.: "Unable to remove the file to be replaced", outro programa segurou o arquivo na hora):
    # o original continua no lugar, e o mesmo arquivo de antes, e nao ha .bak. So pula, sem parar a rotina.
    if ($trocando -and -not [IO.File]::Exists($bakE)) {
      $mesmo = $false; try { $mesmo = ([NatLinks3]::IdDe($e.p) -eq $e.id -and (New-Object IO.FileInfo($e.p)).Length -eq $e.len) } catch { }
      if ($mesmo -and -not [IO.File]::Exists($e.t)) { Diz ("   pulado: outro programa segurou o arquivo na hora da troca; original intacto: {0} ({1})" -f $e.p, $msg); return }
    }
    if ($trocando) { Diz ("   ATENCAO: troca falhou com o arquivo no lugar ({0}): {1}" -f $msg, $e.p); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} troca falhou, arquivo no lugar, verificar sobras: {1}" -f (Get-Date), $e.p); Para ("ERRO: troca falhou em " + $e.p) -Travar }
    return
  }
  if ([IO.File]::Exists($bakE)) {
    try { [IO.File]::Move($bakE, $e.p); try { if ([IO.File]::Exists($e.t)) { [IO.File]::Delete($e.t) } } catch { }
      Diz ("   ATENCAO: troca falhou ({0}); original restaurado: {1}" -f $msg, $e.p) }
    catch { Diz ("   ATENCAO: troca falhou e nao consegui restaurar {0}; o original esta em {1}" -f $e.p, $bakE); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} original em {1} (deveria estar em {2})" -f (Get-Date), $bakE, $e.p) }
  } elseif ($trocando -and [IO.File]::Exists($e.t)) {
    try { [IO.File]::Move($e.t, $e.p); try { [IO.File]::SetCreationTimeUtc($e.p, $e.ct); [IO.File]::SetLastWriteTimeUtc($e.p, $e.wt) } catch { }
      Diz ("   ATENCAO: troca falhou ({0}); copia conferida colocada no lugar: {1}" -f $msg, $e.p) }
    catch { Diz ("   ATENCAO: troca falhou e a copia conferida esta em {0}" -f $e.t); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} copia conferida em {1} (deveria estar em {2})" -f (Get-Date), $e.t, $e.p) }
  } elseif (-not $trocando) {
    try { if ([IO.File]::Exists($e.t)) { [IO.File]::Delete($e.t) } } catch { }   # o proprio usuario apagou/moveu o arquivo antes da troca
    return
  } else { Diz ("   ATENCAO: {0} nao esta no lugar depois da troca ({1})" -f $e.p, $msg); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} sumiu na troca: {1}" -f (Get-Date), $e.p) }
  Para ("ERRO: troca falhou em " + $e.p) -Travar
}
function Efetiva {
  if ($script:pend.Count -eq 0) { return }
  # um flush forcado no ultimo arquivo do grupo: manda o SSD gravar tudo o que esta no cache dele antes das trocas.
  # Sem essa garantia nada e trocado: as copias sao descartadas e os originais ficam como estao.
  $t = [Diagnostics.Stopwatch]::StartNew(); $erroFlush = $null
  try { $fl = New-Object IO.FileStream($script:pend[$script:pend.Count - 1].t, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, ([IO.FileShare]::ReadWrite -bor [IO.FileShare]::Delete)); try { $fl.Flush($true) } finally { $fl.Close() } } catch { $erroFlush = $_.Exception.Message }
  $t.Stop()
  if ($erroFlush) { Descarta; Para ("ERRO: flush do grupo falhou: " + $erroFlush) -Travar; return }
  if ($t.Elapsed.TotalMilliseconds -gt $AbortaMs) { Descarta; Para ("PARADO: flush do grupo levou {0:N0} ms" -f $t.Elapsed.TotalMilliseconds); return }
  # reset do SSD enquanto o grupo era gravado: a conferencia pode ter lido o cache do controlador; nao troca nada
  $r = Resets $script:inicio
  if ($r -gt $script:resets) { $script:resets = $r; Descarta; Para "ERRO: reset do SSD durante o grupo; copias descartadas, originais mantidos" -Travar; return }
  foreach ($e in $script:pend.ToArray()) {
    if ($script:abortar -and $script:motivo -like 'ERRO*') { try { if ([IO.File]::Exists($e.t) -and [IO.File]::Exists($e.p)) { [IO.File]::Delete($e.t) } } catch { }; continue }
    $bakE = $e.p + $BAK; $trocando = $false
    try {
      if ([IO.File]::Exists($bakE)) { throw "ja existe $bakE de uma troca anterior" }
      # trava o original contra gravacao de outros programas ate o fim da troca e confere que e o mesmo arquivo da copia
      $guard = New-Object IO.FileStream($e.p, [IO.FileMode]::Open, [IO.FileAccess]::Read, ([IO.FileShare]::Read -bor [IO.FileShare]::Delete))
      try {
        if ($guard.Length -ne $e.len -or [NatLinks3]::Id($guard.SafeFileHandle) -ne $e.id -or [NatLinks3]::Change($guard.SafeFileHandle) -ne $e.chg -or
            [NatLinks3]::EaSize($guard.SafeFileHandle) -ne 0 -or [IO.File]::GetLastWriteTimeUtc($e.p) -ne $e.wt) { throw "original alterado durante a renovacao; copia descartada" }
        $trocando = $true
        [IO.File]::Replace($e.t, $e.p, $bakE)
        $trocando = $false
      } finally { $guard.Close() }
      # o .bak tem de ser o arquivo que foi copiado; se outro programa salvou por cima no meio, o .bak e a versao NOVA
      $idBak = [uint64]0; try { $idBak = [NatLinks3]::IdDe($bakE) } catch { }
      if ($idBak -ne $e.id) {
        $desfez = $false
        try { [IO.File]::Move($e.p, $e.t); [IO.File]::Move($bakE, $e.p); $desfez = $true; try { [IO.File]::Delete($e.t) } catch { } } catch { }
        if ($desfez) { Diz ("   ATENCAO: outro programa salvou {0} durante a troca; a versao dele foi mantida" -f $e.p) }
        else { Diz ("   ATENCAO: outro programa salvou {0} durante a troca e nao consegui desfazer; a versao dele esta em {1}" -f $e.p, $bakE); Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} versao nova de {1} esta em {2}; NAO apagar" -f (Get-Date), $e.p, $bakE) }
        Para ("ERRO: arquivo salvo por outro programa durante a troca: " + $e.p) -Travar
        continue
      }
      # restaura as datas uma a uma e confere; se nao deu, o .bak (com a data original) fica para a rotina devolver
      $erroData = $null
      try { [IO.File]::SetCreationTimeUtc($e.p, $e.ct) } catch { $erroData = $_.Exception.Message }
      try { [IO.File]::SetLastWriteTimeUtc($e.p, $e.wt) } catch { $erroData = $_.Exception.Message }
      try { [IO.File]::SetLastAccessTimeUtc($e.p, $e.at) } catch { }
      $dataOk = $false; try { $dataOk = ([IO.File]::GetLastWriteTimeUtc($e.p) -eq $e.wt -and [IO.File]::GetCreationTimeUtc($e.p) -eq $e.ct) } catch { }
      if (-not $dataOk) { Diz ("   ATENCAO: nao consegui restaurar a data de {0} ({1}); a data original fica guardada em {2}" -f $e.p, $erroData, $bakE) }
      if ($Sobras) { if ($dataOk) { Anota $Sobras ("{0}`t{1}" -f $bakE, $e.wt.Ticks) } else { Anota $Sobras $bakE } }   # finalizado no proximo ciclo da rotina
      elseif ($dataOk) { try { [IO.File]::SetAttributes($bakE, [IO.FileAttributes]::Normal); [IO.File]::Delete($bakE) } catch { } }
      else { Anota $Pendencias ("{0:yyyy-MM-dd HH:mm} data de {1} nao restaurada; original mantido em {2}" -f (Get-Date), $e.p, $bakE) }
      $script:feito += $e.len; $script:ok++
      Anota $Registro $e.p
    } catch {
      $script:pulados++
      $msg = $_.Exception.Message; if ($_.Exception.InnerException) { $msg = $_.Exception.InnerException.Message }
      try { Recupera $e $bakE $trocando $msg } catch { Diz ("   ATENCAO: erro ao recuperar {0}: {1}" -f $e.p, $_.Exception.Message); Para ("ERRO: recuperacao falhou em " + $e.p) -Travar }
    }
  }
  $script:pend.Clear(); $script:pendBytes = 0L
  if ($t.Elapsed.TotalMilliseconds -gt $LentoMs -and -not $script:abortar) { $script:pausas++; Diz ("   SSD lento ({0:N0} ms no flush do grupo): pausa de {1} s" -f $t.Elapsed.TotalMilliseconds, $PausaSeg); Start-Sleep -Seconds $PausaSeg }
}

foreach ($path in $lista) {
  if ($abortar) { break }
  if ($Trava -and (Test-Path -LiteralPath $Trava)) { $motivo = "BLOQUEADO: existe $Trava"; break }
  if (($feito + $pendBytes) -ge $budget) { $motivo = "limite de $LimiteGB GB atingido"; break }
  if ($LimiteArquivos -gt 0 -and ($ok + $pend.Count) -ge $LimiteArquivos) { $motivo = "limite de $LimiteArquivos arquivos atingido"; break }
  if ($ParaSeUsar -and $ocioTipo) { $sem = $ocioTipo::SegundosSemUso(); if ($sem -ge 0 -and $sem -lt $UsoSeg) { $motivo = 'o PC voltou a ser usado'; break } }
  if ($gravado -ge $proxCheque) {
    $proxCheque = $gravado + 256MB
    $r = Resets $inicio
    if ($r -gt $resets) { $resets = $r; Descarta; Para "ERRO: reset do SSD durante a execucao (grupo pendente descartado)" -Travar; break }
    Diz ("Progresso: {0} arquivos, {1:N1} GB, {2:N0} MB/s medios, {3} pausas, {4} pulados." -f $ok, ($feito/1GB), (($feito/1MB)/[Math]::Max(1,$swT.Elapsed.TotalSeconds)), $pausas, $pulados)
  }
  $tmp = $path + $SUF; $erroHash = $false; $criou = $false; $efetivar = $false
  try {
    $fi = New-Object IO.FileInfo($path)
    if (-not $fi.Exists -or ($fi.Attributes -band $skipAttr) -or (NossoNome $fi.Name)) { $pulados++; continue }
    if ([IO.File]::Exists($path + $BAK)) { $pulados++; continue }   # troca anterior ainda sendo finalizada pela rotina
    if ([NatLinks3]::Count($path) -ne 1) { $pulados++; continue }
    if (-not [NatLinks3]::PodeTrocar($path)) { $pulados++; continue }
    $drv = New-Object IO.DriveInfo([IO.Path]::GetPathRoot($path)); $livre = $drv.AvailableFreeSpace; $margem = [int64]($MargemLivreGB * 1GB)
    if ($livre -lt $margem) { Para ([string]::Format($inv, 'PARADO: pouco espaco livre ({0:0.0} GB livres, minimo {1} GB)', ($livre / 1GB), $MargemLivreGB)); break }
    if ($livre -lt ($fi.Length + $margem)) { $pulados++; $semEspaco++; if ($semEspaco -le 3) { Diz ("   pulado por falta de espaco: {0} ({1:N1} GB; livres {2:N1} GB)" -f $path, ($fi.Length/1GB), ($livre/1GB)) }; continue }
    $sh = [System.Security.Cryptography.SHA256]::Create()
    # aberto negando gravacao a outros: o que e copiado e exatamente o que esta no arquivo agora
    $src = New-Object IO.FileStream($path, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read, 1MB)
    try {
      if ([NatLinks3]::EaSize($src.SafeFileHandle) -ne 0) { $pulados++; continue }   # atributos estendidos (ex.: WSL) nao sobrevivem a troca
      $fi.Refresh(); $ct = $fi.CreationTimeUtc; $wt = $fi.LastWriteTimeUtc; $at = $fi.LastAccessTimeUtc; $len = $src.Length
      $id = [NatLinks3]::Id($src.SafeFileHandle); $chg = [NatLinks3]::Change($src.SafeFileHandle)
      $dst = New-Object IO.FileStream($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None, 1MB)
      $criou = $true
      try {
        while (($n = $src.Read($buf, 0, $buf.Length)) -gt 0) {
          [void]$sh.TransformBlock($buf, 0, $n, $null, 0)
          $t = [Diagnostics.Stopwatch]::StartNew(); $dst.Write($buf, 0, $n); $t.Stop(); $gravado += $n
          if ($t.Elapsed.TotalMilliseconds -gt $AbortaMs) { Para ("PARADO: bloco levou {0:N0} ms" -f $t.Elapsed.TotalMilliseconds); break }
          if ($t.Elapsed.TotalMilliseconds -gt $LentoMs) { $pausas++; Diz ("   SSD lento ({0:N0} ms num bloco): pausa de {1} s" -f $t.Elapsed.TotalMilliseconds, $PausaSeg); Start-Sleep -Seconds $PausaSeg }
        }
      } finally { $dst.Close() }
    } finally { $src.Close() }
    if ($abortar) { [IO.File]::Delete($tmp); break }
    [void]$sh.TransformFinalBlock($buf, 0, 0); $h1 = [BitConverter]::ToString($sh.Hash)
    $t = [Diagnostics.Stopwatch]::StartNew(); $h2 = HashSemCache $tmp; $t.Stop()
    if ((New-Object IO.FileInfo($tmp)).Length -ne $len -or $h1 -ne $h2) { [IO.File]::Delete($tmp); $erroHash = $true }
    else {
      $pend.Add([pscustomobject]@{ p = $path; t = $tmp; ct = $ct; wt = $wt; at = $at; len = $len; id = $id; chg = $chg }); $pendBytes += $len
      if ($t.Elapsed.TotalMilliseconds -gt $AbortaMs -and $len -lt 256MB) { Para ("PARADO: conferencia levou {0:N0} ms" -f $t.Elapsed.TotalMilliseconds) }
      if ($pendBytes -ge 128MB -or $abortar) { $efetivar = $true }
      $criou = $false   # a copia agora pertence ao grupo pendente; so Efetiva/Descarta mexem nela
    }
  } catch {
    $pulados++; if ($pulados -le 3) { Diz ("   pulado: {0} -> {1}" -f $path, $_.Exception.Message) }
    # so apaga a copia que esta execucao criou, e so com o original no lugar
    if ($criou) { try { if ([IO.File]::Exists($tmp) -and [IO.File]::Exists($path)) { [IO.File]::Delete($tmp) } } catch { } }
  }
  if ($erroHash) {
    # o SSD (ou a memoria) devolveu bytes diferentes do que foi gravado: nao confia em mais nenhuma troca
    Descarta
    Para ("ERRO: copia diferente do original (original mantido): $path") -Travar
    break
  }
  if ($efetivar) {
    try { Efetiva } catch { Diz ("   ATENCAO: erro inesperado nas trocas: " + $_.Exception.Message); Descarta; Para ("ERRO: erro inesperado nas trocas: " + $_.Exception.Message) -Travar }
  }
}
if ($abortar -and $motivo -like 'ERRO*') { Descarta }
$guardaMotivo = $motivo
if (-not ($abortar -and $motivo -like 'ERRO*')) {
  $antes = $abortar; $abortar = $false
  try { Efetiva } catch { Diz ("   ATENCAO: erro inesperado nas trocas: " + $_.Exception.Message); Descarta; Para ("ERRO: erro inesperado nas trocas: " + $_.Exception.Message) -Travar }
  if ($abortar) { $guardaMotivo = $motivo }; $abortar = $abortar -or $antes
}
if ($semEspaco -gt 3) { Diz ("   ... e mais {0} arquivos pulados por falta de espaco" -f ($semEspaco - 3)) }
Fim $ok $feito $gravado $guardaMotivo $pulados $pausas $swT.Elapsed.TotalSeconds $inicio
