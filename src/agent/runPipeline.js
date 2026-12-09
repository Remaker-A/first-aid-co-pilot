import { DemoEventPlayer } from "../demo/demoEventPlayer.js";
import { AgentStage } from "../domain/stages.js";
import { createInitialSessionState } from "../domain/types.js";
import { advanceStateMachine } from "../engine/stateMachine.js";
import { validateAction } from "../engine/actionValidator.js";
import {
  recordGuidanceArbitration,
  resolveGemmaAuthority
} from "../engine/guidanceArbitration.js";
import { sessionReducer } from "../engine/sessionReducer.js";
import { installCooldownsAlias } from "../engine/sessionReducer.js";
import { isThrottled, isRepeatTts, recordCooldown, resetCooldownsForSession, getCooldownsForSession } from "../engine/throttleChecker.js";
import { createSessionLog } from "../report/sessionLog.js";
import { generateHandoverReport } from "../report/handoverReportGenerator.js";
import { generateHandoverNarrative } from "../report/handoverNarrative.js";
import { createDecisionFrame } from "../gemma/decisionFrame.js";
import { GemmaRuntime } from "../gemma/runtime.js";

const defaultNowFn = () => new Date().toISOString();

// runAgentPipeline keeps the medical flow rule-driven. Gemma is an OPTIONAL,
// non-critical wording supplement controlled by `options.useGemma`. As of this
// change the supplement defaults ON for live/CLI callers: omitting `useGemma`
// is treated as enabled. When enabled the pipeline must await Gemma, so it
// returns a Promise resolving to the result shape plus a `gemma` summary.
//
// Deterministic callers must OPT OUT with `useGemma:false`, which restores the
// fully synchronous, rule-only behavior (identical output, no model calls):
//   - demo replay (`runDemoPipeline` defaults useGemma:false) and its tests,
//   - the voice service, which deliberately consumes the deterministic
//     state-machine actions and layers its own Gemma supplement afterwards.
export function runAgentPipeline(options = {}) {
  const useGemma = options.useGemma ?? true;
  if (useGemma) {
    return runAgentPipelineWithGemma(options);
  }

  return runAgentPipelineSync(options);
}

// stepAgentTurn advances a single agent turn: it reduces the event into the
// session state, runs the state machine + rule feedback, validates the candidate
// action, and (when a Gemma `runtime` is supplied) layers the non-critical wording
// supplement. It returns `{ state, action, source, validation, transition }`, where
// `action` is `null` for turns that produce no guidance.
//
// This is the shared per-event core used by BOTH pipelines below, and is exported
// so closed-loop drivers (e.g. the scene simulator) can advance one event at a time.
//
// Sync/async dispatch mirrors `runAgentPipeline`:
//   - no `runtime`  -> fully synchronous, rule-only (returns a plain object),
//   - with `runtime` -> awaits the Gemma supplement (returns a Promise).
export function stepAgentTurn(state, event, options = {}) {
  // `now` defaults to the event's own timestamp, so callers that drive one event
  // at a time (the scenario-collapse stepper, the scene simulator) get the same
  // time judgment as the pipeline replay loop without having to pass `now`
  // explicitly. Conformance tests that freeze Date via withFrozenNow still work
  // because the frozen Date IS the wall clock. Falling back to wall clock only
  // when the event has no timestamp (which should not happen for real events).
  const eventNow = event?.timestamp
    ? () => event.timestamp
    : defaultNowFn;
  const { runtime, now = eventNow } = options;
  const sessionId = options.sessionId ?? state?.session_id ?? null;
  // Auto-reset stale cooldown records when the caller is starting a fresh session
  // run. The side channel is module-level, so without this, a second run with the
  // same session_id (e.g. pipeline then stepper in the same test, or consecutive
  // conformance cases that share sess_conformance) would inherit the first run's
  // cooldowns and wrongly throttle actions. Detection: if the incoming state's
  // handover_timeline is empty but the store has entries, those entries belong to
  // a prior completed run.
  maybeResetStaleCooldowns(sessionId, state);
  const stepped = stepStateMachine(state, event, now);
  const nextState = stepped.state;
  const candidate = stepped.transition.action;

  if (runtime) {
    return stepAgentTurnWithGemma({
      nextState,
      candidate,
      event,
      runtime,
      sessionId,
      now,
      transition: stepped.transition
    });
  }

  return stepAgentTurnRuleOnly({ nextState, candidate, now, transition: stepped.transition });
}

// Reset stale cooldown records when the caller is starting a fresh session run.
// The side channel is module-level, so without this, a second run with the same
// session_id would inherit the first run's cooldowns and wrongly throttle.
//
// Detection heuristic: if the incoming state has NO handover_timeline entries
// (meaning no events have been reduced yet for this state object) but the side
// channel already has cooldown entries for this session_id, those entries are
// stale from a prior run. A continuation turn always has a non-empty timeline
// because sessionReducer appends to it on every accepted event.
//
// IMPORTANT: the reset must happen BEFORE stepStateMachine so the first turn of
// a fresh run is not wrongly throttled. It must NOT happen on every turn, or
// cooldowns accumulated within the current run are wiped.
function maybeResetStaleCooldowns(sessionId, state) {
  if (sessionId == null) return;
  const existing = getCooldownsForSession(sessionId);
  if (Object.keys(existing).length === 0) return;
  // Only reset when the state has no timeline entries. The FIRST turn of a
  // fresh run sees an empty timeline (createInitialSessionState sets it to []).
  // After stepStateMachine runs, the reducer appends to the timeline, so
  // subsequent turns have a non-empty timeline and are NOT reset.
  const timeline = state?.handover_timeline;
  if (Array.isArray(timeline) && timeline.length > 0) return;
  resetCooldownsForSession(sessionId);
}

function stepAgentTurnRuleOnly({ nextState, candidate, now, transition }) {
  if (!candidate) {
    return { state: nextState, action: null, source: null, validation: null, transition };
  }

  const validation = validateAction(candidate, nextState);
  const action = validation.action;

  // Cooldown enforcement: a non-critical action whose throttle_key was delivered
  // within its declared min_interval_ms is suppressed (returns null action) but
  // its cooldown record is left intact. Critical actions are never throttled.
  if (action && isThrottled(action, nextState, now)) {
    return {
      state: nextState,
      action: null,
      source: "throttled",
      validation,
      transition,
      throttled: true,
      throttled_action: action,
    };
  }

  // After the cooldown expires the action fires again, but if its TTS text is
  // verbatim the same as the last delivery AND we are still inside the 2x
  // cooldown window, drop only the spoken line. The UI / haptic / tool channels
  // still deliver; the rescuer simply is not told the exact same words twice in
  // a row. Critical actions are exempt.
  let deliveredAction = action;
  if (action && isRepeatTts(action, nextState, now)) {
    deliveredAction = {
      ...action,
      tts: { ...action.tts, text: "" },
    };
  }

  if (deliveredAction) {
    recordCooldown(deliveredAction, nextState, now);
  }

  return {
    state: nextState,
    action: deliveredAction,
    source: deliveredAction?.source ?? "state_machine",
    validation,
    transition
  };
}

async function stepAgentTurnWithGemma({ nextState, candidate, event, runtime, sessionId, now, transition }) {
  if (!candidate) {
    return { state: nextState, action: null, source: null, validation: null, transition };
  }

  const stateValidation = validateAction(candidate, nextState);
  const decision = await supplementWithGemma({
    stateAction: stateValidation.action,
    stateValidation,
    state: nextState,
    event,
    runtime,
    sessionId
  });

  const action = decision.action;
  if (action && isThrottled(action, nextState, now)) {
    return {
      state: nextState,
      action: null,
      source: "throttled",
      validation: decision.validation,
      gemmaFallbackReason: decision.gemmaFallbackReason ?? null,
      gemmaViolations: decision.gemmaViolations ?? [],
      transition,
      throttled: true,
      throttled_action: action,
    };
  }

  // After the cooldown expires the action fires again, but if its TTS text is
  // verbatim the same as the last delivery, drop only the spoken line (see
  // stepAgentTurnRuleOnly for the rationale). Critical actions are exempt.
  let deliveredAction = action;
  if (action && isRepeatTts(action, nextState, now)) {
    deliveredAction = {
      ...action,
      tts: { ...action.tts, text: "" },
    };
  }

  if (deliveredAction) {
    recordCooldown(deliveredAction, nextState, now);
  }

  return {
    state: nextState,
    action: deliveredAction,
    source: decision.source,
    validation: decision.validation,
    gemmaFallbackReason: decision.gemmaFallbackReason ?? null,
    gemmaViolations: decision.gemmaViolations ?? [],
    transition
  };
}

function runAgentPipelineSync({
  events = [],
  mode = "demo_replay",
  sessionId = "sess_demo_001",
  now = defaultNowFn
} = {}) {
  const log = createSessionLog({ sessionId });
  let state = createInitialSessionState({ sessionId, mode, now });
  // Clear any stale cooldown records for this session id so each pipeline run
  // starts with a clean throttle state (the side channel is module-level).
  resetCooldownsForSession(sessionId);
  const actions = [];

  for (const event of events) {
    // During a full-history replay each event is judged against the time it was
    // originally received (its own `timestamp`), not the current wall clock.
    // Otherwise events older than their `ttl_ms` would expire on every replay
    // and unwind long sessions (issue #13). The caller's `now` is still honored
    // for events that carry no timestamp of their own.
    const turnNow = event.timestamp
      ? () => event.timestamp
      : (typeof now === "function" ? now : () => now);
    const turn = stepAgentTurn(state, event, { now: turnNow });
    state = turn.state;
    log.recordEvent(event, state);
    log.recordState(state, event);

    if (!turn.action) {
      continue;
    }

    actions.push(turn.action);
    log.recordAction(turn.action, state, turn.validation);
  }

  return {
    state,
    actions,
    log: log.toJSON(),
    report: generateHandoverReport(log.toJSON(), state)
  };
}

// Async variant that lets Gemma supplement wording on non-critical turns. The
// state machine still owns the medical flow: critical / tool-bearing actions are
// dispatched as-is, every Gemma patch is run through the ActionValidator, and if
// Gemma is unavailable or returns an invalid patch we fall back seamlessly to the
// validated state-machine action (i.e. identical to the no-Gemma behavior).
export async function runAgentPipelineWithGemma({
  events = [],
  mode = "demo_assisted",
  sessionId = "sess_demo_001",
  now = defaultNowFn,
  gemmaRuntime,
  gemma
} = {}) {
  const runtime = gemmaRuntime || new GemmaRuntime(gemma || {});
  const log = createSessionLog({ sessionId });
  let state = createInitialSessionState({ sessionId, mode, now });
  // Clear any stale cooldown records for this session id so each pipeline run
  // starts with a clean throttle state (the side channel is module-level).
  resetCooldownsForSession(sessionId);
  const actions = [];
  const guidance = [];

  for (const event of events) {
    // Same replay-clock pinning as runAgentPipelineSync: judge each event
    // against its own original timestamp, not the wall clock (issue #13).
    const turnNow = event.timestamp
      ? () => event.timestamp
      : (typeof now === "function" ? now : () => now);
    const turn = await stepAgentTurn(state, event, { runtime, sessionId, now: turnNow });
    state = turn.state;
    log.recordEvent(event, state);
    log.recordState(state, event);

    if (!turn.action) {
      continue;
    }

    actions.push(turn.action);
    log.recordAction(turn.action, state, turn.validation);
    guidance.push({
      stage: state.current_stage,
      intent: turn.action.intent,
      source: turn.source,
      gemma_fallback_reason: turn.gemmaFallbackReason ?? null,
      gemma_violations: turn.gemmaViolations ?? []
    });
  }

  const report = generateHandoverReport(log.toJSON(), state);
  // WD 第五点：终态（S9）让 Gemma 把结构化交接报告"叙述化"。仅在到达交接阶段、
  // 且 runtime 支持 generateNarrative 时触发；任何失败都安全回退确定性模板，
  // 因此对只实现 generatePatch 的 runtime（或无模型）零影响。
  const handover = await maybeGenerateHandoverNarrative({ report, state, runtime, sessionId });
  if (handover) {
    report.narrative = handover.narrative;
    report.narrative_source = handover.source;
    report.narrative_intent = handover.intent;
  }

  return {
    state,
    actions,
    log: log.toJSON(),
    report,
    gemma: {
      used: true,
      guidance,
      handover: handover
        ? {
            source: handover.source,
            intent: handover.intent,
            fallback_reason: handover.fallbackReason,
            violations: handover.violations
          }
        : null
    }
  };
}

async function maybeGenerateHandoverNarrative({ report, state, runtime, sessionId }) {
  if (state?.current_stage !== AgentStage.S9_HANDOVER) {
    return null;
  }

  if (!runtime || typeof runtime.generateNarrative !== "function") {
    return null;
  }

  return generateHandoverNarrative({ report, state, runtime, sessionId });
}

async function supplementWithGemma({ stateAction, stateValidation, state, event, runtime, sessionId }) {
  // Critical / tool-bearing flow stays fully state-machine-driven.
  if (isCriticalFlowAction(stateAction)) {
    return { action: stateAction, validation: stateValidation, source: "state_machine_critical" };
  }

  let gemmaResult = null;
  try {
    const frame = createDecisionFrame({
      state,
      event,
      userInput: event?.user_input
    });
    gemmaResult = await runtime.generatePatch(frame);
  } catch (error) {
    return {
      action: stateAction,
      validation: stateValidation,
      source: "state_machine",
      gemmaFallbackReason: error?.message || "gemma_runtime_error"
    };
  }

  // Gemma unavailable (model missing, CLI failure, invalid JSON, ...) -> keep the
  // validated state-machine action so behavior is identical to the no-Gemma path.
  if (!gemmaResult || gemmaResult.fallback || !gemmaResult.patch) {
    return {
      action: stateAction,
      validation: stateValidation,
      source: "state_machine",
      gemmaFallbackReason: gemmaResult?.fallbackReason || gemmaResult?.reason || null
    };
  }

  const gemmaValidation = validateAction(
    toGemmaGuidanceCandidate(gemmaResult.patch, state, sessionId),
    state
  );

  // Gemma may only supplement when it produces a patch that passes the
  // ActionValidator. An invalid patch never overrides the rule-driven action.
  if (gemmaValidation.ok) {
    // Tier-2 授权信封：状态机 intent 是 restricted -> 仅润色（换义丢弃）；是 autonomy
    // 且 Gemma 选的也是 autonomy 子集 -> 允许在该阶段自选 intent。
    const changedIntent = gemmaValidation.action.intent !== stateAction.intent;
    const authority = resolveGemmaAuthority({
      stage: state.current_stage,
      stateIntent: stateAction.intent,
      gemmaIntent: gemmaValidation.action.intent
    });

    if (changedIntent && !authority.allowIntentChange) {
      recordGuidanceArbitration({
        session_id: sessionId,
        stage: state.current_stage ?? null,
        state_intent: stateAction.intent,
        gemma_intent: gemmaValidation.action.intent,
        state_scope: authority.stateScope,
        gemma_scope: authority.gemmaScope,
        allow_intent_change: false,
        chosen_source: "state_machine"
      });
      return { action: stateAction, validation: stateValidation, source: "state_machine" };
    }

    const source = changedIntent ? "gemma_autonomy" : "gemma_agent";
    recordGuidanceArbitration({
      session_id: sessionId,
      stage: state.current_stage ?? null,
      state_intent: stateAction.intent,
      gemma_intent: gemmaValidation.action.intent,
      state_scope: authority.stateScope,
      gemma_scope: authority.gemmaScope,
      allow_intent_change: authority.allowIntentChange,
      chosen_source: source
    });
    return { action: gemmaValidation.action, validation: gemmaValidation, source };
  }

  return {
    action: stateAction,
    validation: stateValidation,
    source: "state_machine",
    gemmaViolations: gemmaValidation.violations || []
  };
}

// Mirrors voice/service.js isCriticalFlowAction. Kept local (not exported) so the
// `src/index.js` star re-exports do not collide with the voice module's export.
function isCriticalFlowAction(action) {
  if (!action) {
    return false;
  }

  if (action.priority === "critical") {
    return true;
  }

  if (action.source === "state_machine" && action.priority === "high") {
    return true;
  }

  const tools = Array.isArray(action.tool_actions)
    ? action.tool_actions
    : action.tool_action
      ? [action.tool_action]
      : [];
  return tools.length > 0;
}

function toGemmaGuidanceCandidate(patch, state, sessionId) {
  return {
    ...patch,
    session_id: sessionId,
    stage: state.current_stage,
    source: "gemma_agent",
    priority: "normal",
    reason_codes: patch.reason ? [patch.reason] : [],
    log_event: {
      type: patch.log_suggestion?.type || patch.intent || "gemma_patch",
      detail: patch.log_suggestion?.detail || patch.reason || patch.intent || "gemma_patch"
    }
  };
}

function stepStateMachine(state, event, now) {
  const reducedState = sessionReducer(state, event, { now });
  const transition = advanceStateMachine(reducedState, event, { now });
  return {
    state: applyTransition(reducedState, transition, now),
    transition
  };
}

function applyTransition(state, transition, now) {
  if (!transition?.next_stage) {
    return state;
  }

  const currentStage = state.current_stage ?? transition.current_stage;
  const nextStage = transition.next_stage;
  const next = {
    ...state,
    previous_stage: currentStage,
    current_stage: nextStage,
    updated_at: now(),
    confirmed_facts: { ...(state.confirmed_facts ?? {}) },
    tool_state: { ...(state.tool_state ?? {}) },
    cpr_state: { ...(state.cpr_state ?? {}) },
    action_control: {
      ...(state.action_control ?? {}),
      cooldowns: { ...(state.action_control?.cooldowns ?? {}) },
    },
  };

  // The spread above drops the non-enumerable `cooldowns` alias; re-install it.
  installCooldownsAlias(next);

  if (
    [
      AgentStage.S4_SUSPECTED_ARREST,
      AgentStage.S5_CALL_EMERGENCY,
      AgentStage.S6_CPR_READY,
      AgentStage.S7_CPR_LOOP,
      AgentStage.S8_ASSISTANCE,
    ].includes(nextStage)
  ) {
    next.confirmed_facts.suspected_cardiac_arrest = true;
  }

  if (nextStage === AgentStage.S9_HANDOVER) {
    next.tool_state.handover_generated = true;
  }

  return next;
}

export function runDemoPipeline({
  script,
  mode = "demo_replay",
  sessionId = "sess_demo_001",
  now,
  useGemma = false,
  gemma,
  gemmaRuntime
} = {}) {
  const player = new DemoEventPlayer({ script, mode, sessionId });
  return runAgentPipeline({
    events: player.events(),
    mode,
    sessionId,
    now,
    useGemma,
    gemma,
    gemmaRuntime
  });
}
