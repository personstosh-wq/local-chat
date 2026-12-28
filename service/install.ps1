# Installs or updates the Local Chat service on the laptop, for this user. No administrator rights.
# Copies the program to Apps\Local Chat Service (the chats in its data folder are left alone), starts it at sign-in,
# and lets this user's Tailscale devices reach it. It listens on this computer only; Tailscale carries the phone to it.
$ErrorActionPreference = 'Stop'
$dir = Join-Path $env:USERPROFILE 'Apps\Local Chat Service'
$port = 8484
New-Item -ItemType Directory -Force $dir | Out-Null
$old = Get-CimInstance Win32_Process -Filter "Name like 'python%'" | Where-Object { $_.CommandLine -like "*$dir\server.py*" }
$old | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
foreach ($f in 'server.py', 'tools.py', 'browser.py', 'usage.py', 'wake.py', 'transcribe.py', 'voice_worker.py') { Copy-Item (Join-Path $PSScriptRoot $f) $dir -Force }
$py = (& python -c "import sys; print(sys.executable)").Trim() -replace 'python\.exe$', 'pythonw.exe'
$task = 'Local Chat service'
$a = New-ScheduledTaskAction -Execute $py -Argument "`"$dir\server.py`" --port $port" -WorkingDirectory $dir
$t = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$s = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1)
Register-ScheduledTask -TaskName $task -Action $a -Trigger $t -Settings $s -Force | Out-Null
Start-ScheduledTask -TaskName $task
$up = $false
foreach ($i in 1..20) { Start-Sleep -Milliseconds 500; $c = New-Object Net.Sockets.TcpClient; try { $c.Connect('127.0.0.1', $port); $up = $true } catch {} ; $c.Close(); if ($up) { break } }
"service answering: $up"
& "$env:ProgramFiles\Tailscale\tailscale.exe" serve --bg --tcp=$port "tcp://127.0.0.1:$port"
& "$env:ProgramFiles\Tailscale\tailscale.exe" serve status
