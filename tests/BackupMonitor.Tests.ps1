BeforeAll {
    Import-Module "$PSScriptRoot/../src/BackupMonitor/BackupMonitor.psd1" -Force

    $script:now = [datetime]'2026-12-27T07:00:00'
    function New-FakeBackup([string] $Folder, [string] $Name, [int] $HoursAgo, [int] $SizeKB) {
        New-Item -ItemType Directory -Path $Folder -Force | Out-Null
        $file = Join-Path $Folder $Name
        $fs = [IO.File]::Create($file); $fs.SetLength($SizeKB * 1KB); $fs.Dispose()
        (Get-Item $file).LastWriteTime = $now.AddHours(-$HoursAgo)
    }
}

Describe 'Get-BackupTargetStatus' {
    BeforeAll {
        $sql = Join-Path $TestDrive 'sql'
        New-FakeBackup $sql 'erp_lunes.bak' 50 4096
        New-FakeBackup $sql 'erp_martes.bak' 20 4096
        New-FakeBackup $sql 'notas.txt' 1 1
    }
    It 'toma el archivo más reciente que cumple el filtro' {
        $r = Get-BackupTargetStatus -Name SQL -Path $sql -Filter '*.bak' -MaxAgeHours 26 -MinSizeMB 1 -Now $now
        $r.Status | Should -Be 'OK'
        $r.LatestFile | Should -Be 'erp_martes.bak'
        $r.AgeHours | Should -Be 20
        $r.SizeMB | Should -Be 4
    }
    It 'detecta respaldos antiguos' {
        (Get-BackupTargetStatus -Name SQL -Path $sql -Filter '*.bak' -MaxAgeHours 12 -Now $now).Status | Should -Be 'Antiguo'
    }
    It 'detecta respaldos demasiado pequeños' {
        (Get-BackupTargetStatus -Name SQL -Path $sql -Filter '*.bak' -MinSizeMB 100 -Now $now).Status | Should -Be 'Pequeno'
    }
    It 'reporta carpetas sin archivos y rutas inexistentes' {
        (Get-BackupTargetStatus -Name SQL -Path $sql -Filter '*.zip' -Now $now).Status | Should -Be 'SinArchivos'
        (Get-BackupTargetStatus -Name NAS -Path (Join-Path $TestDrive 'no-existe') -Now $now).Status | Should -Be 'Inaccesible'
    }
}

Describe 'Test-BackupHealth' {
    BeforeAll {
        $root = Join-Path $TestDrive 'sitios'
        New-FakeBackup (Join-Path $root 'cedis\diario') 'respaldo.zip' 10 2048
        New-FakeBackup (Join-Path $root 'oficinas\2026\12') 'respaldo.zip' 40 2048
        $config = @{
            targets = @(
                @{ name = 'CEDIS'; path = (Join-Path $root 'cedis\diario'); filter = '*.zip'; maxAgeHours = 26; minSizeMB = 1 }
                @{ name = 'Oficinas'; path = (Join-Path $root 'oficinas'); filter = '*.zip'; maxAgeHours = 26; recurse = $true }
                @{ name = 'Almacén norte'; path = (Join-Path $root 'norte') }
            )
        }
        $script:configPath = Join-Path $TestDrive 'config.json'
        $config | ConvertTo-Json -Depth 4 | Set-Content $configPath -Encoding UTF8
    }
    It 'revisa cada destino con sus propios límites' {
        $r = @(Test-BackupHealth -ConfigPath $configPath -Now $now)
        $r.Status | Should -Be @('OK', 'Antiguo', 'Inaccesible')
        $r[2].Name | Should -Be 'Almacén norte'
    }
    It 'rechaza configuraciones incompletas' {
        $bad = Join-Path $TestDrive 'mala.json'
        '{ "targets": [ { "name": "Sin ruta" } ] }' | Set-Content $bad -Encoding UTF8
        { Test-BackupHealth -ConfigPath $bad } | Should -Throw "*'path'*"
    }
}

Describe 'Aviso y código de salida' {
    BeforeAll {
        $script:ok = [pscustomobject]@{ Name = 'A'; Status = 'OK'; Detail = $null }
        $script:old = [pscustomobject]@{ Name = 'B'; Status = 'Antiguo'; Detail = '40 h' }
        $script:gone = [pscustomobject]@{ Name = 'C'; Status = 'Inaccesible'; Detail = 'sin ruta' }
    }
    It 'lista solo los destinos con problemas' {
        $m = ConvertTo-BackupAlertMessage -Results @($ok, $old) -ComputerName SRV01
        $m | Should -Match '1 de 2'
        $m | Should -Match '\*\*B\*\*'
        $m | Should -Not -Match '\*\*A\*\*'
    }
    It 'da el código de salida según la gravedad' {
        Get-BackupExitCode -Results @($ok) | Should -Be 0
        Get-BackupExitCode -Results @($ok, $old) | Should -Be 1
        Get-BackupExitCode -Results @($old, $gone) | Should -Be 2
    }
    It 'envía el aviso como JSON por https' {
        Mock Invoke-RestMethod -ModuleName BackupMonitor { }
        Send-BackupAlert -Message 'prueba' -WebhookUrl 'https://example.com/hook'
        Should -Invoke Invoke-RestMethod -ModuleName BackupMonitor -Times 1 -Exactly -ParameterFilter { $Method -eq 'Post' }
    }
    It 'rechaza webhooks sin https' {
        { Send-BackupAlert -Message 'x' -WebhookUrl 'http://example.com/hook' } | Should -Throw '*https*'
    }
}
