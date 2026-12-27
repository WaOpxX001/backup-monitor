#Requires -Version 5.1
<#
    BackupMonitor
    Revisa que los respaldos de cada sitio existan, sean recientes y tengan un tamaño
    razonable, y avisa por Teams (o cualquier webhook) cuando algo falla.
    Pensado para correr desde el Programador de tareas.
#>

Set-StrictMode -Version Latest

function Get-BackupTargetStatus {
    <#
    .SYNOPSIS
        Revisa un destino de respaldo y regresa su estado.
    .DESCRIPTION
        Busca el archivo más reciente que cumpla el filtro y lo compara contra la antigüedad
        y el tamaño mínimos. Estados posibles: OK, Antiguo, Pequeno, SinArchivos, Inaccesible.
    .EXAMPLE
        Get-BackupTargetStatus -Name 'NAS Tultepec' -Path '\\nas01\respaldos\sql' -Filter '*.bak' -MaxAgeHours 26 -MinSizeMB 500
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Name,
        [Parameter(Mandatory)] [string] $Path,
        [string] $Filter = '*',
        [ValidateRange(1, 8760)] [int] $MaxAgeHours = 26,
        [ValidateRange(0, 10485760)] [double] $MinSizeMB = 0,
        [switch] $Recurse,
        [datetime] $Now = (Get-Date)
    )
    $result = [ordered]@{
        Name = $Name; Path = $Path; Status = $null; LatestFile = $null
        LastWrite = $null; AgeHours = $null; SizeMB = $null; Detail = $null
    }
    if (-not (Test-Path -LiteralPath $Path)) {
        $result.Status = 'Inaccesible'
        $result.Detail = 'No se encontró la ruta o no hay permisos.'
        return [pscustomobject]$result
    }
    try {
        $latest = Get-ChildItem -LiteralPath $Path -Filter $Filter -File -Recurse:$Recurse -ErrorAction Stop |
            Sort-Object LastWriteTime -Descending |
            Select-Object -First 1
    }
    catch {
        $result.Status = 'Inaccesible'
        $result.Detail = $_.Exception.Message
        return [pscustomobject]$result
    }
    if (-not $latest) {
        $result.Status = 'SinArchivos'
        $result.Detail = "Ningún archivo coincide con '$Filter'."
        return [pscustomobject]$result
    }

    $age = [Math]::Round(($Now - $latest.LastWriteTime).TotalHours, 1)
    $size = [Math]::Round($latest.Length / 1MB, 1)
    $result.LatestFile = $latest.Name
    $result.LastWrite = $latest.LastWriteTime
    $result.AgeHours = $age
    $result.SizeMB = $size

    if ($age -gt $MaxAgeHours) {
        $result.Status = 'Antiguo'
        $result.Detail = "El último respaldo tiene $age h (límite $MaxAgeHours h)."
    }
    elseif ($size -lt $MinSizeMB) {
        $result.Status = 'Pequeno'
        $result.Detail = "Pesa $size MB (mínimo $MinSizeMB MB)."
    }
    else {
        $result.Status = 'OK'
    }
    [pscustomobject]$result
}

function Read-BackupConfig {
    <#
    .SYNOPSIS
        Lee y valida el archivo JSON de configuración.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [ValidateScript({ Test-Path $_ -PathType Leaf })] [string] $Path
    )
    $config = Get-Content -LiteralPath $Path -Raw -Encoding UTF8 | ConvertFrom-Json
    if (-not ($config.PSObject.Properties.Name -contains 'targets') -or -not @($config.targets).Count) {
        throw "La configuración no tiene destinos ('targets')."
    }
    $i = 0
    foreach ($t in $config.targets) {
        $i++
        foreach ($field in 'name', 'path') {
            if (-not ($t.PSObject.Properties.Name -contains $field) -or [string]::IsNullOrWhiteSpace([string]$t.$field)) {
                throw "El destino $i no tiene '$field'."
            }
        }
    }
    $config
}

function Test-BackupHealth {
    <#
    .SYNOPSIS
        Revisa todos los destinos de la configuración.
    .EXAMPLE
        Test-BackupHealth -ConfigPath .\config.json | Format-Table Name, Status, AgeHours, SizeMB
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $ConfigPath,
        [datetime] $Now = (Get-Date)
    )
    $config = Read-BackupConfig -Path $ConfigPath
    foreach ($t in $config.targets) {
        $names = @($t.PSObject.Properties.Name)
        $params = @{ Name = $t.name; Path = [Environment]::ExpandEnvironmentVariables($t.path); Now = $Now }
        if ($names -contains 'filter') { $params.Filter = $t.filter }
        if ($names -contains 'maxAgeHours') { $params.MaxAgeHours = $t.maxAgeHours }
        if ($names -contains 'minSizeMB') { $params.MinSizeMB = $t.minSizeMB }
        if ($names -contains 'recurse' -and $t.recurse) { $params.Recurse = $true }
        Get-BackupTargetStatus @params
    }
}

function ConvertTo-BackupAlertMessage {
    <#
    .SYNOPSIS
        Texto del aviso (Markdown sencillo) con los destinos que no están OK.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [object[]] $Results,
        [string] $ComputerName = $env:COMPUTERNAME
    )
    $bad = @($Results | Where-Object Status -NE 'OK')
    if (-not $bad.Count) {
        return "Respaldos OK: $($Results.Count) destinos revisados desde $ComputerName."
    }
    $lines = @("**$($bad.Count) de $($Results.Count) respaldos con problemas** (revisado desde $ComputerName)", '')
    foreach ($r in $bad) {
        $lines += "- **$($r.Name)** · $($r.Status): $($r.Detail)"
    }
    $lines -join "`n"
}

function Send-BackupAlert {
    <#
    .SYNOPSIS
        Envía el aviso a un webhook (flujo de Power Automate para Teams, Slack, etc.).
    .DESCRIPTION
        La URL del webhook es un secreto: se lee del parámetro o de la variable de entorno
        BACKUP_MONITOR_WEBHOOK, nunca del archivo de configuración del repositorio.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)] [string] $Message,
        [string] $WebhookUrl = $env:BACKUP_MONITOR_WEBHOOK
    )
    if (-not $WebhookUrl) { throw 'Falta la URL del webhook (parámetro o BACKUP_MONITOR_WEBHOOK).' }
    if ($WebhookUrl -notmatch '^https://') { throw 'El webhook debe usar https.' }
    $body = @{ text = $Message } | ConvertTo-Json -Compress
    if ($PSCmdlet.ShouldProcess('webhook', 'Enviar aviso de respaldos')) {
        Invoke-RestMethod -Uri $WebhookUrl -Method Post -ContentType 'application/json; charset=utf-8' `
            -Body ([Text.Encoding]::UTF8.GetBytes($body)) -ErrorAction Stop | Out-Null
    }
}

function Get-BackupExitCode {
    <#
    .SYNOPSIS
        0 si todo está OK, 1 si hay respaldos antiguos o pequeños, 2 si hay rutas inaccesibles o vacías.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Results
    )
    if (@($Results | Where-Object { $_.Status -in 'Inaccesible', 'SinArchivos' }).Count) { return 2 }
    if (@($Results | Where-Object Status -NE 'OK').Count) { return 1 }
    0
}

Export-ModuleMember -Function Get-BackupTargetStatus, Read-BackupConfig, Test-BackupHealth,
    ConvertTo-BackupAlertMessage, Send-BackupAlert, Get-BackupExitCode
