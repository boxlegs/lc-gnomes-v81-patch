[CmdletBinding()]
param(
    [Parameter(Mandatory)] [string] $OriginalZip,
    [Parameter(Mandatory)] [string] $GameDirectory,
    [Parameter(Mandatory)] [string] $LethalLibDll,
    [string] $OutputZip = (Join-Path $PSScriptRoot 'Gnomes-v81-2.1.26.zip')
)

$ErrorActionPreference = 'Stop'
$version = '2.1.26'
$originalHash = '246BEE22098235BBDB93B61320D42D889507054D62BD344C6EFB5E2A405974BC'
if ((Get-FileHash -LiteralPath $OriginalZip).Hash -ne $originalHash) {
    throw 'Use the original Sconeys-Gnomes 2.1.21 Thunderstore ZIP.'
}

$game = (Resolve-Path -LiteralPath $GameDirectory).Path
$managed = Join-Path $game 'Lethal Company_Data\Managed'
$core = Join-Path $game 'BepInEx\core'
Add-Type -Path (Join-Path $core 'Mono.Cecil.dll')
Add-Type -Path (Join-Path $core 'Mono.Cecil.Rocks.dll')

$stage = Join-Path ([IO.Path]::GetTempPath()) ('gnomes-build-' + [guid]::NewGuid().ToString('N'))
$package = Join-Path $stage 'package'
$plugins = Join-Path $package 'plugins\Gnomes'
New-Item -ItemType Directory -Path $plugins | Out-Null

$resolver = [Mono.Cecil.DefaultAssemblyResolver]::new()
foreach ($directory in $managed, $core, (Split-Path (Resolve-Path -LiteralPath $LethalLibDll).Path)) {
    $resolver.AddSearchDirectory($directory)
}
$reader = [Mono.Cecil.ReaderParameters]::new()
$reader.AssemblyResolver = $resolver
$mod = $null

try {
    $original = Join-Path $stage 'original'
    Expand-Archive -LiteralPath $OriginalZip -DestinationPath $original
    $mod = [Mono.Cecil.ModuleDefinition]::ReadModule((Join-Path $original 'Gnomes.dll'), $reader)
    $gameApi = $resolver.Resolve([Mono.Cecil.AssemblyNameReference]::new('Assembly-CSharp', [version]'0.0.0.0')).MainModule
    $player = $gameApi.GetType('GameNetcodeStuff.PlayerControllerB')
    $enemy = $gameApi.GetType('EnemyAI')
    $item = $mod.GetType('Gnomes.src.Items.GnomeItem')
    $plugin = $mod.GetType('Gnomes.Plugin')
    $op = [Mono.Cecil.Cil.OpCodes]

    function Find-Method($type, [string] $name, [int] $parameters) {
        $methods = @($type.Methods.Where({ $_.Name -eq $name -and $_.Parameters.Count -eq $parameters }))
        if ($methods.Count -ne 1) {
            throw "Expected one method named $name with $parameters parameters in $($type.FullName)."
        }
        return $methods[0]
    }

    # Bind to the v81 overloads using their declared optional defaults.
    $changedCalls = @{
        'System.Boolean EnemyAI::PlayerIsTargetable(GameNetcodeStuff.PlayerControllerB,System.Boolean,System.Boolean)' =
            Find-Method $enemy 'PlayerIsTargetable' 4
        'System.Boolean EnemyAI::TargetClosestPlayer(System.Single,System.Boolean,System.Single)' =
            Find-Method $enemy 'TargetClosestPlayer' 6
        'System.Boolean GameNetcodeStuff.PlayerControllerB::HasLineOfSightToPosition(UnityEngine.Vector3,System.Single,System.Int32,System.Single)' =
            Find-Method $player 'HasLineOfSightToPosition' 5
    }
    $count = 0
    foreach ($type in $mod.Types) {
        foreach ($method in $type.Methods.Where({ $_.HasBody })) {
            $il = $method.Body.GetILProcessor()
            foreach ($call in @($method.Body.Instructions)) {
                if ($call.Operand -isnot [Mono.Cecil.MethodReference] -or !$changedCalls.ContainsKey($call.Operand.FullName)) {
                    continue
                }
                $replacement = $changedCalls[$call.Operand.FullName]
                $added = @($replacement.Parameters | Select-Object -Skip $call.Operand.Parameters.Count)
                $constants = foreach ($parameter in $added) {
                    if (!$parameter.HasConstant -or $parameter.Constant -isnot [bool] -and $parameter.Constant -isnot [int]) {
                        throw "Unexpected optional parameter $parameter on $replacement."
                    }
                    $il.Create($op::Ldc_I4, [int]$parameter.Constant)
                }

                # Keep the original instruction as the entry point even when it is a branch target.
                $newCall = $il.Create($call.OpCode, $mod.ImportReference($replacement))
                $call.OpCode = $constants[0].OpCode
                $call.Operand = $constants[0].Operand
                $cursor = $call
                foreach ($constant in ($constants | Select-Object -Skip 1)) {
                    $il.InsertAfter($cursor, $constant)
                    $cursor = $constant
                }
                $il.InsertAfter($cursor, $newCall)
                $count++
            }
            # Some original branches exceed the short form's range after adding arguments.
            [Mono.Cecil.Rocks.MethodBodyRocks]::SimplifyMacros($method.Body)
        }
    }
    if ($count -ne 18) { throw "Expected 18 changed AI call sites, found $count." }

    $grabbable = $item.BaseType.Resolve()
    $owner = $mod.ImportReference((Find-Method $grabbable.BaseType.Resolve() 'get_IsOwner' 0))
    $playerHeldBy = $mod.ImportReference($grabbable.Fields.Where({ $_.Name -eq 'playerHeldBy' })[0])
    $insideFactory = $mod.ImportReference($player.Fields.Where({ $_.Name -eq 'isInsideFactory' })[0])
    $movementAudio = $mod.ImportReference($player.Fields.Where({ $_.Name -eq 'movementAudio' })[0])
    $triggered = $item.Fields.Where({ $_.Name -eq 'teleporttimertriggered' })[0]
    $timer = $item.Fields.Where({ $_.Name -eq 'teleporttimer' })[0]
    $sound = $item.Fields.Where({ $_.Name -eq 'gnomeTeleport' })[0]
    $references = @{}
    foreach ($reference in $mod.GetMemberReferences()) { $references[$reference.FullName] = $reference }
    $isNull = $references['System.Boolean UnityEngine.Object::op_Equality(UnityEngine.Object,UnityEngine.Object)']
    if (!$isNull) {
        $unityObject = $grabbable.BaseType.Resolve().BaseType.Resolve()
        while ($unityObject.FullName -ne 'UnityEngine.Object') { $unityObject = $unityObject.BaseType.Resolve() }
        $isNull = $mod.ImportReference((Find-Method $unityObject 'op_Equality' 2))
    }
    $round = $gameApi.GetType('StartOfRound')
    $getRound = $mod.ImportReference((Find-Method $round 'get_Instance' 0))
    $seed = $mod.ImportReference($round.Fields.Where({ $_.Name -eq 'randomMapSeed' })[0])
    $random = $references['System.Void System.Random::.ctor(System.Int32)']
    $next = $references['System.Int32 System.Random::Next(System.Int32,System.Int32)']
    $playSound = $references['System.Void UnityEngine.AudioSource::PlayOneShot(UnityEngine.AudioClip)']
    $drop = $mod.ImportReference((Find-Method $player 'DropAllHeldItemsAndSyncNonexact' 0))

    $holder = [Mono.Cecil.MethodDefinition]::new(
        'GetLocalHolderInFactory', [Mono.Cecil.MethodAttributes]::Private, $mod.ImportReference($player))
    $item.Methods.Add($holder)
    $holder.Body.InitLocals = $true
    $holder.Body.Variables.Add([Mono.Cecil.Cil.VariableDefinition]::new($holder.ReturnType))
    $il = $holder.Body.GetILProcessor()
    $noHolder = $il.Create($op::Ldnull)
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Call, $owner)
    $il.Emit($op::Brfalse, $noHolder)
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Ldfld, $playerHeldBy)
    $il.Emit($op::Stloc_0)
    $il.Emit($op::Ldloc_0)
    $il.Emit($op::Ldnull)
    $il.Emit($op::Call, $isNull)
    $il.Emit($op::Brtrue, $noHolder)
    $il.Emit($op::Ldloc_0)
    $il.Emit($op::Callvirt, $owner)
    $il.Emit($op::Brfalse, $noHolder)
    $il.Emit($op::Ldloc_0)
    $il.Emit($op::Ldfld, $insideFactory)
    $il.Emit($op::Brfalse, $noHolder)
    $il.Emit($op::Ldloc_0)
    $il.Emit($op::Ret)
    $il.Append($noHolder)
    $il.Emit($op::Ret)

    function Reset-Body($method) {
        $method.Body = [Mono.Cecil.Cil.MethodBody]::new($method)
        return $method.Body.GetILProcessor()
    }

    $il = Reset-Body (Find-Method $item 'GrabItem' 0)
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Call, $mod.ImportReference((Find-Method $grabbable 'GrabItem' 0)))
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Ldc_R4, [single]0)
    $il.Emit($op::Stfld, $timer)
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Call, $holder)
    $il.Emit($op::Ldnull)
    $il.Emit($op::Cgt_Un)
    $il.Emit($op::Stfld, $triggered)
    $il.Emit($op::Ret)

    # The original roll already uses the shared map seed. The local holder can make
    # the same roll directly and use v81's built-in inventory sync.
    $roll = Find-Method $item 'RollChanceToTeleport' 0
    $il = Reset-Body $roll
    $roll.Body.InitLocals = $true
    $roll.Body.Variables.Add([Mono.Cecil.Cil.VariableDefinition]::new($holder.ReturnType))
    $done = $il.Create($op::Ret)
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Call, $holder)
    $il.Emit($op::Stloc_0)
    $il.Emit($op::Ldloc_0)
    $il.Emit($op::Brfalse, $done)
    $il.Emit($op::Call, $getRound)
    $il.Emit($op::Ldfld, $seed)
    $il.Emit($op::Newobj, $random)
    $il.Emit($op::Ldc_I4_0)
    $il.Emit($op::Ldc_I4, 100)
    $il.Emit($op::Callvirt, $next)
    $il.Emit($op::Ldc_I4, 75)
    $il.Emit($op::Ble, $done)
    $il.Emit($op::Ldloc_0)
    $il.Emit($op::Ldfld, $movementAudio)
    $il.Emit($op::Ldarg_0)
    $il.Emit($op::Ldfld, $sound)
    $il.Emit($op::Callvirt, $playSound)
    $il.Emit($op::Ldloc_0)
    $il.Emit($op::Callvirt, $drop)
    $il.Append($done)

    # These private RPCs only implemented the old holder lookup and map-seeded roll.
    # The private teleport RPC chain had no caller in 2.1.21.
    $obsolete = @($item.Methods.Where({ $_.Name -match '^(InitializeRPCS_GnomeItem|__rpc_handler_\d+|(UpdatePlayerHeldBy|TeleportPlayer|RandomNumber)(Server|Client)Rpc)$' }))
    if ($obsolete.Count -ne 13) { throw 'Unexpected Gnome Item RPC layout.' }
    foreach ($method in $obsolete) { [void] $item.Methods.Remove($method) }
    foreach ($field in @($item.Fields.Where({ $_.Name -in 'playerID', 'localPlayer', 'randomchance' }))) {
        [void] $item.Fields.Remove($field)
    }

    # Match the red gnome's prefab and enemy registration for the blue asset
    # that the original Awake already loads.
    $awake = Find-Method $plugin 'Awake' 0
    $blueAsset = $awake.Body.Instructions.Where({ $_.OpCode -eq $op::Ldstr -and $_.Operand -eq 'BlueGnomeAI' })[0]
    $blueEnemy = $blueAsset.Next.Next.Operand
    $blueWeight = $plugin.Fields.Where({ $_.Name -eq 'bluegnomespawnrate' })[0]
    $registerPrefab = $references['System.Void LethalLib.Modules.NetworkPrefabs::RegisterNetworkPrefab(UnityEngine.GameObject)']
    $fixMixerGroups = $references['System.Void LethalLib.Modules.Utilities::FixMixerGroups(UnityEngine.GameObject)']
    $registerEnemy = $references['System.Void LethalLib.Modules.Enemies::RegisterEnemy(EnemyType,System.Int32,LethalLib.Modules.Levels/LevelTypes,LethalLib.Modules.Enemies/SpawnType,TerminalNode,TerminalKeyword)']
    $enemyPrefab = $references['UnityEngine.GameObject EnemyType::enemyPrefab']
    $loadedMessage = $awake.Body.Instructions.Where({ $_.OpCode -eq $op::Ldstr -and $_.Operand -eq 'Plugin Gnomes is loaded!' })[0]
    $insertBefore = $loadedMessage.Previous
    $il = $awake.Body.GetILProcessor()
    $registration = @(
        $il.Create($op::Ldloc, $blueEnemy)
        $il.Create($op::Ldfld, $enemyPrefab)
        $il.Create($op::Call, $registerPrefab)
        $il.Create($op::Ldloc, $blueEnemy)
        $il.Create($op::Ldfld, $enemyPrefab)
        $il.Create($op::Call, $fixMixerGroups)
        $il.Create($op::Ldloc, $blueEnemy)
        $il.Create($op::Ldarg_0)
        $il.Create($op::Ldfld, $blueWeight)
        $il.Create($op::Ldc_I4_M1)
        $il.Create($op::Ldc_I4_0)
        $il.Create($op::Ldnull)
        $il.Create($op::Ldnull)
        $il.Create($op::Call, $registerEnemy)
    )
    foreach ($instruction in $registration) { $il.InsertBefore($insertBefore, $instruction) }

    # Keep the original prefab script types and forward their Unity callbacks to the v81 AI.
    $dotnet = Join-Path $env:ProgramFiles 'dotnet\dotnet.exe'
    $sdk = (& $dotnet --list-sdks | Select-Object -Last 1) -match '^([^ ]+) \[(.+)\]$'
    if (!$sdk) { throw 'A .NET SDK is required to build GnomeBehavior.cs.' }
    $compiler = Join-Path $Matches[2] "$($Matches[1])\Roslyn\bincore\csc.dll"
    $aiDll = Join-Path $plugins 'Gnomes.Behavior.dll'
    $compilerRefs = @('mscorlib', 'netstandard', 'System', 'Assembly-CSharp', 'Unity.Netcode.Runtime',
        'UnityEngine', 'UnityEngine.CoreModule', 'UnityEngine.PhysicsModule', 'UnityEngine.AIModule',
        'UnityEngine.AudioModule') | ForEach-Object { "/reference:$(Join-Path $managed "$_.dll")" }
    & $dotnet $compiler /nologo /noconfig /nostdlib+ /optimize+ /target:library "/out:$aiDll" @compilerRefs (Join-Path $PSScriptRoot 'GnomeBehavior.cs')
    if ($LASTEXITCODE -ne 0) { throw 'Could not compile GnomeBehavior.cs.' }
    $resolver.AddSearchDirectory($plugins)
    $ai = $resolver.Resolve([Mono.Cecil.AssemblyNameReference]::new('Gnomes.Behavior', [version]'0.0.0.0')).MainModule.GetType('GnomeBehavior')
    $think = $mod.ImportReference((Find-Method $ai 'Think' 3))
    $collide = $mod.ImportReference((Find-Method $ai 'Collide' 6))
    $initializeSpawn = $mod.ImportReference((Find-Method $ai 'InitializeSpawnSide' 1))
    $baseUpdate = $mod.ImportReference((Find-Method $enemy 'Update' 0))
    $baseThink = $mod.ImportReference((Find-Method $enemy 'DoAIInterval' 0))
    foreach ($typeName in 'Gnomes.GnomeAI', 'Gnomes.FlashbangGnomeAI') {
        $type = $mod.GetType($typeName)
        $blue = $type.Name -eq 'FlashbangGnomeAI'
        $blueFlag = if ($blue) { $op::Ldc_I4_1 } else { $op::Ldc_I4_0 }
        $hitTimer = $type.Fields.Where({ $_.Name -eq 'timeSinceHittingLocalPlayer' })[0]
        $teleportSound = $type.Fields.Where({ $_.Name -eq 'gnomeTeleport' })[0]

        $start = Find-Method $type 'Start' 0
        $baseStart = $start.Body.Instructions.Where({ $_.Operand -is [Mono.Cecil.MethodReference] -and $_.Operand.FullName -eq 'System.Void EnemyAI::Start()' })[0]
        $il = $start.Body.GetILProcessor()
        $il.InsertBefore($baseStart.Next, $il.Create($op::Ldarg_0))
        $il.InsertAfter($baseStart.Next, $il.Create($op::Call, $initializeSpawn))

        $il = Reset-Body (Find-Method $type 'Update' 0)
        $il.Emit($op::Ldarg_0)
        $il.Emit($op::Call, $baseUpdate)
        $il.Emit($op::Ldarg_0)
        $il.Emit($op::Ldarg_0)
        if ($blue) {
            $sightTimer = $type.Fields.Where({ $_.Name -eq 'chaseTime' })[0]
            $idleTimer = $type.Fields.Where({ $_.Name -eq 'teleportTimer' })[0]
            $il.Emit($op::Ldflda, $sightTimer)
            $il.Emit($op::Ldarg_0)
            $il.Emit($op::Ldflda, $idleTimer)
            $update = $mod.ImportReference((Find-Method $ai 'UpdateBlue' 4))
        } else {
            $corner = $type.Fields.Where({ $_.Name -eq 'cornerDetection' })[0]
            $il.Emit($op::Ldfld, $corner)
            $update = $mod.ImportReference((Find-Method $ai 'UpdateRed' 4))
        }
        $il.Emit($op::Ldarg_0)
        $il.Emit($op::Ldflda, $hitTimer)
        if (!$blue) {
            $il.Emit($op::Ldarg_0)
            $il.Emit($op::Ldfld, $teleportSound)
        }
        $il.Emit($op::Call, $update)
        $il.Emit($op::Ret)

        $il = Reset-Body (Find-Method $type 'DoAIInterval' 0)
        $il.Emit($op::Ldarg_0)
        $il.Emit($blueFlag)
        if ($blue) {
            $il.Emit($op::Ldarg_0)
            $il.Emit($op::Ldfld, $sightTimer)
        } else {
            $il.Emit($op::Ldc_R4, [single]0)
        }
        $il.Emit($op::Call, $think)
        $il.Emit($op::Ldarg_0)
        $il.Emit($op::Call, $baseThink)
        $il.Emit($op::Ret)

        $il = Reset-Body (Find-Method $type 'OnCollideWithPlayer' 1)
        $il.Emit($op::Ldarg_0)
        $il.Emit($op::Ldarg_1)
        $il.Emit($blueFlag)
        $il.Emit($op::Ldarg_0)
        $il.Emit($op::Ldfld, $teleportSound)
        if ($blue) {
            $il.Emit($op::Ldarg_0)
            $il.Emit($op::Ldfld, $type.Fields.Where({ $_.Name -eq 'flashbangSound' })[0])
        } else {
            $il.Emit($op::Ldnull)
        }
        $il.Emit($op::Ldarg_0)
        $il.Emit($op::Ldflda, $hitTimer)
        $il.Emit($op::Call, $collide)
        $il.Emit($op::Ret)

        # Unused private routines contained the old unbounded teleport and stun loops.
        foreach ($method in @($type.Methods.Where({ $_.IsPrivate -and $_.Name -in 'GenerateTeleportLocation', 'StunExplosion' }))) {
            [void] $type.Methods.Remove($method)
        }
    }

    foreach ($type in $mod.Types) {
        foreach ($method in $type.Methods.Where({ $_.HasBody })) {
            [Mono.Cecil.Rocks.MethodBodyRocks]::OptimizeMacros($method.Body)
        }
    }

    $metadata = $plugin.CustomAttributes.Where({ $_.AttributeType.FullName -eq 'BepInEx.BepInPlugin' })[0]
    $metadata.ConstructorArguments[2] = [Mono.Cecil.CustomAttributeArgument]::new($mod.TypeSystem.String, $version)
    $patchedDll = Join-Path $plugins 'Gnomes.dll'
    $mod.Write($patchedDll)
    $mod.Dispose()
    $mod = $null

    $check = [Mono.Cecil.ModuleDefinition]::ReadModule($patchedDll, $reader)
    try {
        foreach ($reference in $check.GetMemberReferences()) {
            if ($reference.DeclaringType.Scope.Name -match '^(System|mscorlib|netstandard)') { continue }
            if (!$reference.Resolve()) { throw "Unresolved member in patched DLL: $reference" }
        }
    } finally {
        $check.Dispose()
    }

    Copy-Item (Join-Path $original 'gnomes-dev') $plugins
    Copy-Item (Join-Path $original 'icon.png') $package
    $manifest = Get-Content (Join-Path $original 'manifest.json') -Raw | ConvertFrom-Json
    $manifest.version_number = $version
    $manifest.description = 'Unofficial Lethal Company v81 update for Sconeys Gnomes. Includes the red and blue gnomes and gnome scrap.'
    $manifest.dependencies = @('BepInEx-BepInExPack-5.4.2100', 'Evaisa-LethalLib-1.2.0')
    $manifest | ConvertTo-Json | Set-Content -Encoding utf8NoBOM (Join-Path $package 'manifest.json')
    Copy-Item (Join-Path $PSScriptRoot 'README.md') $package
    Compress-Archive -Path (Join-Path $package '*') -DestinationPath $OutputZip -Force
    Write-Output (Get-Item -LiteralPath $OutputZip).FullName
} finally {
    if ($mod) { $mod.Dispose() }
    $resolver.Dispose()
    $tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\', '/')
    $resolvedStage = (Resolve-Path -LiteralPath $stage).Path
    if ((Split-Path $resolvedStage) -eq $tempRoot -and (Split-Path $resolvedStage -Leaf) -match '^gnomes-build-[0-9a-f]{32}$') {
        Remove-Item -LiteralPath $resolvedStage -Recurse -Force
    }
}
