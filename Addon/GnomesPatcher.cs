using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Reflection;
using System.Security.Cryptography;
using BepInEx.Bootstrap;
using BepInEx.Logging;
using HarmonyLib;
using Mono.Cecil;
using Mono.Cecil.Rocks;
using IL = Mono.Cecil.Cil;

public static class GnomesPatcher
{
    private const string OriginalHash = "14CBF75D0F0283B19DD9F32F683FB11F3A0D54EE384698F507851ECCEBFC8FEB";
    private const string PatchId = "boxlegs.gnomes.v81patch";
    private static string DirectoryPath => Path.GetDirectoryName(typeof(GnomesPatcher).Assembly.Location);
    public static IEnumerable<string> TargetDLLs => new[] { "UnityEngine.CoreModule.dll" };

    public static void Patch(AssemblyDefinition assembly)
    {
        // Install the chainloader hook at its entry point, once Unity has initialized.
        var entry = assembly.MainModule.GetType("UnityEngine.Application").Methods
            .Single(method => method.Name == ".cctor");
        var call = entry.Body.Instructions.SingleOrDefault(instruction =>
            instruction.Operand is MethodReference method &&
            method.FullName == "System.Void BepInEx.Bootstrap.Chainloader::Start()");
        if (call == null)
            return;
        call.Operand = assembly.MainModule.ImportReference(typeof(GnomesPatcher).GetMethod(nameof(Start)));
    }

    public static void Start()
    {
        var harmony = new Harmony(PatchId);
        var start = typeof(Chainloader).GetMethod(nameof(Chainloader.Start));
        try
        {
            harmony.Patch(start, transpiler: new HarmonyMethod(typeof(GnomesPatcher).GetMethod(nameof(Redirect))));
        }
        catch (Exception error)
        {
            Logger.CreateLogSource("Gnomes v81 Patch").LogError(error);
        }
        try
        {
            Chainloader.Start();
        }
        finally
        {
            harmony.Unpatch(start, HarmonyPatchType.Transpiler, PatchId);
        }
    }

    public static IEnumerable<CodeInstruction> Redirect(IEnumerable<CodeInstruction> instructions)
    {
        var load = typeof(Assembly).GetMethod(nameof(Assembly.LoadFile), new[] { typeof(string) });
        var patchedLoad = typeof(GnomesPatcher).GetMethod(nameof(LoadGnomes));
        foreach (var instruction in instructions)
        {
            if (instruction.Calls(load))
                instruction.operand = patchedLoad;
            yield return instruction;
        }
    }

    public static Assembly LoadGnomes(string path)
    {
        if (!string.Equals(Path.GetFileName(path), "Gnomes.dll", StringComparison.OrdinalIgnoreCase))
            return Assembly.LoadFile(path);

        var log = Logger.CreateLogSource("Gnomes v81 Patch");
        try
        {
            byte[] original = File.ReadAllBytes(path);
            using (var sha = SHA256.Create())
            {
                string hash = BitConverter.ToString(sha.ComputeHash(original)).Replace("-", "");
                if (hash != OriginalHash)
                {
                    log.LogWarning("Expected the unmodified Sconeys Gnomes 2.1.21 DLL. Loading without this patch.");
                    return Assembly.LoadFile(path);
                }
            }

            string helperPath = Path.Combine(DirectoryPath, "Gnomes.Behavior.dll");
            using (var input = new MemoryStream(original))
            using (var mod = ModuleDefinition.ReadModule(input))
            using (var support = ModuleDefinition.ReadModule(helperPath))
            using (var output = new MemoryStream())
            {
                Rewrite(mod, support);
                mod.Write(output);
                Assembly.LoadFile(helperPath);
                var patched = Assembly.Load(output.ToArray());
                log.LogInfo("Patched Sconeys Gnomes 2.1.21 in memory for v81.");
                return patched;
            }
        }
        catch (Exception error)
        {
            log.LogError("Could not apply the Gnomes v81 patch: " + error);
            return Assembly.LoadFile(path);
        }
    }

    private static void Rewrite(ModuleDefinition module, ModuleDefinition support)
    {
        var ai = support.GetType("GnomeBehavior");
        var helpers = support.GetType("GnomeSupport");
        var plugin = module.GetType("Gnomes.Plugin");
        var awake = Method(plugin, "Awake");
        awake.Body.SimplifyMacros();
        var blueAsset = awake.Body.Instructions.Single(instruction => Equals(instruction.Operand, "BlueGnomeAI"));
        var blueEnemy = (IL.VariableDefinition)blueAsset.Next.Next.Operand;
        var sink = awake.Body.Instructions.Single(instruction => Equals(instruction.Operand, "Plugin Gnomes is loaded!")).Previous;
        var il = awake.Body.GetILProcessor();
        il.InsertBefore(sink, il.Create(IL.OpCodes.Ldloc, blueEnemy));
        il.InsertBefore(sink, il.Create(IL.OpCodes.Ldarg_0));
        il.InsertBefore(sink, il.Create(IL.OpCodes.Ldfld, Field(plugin, "bluegnomespawnrate")));
        il.InsertBefore(sink, il.Create(IL.OpCodes.Call, module.ImportReference(Method(helpers, "RegisterBlue"))));
        awake.Body.OptimizeMacros();

        PatchScrap(module, helpers);
        PatchEnemy(module, ai, module.GetType("Gnomes.GnomeAI"), false);
        PatchEnemy(module, ai, module.GetType("Gnomes.FlashbangGnomeAI"), true);
    }

    private static void PatchScrap(ModuleDefinition module, TypeDefinition helpers)
    {
        var item = module.GetType("Gnomes.src.Items.GnomeItem");
        var grab = Method(item, "GrabItem");
        var baseGrab = (MethodReference)grab.Body.Instructions.Single(i =>
            i.Operand is MethodReference method && method.FullName == "System.Void GrabbableObject::GrabItem()").Operand;
        var il = Reset(grab);
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(IL.OpCodes.Call, baseGrab);
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(IL.OpCodes.Ldc_R4, 0f);
        il.Emit(IL.OpCodes.Stfld, Field(item, "teleporttimer"));
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(IL.OpCodes.Call, module.ImportReference(Method(helpers, "CanArmScrap")));
        il.Emit(IL.OpCodes.Stfld, Field(item, "teleporttimertriggered"));
        il.Emit(IL.OpCodes.Ret);

        il = Reset(Method(item, "RollChanceToTeleport"));
        il.Emit(IL.OpCodes.Ldarg_0);
        LoadField(il, Field(item, "gnomeTeleport"));
        il.Emit(IL.OpCodes.Call, module.ImportReference(Method(helpers, "RollScrap")));
        il.Emit(IL.OpCodes.Ret);

        foreach (var method in item.Methods.Where(method => method.Name == "InitializeRPCS_GnomeItem" ||
            method.Name.StartsWith("__rpc_handler_", StringComparison.Ordinal) ||
            method.CustomAttributes.Any(attribute => attribute.AttributeType.FullName == "Unity.Netcode.ServerRpcAttribute" ||
                attribute.AttributeType.FullName == "Unity.Netcode.ClientRpcAttribute")).ToArray())
            item.Methods.Remove(method);
    }

    private static void PatchEnemy(ModuleDefinition module, TypeDefinition ai, TypeDefinition enemy, bool blue)
    {
        var start = Method(enemy, "Start");
        var baseStart = start.Body.Instructions.Single(i => i.Operand is MethodReference method &&
            method.FullName == "System.Void EnemyAI::Start()");
        var il = start.Body.GetILProcessor();
        var load = il.Create(IL.OpCodes.Ldarg_0);
        il.InsertAfter(baseStart, load);
        il.InsertAfter(load, il.Create(IL.OpCodes.Call, module.ImportReference(Method(ai, "InitializeSpawnSide"))));

        var hitTimer = Field(enemy, "timeSinceHittingLocalPlayer");
        var sound = Field(enemy, "gnomeTeleport");
        var update = Method(enemy, "Update");
        var baseUpdate = (MethodReference)update.Body.Instructions.Single(i =>
            i.Operand is MethodReference method && method.FullName == "System.Void EnemyAI::Update()").Operand;
        il = Reset(update);
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(IL.OpCodes.Call, baseUpdate);
        il.Emit(IL.OpCodes.Ldarg_0);
        if (blue)
        {
            LoadField(il, Field(enemy, "chaseTime"), true);
            LoadField(il, Field(enemy, "teleportTimer"), true);
        }
        else
            LoadField(il, Field(enemy, "cornerDetection"));
        LoadField(il, hitTimer, true);
        if (!blue)
            LoadField(il, sound);
        il.Emit(IL.OpCodes.Call, module.ImportReference(Method(ai, blue ? "UpdateBlue" : "UpdateRed")));
        il.Emit(IL.OpCodes.Ret);

        var think = Method(enemy, "DoAIInterval");
        var baseThink = (MethodReference)think.Body.Instructions.Single(i =>
            i.Operand is MethodReference method && method.FullName == "System.Void EnemyAI::DoAIInterval()").Operand;
        il = Reset(think);
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(blue ? IL.OpCodes.Ldc_I4_1 : IL.OpCodes.Ldc_I4_0);
        if (blue)
            LoadField(il, Field(enemy, "chaseTime"));
        else
            il.Emit(IL.OpCodes.Ldc_R4, 0f);
        il.Emit(IL.OpCodes.Call, module.ImportReference(Method(ai, "Think")));
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(IL.OpCodes.Call, baseThink);
        il.Emit(IL.OpCodes.Ret);

        il = Reset(Method(enemy, "OnCollideWithPlayer"));
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(IL.OpCodes.Ldarg_1);
        il.Emit(blue ? IL.OpCodes.Ldc_I4_1 : IL.OpCodes.Ldc_I4_0);
        LoadField(il, sound);
        if (blue)
            LoadField(il, Field(enemy, "flashbangSound"));
        else
            il.Emit(IL.OpCodes.Ldnull);
        LoadField(il, hitTimer, true);
        il.Emit(IL.OpCodes.Call, module.ImportReference(Method(ai, "Collide")));
        il.Emit(IL.OpCodes.Ret);

        foreach (var method in enemy.Methods.Where(method => method.IsPrivate &&
            (method.Name == "GenerateTeleportLocation" || method.Name == "StunExplosion" ||
             method.Name == "FoundClosestPlayerInRange" || method.Name == "TargetClosestPlayerInAnyCase")).ToArray())
            enemy.Methods.Remove(method);
    }

    private static void LoadField(IL.ILProcessor il, FieldReference field, bool address = false)
    {
        il.Emit(IL.OpCodes.Ldarg_0);
        il.Emit(address ? IL.OpCodes.Ldflda : IL.OpCodes.Ldfld, field);
    }

    private static MethodDefinition Method(TypeDefinition type, string name) => type.Methods.Single(method => method.Name == name);
    private static FieldDefinition Field(TypeDefinition type, string name) => type.Fields.Single(field => field.Name == name);

    private static IL.ILProcessor Reset(MethodDefinition method)
    {
        method.Body = new IL.MethodBody(method);
        return method.Body.GetILProcessor();
    }
}
