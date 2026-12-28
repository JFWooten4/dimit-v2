$ErrorActionPreference = "Stop"
Set-StrictMode -Version Latest

$root = Split-Path -Parent $PSScriptRoot
$folder = Join-Path $env:LOCALAPPDATA "Programs\Dimit"
$target = Join-Path $folder "Dimit.exe"

function Assert-Equal($actual, $expected, [string]$message) {
  if ($actual -ne $expected) {
    throw "${message}: expected '$expected', got '$actual'"
  }
}

Assert-Equal (Test-Path -LiteralPath $target -PathType Leaf) $true "Installed executable"
Assert-Equal (@(Get-Process Dimit -ErrorAction SilentlyContinue).Count) 0 "Installer did not launch Dimit"
foreach ($license in @("LICENSE", "LICENSE-base")) {
  $expected = (Get-FileHash -LiteralPath (Join-Path $root $license)).Hash
  $actual = (Get-FileHash -LiteralPath (Join-Path $folder $license)).Hash
  Assert-Equal $actual $expected "Installed $license"
}
$shortcut = Join-Path ([Environment]::GetFolderPath("Programs")) "Dimit.lnk"
Assert-Equal (Test-Path -LiteralPath $shortcut -PathType Leaf) $true "Start menu shortcut"
$link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
Assert-Equal $link.TargetPath $target "Shortcut target"
Assert-Equal $link.WorkingDirectory $folder "Shortcut working directory"

# Load the assembly without invoking its entry point or touching display hardware.
$assembly = [Reflection.Assembly]::LoadFrom($target)
$resources = @{
  Cities = "Dimit\Features\CityList.swift"
  Strings = "Dimit\Resources\Localizable.xcstrings"
  Twilight = "Windows\Twilight.png"
}
foreach ($name in $resources.Keys) {
  $stream = $assembly.GetManifestResourceStream($name)
  if ($null -eq $stream) { throw "Missing embedded resource $name" }
  $sha = [Security.Cryptography.SHA256]::Create()
  try {
    $actual = [BitConverter]::ToString($sha.ComputeHash($stream)).Replace("-", "")
    $expected = (Get-FileHash -LiteralPath (Join-Path $root $resources[$name])).Hash
    Assert-Equal $actual $expected "Embedded $name"
  } finally {
    $sha.Dispose()
    $stream.Dispose()
  }
}

# Exercise the shipped scheduling implementation with an isolated registry key.
$type = $assembly.GetType("Dimit.Schedule", $true)
$registryPath = "Software\Dimit-CI-" + [Guid]::NewGuid().ToString("N")
$key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($registryPath)
try {
  $constructor = $type.GetConstructor([type[]]@([Microsoft.Win32.RegistryKey]))
  $schedule = $constructor.Invoke([object[]]@($key))
  $method = $type.GetMethod("Target")

  function Assert-Target([int]$mode, [datetime]$time, [int]$kelvin, [int]$brightness) {
    $arguments = [object[]]@($mode, $time, [int]0, [int]0)
    Assert-Equal ($method.Invoke($schedule, $arguments)) $true "Schedule target available"
    Assert-Equal $arguments[2] $kelvin "Schedule warmth"
    Assert-Equal $arguments[3] $brightness "Schedule brightness"
  }

  $day = [datetime]::new(2026, 6, 15)
  Assert-Target 1 ($day.AddHours(8)) 4000 100
  Assert-Target 1 ($day.AddHours(19)) 2700 80
  Assert-Target 1 ($day.AddHours(23)) 0 40
  Assert-Target 2 ($day.AddHours(7)) 0 40
  Assert-Target 2 ($day.AddHours(13)) 6500 100
  Assert-Target 2 ($day.AddHours(23)) 0 40

  $type.GetField("Login").SetValue($schedule, $true)
  $type.GetField("Session").SetValue($schedule, $day)
  Assert-Target 2 ($day.AddHours(6)) 6500 100
  Assert-Target 2 ($day.AddHours(16)) 0 40
} finally {
  $key.Dispose()
  [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($registryPath)
}

Write-Host "Windows installer, embedded resources, and schedule checks passed."
