# AI Model Consolidation — Decision Record

**Status:** DEFERRED (keeping two models for now)
**Decided:** 2026-06-18
**Owner:** Ameer

---

## Current state (what ships today)

Intentional runs **two on-device models**:

| Role | Model | Where | Sees pixels? |
|------|-------|-------|--------------|
| Relevance / distraction **scoring** (enforcement: red-tint, blocking, nudges) | **Qwen3-4B (text-only)** `mlx-community/Qwen3-4B-Instruct-2507-4bit` via `MLXLLM` | `RelevanceScorer.scoreRelevance` → `scoreWithMLX` (hardcoded text, see `RelevanceScorer.swift:710`) | No — fed **OCR text** (Apple Vision) extracted from a screenshot |
| Coach **screen descriptions** (telemetry / activity stream) | **Qwen3-VL-4B (vision)** `mlx-community/Qwen3-VL-4B-Instruct-4bit` via `MLXVLM` | `RelevanceScorer.describeScreenForTelemetry` → `VLMDescriber` (`VLMDescriber.swift:32`) | Yes — captures the screen directly |

So: a **text scorer + OCR** for enforcement, and a **separate vision model** for the coach's descriptions. OCR is the perception layer for the text scorer and the fallback for the describer.

---

## What Ameer wants (future target)

**One multimodal model doing everything**, specifically:

1. **A single model** that, on each screen-look, returns relevance/distraction verdict **and** a category **and** a one-line description — replacing both the text scorer and the separate describer.
2. **The bench-winning model: `Qwen3.5-4B-4bit` with the `v2_catfirst` prompt** — `vlm_bench/RESULTS.md` (Round 2, 2026-06-12) scored it **100% category accuracy**, 1.87/2 descriptions, zero hallucinations, and a tighter latency tail than Qwen3-VL. The bench's explicit recommendation: *"One-model strategy (recommended): Qwen3.5-4B-4bit … can also replace the existing Qwen3-4B text scorer (one model in memory instead of two)."*
3. **Delete OCR entirely.** Ameer considers it useless — the bench backs this: OCR+text scored **0/11 on entertainment/video shots and 23% category accuracy overall**, because video frames have almost no OCR-able text. A vision model reads the screen directly and doesn't need it.
4. **The RAM win:** dropping the second resident model frees roughly the text model's footprint (~2–3 GB of 4-bit weights), which is the "save ~4 GB / one model not two" goal.

---

## Why we did NOT switch now (the blocker)

**The Swift vision library cannot load a Qwen3.5 *vision* model — it doesn't exist for Swift.**

- The app pins `mlx-swift-lm` at revision `a3e1bf4`. Its `VLMModelFactory.swift` registers vision architectures `qwen2_5_vl` and `qwen3_vl` only — **no `qwen3_5` at all** (verified on disk, `VLMModelFactory.swift:87-88`).
- **Even the latest upstream `mlx-swift-lm` (main)** has `qwen3_5` mapping to `Qwen35Configuration` — the **text-only** Qwen3.5. There is **no Qwen3.5 *vision* port in the Swift library**, current or upstream.
- The bench ran Qwen3.5 via **Python `mlx-vlm 0.6.3`**, which *does* have a Qwen3.5 vision implementation. The macOS app does **not** use Python mlx-vlm — it uses Swift `mlx-swift-lm`. That parity gap is the entire blocker.

Pointing the app at `Qwen3.5-4B` today would **fail to instantiate** (no matching Swift model type). Getting it would require either:
- **(a) Porting the Qwen3.5-VL architecture into `mlx-swift-lm` ourselves** — a real, uncertain chunk of work (port the model + processor + config from the Python reference), or
- **(b) Waiting for upstream `mlx-swift-lm` to add a Qwen3.5 *vision* model type**, then bumping the package (then it's ~a one-line model-id change + prompt swap).

## The alternative we considered and declined

Consolidate **now on Qwen3-VL-4B** (which *is* loadable, already shipped): route both scoring and description through it, delete OCR, delete the text Qwen3-4B → one model, OCR gone, RAM freed. Cost: the bench's **90%** category accuracy (Qwen3-VL) instead of the tuned **100%** (Qwen3.5), and a worse latency tail.

**Ameer chose to keep the two-model status quo for now** rather than (a) take the 90%/latency tradeoff of a Qwen3-VL consolidation, or (b) invest in the Qwen3.5-VL Swift port. OCR therefore also stays for now — it's the text scorer's perception layer and can't be removed while the text scorer remains the enforcement model. **OCR removal is coupled to the single-VLM switch**, not a standalone change.

---

## Triggers to revisit

Switch when **any** of these becomes true:
1. Upstream `mlx-swift-lm` ships a **Qwen3.5 *vision*** model type (watch `VLMModelFactory.swift` for a `qwen3_5_vl`-style entry) → bump the package, swap the model id, apply the `v2_catfirst` prompt, delete OCR + text Qwen3-4B.
2. We decide the **Qwen3-VL-4B consolidation** (90% cat, runnable today) is good enough → do it now without waiting for Qwen3.5.
3. We choose to **port Qwen3.5-VL to Swift** ourselves.

When revisiting, re-run the reusable bench: `vlm_bench/run_all.sh` then `score_results.py` (test set: `vlm_bench/`).

## Evidence / pointers
- Bench: `vlm_bench/RESULTS.md` (Round 1 + Round 2 + OCR baseline).
- Scoring is text-only: `Intentional/RelevanceScorer.swift:570` (`scoreRelevance`), `:710` ("always Qwen3-4B via MLX").
- VLM (descriptions only): `Intentional/VLMDescriber.swift:32`, `Intentional/RelevanceScorer.swift:1490` (`describeScreenForTelemetry`).
- Swift library limit: `mlx-swift-lm` `VLMModelFactory.swift:87-88` (pinned `a3e1bf4`); upstream main `qwen3_5` = text-only `Qwen35Configuration`.
