<#
.SYNOPSIS
  Read-only audit of local Claude Desktop, Claude Code (Windows + WSL),
  registry/credential traces, browser profiles, and active proxy parent processes.
.DESCRIPTION
  Performs zero modifications and redacts secrets/credentials. Uses a
  level-by-level walker so NTFS junctions/symlinks are never traversed, decodes
  WSL output as UTF-16LE with LF-only stdin, and enumerates Windows Credential
  Manager via locale-independent Win32 APIs.
  Note: Probing stopped WSL distros via wsl.exe may start them; pass
  -RunningWslOnly to inspect only currently running WSL distributions.
.PARAMETER IncludeNetwork
  Include system timezone/locale, redacted proxy summary, and active proxy
  parent-process trace.
.PARAMETER RunningWslOnly
  Inspect only currently running WSL distros so stopped distros are not started.
#>
[CmdletBinding()]
param(
  [switch]$IncludeNetwork,
  [switch]$RunningWslOnly
)

$ErrorActionPreference = 'SilentlyContinue'

function Write-Section([string]$Title) {
  Write-Output ""
  Write-Output ("=== {0} ===" -f $Title)
}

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

function Get-SafeTreeAudit([string]$RootPath) {
  $result = [PSCustomObject]@{
    Files         = 0
    Bytes         = [int64]0
    ReparsePoints = New-Object System.Collections.Generic.List[string]
    Errors        = New-Object System.Collections.Generic.List[string]
    RootIsLink    = $false
  }
  if (-not (Test-PathExistsIncludingBrokenLink $RootPath)) { return $result }

  if (Test-IsReparsePoint $RootPath) {
    $result.RootIsLink = $true
    $result.ReparsePoints.Add($RootPath)
    return $result
  }

  $stack = New-Object System.Collections.Generic.Stack[string]
  $stack.Push($RootPath)

  while ($stack.Count -gt 0) {
    $curr = $stack.Pop()
    try {
      $dirInfo = New-Object System.IO.DirectoryInfo($curr)
      $entries = $dirInfo.GetFileSystemInfos()
    } catch {
      $result.Errors.Add(("{0}: {1}" -f $curr, $_.Exception.Message))
      continue
    }

    foreach ($entry in $entries) {
      try {
        $isReparse = (($entry.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        if ($isReparse) {
          $result.ReparsePoints.Add($entry.FullName)
          continue
        }
        if ($entry -is [System.IO.DirectoryInfo]) {
          $stack.Push($entry.FullName)
        } elseif ($entry -is [System.IO.FileInfo]) {
          $result.Files++
          $result.Bytes += $entry.Length
        }
      } catch {
        $result.Errors.Add(("{0}: {1}" -f $entry.FullName, $_.Exception.Message))
      }
    }
  }
  return $result
}

function Format-ProxyServerRedacted([string]$RawProxy) {
  if ([string]::IsNullOrWhiteSpace($RawProxy)) { return 'none' }
  $parts = $RawProxy -split ';'
  $safeParts = foreach ($part in $parts) {
    $p = $part.Trim()
    if (-not $p) { continue }
    # Strip any embedded user:pass@ credentials before host:port
    $p -replace '://[^/@\s]+@', '://[REDACTED]@' -replace '^([^=\s]+=)?[^/@\s]+@', '$1[REDACTED]@'
  }
  return ($safeParts -join '; ')
}

function Get-WindowsCredentialTargets {
  $typeName = 'ClaudeAuditCredHelper'
  if (-not ([System.Management.Automation.PSTypeName]$typeName).Type) {
    $code = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public static class ClaudeAuditCredHelper {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct CREDENTIAL {
        public uint Flags;
        public uint Type;
        public IntPtr TargetName;
        public IntPtr Comment;
        public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
        public uint CredentialBlobSize;
        public IntPtr CredentialBlob;
        public uint Persist;
        public uint AttributeCount;
        public IntPtr Attributes;
        public IntPtr TargetAlias;
        public IntPtr UserName;
    }

    [DllImport("advapi32.dll", EntryPoint = "CredEnumerateW", CharSet = CharSet.Unicode, SetLastError = true)]
    private static extern bool CredEnumerate(string filter, int flag, out int count, out IntPtr pCredentials);

    [DllImport("advapi32.dll", SetLastError = true)]
    private static extern void CredFree(IntPtr buffer);

    public static string[] ListTargetNames() {
        int count;
        IntPtr pCreds;
        if (!CredEnumerate(null, 0, out count, out pCreds)) {
            int err = Marshal.GetLastWin32Error();
            if (err == 1168) { return new string[0]; } // ERROR_NOT_FOUND
            throw new System.ComponentModel.Win32Exception(err);
        }
        try {
            var list = new List<string>(count);
            for (int i = 0; i < count; i++) {
                IntPtr ptr = Marshal.ReadIntPtr(pCreds, i * IntPtr.Size);
                CREDENTIAL cred = (CREDENTIAL)Marshal.PtrToStructure(ptr, typeof(CREDENTIAL));
                if (cred.TargetName != IntPtr.Zero) {
                    string name = Marshal.PtrToStringUni(cred.TargetName);
                    if (!string.IsNullOrEmpty(name)) { list.Add(name); }
                }
            }
            return list.ToArray();
        } finally {
            CredFree(pCreds);
        }
    }
}
'@
    Add-Type -TypeDefinition $code -Language CSharp -ErrorAction Stop
  }
  return [ClaudeAuditCredHelper]::ListTargetNames()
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

function Get-WslDistros([switch]$RunningOnly) {
  $wslExe = Get-Command wsl.exe -ErrorAction SilentlyContinue
  if (-not $wslExe) {
    return [PSCustomObject]@{ Available = $false; Status = 'NOT_INSTALLED'; Distros = @(); Error = $null }
  }
  $args = if ($RunningOnly) { '--list --running --quiet' } else { '--list --quiet' }
  try {
    $res = Invoke-NativeCapture -FileName $wslExe.Source -Arguments $args -StdoutEncoding ([System.Text.Encoding]::Unicode)
  } catch {
    return [PSCustomObject]@{ Available = $true; Status = 'UNKNOWN'; Distros = @(); Error = $_.Exception.Message }
  }
  if ($res.ExitCode -ne 0) {
    return [PSCustomObject]@{ Available = $true; Status = 'UNKNOWN'; Distros = @(); Error = ("wsl.exe exited {0}" -f $res.ExitCode) }
  }
  $distros = New-Object System.Collections.Generic.List[string]
  foreach ($rawLine in ($res.StdOut -split "`r?`n")) {
    $clean = (($rawLine -replace "`0", '') -replace [string][char]0xFEFF, '').Trim()
    if ($clean -and $clean -notmatch '^docker-desktop($|-)') {
      $distros.Add($clean)
    }
  }
  return [PSCustomObject]@{ Available = $true; Status = 'OK'; Distros = $distros.ToArray(); Error = $null }
}

Write-Section "1. PROCESSES, SERVICES & PACKAGES"
$procs = Get-Process | Where-Object { $_.ProcessName -match '^claude$|^cowork-svc$|anthropic' }
if ($procs) {
  foreach ($p in $procs) {
    Write-Output ("PROCESS : {0} (PID={1}) {2}" -f $p.ProcessName, $p.Id, $p.Path)
  }
} else {
  Write-Output "PROCESS : none"
}

$svcs = Get-CimInstance Win32_Service | Where-Object {
  $_.Name -eq 'CoworkVMService' -or
  $_.PathName -match 'Claude_.*pzs8sxrjxfjjc|AnthropicClaude|cowork-svc\.exe'
}
if ($svcs) {
  foreach ($s in $svcs) {
    Write-Output ("SERVICE : {0} | DisplayName={1} | State={2} | StartMode={3}" -f $s.Name, $s.DisplayName, $s.State, $s.StartMode)
  }
} else {
  Write-Output "SERVICE : none"
}

$pkgs = Get-AppxPackage | Where-Object {
  $_.PackageFamilyName -eq 'Claude_pzs8sxrjxfjjc' -or
  ($_.Name -eq 'Claude' -and $_.Publisher -match 'Anthropic')
}
if ($pkgs) {
  foreach ($pkg in $pkgs) {
    Write-Output ("MSIX    : {0} | Family={1} | Version={2}" -f $pkg.Name, $pkg.PackageFamilyName, $pkg.Version)
  }
} else {
  Write-Output "MSIX    : none"
}

$whereClaude = & where.exe claude 2>$null
if ($whereClaude) {
  foreach ($w in $whereClaude) { Write-Output "CLI_BIN : $w" }
} else {
  Write-Output "CLI_BIN : none on PATH"
}

Write-Section "2. WINDOWS FILE & DIRECTORY RESIDUES (NO REPARSE TRAVERSAL)"
$desktopDataPaths = @(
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
$desktopInstallPaths = @(
  "$env:LOCALAPPDATA\AnthropicClaude",
  "$env:LOCALAPPDATA\AnthropicClaude-updater",
  "$env:LOCALAPPDATA\Programs\Claude"
)
$cliPaths = @(
  "$env:USERPROFILE\.claude",
  "$env:USERPROFILE\.claude.json",
  "$env:USERPROFILE\.claude.json.backup",
  "$env:USERPROFILE\.local\bin\claude.exe",
  "$env:USERPROFILE\.local\share\claude",
  "$env:USERPROFILE\.local\state\claude",
  "$env:USERPROFILE\.config\claude",
  "$env:USERPROFILE\.cache\claude"
)
$thirdPartyPaths = @(
  "$env:USERPROFILE\.t3\caches\claudeAgent.json"
)

$script:foundAny = $false
function Show-PathStatus([string]$Label, [string]$Path) {
  if (-not (Test-PathExistsIncludingBrokenLink $Path)) { return }
  $script:foundAny = $true
  if (Test-IsReparsePoint $Path) {
    $brokenTag = if (Test-Path -LiteralPath $Path) { 'REPARSE POINT / LINK' } else { 'BROKEN LINK / REPARSE POINT' }
    Write-Output ("{0,-8}: {1} [{2}]" -f $Label, $Path, $brokenTag)
    return
  }
  $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
  if ($item -and $item.PSIsContainer) {
    $stat = Get-SafeTreeAudit $Path
    $mb = [math]::Round($stat.Bytes / 1MB, 2)
    $errNote = if ($stat.Errors.Count -gt 0) { ", accessErrors=$($stat.Errors.Count)" } else { "" }
    Write-Output ("{0,-8}: {1} (files={2}, size={3}MB, links={4}{5})" -f $Label, $Path, $stat.Files, $mb, $stat.ReparsePoints.Count, $errNote)
  } elseif ($item) {
    Write-Output ("{0,-8}: {1} ({2} bytes)" -f $Label, $Path, $item.Length)
  } else {
    Write-Output ("{0,-8}: {1} (unable to inspect; possible access error)" -f $Label, $Path)
  }
}

foreach ($p in $desktopDataPaths)    { Show-PathStatus 'DESKTOP' $p }
foreach ($p in $desktopInstallPaths) { Show-PathStatus 'INSTALL' $p }
foreach ($p in $cliPaths)            { Show-PathStatus 'CLI'     $p }
foreach ($p in $thirdPartyPaths)     { Show-PathStatus '3P_CACHE' $p }

# Timestamped ~/.claude.json.backup* files
Get-ChildItem -LiteralPath $env:USERPROFILE -Filter '.claude.json.backup*' -Force -ErrorAction SilentlyContinue | ForEach-Object {
  if ($_.FullName -ne "$env:USERPROFILE\.claude.json.backup") {
    Show-PathStatus 'CLI' $_.FullName
  }
}

foreach ($globalDir in @("$env:APPDATA\npm", "$env:LOCALAPPDATA\pnpm", "$env:USERPROFILE\.bun\bin")) {
  if (Test-Path -LiteralPath $globalDir) {
    Get-ChildItem -LiteralPath $globalDir -Force -ErrorAction SilentlyContinue |
      Where-Object { $_.Name -match '^claude(\.cmd|\.ps1|\.exe)?$' } | ForEach-Object {
        $script:foundAny = $true
        Write-Output ("GLOBAL  : {0} (manual uninstall via npm/pnpm/bun)" -f $_.FullName)
      }
  }
}
if (-not $script:foundAny) { Write-Output "FILES   : none found" }

Write-Section "3. REPARSE POINTS / JUNCTIONS INSIDE ~/.claude (LEVEL-BY-LEVEL)"
$dotClaude = "$env:USERPROFILE\.claude"
if (Test-PathExistsIncludingBrokenLink $dotClaude) {
  $claudeAudit = Get-SafeTreeAudit $dotClaude
  if ($claudeAudit.RootIsLink) {
    Write-Output "WARNING : ~/.claude ITSELF is a symlink/junction! Preservation mode (-KeepCustomConfig) must NOT be used."
  } elseif ($claudeAudit.ReparsePoints.Count -gt 0) {
    Write-Output "WARNING : Found NTFS junctions/symlinks inside ~/.claude. Unlink before deletion; do NOT traverse!"
    foreach ($rp in $claudeAudit.ReparsePoints) {
      $item = Get-Item -LiteralPath $rp -Force -ErrorAction SilentlyContinue
      $target = if ($item -and $item.Target) { ($item.Target -join ', ') } else { 'unknown/dangling' }
      Write-Output ("  LINK  : {0} -> {1}" -f $rp, $target)
    }
  } else {
    Write-Output "LINK    : none inside ~/.claude"
  }

  if (-not $claudeAudit.RootIsLink) {
    $customHits = @()
    foreach ($c in @('skills', 'plugins', 'settings.json', 'CLAUDE.md')) {
      if (Test-Path -LiteralPath (Join-Path $dotClaude $c)) { $customHits += $c }
    }
    if ($customHits.Count -gt 0) {
      Write-Output ("CUSTOM  : Present in ~/.claude -> {0}" -f ($customHits -join ', '))
    }
  }
} else {
  Write-Output "LINK    : ~/.claude does not exist"
}

Write-Section "4. REGISTRY, CREDENTIALS (LOCALE-INDEPENDENT) & ENV VARS"
$regTargets = @(
  'HKCU:\Software\Google\Chrome\NativeMessagingHosts\com.anthropic.claude_browser_extension',
  'HKCU:\Software\Microsoft\Edge\NativeMessagingHosts\com.anthropic.claude_browser_extension',
  'HKCU:\Software\Classes\claude',
  'HKCU:\Software\Microsoft\Windows\CurrentVersion\App Paths\Claude.exe',
  'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\Claude.exe'
)
$regFound = $false
# Chrome reads external installs separately from NativeMessagingHosts.
$chromeId = 'fcoeoabgfenejglbffodgkkbkcdhcgfn'
foreach ($root in 'HKCU:\Software', 'HKLM:\Software', 'HKLM:\Software\WOW6432Node') {
  $rk = "$root\Google\Chrome\Extensions\$chromeId"
  try {
    $null = Get-Item -LiteralPath $rk -ErrorAction Stop
    $scope = if ($root -like 'HKCU:*') { '-ChromeExtension' } else { 'machine-wide, manual review' }
    Write-Output "CHROME  : Claude external install ($scope) | $rk"
    $regFound = $true
  } catch [System.Management.Automation.ItemNotFoundException] {
    continue
  } catch {
    Write-Output "CHROME  : UNKNOWN (cannot inspect registry key) | $rk"
    $regFound = $true
  }
}
foreach ($rk in $regTargets) {
  if (Test-Path -LiteralPath $rk) {
    $regFound = $true
    Write-Output "REGKEY  : $rk"
  }
}
Get-ChildItem 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall',
              'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall',
              'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall' -ErrorAction SilentlyContinue | ForEach-Object {
  $props = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
  if ($props.DisplayName -match '^Claude($|\s)|Anthropic') {
    $regFound = $true
    Write-Output ("UNINST  : {0} | {1}" -f $props.DisplayName, $props.InstallLocation)
  }
}
if (-not $regFound) { Write-Output "REGKEY  : none" }

try {
  $allTargets = Get-WindowsCredentialTargets
  $credHits = @($allTargets | Where-Object { $_ -match 'claude|anthropic' })
  if ($credHits.Count -gt 0) {
    foreach ($t in $credHits) {
      $safeTarget = ($t -replace '://[^/@\s]+@', '://[REDACTED]@') -replace '\?.*$', '?[REDACTED]'
      Write-Output ("CRED    : {0} (manual removal via Credential Manager)" -f $safeTarget)
    }
  } else {
    Write-Output "CRED    : none"
  }
} catch {
  Write-Output ("CRED    : UNKNOWN ({0})" -f $_.Exception.Message)
}

$envFound = $false
foreach ($scope in @('User', 'Machine')) {
  $vars = [Environment]::GetEnvironmentVariables($scope)
  foreach ($k in $vars.Keys) {
    if ($k -match '^(CLAUDE|ANTHROPIC)_' -or $k -match '^(CLAUDE|ANTHROPIC)$') {
      $envFound = $true
      Write-Output ("ENV({0}): {1} = [REDACTED] (manual edit if desired)" -f $scope, $k)
    }
  }
}
if (-not $envFound) { Write-Output "ENV     : none" }

Write-Section "5. BROWSER PROFILES WITH POSSIBLE CLAUDE / ANTHROPIC DATA (HEURISTIC, READ-ONLY)"
$chromiumRoots = @(
  @{ Name = 'Chrome'; Path = "$env:LOCALAPPDATA\Google\Chrome\User Data" },
  @{ Name = 'Edge';   Path = "$env:LOCALAPPDATA\Microsoft\Edge\User Data" },
  @{ Name = 'Brave';  Path = "$env:LOCALAPPDATA\BraveSoftware\Brave-Browser\User Data" }
)
$browserHit = $false
foreach ($b in $chromiumRoots) {
  if (-not (Test-Path -LiteralPath $b.Path) -or (Test-IsReparsePoint $b.Path)) { continue }
  Get-ChildItem -LiteralPath $b.Path -Directory -ErrorAction SilentlyContinue |
    Where-Object { ($_.Name -eq 'Default' -or $_.Name -like 'Profile *') -and
      -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) } | ForEach-Object {
      if ($b.Name -eq 'Chrome') {
        $extensions = Join-Path $_.FullName 'Extensions'
        $extension = Join-Path $extensions $chromeId
        if (-not (Test-IsReparsePoint $extensions) -and
            (Test-Path -LiteralPath $extension -PathType Container) -and
            -not (Test-IsReparsePoint $extension)) {
          Write-Output "CHROME  : Claude extension files | $extension (review in chrome://extensions)"
        }
      }
      $ls = Join-Path $_.FullName 'Local Storage\leveldb'
      if ((Test-Path -LiteralPath $ls) -and (-not (Test-IsReparsePoint $ls))) {
        $regFiles = Get-ChildItem -LiteralPath $ls -File -Force -ErrorAction SilentlyContinue |
          Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) }
        if ($regFiles) {
          $hit = $regFiles | Select-String -Pattern 'claude\.ai|claude\.com|anthropic\.com' -ErrorAction SilentlyContinue | Select-Object -First 1
          if ($hit) {
            $browserHit = $true
            Write-Output ("BROWSER : {0} | {1} | PossibleClaudeLocalStorage=True (heuristic)" -f $b.Name, $_.Name)
          }
        }
      }
    }
}
$ffRoot = "$env:APPDATA\Mozilla\Firefox\Profiles"
if (Test-Path -LiteralPath $ffRoot) {
  Get-ChildItem -LiteralPath $ffRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $st = Join-Path $_.FullName 'storage\default'
    if ((Test-Path -LiteralPath $st) -and (-not (Test-IsReparsePoint $st))) {
      $ffHit = Get-ChildItem -LiteralPath $st -Directory -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -match 'claude\.ai|claude\.com|anthropic\.com' } | Select-Object -First 1
      if ($ffHit) {
        $browserHit = $true
        Write-Output ("BROWSER : Firefox | {0} | PossibleClaudeStorage=True (heuristic)" -f $_.Name)
      }
    }
  }
}
if (-not $browserHit) { Write-Output "BROWSER : no Claude LocalStorage heuristic matches" }

Write-Section "6. WSL DISTROS"
$wslInfo = Get-WslDistros -RunningOnly:$RunningWslOnly
if (-not $wslInfo.Available) {
  Write-Output "WSL     : not installed"
} elseif ($wslInfo.Status -ne 'OK') {
  Write-Output ("WSL     : UNKNOWN ({0})" -f $wslInfo.Error)
} elseif ($wslInfo.Distros.Count -eq 0) {
  $scopeNote = if ($RunningWslOnly) { 'running ' } else { '' }
  Write-Output ("WSL     : no {0}Linux user distros found" -f $scopeNote)
} else {
  $wslAuditScript = @'
for p in "$HOME/.claude" "$HOME/.claude.json" "$HOME/.claude.json.backup" "$HOME/.local/state/claude" "$HOME/.local/share/claude" "$HOME/.local/bin/claude" "$HOME/.config/claude" "$HOME/.cache/claude" "$HOME/.cache/claude-cli-nodejs"; do
  if [ -e "$p" ] || [ -L "$p" ]; then
    printf '%s\n' "$p"
  fi
done
for b in "$HOME"/.claude.json.backup*; do
  if [ "$b" != "$HOME/.claude.json.backup" ] && { [ -e "$b" ] || [ -L "$b" ]; }; then
    printf '%s\n' "$b"
  fi
done
'@
  $wslExePath = (Get-Command wsl.exe).Source
  foreach ($d in $wslInfo.Distros) {
    if ($d -match '["\r\n\t]') {
      Write-Output ("WSL({0}): UNKNOWN (invalid distro name characters)" -f $d)
      continue
    }
    $distroArg = if ($d -match '\s') { '"' + $d + '"' } else { $d }
    $res = Invoke-NativeCapture -FileName $wslExePath -Arguments ("-d {0} -- sh -s" -f $distroArg) -StdinLfText $wslAuditScript -StdoutEncoding ([System.Text.Encoding]::UTF8)
    if ($res.ExitCode -ne 0) {
      Write-Output ("WSL({0}): UNKNOWN (exit={1})" -f $d, $res.ExitCode)
      continue
    }
    $nonEmpty = @($res.StdOut -split "`r?`n" | Where-Object { $_ -and $_.Trim() })
    if ($nonEmpty.Count -gt 0) {
      foreach ($h in $nonEmpty) {
        Write-Output ("WSL({0}): {1}" -f $d, $h.Trim())
      }
    } else {
      Write-Output ("WSL({0}): clean" -f $d)
    }
  }
}

if ($IncludeNetwork) {
  Write-Section "7. ACTIVE PROXY CLIENT (PARENT PROCESS TRACE) & SYSTEM LOCALE"
  $tz = Get-TimeZone
  $loc = Get-WinSystemLocale
  Write-Output ("TIMEZONE: {0} ({1})" -f $tz.Id, $tz.DisplayName)
  Write-Output ("LOCALE  : {0}" -f $loc.Name)

  $winInet = Get-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings'
  Write-Output ("SYSPROXY: Enable={0} | Server={1}" -f $winInet.ProxyEnable, (Format-ProxyServerRedacted $winInet.ProxyServer))

  $proxyProcs = Get-CimInstance Win32_Process | Where-Object {
    $_.Name -match '^(mihomo|clash|sing-box|xray|v2ray|hysteria|tailscaled)'
  }
  if ($proxyProcs) {
    foreach ($pp in $proxyProcs) {
      $parent = Get-CimInstance Win32_Process -Filter ("ProcessId = {0}" -f $pp.ParentProcessId)
      $parentName = if ($parent) { $parent.Name } else { 'unknown' }
      $parentPath = if ($parent -and $parent.ExecutablePath) { $parent.ExecutablePath } else { 'unavailable' }
      Write-Output ("PROXY   : {0} (PID={1}) <- Parent: {2} (PID={3}, Path={4})" -f $pp.Name, $pp.ProcessId, $parentName, $pp.ParentProcessId, $parentPath)
    }
  } else {
    Write-Output "PROXY   : no common proxy core process running"
  }
}
