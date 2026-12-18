// Pure helpers shared by the bridge and its tests.

/**
 * The agent is doing work the user should see as "running": a foreground turn, or a background
 * task still going after the foreground turn ended (Claude Code reports those with status "idle"
 * and a non-zero backgroundWork count).
 */
export function isWorking(agent) {
  return agent.status === "running" || (agent.backgroundWork?.count ?? 0) > 0;
}

/** Work begins when the agent starts working and was not working before; startup counts too. */
export function startedTurn(wasWorking, agent) {
  return isWorking(agent) && !wasWorking;
}

/** Work ends when an agent we saw working stops working and settles into idle or error. */
export function endedTurn(wasWorking, agent) {
  return wasWorking === true && !isWorking(agent) && (agent.status === "idle" || agent.status === "error");
}

/**
 * After a reconnect the snapshot is all we get. A turn that finished while the link was down
 * still carries its attention timestamp, which is newer than the previous snapshot.
 */
export function finishedWhileAway(agent, previousSnapshotAt) {
  // A turn whose background task is still running has not finished, however stale the snapshot.
  if (isWorking(agent)) return false;
  if (previousSnapshotAt == null || !agent.attentionTimestamp) return false;
  if (agent.attentionReason !== "finished" && agent.attentionReason !== "error") return false;
  return Date.parse(agent.attentionTimestamp) > previousSnapshotAt;
}

/**
 * A question or permission prompt the agent waits on. Its status stays "running" meanwhile,
 * so this is the only sign that the user is needed.
 */
export function pendingInput(agent) {
  const pending = agent.pendingPermissions?.[0];
  if (!pending) return null;
  return { id: pending.id, text: pending.title || pending.description || pending.name || null };
}

/** Children delegated by another agent report to their parent, not to the user. */
export function isReportable(agent) {
  return !agent.labels?.["paseo.parent-agent-id"];
}

/** The agents a host lists right now, and which of them are working. */
export function hostAgents(entries = []) {
  const agentIds = [];
  const workingAgentIds = [];
  for (const { agent } of entries) {
    agentIds.push(agent.id);
    if (isWorking(agent)) workingAgentIds.push(agent.id);
  }
  return { agentIds, workingAgentIds };
}

/** The final reply is the trailing run of assistant message chunks in the latest turn. */
export function finalReply(entries = []) {
  const chunks = [];
  for (let i = entries.length - 1; i >= 0; i--) {
    const item = entries[i]?.item;
    if (item?.type === "assistant_message") {
      chunks.unshift(item.text ?? "");
    } else if (chunks.length > 0) {
      break;
    }
  }
  const text = chunks.join("").trim();
  return text || null;
}
