[CmdletBinding()]
param([switch]$NoLaunch)
$ErrorActionPreference = 'Stop'
$compiler = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$folder = Join-Path $env:LOCALAPPDATA 'Programs\Dimit'
$target = Join-Path $folder 'Dimit.exe'
$shortcut = Join-Path ([Environment]::GetFolderPath('Programs')) 'Dimit.lnk'
if (Get-Process Dimit -ErrorAction SilentlyContinue) {
    throw 'Quit Dimit from its tray menu before updating.'
}
New-Item -ItemType Directory -Path $folder -Force | Out-Null
$sources = Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.cs' -File
& $compiler /nologo /target:winexe /optimize+ "/out:$target" "/win32icon:$PSScriptRoot\Dimit.ico" "/resource:$PSScriptRoot\..\Dimit\Features\CityList.swift,Cities" /reference:System.Web.Extensions.dll /reference:System.Device.dll "/resource:$PSScriptRoot\..\Dimit\Resources\Localizable.xcstrings,Strings" "/resource:$PSScriptRoot\Twilight.png,Twilight" $sources.FullName
if ($LASTEXITCODE -ne 0) { throw 'Dimit compilation failed.' }
Copy-Item -LiteralPath "$PSScriptRoot\..\LICENSE", "$PSScriptRoot\..\LICENSE-base" -Destination $folder
$link = (New-Object -ComObject WScript.Shell).CreateShortcut($shortcut)
$link.TargetPath = $target
$link.WorkingDirectory = $folder
$link.Save()
if (!$NoLaunch) { Start-Process -FilePath $target }
