import assert from "node:assert/strict";
import test from "node:test";
import { endedTurn, finalReply, finishedWhileAway, hostAgents, isReportable, isWorking, pendingInput, startedTurn } from "./turns.mjs";

test("an agent is working while running or while a background task runs", () => {
  assert.equal(isWorking({ status: "running" }), true);
  assert.equal(isWorking({ status: "idle", backgroundWork: { count: 2 } }), true);
  assert.equal(isWorking({ status: "idle", backgroundWork: { count: 0 } }), false);
  assert.equal(isWorking({ status: "idle" }), false);
  assert.equal(isWorking({ status: "error" }), false);
});

test("a turn ends only when all work stops, on idle or error", () => {
  assert.equal(endedTurn(true, { status: "idle" }), true);
  assert.equal(endedTurn(true, { status: "error" }), true);
  // The last background task finished: idle with no background work left.
  assert.equal(endedTurn(true, { status: "idle", backgroundWork: { count: 0 } }), true);
  // A background task is still running after the foreground turn: not ended yet.
  assert.equal(endedTurn(true, { status: "idle", backgroundWork: { count: 1 } }), false);
  assert.equal(endedTurn(false, { status: "idle" }), false);
  assert.equal(endedTurn(true, { status: "closed" }), false);
});

test("delegated children are not reported", () => {
  assert.equal(isReportable({ labels: {} }), true);
  assert.equal(isReportable({ labels: { "paseo.parent-agent-id": "a" } }), false);
});

test("the final reply joins the trailing assistant chunks", () => {
  const item = (type, text) => ({ item: { type, text } });
  assert.equal(finalReply([
    item("user_message", "q"), item("assistant_message", "early"), item("tool_call"),
    item("assistant_message", "Done.\n\n"), item("assistant_message", "| a |"),
  ]), "Done.\n\n| a |");
  assert.equal(finalReply([item("user_message", "q"), item("tool_call")]), null);
  assert.equal(finalReply([]), null);
});

test("a reconnect snapshot reports turns that finished while the link was down", () => {
  const before = Date.parse("2026-11-18T15:03:00Z");
  const agent = (attentionTimestamp, attentionReason = "finished") => ({ status: "idle", attentionReason, attentionTimestamp });
  assert.equal(finishedWhileAway(agent("2026-11-18T15:03:37Z"), before), true);
  assert.equal(finishedWhileAway(agent("2026-11-18T15:02:00Z"), before), false);
  assert.equal(finishedWhileAway(agent("2026-11-18T15:03:37Z", "permission"), before), false);
  assert.equal(finishedWhileAway(agent(null), before), false);
  // The first snapshot after start only seeds state.
  assert.equal(finishedWhileAway(agent("2026-11-18T15:03:37Z"), undefined), false);
  // A background task is still running: not finished, even if the snapshot looks stale.
  assert.equal(finishedWhileAway(
    { status: "idle", backgroundWork: { count: 1 }, attentionReason: "finished", attentionTimestamp: "2026-11-18T15:03:37Z" },
    before), false);
});

test("a turn starts when work begins: running, a background task, or work already underway at startup", () => {
  assert.equal(startedTurn(false, { status: "running" }), true);
  assert.equal(startedTurn(undefined, { status: "running" }), true);
  // A background task begins while the foreground stays idle.
  assert.equal(startedTurn(false, { status: "idle", backgroundWork: { count: 1 } }), true);
  assert.equal(startedTurn(undefined, { status: "idle", backgroundWork: { count: 1 } }), true);
  // Already working: a foreground turn handing off to a background task is not a new start.
  assert.equal(startedTurn(true, { status: "running" }), false);
  assert.equal(startedTurn(true, { status: "idle", backgroundWork: { count: 1 } }), false);
  assert.equal(startedTurn(false, { status: "idle" }), false);
});

test("a pending question or permission is the input the agent waits for", () => {
  const question = { id: "p1", kind: "question", name: "AskUserQuestion", title: "Which commands?", description: "a / b" };
  assert.deepEqual(pendingInput({ pendingPermissions: [question] }), { id: "p1", text: "Which commands?" });
  assert.deepEqual(pendingInput({ pendingPermissions: [{ id: "p2", name: "Bash", description: "rm -rf build" }] }),
    { id: "p2", text: "rm -rf build" });
  assert.deepEqual(pendingInput({ pendingPermissions: [{ id: "p3", name: "Bash" }] }), { id: "p3", text: "Bash" });
  assert.equal(pendingInput({ pendingPermissions: [] }), null);
  assert.equal(pendingInput({}), null);
});

test("a host's live agents list which are present and which are working", () => {
  const entries = [
    { agent: { id: "a1", status: "idle" } },
    { agent: { id: "a2", status: "running" } },
    { agent: { id: "a3", status: "idle", backgroundWork: { count: 1 } } },
    { agent: { id: "a4", status: "error" } },
  ];
  assert.deepEqual(hostAgents(entries), {
    agentIds: ["a1", "a2", "a3", "a4"],
    workingAgentIds: ["a2", "a3"],
  });
  assert.deepEqual(hostAgents([]), { agentIds: [], workingAgentIds: [] });
});
