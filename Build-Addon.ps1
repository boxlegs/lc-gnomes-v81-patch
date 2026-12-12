[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $GameDirectory,
    [Parameter(Mandatory)] [string] $LethalLibDll,
    [string] $WebsiteUrl = 'https://github.com/boxlegs/lc-gnomes-v81-patch',
    [string] $OutputDirectory = (Join-Path $PSScriptRoot 'dist')
)

$ErrorActionPreference = 'Stop'
$version = '2.1.26'
$game = (Resolve-Path -LiteralPath $GameDirectory).Path
$managed = Join-Path $game 'Lethal Company_Data\Managed'
$core = Join-Path $game 'BepInEx\core'
$lethalLib = (Resolve-Path -LiteralPath $LethalLibDll).Path
$dotnet = Join-Path $env:ProgramFiles 'dotnet\dotnet.exe'
if ((& $dotnet --list-sdks | Select-Object -Last 1) -notmatch '^([^ ]+) \[(.+)\]$') {
    throw 'Install a .NET SDK to build Gnomes v81 Patch.'
}
$compiler = Join-Path $Matches[2] "$($Matches[1])\Roslyn\bincore\csc.dll"

New-Item -ItemType Directory -Path $OutputDirectory -Force | Out-Null
$output = (Resolve-Path -LiteralPath $OutputDirectory).Path
$stage = Join-Path $output ('stage-' + [guid]::NewGuid().ToString('N'))
$patchers = Join-Path $stage 'patchers\Gnomes_v81_Patch'
New-Item -ItemType Directory -Path $patchers | Out-Null

try {
    $framework = @('mscorlib', 'netstandard', 'System', 'System.Core') |
        ForEach-Object { "/reference:$(Join-Path $managed "$_.dll")" }
    $gameReferences = @('Assembly-CSharp', 'Unity.Netcode.Runtime', 'UnityEngine',
        'UnityEngine.CoreModule', 'UnityEngine.PhysicsModule', 'UnityEngine.AIModule',
        'UnityEngine.AudioModule') | ForEach-Object { "/reference:$(Join-Path $managed "$_.dll")" }
    $loaderReferences = @('BepInEx', 'Mono.Cecil', 'Mono.Cecil.Rocks', '0Harmony') |
        ForEach-Object { "/reference:$(Join-Path $core "$_.dll")" }

    & $dotnet $compiler /nologo /noconfig /nostdlib+ /optimize+ /target:library `
        "/out:$patchers\Gnomes.Behavior.dll" @framework @gameReferences "/reference:$lethalLib" `
        (Join-Path $PSScriptRoot 'GnomeBehavior.cs') (Join-Path $PSScriptRoot 'Addon/GnomeSupport.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Could not build the gnome behaviors.' }

    & $dotnet $compiler /nologo /noconfig /nostdlib+ /optimize+ /target:library `
        "/out:$patchers\GnomesV81Patch.dll" @framework @loaderReferences `
        (Join-Path $PSScriptRoot 'Addon/GnomesPatcher.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Could not build the Gnomes v81 preloader patcher.' }

    @{
        name = 'Gnomes_v81_Patch'
        version_number = $version
        description = 'Compatibility add-on for Sconeys Gnomes on Lethal Company v81. Restores the red teleporting gnome, blue flashbang gnome and gnome scrap.'
        website_url = $WebsiteUrl
        dependencies = @('BepInEx-BepInExPack-5.4.2100', 'Evaisa-LethalLib-1.2.0', 'Sconeys-Gnomes-2.1.21')
    } | ConvertTo-Json | Set-Content -Encoding utf8NoBOM (Join-Path $stage 'manifest.json')
    Copy-Item (Join-Path $PSScriptRoot 'Addon/README.md') (Join-Path $stage 'README.md')
    Copy-Item (Join-Path $PSScriptRoot 'Addon/icon.png') (Join-Path $stage 'icon.png')
    $archive = Join-Path $output "Gnomes_v81_Patch-$version.zip"
    Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $archive -Force
    Get-Item -LiteralPath $archive | Select-Object -ExpandProperty FullName
} finally {
    $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
    if ((Split-Path $resolvedStage) -eq $output -and (Split-Path $resolvedStage -Leaf) -match '^stage-[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $resolvedStage -Recurse -Force
    }
}
