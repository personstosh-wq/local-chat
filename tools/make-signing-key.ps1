# Makes the Android signing key for Local Chat, once, and hands the two GitHub secrets over by clipboard.
# Nothing secret is shown on screen. Every later version must be signed with this same key, so keep the folder.
#   -Test makes a throwaway key in a temporary folder, checks it, and deletes it.
param([switch]$Test)
$ErrorActionPreference = 'Stop'
$ssl = 'C:\Program Files\Git\mingw64\bin\openssl.exe', 'C:\Program Files\Git\usr\bin\openssl.exe' | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $ssl) { throw 'openssl was not found (it comes with Git for Windows).' }
$dir = if ($Test) { Join-Path $env:TEMP "lc-key-test-$PID" } else { Join-Path $env:USERPROFILE 'Apps\Local Chat Signing' }
$key = Join-Path $dir 'local-chat-release.jks'
$pass = Join-Path $dir 'password.txt'
New-Item -ItemType Directory -Force $dir | Out-Null
if (-not (Test-Path $key)) {
    $b = New-Object byte[] 24
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
    $env:LC_PW = ([Convert]::ToBase64String($b) -replace '[^A-Za-z0-9]', 'x')
    $pem = Join-Path $dir 'k.pem'; $crt = Join-Path $dir 'c.pem'
    $ErrorActionPreference = 'Continue'
    & $ssl req -x509 -newkey rsa:2048 -sha256 -days 10950 -nodes -subj '/CN=Local Chat' -keyout $pem -out $crt 2>$null
    & $ssl pkcs12 -export -name upload -inkey $pem -in $crt -out $key -passout env:LC_PW 2>$null
    $made = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    Remove-Item $pem, $crt -ErrorAction SilentlyContinue
    if ($made -ne 0 -or -not (Test-Path $key)) { throw 'The key could not be made.' }
    [IO.File]::WriteAllText($pass, $env:LC_PW)
    if (-not $Test) { & icacls $dir /inheritance:r /grant:r "${env:USERNAME}:(OI)(CI)F" | Out-Null }
}
$env:LC_PW = [IO.File]::ReadAllText($pass)
$ErrorActionPreference = 'Continue'
$look = & $ssl pkcs12 -in $key -passin env:LC_PW -nokeys 2>$null
$good = ($LASTEXITCODE -eq 0) -and ("$look" -match 'friendlyName: upload')
$ErrorActionPreference = 'Stop'
$env:LC_PW = $null
if (-not $good) { throw 'The key does not open with its password.' }
if ($Test) { Remove-Item $dir -Recurse -Force; 'Test key made, opened with its password, and deleted.'; exit 0 }
$page = 'https://github.com/personstosh-wq/local-chat/settings/secrets/actions/new'
Start-Process $page
Set-Clipboard ([Convert]::ToBase64String([IO.File]::ReadAllBytes($key)))
Write-Host "`n1. On the GitHub page that opened, Name:  ANDROID_KEYSTORE_BASE64"
Write-Host '   Paste (Ctrl+V) into Secret, then Add secret.'
[void](Read-Host '   Press Enter here when it is added')
Start-Process $page
Set-Clipboard ([IO.File]::ReadAllText($pass))
Write-Host "`n2. On the new page, Name:  ANDROID_KEYSTORE_PASSWORD"
Write-Host '   Paste into Secret, then Add secret.'
[void](Read-Host '   Press Enter here when it is added')
Set-Clipboard ' '
Write-Host "`nDone, and the clipboard is cleared. Keep this folder, and a copy somewhere safe:`n  $dir"
