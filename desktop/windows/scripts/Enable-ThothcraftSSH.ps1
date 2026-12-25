#Requires -RunAsAdministrator
# Run only after the interactive user consents to this paired Brain.
param(
  [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9_.][A-Za-z0-9_.-]{0,63}$')][string]$Account,
  [Parameter(Mandatory)][ValidatePattern('^[0-9.,]+$')][string]$Sources
)
$ErrorActionPreference = 'Stop'
$allowed = $Sources.Split(',')
foreach ($source in $allowed) {
  $ip = [ipaddress]::Parse($source)
  if ($ip.ToString() -ne $source -or $ip.AddressFamily -ne 'InterNetwork' -or
      $source -notmatch '^(10\.|192\.168\.|172\.(1[6-9]|2\d|3[01])\.|100\.(6[4-9]|[789]\d|1[01]\d|12[0-7])\.)') {
    throw 'A private Brain address is required.'
  }
}
$bin = Join-Path $env:SystemRoot 'System32\OpenSSH'
$directory = Join-Path $env:ProgramData 'ssh'
$config = Join-Path $directory 'sshd_config'
$installed = Test-Path "$bin\sshd.exe"
$oldRule = Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue
if (!$installed) {
  Write-Host 'Installing the Windows OpenSSH Server optional feature. Windows Update may take several minutes.'
  $feature = Get-WindowsCapability -Online -Name 'OpenSSH.Server*' | Select-Object -First 1
  if (!$feature) { throw 'OpenSSH Server is unavailable on this version of Windows.' }
  $result = Add-WindowsCapability -Online -Name $feature.Name
  if (!$oldRule) {
    Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue | Disable-NetFirewallRule | Out-Null
  }
  if ($result.RestartNeeded) { exit 3010 }
}
if (!(Test-Path $directory)) { New-Item -ItemType Directory $directory | Out-Null }
if (!(Test-Path $config)) { Copy-Item "$bin\sshd_config_default" $config }
& "$bin\ssh-keygen.exe" -A
if ($LASTEXITCODE) { throw 'Could not generate Windows host keys.' }
# Windows normally shares one key file among all administrator accounts.
# A first matching user section keeps the grant in this user's own key file.
$original = [IO.File]::ReadAllText($config)
$marker = "# Thothcraft account $Account"
$updated = $original
if (!$original.Contains($marker)) {
  $block = "$marker`r`nMatch User $Account`r`n    AuthorizedKeysFile .ssh/authorized_keys`r`n"
  $first = [regex]::Match($original, '(?im)^\s*Match\s+')
  if ($first.Success) { $updated = $original.Insert($first.Index, "`r`n$block") }
  else { $updated = $original + "`r`n" + $block }
  if (!$installed) { $updated = "PasswordAuthentication no`r`n" + $updated }
}
$utf8 = New-Object System.Text.UTF8Encoding($false)
$changed = $updated -cne $original
$service = Get-Service sshd
$running = $service.Status -eq 'Running'
try {
  if ($changed) { [IO.File]::WriteAllText($config, $updated, $utf8) }
  & "$bin\sshd.exe" -t -f $config
  if ($LASTEXITCODE) { throw 'OpenSSH configuration validation failed.' }
  $rule = 'Thothcraft-SSH-' + $Account
  if (Get-NetFirewallRule -Name $rule -ErrorAction SilentlyContinue) {
    Set-NetFirewallRule -Name $rule -RemoteAddress $allowed -Enabled True | Out-Null
  } else {
    New-NetFirewallRule -Name $rule -DisplayName 'Thothcraft paired Brain' -Direction Inbound -Protocol TCP -LocalPort 22 -Program "$bin\sshd.exe" -RemoteAddress $allowed -Action Allow | Out-Null
  }
  Set-Service sshd -StartupType Automatic
  if (!$running) { Start-Service sshd }
  elseif ($changed) { Restart-Service sshd }
  (Get-Service sshd).WaitForStatus('Running', [timespan]::FromSeconds(20))
} catch {
  if ($changed) { [IO.File]::WriteAllText($config, $original, $utf8) }
  if ($running -and (Get-Service sshd).Status -ne 'Running') { Start-Service sshd }
  throw
}
