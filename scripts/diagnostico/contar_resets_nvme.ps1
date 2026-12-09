# Conta por dia os resets do NVMe (stornvme 129) e os I/Os > 30 s (NTFS 147) nos ultimos N dias
param([int]$Dias = 14)
$start = (Get-Date).AddDays(-$Dias)
"=== stornvme 129 (reset do SSD) por dia ==="
Get-WinEvent -FilterHashtable @{LogName='System'; ProviderName='stornvme'; Id=129; StartTime=$start} -ErrorAction SilentlyContinue | Group-Object { $_.TimeCreated.ToString('yyyy-MM-dd') } | Sort-Object Name | ForEach-Object { "{0}  {1,4}" -f $_.Name, $_.Count }
"=== NTFS 147 (I/O com mais de 30 s) por dia ==="
Get-WinEvent -FilterHashtable @{LogName='Microsoft-Windows-Ntfs/Operational'; Id=147; StartTime=$start} -ErrorAction SilentlyContinue | Group-Object { $_.TimeCreated.ToString('yyyy-MM-dd') } | Sort-Object Name | ForEach-Object { "{0}  {1,4}" -f $_.Name, $_.Count }
