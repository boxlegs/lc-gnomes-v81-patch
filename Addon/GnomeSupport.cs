using LethalLib.Modules;
using UnityEngine;

public static class GnomeSupport
{
    public static void RegisterBlue(EnemyType enemy, int weight)
    {
        NetworkPrefabs.RegisterNetworkPrefab(enemy.enemyPrefab);
        Utilities.FixMixerGroups(enemy.enemyPrefab);
        Enemies.RegisterEnemy(enemy, weight, Levels.LevelTypes.All, Enemies.SpawnType.Default, null, null);
    }

    public static bool CanArmScrap(GrabbableObject item)
    {
        var player = item.playerHeldBy;
        return item.IsOwner && player != null && player.IsOwner && player.isInsideFactory;
    }

    public static void RollScrap(GrabbableObject item, AudioClip sound)
    {
        if (!CanArmScrap(item) || new System.Random(StartOfRound.Instance.randomMapSeed).Next(100) <= 75)
            return;

        var player = item.playerHeldBy;
        if (sound != null && player.movementAudio != null)
            player.movementAudio.PlayOneShot(sound);
        player.DropAllHeldItemsAndSyncNonexact();
    }
}
