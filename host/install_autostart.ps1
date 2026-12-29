param(
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$TaskName = "LapDuoHostAutoStart"
$RunKeyPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Run"
$RunValueName = "LapDuoHost"
$PythonW = "D:\Python312\pythonw.exe"
$Watchdog = "D:\LapDuo\host\lapduo_watchdog.py"

if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $RunKeyPath -Name $RunValueName -ErrorAction SilentlyContinue
    Write-Output "LapDuo auto-start removed."
    exit 0
}

if (-not (Test-Path $PythonW)) {
    throw "pythonw.exe not found at $PythonW"
}
if (-not (Test-Path $Watchdog)) {
    throw "lapduo_watchdog.py not found at $Watchdog"
}

# 1. Register Windows Scheduled Task (runs silently at logon, never times out, auto-restarts on failure)
$Action = New-ScheduledTaskAction -Execute $PythonW -Argument "-X utf8 `"$Watchdog`"" -WorkingDirectory "D:\LapDuo\host"
$Trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$Settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -StartWhenAvailable `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 999 `
    -RestartInterval (New-TimeSpan -Minutes 1) `
    -MultipleInstances IgnoreNew

Register-ScheduledTask `
    -TaskName $TaskName `
    -Action $Action `
    -Trigger $Trigger `
    -Settings $Settings `
    -Description "折本 LapDuo 7x24 后台远程被控端（开机自动静默启动与断线守护）" `
    -Force | Out-Null

# 2. Backup HKCU Run registry entry (protected by Win32 Named Mutex inside lapduo_watchdog.py)
Set-ItemProperty -Path $RunKeyPath -Name $RunValueName -Value "`"$PythonW`" -X utf8 `"$Watchdog`""

Write-Output "Registered Scheduled Task '$TaskName' and HKCU Run entry '$RunValueName'."

# 3. Launch via Task Scheduler right now so it lives completely outside any terminal/IDE job object
Start-ScheduledTask -TaskName $TaskName
Write-Output "Started Scheduled Task '$TaskName'."
