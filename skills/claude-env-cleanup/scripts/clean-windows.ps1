<#
.SYNOPSIS
  Safe, junction-aware cleanup script for Claude Desktop and Claude Code on
  Windows (including MSIX Claude-Data, CoworkVMService, and WSL).
.DESCRIPTION
  Runs in DRY-RUN mode by default. Pass -Execute to perform actual changes.
  Uses a strictly non-recursive, level-by-level directory walker that treats
  NTFS junctions/symlinks (reparse points) as terminal entries and never calls
  Remove-Item -Recurse, preventing Windows PowerShell 5.1 from traversing into
  shared targets (such as ~/.agents/skills). Returns nonzero if any approved
  action fails or requires Administrator elevation.
.PARAMETER ChromeExtension
  Remove only the current user's Claude external install registration for
  Chrome. Browser profiles and machine-wide registrations are left untouched.
.EXAMPLE
  # Dry-run preview of full Desktop + CLI + WSL cleanup
  .\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp

  # Execute cleanup while preserving ~/.claude/{skills,plugins,settings.json,CLAUDE.md}
  .\clean-windows.ps1 -Desktop -Cli -Wsl -UninstallApp -KeepCustomConfig -Execute
#>
[CmdletBinding()]
param(
  [switch]$Desktop,
  [switch]$Cli,
  [switch]$Wsl,
  [switch]$UninstallApp,
  [switch]$ThirdPartyCaches,
  [switch]$ChromeExtension,
  [switch]$KeepCustomConfig,
  [switch]$RunningWslOnly,
  [switch]$Execute
)

$ErrorActionPreference = 'Continue'

if (-not ($Desktop -or $Cli -or $Wsl -or $UninstallApp -or $ThirdPartyCaches -or $ChromeExtension)) {
  Write-Output "No cleanup scope specified. Pass one or more of: -Desktop, -Cli, -Wsl, -UninstallApp, -ThirdPartyCaches, -ChromeExtension"
  Write-Output "Add -Execute to apply changes (default is dry-run preview)."
  exit 1
}

$mode = if ($Execute) { 'EXECUTE' } else { 'DRY-RUN' }
Write-Output ("=== CLAUDE CLEANUP ({0}) ===" -f $mode)

$removedItems   = New-Object System.Collections.Generic.List[string]
$unlinkedItems  = New-Object System.Collections.Generic.List[string]
$preservedItems = New-Object System.Collections.Generic.List[string]
$needsElevation = New-Object System.Collections.Generic.List[string]
$failedItems    = New-Object System.Collections.Generic.List[string]

function Test-PathExistsIncludingBrokenLink([string]$Path) {
  if (Test-Path -LiteralPath $Path) { return $true }
  try {
    [void][System.IO.File]::GetAttributes($Path)
    return $true
  } catch {
    return $false
  }
}

function Test-IsReparsePoint([string]$Path) {
  try {
    $attrs = [System.IO.File]::GetAttributes($Path)
    return (($attrs -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
  } catch {
    return $false
  }
}

function Test-AncestorHasReparsePoint([string]$Path, [string]$StopAtAncestor) {
  $curr = Split-Path -Path $Path -Parent
  $stopNorm = $StopAtAncestor.TrimEnd('\').ToLowerInvariant()
  while ($curr -and ($curr.TrimEnd('\').ToLowerInvariant() -ne $stopNorm)) {
    if (Test-IsReparsePoint $curr) { return $true }
    $parent = Split-Path -Path $curr -Parent
    if ($parent -eq $curr) { break }
    $curr = $parent
  }
  return $false
}

function Clear-ReadOnlyFlag([string]$Path) {
  try {
    $attrs = [System.IO.File]::GetAttributes($Path)
    if (($attrs -band [System.IO.FileAttributes]::ReadOnly) -ne 0) {
      [System.IO.File]::SetAttributes($Path, ($attrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
    }
  } catch {
    # Let the subsequent delete report exact access error if setting attributes failed.
  }
}

function Unlink-ReparsePoint {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [ref]$Succeeded
  )
  if (-not $Execute) {
    Write-Output "[DRY-RUN] Would unlink reparse point (preserving target): $Path"
    if ($PSBoundParameters.ContainsKey('Succeeded')) { $Succeeded.Value = $true }
    return
  }
  try {
    $attrs = [System.IO.File]::GetAttributes($Path)
    Clear-ReadOnlyFlag $Path
    if (($attrs -band [System.IO.FileAttributes]::Directory) -ne 0) {
      [System.IO.Directory]::Delete($Path, $false)
    } else {
      [System.IO.File]::Delete($Path)
    }
    if (Test-PathExistsIncludingBrokenLink $Path) {
      $failedItems.Add("Unlink postcondition failed: $Path")
      Write-Warning "FAILED TO UNLINK: $Path"
      if ($PSBoundParameters.ContainsKey('Succeeded')) { $Succeeded.Value = $false }
      return
    }
    $unlinkedItems.Add($Path)
    Write-Output "UNLINKED : $Path"
    if ($PSBoundParameters.ContainsKey('Succeeded')) { $Succeeded.Value = $true }
    return
  } catch [System.UnauthorizedAccessException] {
    $needsElevation.Add($Path)
    Write-Warning "ACCESS DENIED (requires Admin): $Path"
    if ($PSBoundParameters.ContainsKey('Succeeded')) { $Succeeded.Value = $false }
    return
  } catch {
    $failedItems.Add(("{0}: {1}" -f $Path, $_.Exception.Message))
    Write-Warning ("FAILED TO UNLINK {0}: {1}" -f $Path, $_.Exception.Message)
    if ($PSBoundParameters.ContainsKey('Succeeded')) { $Succeeded.Value = $false }
    return
  }
}

function Remove-FileSafely([string]$Path) {
  if (-not (Test-PathExistsIncludingBrokenLink $Path)) { return }
  if (Test-IsReparsePoint $Path) {
    Unlink-ReparsePoint $Path
    return
  }
  if (-not $Execute) {
    Write-Output "[DRY-RUN] Would remove file: $Path"
    return
  }
  try {
    Clear-ReadOnlyFlag $Path
    [System.IO.File]::Delete($Path)
    if (Test-PathExistsIncludingBrokenLink $Path) {
      $failedItems.Add("File still exists: $Path")
      Write-Warning "FAILED TO REMOVE FILE: $Path"
      return
    }
    $removedItems.Add($Path)
    Write-Output "REMOVED  : $Path"
  } catch [System.UnauthorizedAccessException] {
    $needsElevation.Add($Path)
    Write-Warning "ACCESS DENIED (requires Admin): $Path"
  } catch {
    $failedItems.Add(("{0}: {1}" -f $Path, $_.Exception.Message))
    Write-Warning ("FAILED TO REMOVE {0}: {1}" -f $Path, $_.Exception.Message)
  }
}

# Strictly non-recursive, level-by-level post-order directory removal.
# Treats every ReparsePoint as a terminal leaf and NEVER calls Remove-Item -Recurse.
function Remove-DirSafely([string]$Path) {
  if (-not (Test-PathExistsIncludingBrokenLink $Path)) { return }

  # If the root itself is a reparse point (including broken junctions/symlinks), unlink directly without entering.
  if (Test-IsReparsePoint $Path) {
    Unlink-ReparsePoint $Path
    return
  }

  $dirsToDelete = New-Object System.Collections.Generic.List[string]
  $filesToDelete = New-Object System.Collections.Generic.List[string]
  $linksToUnlink = New-Object System.Collections.Generic.List[string]
  $enumFailed = $false

  $stack = New-Object System.Collections.Generic.Stack[string]
  $stack.Push($Path)

  while ($stack.Count -gt 0) {
    $curr = $stack.Pop()
    $dirsToDelete.Add($curr)
    try {
      $dirInfo = New-Object System.IO.DirectoryInfo($curr)
      $entries = $dirInfo.GetFileSystemInfos()
    } catch [System.UnauthorizedAccessException] {
      $enumFailed = $true
      $needsElevation.Add($curr)
      Write-Warning "ACCESS DENIED enumerating (requires Admin): $curr"
      continue
    } catch {
      $enumFailed = $true
      $failedItems.Add(("Enumeration failed for {0}: {1}" -f $curr, $_.Exception.Message))
      Write-Warning ("ENUMERATION FAILED {0}: {1}" -f $curr, $_.Exception.Message)
      continue
    }

    foreach ($entry in $entries) {
      try {
        if (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
          $linksToUnlink.Add($entry.FullName)
          continue
        }
        if ($entry -is [System.IO.DirectoryInfo]) {
          $stack.Push($entry.FullName)
        } else {
          $filesToDelete.Add($entry.FullName)
        }
      } catch {
        $enumFailed = $true
        $failedItems.Add(("Entry inspection failed for {0}: {1}" -f $entry.FullName, $_.Exception.Message))
      }
    }
  }

  if (-not $Execute) {
    Write-Output ("[DRY-RUN] Would remove directory: {0} (dirs={1}, files={2}, links={3})" -f $Path, $dirsToDelete.Count, $filesToDelete.Count, $linksToUnlink.Count)
    foreach ($lnk in $linksToUnlink) {
      Write-Output ("[DRY-RUN]   Would unlink reparse point (preserving target): {0}" -f $lnk)
    }
    return
  }

  if ($enumFailed) {
    Write-Warning "ABORTED parent directory removal due to enumeration failure: $Path"
    return
  }

  # Phase 1: Unlink all reparse points first. Abort parent removal if ANY unlink fails.
  $allOk = $true
  foreach ($lnk in ($linksToUnlink | Sort-Object Length -Descending)) {
    $unlinkOk = $false
    Unlink-ReparsePoint -Path $lnk -Succeeded ([ref]$unlinkOk)
    if (-not $unlinkOk) { $allOk = $false }
  }
  if (-not $allOk) {
    Write-Warning "ABORTED parent directory removal because one or more reparse points failed to unlink: $Path"
    return
  }

  # Phase 2: Delete regular files directly.
  foreach ($f in $filesToDelete) {
    try {
      Clear-ReadOnlyFlag $f
      [System.IO.File]::Delete($f)
    } catch [System.UnauthorizedAccessException] {
      $allOk = $false
      $needsElevation.Add($f)
      Write-Warning "ACCESS DENIED (requires Admin): $f"
    } catch {
      $allOk = $false
      $failedItems.Add(("{0}: {1}" -f $f, $_.Exception.Message))
      Write-Warning ("FAILED TO DELETE FILE {0}: {1}" -f $f, $_.Exception.Message)
    }
  }
  if (-not $allOk) {
    Write-Warning "PARTIAL REMOVAL: some files could not be deleted under $Path"
    return
  }

  # Phase 3: Delete now-empty directories deepest-first using non-recursive Directory.Delete(dir, $false).
  foreach ($d in ($dirsToDelete | Sort-Object Length -Descending)) {
    try {
      Clear-ReadOnlyFlag $d
      [System.IO.Directory]::Delete($d, $false)
    } catch [System.UnauthorizedAccessException] {
      $allOk = $false
      $needsElevation.Add($d)
      Write-Warning "ACCESS DENIED (requires Admin): $d"
    } catch {
      $allOk = $false
      $failedItems.Add(("{0}: {1}" -f $d, $_.Exception.Message))
      Write-Warning ("FAILED TO DELETE DIR {0}: {1}" -f $d, $_.Exception.Message)
    }
  }

  if ($allOk -and (-not (Test-PathExistsIncludingBrokenLink $Path))) {
    $removedItems.Add($Path)
    Write-Output "REMOVED  : $Path"
    return
  }
  if ($allOk) {
    $failedItems.Add("Directory still exists after deletion: $Path")
  }
}

function Invoke-NativeCapture {
  param(
    [Parameter(Mandatory = $true)][string]$FileName,
    [Parameter(Mandatory = $true)][string]$Arguments,
    [string]$StdinLfText,
    [System.Text.Encoding]$StdoutEncoding = [System.Text.Encoding]::UTF8
  )
  $psi = New-Object System.Diagnostics.ProcessStartInfo
  $psi.FileName = $FileName
  $psi.Arguments = $Arguments
  $psi.UseShellExecute = $false
  $psi.CreateNoWindow = $true
  $psi.RedirectStandardOutput = $true
  $psi.RedirectStandardError = $true
  $psi.StandardOutputEncoding = $StdoutEncoding
  $psi.StandardErrorEncoding = $StdoutEncoding
  if ($null -ne $StdinLfText) {
    $psi.RedirectStandardInput = $true
  }

  $proc = New-Object System.Diagnostics.Process
  $proc.StartInfo = $psi
  [void]$proc.Start()

  if ($null -ne $StdinLfText) {
    $lfOnly = ($StdinLfText -replace "`r`n", "`n") -replace "`r", "`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($lfOnly)
    $proc.StandardInput.BaseStream.Write($bytes, 0, $bytes.Length)
    $proc.StandardInput.BaseStream.Flush()
    $proc.StandardInput.Close()
  }

  $stdoutTask = $proc.StandardOutput.ReadToEndAsync()
  $stderrTask = $proc.StandardError.ReadToEndAsync()
  $proc.WaitForExit()

  return [PSCustomObject]@{
    ExitCode = $proc.ExitCode
    StdOut   = $stdoutTask.Result
    StdErr   = $stderrTask.Result
  }
}

# 1. Scope-matched process shutdown
if ($Desktop -or $UninstallApp) {
  $desktopProcs = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -eq 'cowork-svc.exe' -or
    ($_.Name -eq 'claude.exe' -and ([string]::IsNullOrEmpty($_.ExecutablePath) -or $_.ExecutablePath -match 'WindowsApps\\Claude_|AnthropicClaude|Programs\\Claude|Claude-Data'))
  }
  foreach ($p in $desktopProcs) {
    if (-not $Execute) {
      Write-Output ("[DRY-RUN] Would stop Desktop/Cowork process: {0} (PID={1})" -f $p.Name, $p.ProcessId)
    } else {
      try {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
        Write-Output ("STOPPED  : {0} (PID={1})" -f $p.Name, $p.ProcessId)
      } catch [System.ComponentModel.Win32Exception] {
        $needsElevation.Add(("Process:{0} (PID={1})" -f $p.Name, $p.ProcessId))
        Write-Warning ("ACCESS DENIED stopping {0} (PID={1}); requires Admin." -f $p.Name, $p.ProcessId)
      } catch {
        $failedItems.Add(("Stop process {0} (PID={1}): {2}" -f $p.Name, $p.ProcessId, $_.Exception.Message))
        Write-Warning ("FAILED TO STOP {0} (PID={1}): {2}" -f $p.Name, $p.ProcessId, $_.Exception.Message)
      }
    }
  }
}

if ($Cli) {
  $cliProcs = Get-CimInstance Win32_Process -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -eq 'claude.exe' -and (-not [string]::IsNullOrEmpty($_.ExecutablePath)) -and ($_.ExecutablePath -notmatch 'WindowsApps\\Claude_|AnthropicClaude|Programs\\Claude')
  }
  foreach ($p in $cliProcs) {
    if (-not $Execute) {
      Write-Output ("[DRY-RUN] Would stop CLI process: {0} (PID={1})" -f $p.Name, $p.ProcessId)
    } else {
      try {
        Stop-Process -Id $p.ProcessId -Force -ErrorAction Stop
        Write-Output ("STOPPED  : {0} (PID={1})" -f $p.Name, $p.ProcessId)
      } catch [System.ComponentModel.Win32Exception] {
        $needsElevation.Add(("Process:{0} (PID={1})" -f $p.Name, $p.ProcessId))
        Write-Warning ("ACCESS DENIED stopping {0} (PID={1}); requires Admin." -f $p.Name, $p.ProcessId)
      } catch {
        $failedItems.Add(("Stop process {0} (PID={1}): {2}" -f $p.Name, $p.ProcessId, $_.Exception.Message))
        Write-Warning ("FAILED TO STOP {0} (PID={1}): {2}" -f $p.Name, $p.ProcessId, $_.Exception.Message)
      }
    }
  }
}

# 2. Uninstall verified MSIX Claude Desktop package & classic install directories
if ($UninstallApp) {
  $pkgs = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object {
    $_.PackageFamilyName -eq 'Claude_pzs8sxrjxfjjc' -or
    ($_.Name -eq 'Claude' -and $_.Publisher -match 'Anthropic')
  }
  foreach ($pkg in $pkgs) {
    if (-not $Execute) {
      Write-Output ("[DRY-RUN] Would uninstall MSIX package: {0}" -f $pkg.PackageFullName)
    } else {
      try {
        Remove-AppxPackage -Package $pkg.PackageFullName -ErrorAction Stop
        $stillPkg = Get-AppxPackage -ErrorAction SilentlyContinue | Where-Object { $_.PackageFullName -eq $pkg.PackageFullName }
        if ($stillPkg) {
          $failedItems.Add("MSIX package still present after uninstall: $($pkg.PackageFullName)")
          Write-Warning "UNINSTALL POSTCONDITION FAILED: $($pkg.PackageFullName)"
        } else {
          $removedItems.Add("MSIX:$($pkg.PackageFullName)")
          Write-Output ("UNINST   : {0}" -f $pkg.PackageFullName)
        }
      } catch {
        $failedItems.Add(("Uninstall {0}: {1}" -f $pkg.PackageFullName, $_.Exception.Message))
        Write-Warning ("UNINSTALL FAILED {0}: {1}" -f $pkg.PackageFullName, $_.Exception.Message)
      }
    }
  }

  foreach ($installDir in @(
    "$env:LOCALAPPDATA\AnthropicClaude",
    "$env:LOCALAPPDATA\AnthropicClaude-updater",
    "$env:LOCALAPPDATA\Programs\Claude"
  )) {
    Remove-DirSafely $installDir
  }
}

# 3. Clean Claude Desktop data, caches, logs, service state, registry (without touching install binaries unless -UninstallApp)
if ($Desktop) {
  $svc = Get-Service -Name 'CoworkVMService' -ErrorAction SilentlyContinue
  if ($svc -and $svc.Status -ne 'Stopped') {
    if (-not $Execute) {
      Write-Output "[DRY-RUN] Would stop service: CoworkVMService (note: service registration is removed by -UninstallApp)"
    } else {
      try {
        Stop-Service -Name 'CoworkVMService' -Force -ErrorAction Stop
        Write-Output "STOPPED  : Service CoworkVMService"
      } catch {
        $needsElevation.Add("Service:CoworkVMService")
        Write-Warning "Could not stop CoworkVMService without Admin privileges."
      }
    }
  }

  $desktopDataDirs = @(
    "$env:LOCALAPPDATA\Claude-Data",
    "$env:LOCALAPPDATA\Packages\Claude_pzs8sxrjxfjjc",
    "$env:LOCALAPPDATA\Claude",
    "$env:LOCALAPPDATA\Claude-3p",
    "$env:APPDATA\Claude",
    "$env:LOCALAPPDATA\claude-desktop",
    "$env:LOCALAPPDATA\claude-cli-nodejs",
    "$env:LOCALAPPDATA\Temp\claude",
    "C:\ProgramData\Claude"
  )
  foreach ($d in $desktopDataDirs) { Remove-DirSafely $d }

  $regKeys = @(
    'HKCU:\Software\Google\Chrome\NativeMessagingHosts\com.anthropic.claude_browser_extension',
    'HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\com.anthropic.claude_browser_extension',
    'HKCU:\Software\Classes\claude',
    'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\Claude.exe'
  )
  foreach ($rk in $regKeys) {
    if (Test-Path -LiteralPath $rk) {
      if (-not $Execute) {
        Write-Output "[DRY-RUN] Would remove registry key: $rk"
      } else {
        try {
          Remove-Item -LiteralPath $rk -Recurse -Force -ErrorAction Stop
          if (Test-Path -LiteralPath $rk) {
            $failedItems.Add("Registry key still exists: $rk")
          } else {
            $removedItems.Add($rk)
            Write-Output "REG_DEL  : $rk"
          }
        } catch {
          $failedItems.Add(("Registry {0}: {1}" -f $rk, $_.Exception.Message))
          Write-Warning ("FAILED REG_DEL {0}: {1}" -f $rk, $_.Exception.Message)
        }
      }
    }
  }
}

# Chrome can keep offering Claude to new profiles after Desktop is gone.
if ($ChromeExtension) {
  $rk = 'HKCU:\Software\Google\Chrome\Extensions\fcoeoabgfenejglbffodgkkbkcdhcgfn'
  try {
    if (Test-Path -LiteralPath $rk -ErrorAction Stop) {
      $key = Get-Item -LiteralPath $rk -ErrorAction Stop
      if ($key.SubKeyCount -ne 0 -or $key.ValueCount -ne 1 -or
          $key.GetValueNames() -notcontains 'update_url' -or
          $key.GetValueKind('update_url') -ne [Microsoft.Win32.RegistryValueKind]::String -or
          $key.GetValue('update_url') -cne 'https://clients2.google.com/service/update2/crx') {
        throw 'Unexpected Claude extension registration. Review manually.'
      }
      if (-not $Execute) {
        Write-Output "[DRY-RUN] Would remove Chrome external install: $rk"
      } else {
        Remove-Item -LiteralPath $rk -ErrorAction Stop
        if (Test-Path -LiteralPath $rk -ErrorAction Stop) {
          throw 'Registry key still exists after removal.'
        }
        $removedItems.Add($rk)
        Write-Output "REG_DEL  : $rk"
      }
    }
  } catch {
    $failedItems.Add(("Registry {0}: {1}" -f $rk, $_.Exception.Message))
  }
}

# 4. Clean Claude Code CLI on Windows
if ($Cli) {
  $dotClaude = "$env:USERPROFILE\.claude"
  if (Test-PathExistsIncludingBrokenLink $dotClaude) {
    if (Test-AncestorHasReparsePoint -Path $dotClaude -StopAtAncestor $env:USERPROFILE) {
      $failedItems.Add("Refused to mutate $dotClaude because an ancestor directory is a reparse point.")
      Write-Warning "REFUSED: ancestor of $dotClaude is a reparse point."
    } elseif ($KeepCustomConfig) {
      if (Test-IsReparsePoint $dotClaude) {
        $failedItems.Add("Refused -KeepCustomConfig because $dotClaude itself is a symlink/junction (would mutate shared target).")
        Write-Warning "REFUSED: $dotClaude is a symlink/junction; -KeepCustomConfig cannot safely enter a linked root."
      } else {
        $preserve = @('skills', 'plugins', 'settings.json', 'CLAUDE.md')
        try {
          $dirInfo = New-Object System.IO.DirectoryInfo($dotClaude)
          $children = $dirInfo.GetFileSystemInfos()
          foreach ($child in $children) {
            if ($preserve -contains $child.Name) {
              $preservedItems.Add($child.FullName)
              Write-Output ("PRESERVE : {0}" -f $child.FullName)
            } elseif (($child.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) {
              Unlink-ReparsePoint $child.FullName
            } elseif ($child -is [System.IO.DirectoryInfo]) {
              Remove-DirSafely $child.FullName
            } else {
              Remove-FileSafely $child.FullName
            }
          }
        } catch {
          $failedItems.Add(("Inspect {0}: {1}" -f $dotClaude, $_.Exception.Message))
          Write-Warning ("FAILED inspecting {0}: {1}" -f $dotClaude, $_.Exception.Message)
        }
      }
    } else {
      Remove-DirSafely $dotClaude
    }
  }

  $cliFiles = New-Object System.Collections.Generic.List[string]
  $cliFiles.Add("$env:USERPROFILE\.claude.json")
  $cliFiles.Add("$env:USERPROFILE\.claude.json.backup")
  $cliFiles.Add("$env:USERPROFILE\.local\bin\claude.exe")
  Get-ChildItem -LiteralPath $env:USERPROFILE -Filter '.claude.json.backup*' -Force -ErrorAction SilentlyContinue | ForEach-Object {
    if (-not $cliFiles.Contains($_.FullName)) { $cliFiles.Add($_.FullName) }
  }
  foreach ($f in $cliFiles) { Remove-FileSafely $f }

  foreach ($d in @(
    "$env:USERPROFILE\.local\share\claude",
    "$env:USERPROFILE\.local\state\claude",
    "$env:USERPROFILE\.config\claude",
    "$env:USERPROFILE\.cache\claude"
  )) {
    Remove-DirSafely $d
  }
}

# 5. Optional third-party host caches (explicit opt-in)
if ($ThirdPartyCaches) {
  Remove-FileSafely "$env:USERPROFILE\.t3\caches\claudeAgent.json"
}

# 6. Clean WSL distros (UTF-16LE distro listing + LF-only stdin)
if ($Wsl) {
  $wslExe = Get-Command wsl.exe -ErrorAction SilentlyContinue
  if (-not $wslExe) {
    Write-Output "WSL_SKIP : wsl.exe not found"
  } else {
    $listArgs = if ($RunningWslOnly) { '--list --running --quiet' } else { '--list --quiet' }
    $listRes = Invoke-NativeCapture -FileName $wslExe.Source -Arguments $listArgs -StdoutEncoding ([System.Text.Encoding]::Unicode)
    if ($listRes.ExitCode -ne 0) {
      $failedItems.Add("WSL distro enumeration failed (exit=$($listRes.ExitCode))")
      Write-Warning ("WSL_FAIL : wsl.exe {0} exited {1}" -f $listArgs, $listRes.ExitCode)
    } else {
      $distros = @($listRes.StdOut -split "`r?`n" | ForEach-Object { (($_ -replace "`0", '') -replace [string][char]0xFEFF, '').Trim() } | Where-Object { $_ -and $_ -notmatch '^docker-desktop($|-)' })
      foreach ($distro in $distros) {
        if (-not $Execute) {
          Write-Output ("[DRY-RUN] Would clean Claude paths in WSL distro '{0}' (KeepCustomConfig={1})" -f $distro, [bool]$KeepCustomConfig)
          continue
        }

        if ($KeepCustomConfig) {
          $wslScript = @'
set -u
case "${HOME:-}" in
  /*) ;;
  *) printf 'ERROR: invalid HOME\n' >&2; exit 2 ;;
esac
if [ -L "$HOME/.claude" ]; then
  printf 'REFUSED: %s/.claude is a symlink; cannot safely run preservation mode\n' "$HOME" >&2
  exit 3
fi
rc=0
if [ -d "$HOME/.claude" ]; then
  for entry in "$HOME/.claude"/* "$HOME/.claude"/.[!.]* "$HOME/.claude"/..?*; do
    [ -e "$entry" ] || [ -L "$entry" ] || continue
    base=$(basename "$entry")
    case "$base" in
      skills|plugins|settings.json|CLAUDE.md) continue ;;
      *) rm -rf -- "$entry" || rc=1 ;;
    esac
  done
fi
for p in "$HOME/.claude.json" "$HOME/.claude.json.backup" "$HOME/.local/state/claude" "$HOME/.local/share/claude" "$HOME/.local/bin/claude" "$HOME/.config/claude" "$HOME/.cache/claude" "$HOME/.cache/claude-cli-nodejs"; do
  if [ -e "$p" ] || [ -L "$p" ]; then
    rm -rf -- "$p" || rc=1
  fi
done
for b in "$HOME"/.claude.json.backup*; do
  if [ -e "$b" ] || [ -L "$b" ]; then
    rm -rf -- "$b" || rc=1
  fi
done
exit "$rc"
'@
        } else {
          $wslScript = @'
set -u
case "${HOME:-}" in
  /*) ;;
  *) printf 'ERROR: invalid HOME\n' >&2; exit 2 ;;
esac
rc=0
if [ -L "$HOME/.claude" ]; then
  rm -f -- "$HOME/.claude" || rc=1
elif [ -e "$HOME/.claude" ]; then
  rm -rf -- "$HOME/.claude" || rc=1
fi
for p in "$HOME/.claude.json" "$HOME/.claude.json.backup" "$HOME/.local/state/claude" "$HOME/.local/share/claude" "$HOME/.local/bin/claude" "$HOME/.config/claude" "$HOME/.cache/claude" "$HOME/.cache/claude-cli-nodejs"; do
  if [ -e "$p" ] || [ -L "$p" ]; then
    rm -rf -- "$p" || rc=1
  fi
done
for b in "$HOME"/.claude.json.backup*; do
  if [ -e "$b" ] || [ -L "$b" ]; then
    rm -rf -- "$b" || rc=1
  fi
done
exit "$rc"
'@
        }

        if ($distro -match '["\r\n\t]') {
          $failedItems.Add(("WSL({0}): invalid distro name characters" -f $distro))
          Write-Warning ("WSL_FAIL : {0} (invalid distro name characters)" -f $distro)
          continue
        }
        $distroArg = if ($distro -match '\s') { '"' + $distro + '"' } else { $distro }
        $wslRes = Invoke-NativeCapture -FileName $wslExe.Source -Arguments ("-d {0} -- sh -s" -f $distroArg) -StdinLfText $wslScript -StdoutEncoding ([System.Text.Encoding]::UTF8)
        if ($wslRes.ExitCode -eq 0) {
          $removedItems.Add("WSL:$distro")
          Write-Output ("WSL_CLEAN: {0} (exit=0)" -f $distro)
        } else {
          $errMsg = if ($wslRes.StdErr) { $wslRes.StdErr.Trim() } else { "exit=$($wslRes.ExitCode)" }
          $failedItems.Add(("WSL({0}): {1}" -f $distro, $errMsg))
          Write-Warning ("WSL_FAIL : {0} ({1})" -f $distro, $errMsg)
        }
      }
    }
  }
}

Write-Output ""
Write-Output ("=== SUMMARY ({0}) ===" -f $mode)
Write-Output ("Removed   : {0}" -f $removedItems.Count)
Write-Output ("Unlinked  : {0}" -f $unlinkedItems.Count)
Write-Output ("Preserved : {0}" -f $preservedItems.Count)
Write-Output ("AdminOnly : {0}" -f $needsElevation.Count)
Write-Output ("Failed    : {0}" -f $failedItems.Count)

if ($Execute -and $needsElevation.Count -gt 0) {
  Write-Output ""
  Write-Output "=== ADMIN ELEVATION NEEDED ==="
  Write-Output "The following targets require an Administrator PowerShell window:"
  foreach ($ne in ($needsElevation | Select-Object -Unique)) {
    Write-Output ("  - {0}" -f $ne)
  }
  Write-Output "Re-run this script with your approved flags in an elevated Administrator PowerShell window."
  Write-Output "Optional separate step (Admin): run 'ipconfig /flushdns' if you also want to flush the Windows DNS cache."
}

if ($failedItems.Count -gt 0) {
  Write-Output ""
  Write-Output "=== FAILURES / REFUSALS ==="
  foreach ($fi in $failedItems) {
    Write-Output ("  - {0}" -f $fi)
  }
}

if (($failedItems.Count -gt 0) -or ($Execute -and ($needsElevation.Count -gt 0))) {
  Write-Output "Run audit-windows.ps1 after resolving remaining items to verify complete cleanup."
  exit 1
}

Write-Output "Next step: run audit-windows.ps1 to independently verify remaining items."
exit 0
