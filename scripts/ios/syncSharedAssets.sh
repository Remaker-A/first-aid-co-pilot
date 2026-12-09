#!/usr/bin/env bash
#
# Copies the shared, platform-neutral assets into the iOS tree.
#
# knowledge/ is the single source of truth for the intent envelope, safety phrases,
# and NLU slots. The iOS copies are build artifacts: never edit anything under
# ios/**/Resources/knowledge, it will be overwritten without warning.
#
# Copies rather than symlinks, deliberately. SwiftPM resolves resource symlinks that
# point outside the package inconsistently across `swift build` and Xcode, and a
# resource that silently fails to bundle would surface as an empty intent whitelist --
# the exact failure the fatalError in KnowledgeBaseLoader exists to make loud.
#
# Run manually, or as an Xcode pre-build step. `--check` verifies the copies are in
# sync without writing, for CI and the pre-commit hook.
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

CORE_KNOWLEDGE="ios/Packages/FirstAidCore/Sources/FirstAidKnowledge/Resources/knowledge"
GEMMA_CORE_KNOWLEDGE="ios/GemmaRunner/GemmaRunnerCore/Resources/knowledge"
CORE_CONFORMANCE="ios/Packages/FirstAidCore/Tests/FirstAidConformanceTests/Resources/conformance"
APP_RESOURCES="ios/FirstAidCopilot/Resources"

CHECK_ONLY=0
QUIET=0
for arg in "$@"; do
  case "$arg" in
    --check) CHECK_ONLY=1 ;;
    --quiet) QUIET=1 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

fail=0

# The knowledge files the core actually reads. The two demo scenarios are excluded:
# they are test fixtures consumed by the conformance corpus, not runtime knowledge.
KNOWLEDGE_FILES=(
  allowed_intents.json
  safety_phrases.json
  nlu_slots.json
  phonetic_intents.json
  # The paraphrase-recovery layer (docs/iOS_Voice_Robustness_Plan.md). All four
  # are data-only and default-off at their consumers, so a stale copy degrades to
  # today's behaviour rather than to a wrong one -- same posture as
  # phonetic_intents.json.
  transcript_normalization.json
  intent_risk_classes.json
  stage_answers.json
  clarify_prompts.json
  open_question_answers.json
  gemma_stage_nlu_policy.json
  gemma_stage_nlu_corpus.json
)

sync_file() {
  local src="$1" dest="$2"
  if [[ ! -f "$src" ]]; then
    echo "error: missing source $src" >&2
    fail=1
    return
  fi

  if [[ $CHECK_ONLY -eq 1 ]]; then
    if ! cmp -s "$src" "$dest"; then
      echo "out of sync: $dest" >&2
      fail=1
    fi
  else
    mkdir -p "$(dirname "$dest")"
    cp "$src" "$dest"
  fi
}

for file in "${KNOWLEDGE_FILES[@]}"; do
  sync_file "knowledge/$file" "$CORE_KNOWLEDGE/$file"
done

# GemmaRunnerCore deliberately has no dependency on FirstAidKnowledge so its
# strict NLU policy tests remain lightweight. Bundle the policy together with
# the exact nlu_slots allow-list it validates against.
for file in nlu_slots.json gemma_stage_nlu_policy.json gemma_stage_nlu_corpus.json; do
  sync_file "knowledge/$file" "$GEMMA_CORE_KNOWLEDGE/$file"
done

# Demo scenarios drive the replay integration tests (Layer 2 of the verification
# plan): every step carries an `expected_agent` block, so they are golden output.
for file in demo_script_cpr_main_v1.json scenario_collapse_vision_v1.json; do
  sync_file "knowledge/$file" "$CORE_CONFORMANCE/scenarios/$file"
done

# Dispatch fixtures carry expected_android_channels; the Swift dispatcher must
# produce the same channel set.
if [[ -d android/app/src/main/assets/fixtures ]]; then
  for fixture in android/app/src/main/assets/fixtures/*.json; do
    [[ -e "$fixture" ]] || continue
    sync_file "$fixture" "$CORE_CONFORMANCE/dispatch/$(basename "$fixture")"
  done
fi

# Generated conformance cases, if genConformance.mjs has been run.
#
# `rsync --delete` rather than per-file `cp`: case ids were renamed from CJK to
# ASCII (a pre-existing 50-file batch), and a plain copy leaves the stale CJK
# files behind. SwiftPM then bundles both, and a glob over Resources picks up
# ghosts the repo no longer ships -- so the Swift conformance runner would
# replay deleted cases against whatever the last regeneration left in them.
#
# The top-level manifest.json is synced too: the Swift runner decodes it to
# verify the corpus is the schema/version it was built for, and a stale
# manifest (wrong count, wrong kinds) is exactly the corruption the integrity
# suite exists to catch.
sync_file "conformance/manifest.json" "$CORE_CONFORMANCE/manifest.json"
if [[ -d conformance/cases ]]; then
  if [[ $CHECK_ONLY -eq 1 ]]; then
    if [[ -d "$CORE_CONFORMANCE/cases" ]]; then
      if ! rsync -a --delete --dry-run conformance/cases/ "$CORE_CONFORMANCE/cases/" \
        | grep -q .; then
        : # in sync
      else
        echo "out of sync: $CORE_CONFORMANCE/cases (stale or missing files)" >&2
        fail=1
      fi
    fi
  else
    mkdir -p "$CORE_CONFORMANCE/cases"
    rsync -a --delete conformance/cases/ "$CORE_CONFORMANCE/cases/"
  fi
fi

# App-target-only assets: the pre-rendered TTS cache and the pose model. Skipped
# when the app target does not exist yet.
if [[ $CHECK_ONLY -eq 0 && -d "ios/FirstAidCopilot" ]]; then
  if [[ -d tts_cache ]]; then
    mkdir -p "$APP_RESOURCES/tts_cache"
    rsync -a --delete tts_cache/ "$APP_RESOURCES/tts_cache/"
  fi
  for file in "${KNOWLEDGE_FILES[@]}"; do
    sync_file "knowledge/$file" "$APP_RESOURCES/knowledge/$file"
  done
fi

if [[ $fail -ne 0 ]]; then
  if [[ $CHECK_ONLY -eq 1 ]]; then
    echo "" >&2
    echo "Shared assets are stale. Run: scripts/ios/syncSharedAssets.sh" >&2
  fi
  exit 1
fi

if [[ $QUIET -eq 0 ]]; then
  if [[ $CHECK_ONLY -eq 1 ]]; then
    echo "shared assets in sync"
  else
    echo "synced shared assets -> ios/"
  fi
fi
