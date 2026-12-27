<#
.SYNOPSIS
    Revisa los respaldos, guarda el resultado en un CSV histórico y avisa si algo falla.
.DESCRIPTION
    Pensado para el Programador de tareas. Códigos de salida:
    0 = todo OK · 1 = respaldos antiguos o pequeños · 2 = rutas inaccesibles o vacías.
.EXAMPLE
    .\Invoke-BackupCheck.ps1 -ConfigPath .\config.json -LogPath D:\Logs\respaldos.csv -Notify
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $ConfigPath,
    [string] $LogPath,
    [switch] $Notify,
    [switch] $NotifyWhenOk
)
Import-Module "$PSScriptRoot\src\BackupMonitor\BackupMonitor.psd1" -Force

$results = @(Test-BackupHealth -ConfigPath $ConfigPath)
$results | Format-Table Name, Status, AgeHours, SizeMB, LatestFile -AutoSize | Out-String | Write-Information -InformationAction Continue

if ($LogPath) {
    $stamp = Get-Date
    $results | Select-Object @{ n = 'CheckedAt'; e = { $stamp } }, Name, Status, AgeHours, SizeMB, LatestFile, Detail |
        Export-Csv -Path $LogPath -Append -NoTypeInformation -Encoding UTF8
}

$code = Get-BackupExitCode -Results $results
if ($Notify -and ($code -gt 0 -or $NotifyWhenOk)) {
    try { Send-BackupAlert -Message (ConvertTo-BackupAlertMessage -Results $results) }
    catch { Write-Warning "No se pudo enviar el aviso: $($_.Exception.Message)" }
}
exit $code
