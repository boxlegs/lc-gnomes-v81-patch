using GameNetcodeStuff;
using UnityEngine;
using UnityEngine.AI;

// The original enemy types stay in Gnomes.dll so the Unity bundle retains its script references.
public static class GnomeBehavior
{
    private const float BluePursuitTime = 6f;

    public static void InitializeSpawnSide(EnemyAI enemy)
    {
        var round = RoundManager.Instance;
        if (round.insideAINodes == null || round.insideAINodes.Length == 0
            || round.outsideAINodesUnordered == null || round.outsideAINodesUnordered.Length == 0)
            return;

        Vector3 position = enemy.transform.position;
        bool outside = ClosestNodeDistance(round.outsideAINodesUnordered, position)
            < ClosestNodeDistance(round.insideAINodes, position);
        if (enemy.isOutside != outside)
            enemy.SetEnemyOutside(outside);
    }

    public static void UpdateRed(EnemyAI enemy, Transform corner, ref float hitTimer, AudioClip teleportSound)
    {
        hitTimer += Time.deltaTime;
        if (enemy.currentBehaviourStateIndex == 1 && hitTimer >= 1f)
        {
            var local = GameNetworkManager.Instance.localPlayerController;
            if (local != null && local.thisController != null && WithinRedReach(enemy, local))
                Collide(enemy, local.thisController, false, teleportSound, null, ref hitTimer);
        }

        if (!enemy.IsOwner || !enemy.ventAnimationFinished || enemy.isEnemyDead)
            return;

        enemy.agent.speed = enemy.stunNormalizedTimer > 0f || IsObserved(enemy, corner) ? 0f : 6f;
    }

    public static void UpdateBlue(EnemyAI enemy, ref float sightTimer, ref float idleTimer, ref float hitTimer)
    {
        hitTimer += Time.deltaTime;
        if (!enemy.IsOwner || !enemy.ventAnimationFinished || enemy.isEnemyDead)
            return;

        if (IsObserved(enemy, null))
        {
            sightTimer = 0f;
        }
        else
        {
            sightTimer += Time.deltaTime;
        }

        bool chasing = enemy.currentBehaviourStateIndex == 1;
        enemy.agent.speed = enemy.stunNormalizedTimer > 0f ? 0f : chasing ? 8f : 2f;
        if (chasing)
        {
            idleTimer = 0f;
        }
        else if ((idleTimer += Time.deltaTime) >= 45f)
        {
            idleTimer = 0f;
            Relocate(enemy, enemy.GetClosestPlayer(), 40f);
        }
    }

    public static void Think(EnemyAI enemy, bool blue, float sightTimer)
    {
        if (!enemy.IsOwner || enemy.isEnemyDead || enemy.inSpecialAnimation || !enemy.agent.enabled)
            return;

        if (!enemy.agent.isOnNavMesh)
        {
            if (!NavMesh.SamplePosition(enemy.transform.position, out NavMeshHit floor, 3f, Filter(enemy))
                || !enemy.agent.Warp(floor.position))
                return;
            enemy.SyncPositionToClients();
        }

        bool pursuing = enemy.currentBehaviourStateIndex == 1;
        bool canPursue = !blue || (pursuing ? sightTimer < BluePursuitTime : IsObserved(enemy, null));

        if (canPursue && enemy.TargetClosestPlayer(1.5f, false, 70f)
            && (blue || pursuing || enemy.mostOptimalDistance < 30f))
        {
            bool needsDestination = !enemy.movingTowardsTargetPlayer || !enemy.moveTowardsDestination;
            if (enemy.currentSearch != null && enemy.currentSearch.inProgress)
                enemy.StopSearch(enemy.currentSearch);
            if (!pursuing)
                enemy.SwitchToBehaviourState(1);

            // Base EnemyAI updates the chase position, but ignores it unless movement is enabled.
            enemy.moveTowardsDestination = true;
            enemy.SetMovingTowardsTargetPlayer(enemy.targetPlayer);
            if (needsDestination)
                enemy.NavigateTowardsTargetPlayer();
            ulong targetClient = enemy.targetPlayer.actualClientId;
            if (enemy.OwnerClientId != targetClient)
                enemy.ChangeEnemyOwnerServerRpc(targetClient);
            return;
        }

        enemy.movingTowardsTargetPlayer = false;
        if (pursuing)
            enemy.SwitchToBehaviourState(0);
        if ((enemy.currentSearch == null || !enemy.currentSearch.inProgress)
            && enemy.allAINodes != null && enemy.allAINodes.Length != 0)
            enemy.StartSearch(enemy.transform.position);
    }

    public static void Collide(EnemyAI enemy, Collider other, bool blue, AudioClip teleportSound,
        AudioClip flashSound, ref float hitTimer)
    {
        if (hitTimer < 1f)
            return;
        var victim = enemy.MeetsStandardPlayerCollisionConditions(other);
        if (victim == null)
            return;

        hitTimer = 0f;
        Vector3 destination = default;
        if (!blue && !TryPickTeleport(victim.transform.position, out destination))
        {
            Debug.LogWarning("[Gnomes] Red gnome contact had no valid indoor teleport destination.");
            return;
        }

        var source = enemy.GetComponentInChildren<AudioSource>();
        if (source != null && teleportSound != null)
            source.PlayOneShot(teleportSound);

        if (blue)
        {
            FlashNearby(enemy, victim);
            if (victim.movementAudio != null && flashSound != null)
                victim.movementAudio.PlayOneShot(flashSound);
        }
        else
        {
            if (victim.movementAudio != null && teleportSound != null)
                victim.movementAudio.PlayOneShot(teleportSound);
            victim.isInElevator = false;
            victim.isInHangarShipRoom = false;
            victim.isInsideFactory = true;
            victim.TeleportPlayer(destination);
        }

        Relocate(enemy, victim, blue ? 40f : 60f);
    }

    private static bool WithinRedReach(EnemyAI enemy, PlayerControllerB player)
    {
        Vector3 origin = enemy.transform.position + Vector3.up * 0.4f;
        Vector3 target = player.thisController.transform.TransformPoint(player.thisController.center);
        if ((target - origin).sqrMagnitude > 1.25f * 1.25f)
            return false;

        // The agent can arrive within reach without overlapping the old prefab trigger.
        return !Physics.Linecast(origin, target, StartOfRound.Instance.collidersAndRoomMaskAndDefault,
            QueryTriggerInteraction.Ignore);
    }

    private static bool TryPickTeleport(Vector3 playerPosition, out Vector3 destination)
    {
        var nodes = RoundManager.Instance.insideAINodes;
        if (nodes == null || nodes.Length == 0)
            nodes = GameObject.FindGameObjectsWithTag("AINode");
        destination = default;
        if (nodes.Length == 0)
            return false;

        // Player teleport uses the indoor walkable mesh, independent of the gnome's enemy area mask.
        const float nearbyDistance = 3f;
        const float preferredDistance = 12f;
        int start = Random.Range(0, nodes.Length);
        float bestDistance = nearbyDistance * nearbyDistance;
        for (int offset = 0; offset < nodes.Length; offset++)
        {
            var node = nodes[(start + offset) % nodes.Length];
            if (node == null || !NavMesh.SamplePosition(node.transform.position, out NavMeshHit hit, 6f, NavMesh.AllAreas))
                continue;
            float distance = (hit.position - playerPosition).sqrMagnitude;
            if (distance <= bestDistance)
                continue;
            destination = hit.position;
            bestDistance = distance;
            if (distance >= preferredDistance * preferredDistance)
                break;
        }

        return bestDistance > nearbyDistance * nearbyDistance;
    }

    private static void FlashNearby(EnemyAI gnome, PlayerControllerB victim)
    {
        // A gnome has no grenade instance for mods that patch the game's grenade method.
        Vector3 origin = gnome.transform.position;
        Vector3 rayOrigin = origin + Vector3.up * 0.5f;
        float distance = Vector3.Distance(victim.transform.position, origin);
        float severity = 7f / Mathf.Max(distance, 0.01f);
        if (Physics.Linecast(rayOrigin, victim.gameplayCamera.transform.position,
            StartOfRound.Instance.collidersAndRoomMaskAndDefault, QueryTriggerInteraction.Ignore))
            severity /= 13f;
        else if (distance < 2f)
            severity = 1f;
        else if (!victim.HasLineOfSightToPosition(origin, 60f, 15, 2f))
            severity /= 3f;

        severity = Mathf.Clamp01(severity);
        HUDManager.Instance.flashFilter = severity;
        SoundManager.Instance.earsRingingTimer = severity;
        foreach (var collider in Physics.OverlapSphere(origin, 12f, 1 << 19))
        {
            var other = collider.GetComponent<EnemyAICollisionDetect>()?.mainScript;
            if (other == null || other == gnome)
                continue;
            Vector3 otherPosition = other.transform.position + Vector3.up * 0.5f;
            if (other.CheckLineOfSightForPosition(rayOrigin, 120f, 23, 7f)
                || (Vector3.Distance(origin, otherPosition) < 11f && !Physics.Linecast(rayOrigin, otherPosition, 256)))
                other.SetEnemyStunned(true, 7.5f);
        }
    }

    private static bool IsObserved(EnemyAI enemy, Transform corner)
    {
        Vector3 center = enemy.transform.position + Vector3.up * 1.6f;
        foreach (var player in StartOfRound.Instance.allPlayerScripts)
        {
            if (player == null || !enemy.PlayerIsTargetable(player))
                continue;
            if (player.HasLineOfSightToPosition(center, 68f, 60, -1f)
                || (corner != null && player.HasLineOfSightToPosition(corner.position + Vector3.up * 1.6f, 68f, 60, -1f)))
                return true;
        }
        return false;
    }

    private static float ClosestNodeDistance(GameObject[] nodes, Vector3 position)
    {
        float closest = float.PositiveInfinity;
        foreach (var node in nodes)
        {
            if (node != null)
                closest = Mathf.Min(closest, (node.transform.position - position).sqrMagnitude);
        }
        return closest;
    }

    private static void Relocate(EnemyAI enemy, PlayerControllerB nearbyPlayer, float minimumDistance)
    {
        if (!enemy.IsOwner || !enemy.agent.enabled)
            return;
        Vector3 reference = nearbyPlayer != null ? nearbyPlayer.transform.position : enemy.transform.position;
        if (!TryPickPosition(enemy.allAINodes, Filter(enemy), reference, minimumDistance, out Vector3 destination)
            || !enemy.agent.Warp(destination))
            return;

        enemy.SyncPositionToClients();
        enemy.SwitchToBehaviourState(0);
        enemy.StartSearch(enemy.transform.position);
    }

    private static bool TryPickPosition(GameObject[] nodes, NavMeshQueryFilter filter, Vector3 reference,
        float minimumDistance, out Vector3 position)
    {
        position = default;
        if (nodes == null || nodes.Length == 0)
            return false;

        // Prefer a random node beyond the original distance. A small layout uses its farthest valid node.
        int start = Random.Range(0, nodes.Length);
        float bestDistance = -1f;
        for (int offset = 0; offset < nodes.Length; offset++)
        {
            var node = nodes[(start + offset) % nodes.Length];
            if (node == null || !NavMesh.SamplePosition(node.transform.position, out NavMeshHit hit, 3f, filter))
                continue;
            float distance = (hit.position - reference).sqrMagnitude;
            if (distance < bestDistance)
                continue;
            position = hit.position;
            bestDistance = distance;
            if (distance >= minimumDistance * minimumDistance)
                break;
        }

        return bestDistance >= 0f;
    }

    private static NavMeshQueryFilter Filter(EnemyAI enemy)
    {
        return new NavMeshQueryFilter { agentTypeID = enemy.agent.agentTypeID, areaMask = enemy.agent.areaMask };
    }
}
