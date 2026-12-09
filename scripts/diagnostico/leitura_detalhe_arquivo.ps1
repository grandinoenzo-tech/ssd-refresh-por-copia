# SOMENTE LEITURA. Para cada arquivo: leitura sequencial sem cache e leitura aleatoria de 4 KB (QD1) dentro
# do proprio arquivo. Serve para separar duas causas de leitura lenta de dado antigo:
#  - se a leitura de 4 KB tambem fica lenta (ms por pagina), o drive esta precisando de muitas tentativas de
#    correcao de erro para ler a celula (memoria NAND com retencao fraca / firmware sem refresh);
#  - se a de 4 KB e normal e so a sequencial e lenta, o problema e a organizacao fisica dos dados.
param([string[]]$Arquivos, [int]$SeqMB = 256, [int]$RandSeg = 5)
$NoBuffering = [System.IO.FileOptions]0x20000000
$share = [System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete
"{0,-10} {1,7} {2,10} {3,11} {4,8} {5,9} {6,9} {7,9} {8,9}  {9}" -f 'gravado','GB','seq MB/s','pior 8MB ms','4K IOPS','media ms','p50 ms','p99 ms','max ms','arquivo'
foreach ($path in $Arquivos) {
  try {
    $fi = New-Object System.IO.FileInfo($path)
    if (-not $fi.Exists) { "nao existe: $path"; continue }
    $chunk = 8MB; $buf = New-Object byte[] $chunk
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share, $chunk, $NoBuffering)
    $limit = [Math]::Min($fi.Length - ($fi.Length % 4096), [int64]$SeqMB * 1MB)
    $read = 0L; $worst = 0.0; $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($read -lt $limit) { $t = [Diagnostics.Stopwatch]::StartNew(); $n = $fs.Read($buf, 0, $chunk); $t.Stop(); if ($n -le 0) { break }; $read += $n; if ($t.Elapsed.TotalMilliseconds -gt $worst) { $worst = $t.Elapsed.TotalMilliseconds }; if ($sw.Elapsed.TotalSeconds -gt 30) { break } }
    $sw.Stop(); $fs.Close()
    $seq = ($read/1MB)/$sw.Elapsed.TotalSeconds
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, $share, 4096, $NoBuffering)
    $b4 = New-Object byte[] 4096; $rnd = New-Object System.Random(7); $maxBlk = [long]($fi.Length / 4096) - 1
    $lat = New-Object System.Collections.Generic.List[double]; $swr = [Diagnostics.Stopwatch]::StartNew()
    while ($swr.Elapsed.TotalSeconds -lt $RandSeg) { $fs.Position = [long]($rnd.NextDouble() * $maxBlk) * 4096; $t = [Diagnostics.Stopwatch]::StartNew(); [void]$fs.Read($b4, 0, 4096); $t.Stop(); $lat.Add($t.Elapsed.TotalMilliseconds) }
    $swr.Stop(); $fs.Close()
    $s = $lat.ToArray(); [Array]::Sort($s); $n = $s.Length
    $name = $fi.Name; if ($name.Length -gt 44) { $name = $name.Substring(0, 44) }
    "{0,-10} {1,7:N2} {2,10:N0} {3,11:N0} {4,8:N0} {5,9:N3} {6,9:N3} {7,9:N3} {8,9:N1}  {9}" -f $fi.CreationTime.ToString('yyyy-MM-dd'), ($fi.Length/1GB), $seq, $worst, ($n/$swr.Elapsed.TotalSeconds), (($s | Measure-Object -Average).Average), $s[[int]($n*0.5)], $s[[Math]::Min($n-1,[int]($n*0.99))], $s[$n-1], $name
  } catch { "erro em $path : $($_.Exception.Message)" }
}
