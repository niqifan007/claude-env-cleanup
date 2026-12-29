# Run with powershell.exe or pwsh -NoProfile -NonInteractive -File tests/chrome-extension.ps1
# Shadow both drives in a child scope. Never register anything with Chrome.
$ErrorActionPreference = 'Stop'
$scripts = Join-Path $PSScriptRoot '..\skills\claude-env-cleanup\scripts'
$fixture = 'Software\ClaudeCleanupTest-' + [guid]::NewGuid().ToString('N')
$root = "HKEY_CURRENT_USER\$fixture"
$id = 'fcoeoabgfenejglbffodgkkbkcdhcgfn'
$url = 'https://clients2.google.com/service/update2/crx'

function Assert-Condition($Condition, $Message) {
  if (-not $Condition) { throw $Message }
}

$null = New-Item -Path "Registry::$root"
try {
  & {
    foreach ($drive in 'HKCU', 'HKLM') {
      $null = New-Item -Path "Registry::$root\$drive"
      $null = New-PSDrive -Name $drive -PSProvider Registry -Root "$root\$drive" -Scope Local
      Assert-Condition ((Get-Item -LiteralPath "$($drive):\").Name -eq "$root\$drive") 'Drive isolation failed'
    }
    $target = "HKCU:\Software\Google\Chrome\Extensions\$id"
    $sibling = 'HKCU:\Software\Google\Chrome\Extensions\aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    $machine = "HKLM:\Software\WOW6432Node\Google\Chrome\Extensions\$id"
    foreach ($path in $target, $sibling, $machine) {
      $null = New-Item -Path $path -Force
      $null = New-ItemProperty -LiteralPath $path -Name update_url -Value $url -PropertyType String
    }
    $audit = & "$scripts\audit-windows.ps1" -RunningWslOnly
    Assert-Condition (($audit -match '-ChromeExtension') -match [regex]::Escape($target)) 'Audit missed the user registration'
    Assert-Condition (($audit -match 'manual review') -match [regex]::Escape($machine)) 'Audit missed the machine registration'

    $clean = "$scripts\clean-windows.ps1"
    $desktop = & $clean -Desktop -UninstallApp
    Assert-Condition (-not ($desktop -match $id)) 'Desktop cleanup included the opt-in registration'
    $preview = & $clean -ChromeExtension
    Assert-Condition ($LASTEXITCODE -eq 0 -and ($preview -match [regex]::Escape($target))) 'Missing preview'
    Assert-Condition (Test-Path -LiteralPath $target) 'Preview removed the registration'
    Set-ItemProperty -LiteralPath $target -Name update_url -Value 'https://example.invalid/private'
    $refusal = & $clean -ChromeExtension -Execute
    Assert-Condition ($LASTEXITCODE -ne 0 -and (Test-Path -LiteralPath $target)) 'Unexpected URL accepted'
    Assert-Condition (-not ($refusal -match 'example.invalid')) 'Unexpected URL exposed'
    Set-ItemProperty -LiteralPath $target -Name update_url -Value $url
    $null = New-ItemProperty -LiteralPath $target -Name extra -Value 'preserve'
    $null = & $clean -ChromeExtension -Execute
    Assert-Condition ($LASTEXITCODE -ne 0 -and (Test-Path -LiteralPath $target)) 'Extra value accepted'
    Remove-ItemProperty -LiteralPath $target -Name extra
    $null = New-Item -Path "$target\child"
    $null = & $clean -ChromeExtension -Execute
    Assert-Condition ($LASTEXITCODE -ne 0 -and (Test-Path -LiteralPath "$target\child")) 'Child key damaged'
    Remove-Item -LiteralPath "$target\child"

    $result = & $clean -ChromeExtension -Execute
    Assert-Condition ($LASTEXITCODE -eq 0 -and -not (Test-Path -LiteralPath $target)) 'Removal failed'
    Assert-Condition ($result -match 'Removed\s+:\s+1$') 'Removal missing from summary'
    $again = & $clean -ChromeExtension -Execute
    Assert-Condition ($LASTEXITCODE -eq 0 -and ($again -match 'Removed\s+:\s+0$')) 'Repeat run failed'
    foreach ($path in $sibling, $machine) {
      Assert-Condition ((Get-ItemPropertyValue -LiteralPath $path -Name update_url) -eq $url) "Changed $path"
    }
  }
} finally {
  [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($fixture)
}
Write-Output 'Chrome extension registration tests passed.'
