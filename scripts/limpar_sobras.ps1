# Lista (padrao) ou apaga (-Apagar) as sobras "nome~RFxxxx.TMP" deixadas pela troca de arquivos que estavam
# em uso. So considera sobra o arquivo cujo nome termina em um ou mais "~RFxxxx.TMP" E cujo arquivo-base
# (o nome sem esses sufixos) existe na mesma pasta; qualquer outro arquivo e ignorado.
# Rodar em PowerShell ABERTO COMO ADMINISTRADOR, de preferencia logo apos reiniciar o PC (sobras ainda em uso
# sao puladas e ficam para a proxima vez).
# Uso:  powershell -ExecutionPolicy Bypass -File "...\limpar_sobras.ps1"            (so lista)
#       powershell -ExecutionPolicy Bypass -File "...\limpar_sobras.ps1" -Apagar    (apaga)
param([switch]$Apagar, [string[]]$Raizes = @($env:USERPROFILE, 'C:\Program Files', 'C:\Program Files (x86)', 'C:\ProgramData'))
$achados = 0; $bytes = 0L; $apagados = 0; $presos = 0; $semBase = 0
foreach ($root in $Raizes) {
  $vis = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
  $st = New-Object System.Collections.Generic.Stack[string]; $st.Push($root)
  while ($st.Count) {
    $d = $st.Pop()
    try {
      $di = New-Object IO.DirectoryInfo($d)
      if (-not $vis.Add($di.FullName.TrimEnd('\'))) { continue }
      foreach ($s in $di.GetDirectories()) { if (-not ($s.Attributes -band [IO.FileAttributes]::ReparsePoint)) { $st.Push($s.FullName) } }
      foreach ($f in $di.GetFiles()) {
        if ($f.Name -notmatch '(~RF[0-9a-f]+\.TMP)+$') { continue }
        $base = Join-Path $f.DirectoryName ($f.Name -replace '(~RF[0-9a-f]+\.TMP)+$', '')
        if (-not (Test-Path -LiteralPath $base -PathType Leaf)) { $semBase++; continue }
        $achados++; $bytes += $f.Length
        if ($Apagar) { try { $f.Attributes = 'Normal'; $f.Delete(); $apagados++ } catch { $presos++ } }
      }
    } catch { }
  }
}
"Sobras encontradas: {0} arquivos, {1:N2} GB. Ignoradas por nao terem arquivo-base ao lado: {2}." -f $achados, ($bytes / 1GB), $semBase
if ($Apagar) { "Apagadas: $apagados. Ainda em uso ou sem permissao (tente de novo apos reiniciar): $presos." } else { 'Nada foi apagado. Para apagar, rode de novo com -Apagar.' }
