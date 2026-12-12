# Gnomes v81 Patch

This unofficial compatibility update patches [Sconeys’ Gnomes 2.1.21](https://thunderstore.io/c/lethal-company/p/Sconeys/Gnomes/) for Steam build 22825947. It includes the red teleporting gnome, the blue flashbang gnome and gnome scrap. Set `BlueGnomeSpawnRate` in `BepInEx/config/sconeys.Gnomes.cfg` to adjust the blue gnome’s spawn weight.

Sconeys created the original mod and assets. This repository contains the compatibility code and build script. The build uses an original 2.1.21 package you download separately.

## Dependency-based add-on

Build the Thunderstore package with `Build-Addon.ps1` in PowerShell 7 using a .NET SDK, a v81 game directory with BepInEx installed, and LethalLib 1.2.0. Install the resulting `dist/Gnomes_v81_Patch-2.1.26.zip` alongside the original Sconeys Gnomes 2.1.21. The add-on applies the changes in memory and uses the assets supplied by the original dependency.

```powershell
./Build-Addon.ps1 -GameDirectory 'D:\Games\steamapps\common\Lethal Company' `
  -LethalLibDll ./LethalLib.dll
```

## Standalone local build

Disable any older Gnomes package in your mod profile. Import `Gnomes-v81-2.1.26.zip` as a local mod, and check that your profile includes BepInExPack and LethalLib 1.2.0. Everyone in the lobby should use the same patched package.

For manual installation, remove the old Gnomes plugin and copy the zip’s `plugins/Gnomes` folder into `BepInEx/plugins`. Keep both DLLs and `gnomes-dev` together. Install LethalLib 1.2.0 and its listed dependencies.

## Rebuild

Run the script in PowerShell 7 with a .NET SDK, the [original 2.1.21 ZIP](https://thunderstore.io/package/download/Sconeys/Gnomes/2.1.21/), a v81 game directory with BepInEx installed, and the DLL from [LethalLib 1.2.0](https://thunderstore.io/c/lethal-company/p/Evaisa/LethalLib/v/1.2.0/).

```powershell
./Patch-Gnomes.ps1 -OriginalZip ./Sconeys-Gnomes-2.1.21.zip `
  -GameDirectory 'D:\Games\steamapps\common\Lethal Company' `
  -LethalLibDll ./LethalLib.dll
```
