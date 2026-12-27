# BackupMonitor

[![CI](https://github.com/WaOpxX001/backup-monitor/actions/workflows/ci.yml/badge.svg)](https://github.com/WaOpxX001/backup-monitor/actions/workflows/ci.yml)
![PowerShell 5.1 y 7](https://img.shields.io/badge/PowerShell-5.1%20%7C%207-5391FE?logo=powershell&logoColor=white)
![Licencia MIT](https://img.shields.io/badge/licencia-MIT-green)

Revisa cada mañana que los respaldos de varios sitios **existan, sean recientes y pesen lo que deben**, y avisa por Teams cuando alguno falla. Sirve para NAS, carpetas compartidas, discos externos o la carpeta sincronizada de OneDrive.

Un respaldo que "terminó" pero pesa 2 KB, o una tarea que dejó de correr hace tres días sin que nadie se diera cuenta, son las fallas que este script busca.

## Cómo funciona

Para cada destino del archivo de configuración busca el archivo más reciente que cumpla el filtro y le asigna un estado:

| Estado | Significa |
|---|---|
| `OK` | Reciente y con tamaño suficiente. |
| `Antiguo` | El último respaldo pasa el límite de horas (`maxAgeHours`). |
| `Pequeno` | Pesa menos de `minSizeMB`; suele indicar un respaldo vacío o cortado. |
| `SinArchivos` | La carpeta existe pero no hay archivos que coincidan. |
| `Inaccesible` | La ruta no existe o la cuenta no tiene permisos. |

`Invoke-BackupCheck.ps1` termina con código **0** (todo bien), **1** (antiguos o pequeños) o **2** (rutas caídas), para que el Programador de tareas o cualquier monitoreo lo marque como fallido.

## Uso

1. Copia `config.example.json` a `config.json` y pon tus rutas. Acepta variables de entorno como `%USERPROFILE%`.
2. Prueba a mano:
   ```powershell
   .\Invoke-BackupCheck.ps1 -ConfigPath .\config.json
   ```
3. Para avisos en Teams, crea un flujo de Power Automate con el desencadenador *"Cuando se recibe una solicitud de webhook de Teams"* y guarda su URL en una variable de entorno de la cuenta que ejecuta la tarea (no en el repositorio):
   ```powershell
   [Environment]::SetEnvironmentVariable('BACKUP_MONITOR_WEBHOOK', 'https://...', 'User')
   ```
4. Prográmalo, por ejemplo a las 7:00:
   ```powershell
   $accion = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument '-NoProfile -ExecutionPolicy Bypass -File C:\Scripts\backup-monitor\Invoke-BackupCheck.ps1 -ConfigPath C:\Scripts\backup-monitor\config.json -LogPath D:\Logs\respaldos.csv -Notify'
   $disparador = New-ScheduledTaskTrigger -Daily -At 7am
   Register-ScheduledTask -TaskName 'Revision de respaldos' -Action $accion -Trigger $disparador
   ```

Con `-LogPath` cada revisión se agrega a un CSV, así se puede ver el historial de cada destino en Excel.

## Configuración

| Campo | Obligatorio | Por defecto | Descripción |
|---|---|---|---|
| `name` | Sí | | Nombre que aparece en el aviso. |
| `path` | Sí | | Carpeta o ruta UNC. |
| `filter` | No | `*` | Patrón de archivo, por ejemplo `*.bak`. |
| `maxAgeHours` | No | `26` | Antigüedad máxima del último respaldo. |
| `minSizeMB` | No | `0` | Tamaño mínimo aceptable. |
| `recurse` | No | `false` | Buscar también en subcarpetas. |

## Pruebas

Las pruebas crean archivos falsos con fechas y tamaños controlados en una carpeta temporal:

```powershell
Install-Module Pester -MinimumVersion 5.5 -Scope CurrentUser
Invoke-Pester ./tests -Output Detailed
```

GitHub Actions las ejecuta en Windows PowerShell 5.1 y PowerShell 7 en cada cambio.
