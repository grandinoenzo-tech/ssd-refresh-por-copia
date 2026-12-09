# SOMENTE LEITURA. Le (sem cache) ate $MaxMB de cada arquivo grande ja existente e relaciona a velocidade
# com a data em que o arquivo foi gravado no SSD. Dado antigo lento = sinal de memoria NAND cansada.
# Nao grava, nao apaga e nao altera nenhum arquivo. Nao imprime nomes de arquivos, so pasta de 1o nivel.
param(
  # Lista: TSV com coluna 4 = tamanho em bytes e coluna 5 = caminho completo
  [Parameter(Mandatory = $true)][string]$Lista,
  [int]$MinMB = 200,
  [int]$MaxMB = 384,
  [int]$ChunkMB = 8
)
$NoBuffering = [System.IO.FileOptions]0x20000000
$big = New-Object System.Collections.Generic.List[string]
$rd = [System.IO.File]::OpenText($Lista)
while (($line = $rd.ReadLine()) -ne $null) { $p = $line.Split("`t"); if ($p.Length -ge 5) { $s = 0L; if ([int64]::TryParse($p[3].Trim(), [ref]$s) -and $s -ge ($MinMB * 1MB)) { $big.Add($p[4].Trim()) } } }
$rd.Close()
$buf = New-Object byte[] ($ChunkMB * 1MB)
$rows = New-Object System.Collections.Generic.List[object]
$swAll = [Diagnostics.Stopwatch]::StartNew()
foreach ($path in $big) {
  if ($path -match '\\(hiberfil|pagefile|swapfile)\.sys$') { continue }
  try {
    $fi = New-Object System.IO.FileInfo($path)
    if (-not $fi.Exists -or $fi.Length -lt ($MinMB * 1MB)) { continue }
    $fs = New-Object System.IO.FileStream($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete), ($ChunkMB * 1MB), $NoBuffering)
    $limit = [Math]::Min($fi.Length - ($fi.Length % 4096), [int64]$MaxMB * 1MB)
    # comeca no meio do arquivo quando ele e maior que o limite, alinhado ao chunk
    $start = 0L; if ($fi.Length -gt 2 * $limit) { $start = [int64]([Math]::Floor(($fi.Length / 2) / ($ChunkMB * 1MB))) * ($ChunkMB * 1MB) }
    $fs.Position = $start
    $read = 0L; $worst = 0.0; $slow = 0
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($read -lt $limit) {
      $t = [Diagnostics.Stopwatch]::StartNew(); $n = $fs.Read($buf, 0, $buf.Length); $t.Stop()
      if ($n -le 0) { break }
      $read += $n; $ms = $t.Elapsed.TotalMilliseconds
      if ($ms -gt $worst) { $worst = $ms }
      if ($ms -gt 100) { $slow++ }
      if ($sw.Elapsed.TotalSeconds -gt 20) { break }
    }
    $sw.Stop(); $fs.Close()
    $top = ($path -split '\\')[1..2] -join '\'
    $rows.Add([pscustomobject]@{ Gravado=$fi.CreationTime; MB=[math]::Round($read/1MB); MBs=[math]::Round(($read/1MB)/$sw.Elapsed.TotalSeconds); PiorMs=[math]::Round($worst,1); Lentos=$slow; Pasta=$top })
  } catch { }
}
$swAll.Stop()
"arquivos lidos: $($rows.Count)   total lido: {0:N1} GB em {1:N0} s" -f (($rows | Measure-Object MB -Sum).Sum/1024), $swAll.Elapsed.TotalSeconds
""
"--- por mes em que o dado foi gravado no SSD ---"
"{0,-8} {1,5} {2,9} {3,9} {4,9} {5,12} {6,14}" -f 'mes','arqs','media','minima','maxima','pior bloco','blocos >100ms'
$rows | Group-Object { $_.Gravado.ToString('yyyy-MM') } | Sort-Object Name | ForEach-Object {
  $g = $_.Group
  "{0,-8} {1,5} {2,7:N0}/s {3,7:N0}/s {4,7:N0}/s {5,9:N0} ms {6,14}" -f $_.Name, $g.Count, (($g | Measure-Object MBs -Average).Average), (($g | Measure-Object MBs -Minimum).Minimum), (($g | Measure-Object MBs -Maximum).Maximum), (($g | Measure-Object PiorMs -Maximum).Maximum), (($g | Measure-Object Lentos -Sum).Sum)
}
""
"--- os 12 mais lentos (sem nome de arquivo) ---"
$rows | Sort-Object MBs | Select-Object -First 12 | ForEach-Object { "{0}  {1,5} MB lidos  {2,6:N0} MB/s  pior bloco {3,8:N1} ms  blocos>100ms {4,3}  {5}" -f $_.Gravado.ToString('yyyy-MM-dd'), $_.MB, $_.MBs, $_.PiorMs, $_.Lentos, $_.Pasta }
""
"--- os 6 mais rapidos ---"
$rows | Sort-Object MBs -Descending | Select-Object -First 6 | ForEach-Object { "{0}  {1,5} MB lidos  {2,6:N0} MB/s  pior bloco {3,8:N1} ms  {4}" -f $_.Gravado.ToString('yyyy-MM-dd'), $_.MB, $_.MBs, $_.PiorMs, $_.Pasta }
