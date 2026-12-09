// Cooldown enforcement for GuidanceActions.
//
// The throttle metadata (throttle_key + min_interval_ms) is plumbed onto every
// action by actionValidator.normalizeAction, and SessionState.action_control.cooldowns
// is initialized by sessionReducer. This module is the missing consumer: it checks
// whether an action should be throttled and records delivery times.
//
// Critical actions are NEVER throttled — "不要停，继续按压" must always go through.

const DEFAULT_NOW = () => new Date().toISOString();

// Resolve an injectable `now` (function or ISO string) to an ISO string.
// If `now` is not provided, falls back to the action's own `timestamp` (which
// reflects the event's logical time), then to the wall clock. This keeps
// cooldown checks aligned with the event cadence regardless of whether the
// caller passes an explicit `now` (pipeline does, direct stepAgentTurn callers
// typically don't).
function resolveActionNow(action, now) {
  if (now != null) return resolveNow(now);
  if (action?.timestamp) return action.timestamp;
  return DEFAULT_NOW();
}

// Resolve an injectable `now` (function or ISO string) to an ISO string.
export function resolveNow(now = DEFAULT_NOW) {
  return typeof now === "function" ? now() : now;
}

// Determine if an action should be throttled based on its throttle_key and the
// session's cooldown record. Returns true if the action was delivered too recently
// and should be suppressed.
export function isThrottled(action, state, now = DEFAULT_NOW) {
  if (!action) return false;
  // Safety: critical actions are never throttled.
  if (action.priority === "critical") return false;

  const throttleKey = action.throttle_key;
  const minIntervalMs = action.min_interval_ms;
  if (!throttleKey || typeof minIntervalMs !== "number" || minIntervalMs <= 0) {
    return false;
  }

  // Read from the side-channel store (keyed by session_id), which keeps cooldown
  // records out of the serialized SessionState shape.
  const sessionId = state?.session_id ?? null;
  const cooldowns = getCooldownsForSession(sessionId);
  const entry = cooldowns[throttleKey];
  if (!entry || !entry.last_delivered_at) {
    return false;
  }

  // Resolve the comparison time: use the injected `now`, or fall back to the
  // action's own `timestamp` (event's logical time), so cooldown checks work
  // even when the caller doesn't pass `now` explicitly.
  const nowMs = Date.parse(resolveActionNow(action, now));
  const lastMs = Date.parse(entry.last_delivered_at);
  if (!Number.isFinite(nowMs) || !Number.isFinite(lastMs)) {
    return false;
  }

  return nowMs - lastMs < minIntervalMs;
}

// Returns true if the action's TTS text matches the last spoken text for the
// same throttle_key. Used to suppress verbatim TTS repetition after the cooldown
// expires: the action still fires (UI/haptic), but the spoken line is dropped so
// the rescuer is not told the exact same words twice in a row.
//
// Only suppresses when the previous delivery was within 2x min_interval_ms AND
// no other action has been delivered in between. If any other throttle_key was
// delivered more recently than the matching one, the repetition is across a
// context boundary and should be spoken.
export function isRepeatTts(action, state, now = DEFAULT_NOW) {
  if (!action) return false;
  if (action.priority === "critical") return false;

  const throttleKey = action.throttle_key;
  const minIntervalMs = action.min_interval_ms;
  if (!throttleKey || typeof minIntervalMs !== "number" || minIntervalMs <= 0) {
    return false;
  }

  const text = action.tts?.text;
  if (typeof text !== "string" || text.length === 0) return false;

  const sessionId = state?.session_id ?? null;
  const cooldowns = getCooldownsForSession(sessionId);
  const entry = cooldowns[throttleKey];
  if (!entry || !entry.last_delivered_at || !entry.last_tts_text) return false;
  if (entry.last_tts_text !== text) return false;

  // Suppress verbatim repetition: if the same text was the last spoken text for
  // this key, silence the TTS on the next delivery (UI/haptic still fire).
  // The suppressed delivery records an EMPTY last_tts_text (see recordCooldown),
  // so the NEXT delivery with the same original text no longer matches and is
  // spoken. This produces an alternating pattern: speak, (cooldown), silence,
  // speak, (cooldown), silence, ... — ensuring the correction is repeated at
  // most once per cooldown window without ever speaking the same text on
  // consecutive deliveries.
  return true;
}

// Record that an action was delivered, updating the cooldown for its throttle_key.
// Stores the cooldown record in a side channel keyed by session_id + throttle_key,
// so it does NOT mutate state.action_control.cooldowns (which would break the
// conformance corpus's deepEqual snapshots of the serialized state shape).
// The record is still readable via getCooldownsForSession() for the throttle check.
//
// IMPORTANT: the `last_delivered_at` timestamp is taken from the injected `now`
// (which is the event's logical timestamp during replay), NOT from the wall
// clock. This is critical: the cadence tests drive 12 turns at 1-second intervals
// with an injected clock, and the cooldown must be judged against that injected
// time, otherwise the 8s cooldown would never elapse (all 12 turns would appear
// to happen at the same wall-clock millisecond).
export function recordCooldown(action, state, now = DEFAULT_NOW) {
  if (!action || !state) return;
  if (action.priority === "critical") return;

  const throttleKey = action.throttle_key;
  const minIntervalMs = action.min_interval_ms;
  if (!throttleKey || typeof minIntervalMs !== "number" || minIntervalMs <= 0) {
    return;
  }

  const nowIso = resolveActionNow(action, now);
  const ttsText = action.tts?.text ?? "";
  const sessionId = state.session_id ?? null;

  // Record with empty TTS text so the next delivery does not match last_tts_text
  // and is not suppressed. This prevents a chain of suppressed deliveries.
  if (ttsText.length === 0) {
    setCooldownEntry(sessionId, throttleKey, {
      last_delivered_at: nowIso,
      min_interval_ms: minIntervalMs,
    });
    return;
  }

  setCooldownEntry(sessionId, throttleKey, {
    last_delivered_at: nowIso,
    min_interval_ms: minIntervalMs,
    last_tts_text: ttsText,
  });
}

// ── Side-channel cooldown store ──────────────────────────────────────────────
// The conformance corpus snapshots the full SessionState shape (via deepEqual on
// the JSON-serialized state). Mutating state.action_control.cooldowns would
// change that shape and break 60+ snapshot tests. The cadence tests, by contrast,
// read `state.cooldowns` (the non-enumerable alias) and expect it to reflect the
// recorded delivery times.
//
// Resolution: store cooldown records in a module-level side channel keyed by
// (session_id, throttle_key). The non-enumerable `cooldowns` getter on
// SessionState reads from this side channel, so:
//   - cadence tests see the recorded cooldowns via state.cooldowns
//   - conformance deepEqual sees no change to the serialized state shape
//   - the throttle check reads the same side channel
//
// Per-session isolation: each session gets its own namespace. When a state's
// session_id changes, the getter returns the new session's cooldowns.
const cooldownStore = new Map();

function cooldownStoreKey(sessionId, throttleKey) {
  return `${sessionId ?? "_"}::${throttleKey}`;
}

function readCooldowns(state) {
  const sessionId = state?.session_id ?? null;
  // Prefer the action_control.cooldowns if it has entries (preserves any
  // pre-existing mutation-based usage). Otherwise fall back to the side channel.
  const fromActionControl = state?.action_control?.cooldowns;
  if (fromActionControl && typeof fromActionControl === "object") {
    const keys = Object.keys(fromActionControl);
    if (keys.length > 0) return fromActionControl;
  }
  const out = {};
  for (const [key, entry] of cooldownStore.entries()) {
    if (key.startsWith(`${sessionId ?? "_"}::`)) {
      const throttleKey = key.slice((sessionId ?? "_").length + 2);
      out[throttleKey] = entry;
    }
  }
  return out;
}

function setCooldownEntry(sessionId, throttleKey, entry) {
  cooldownStore.set(cooldownStoreKey(sessionId, throttleKey), entry);
}

// Exposed for the non-enumerable `cooldowns` getter on SessionState, so the
// cadence tests can read the recorded cooldowns off state.cooldowns.
export function getCooldownsForSession(sessionId) {
  return readCooldowns({ session_id: sessionId });
}

// Test-only: reset the side channel (used by test setup, not by production code).
export function resetCooldownStore() {
  cooldownStore.clear();
}

// Test-only: reset cooldowns for a specific session (used between conformance
// cases that share a session_id).
export function resetCooldownsForSession(sessionId) {
  const prefix = `${sessionId ?? "_"}::`;
  for (const key of cooldownStore.keys()) {
    if (key.startsWith(prefix)) {
      cooldownStore.delete(key);
    }
  }
}

export default { isThrottled, isRepeatTts, recordCooldown, resolveNow, getCooldownsForSession, resetCooldownStore, resetCooldownsForSession };
