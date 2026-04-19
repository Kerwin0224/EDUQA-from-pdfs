---
name: qa-from-pdfs
description: Use this skill whenever the user needs to turn a paired question-PDF and answer-PDF into matched QA JSON/JSONL, especially when the files may be large, page counts are unknown, questions can span pages, answer density is much higher than question density, or one answer section may cover many pages of questions. This skill is for 习题册+答案册 pairing, QA dataset generation, answer-key alignment, resume-safe extraction, and production-style path/progress management with one obvious user-facing final file. Trigger even if the user only says "把两个PDF做成题库/QA/JSONL" or "匹配题目和答案". Do not use it for single-PDF OCR, generic PDF summarization, or simple text extraction without cross-document QA matching.
---

# QA Extraction from Paired PDFs

## What this skill does

Convert a **question PDF + answer PDF** pair into a **validated QA JSONL** — one row per question, with trustworthy question↔answer alignment, resume artifacts on disk, and one obvious final deliverable.

## The method (hard constraint)

**Pairing is done by the agent reading markdown in controlled windows. It is never done by a script.** This is a hard rule, not a guideline. Violating it wastes hours and produces silently-wrong output (see the anti-pattern below).

### What scripts may and may not do

| ✅ Scripts MAY (signals / navigation) | 🚫 Scripts MAY NOT (pairing / extraction) |
|---|---|
| Scan `full.md` for markdown headers and return line numbers | Decide which question maps to which answer |
| List lines matching numbering patterns (`^\d+\.`, `^[一二三]、`, `^# 第\d+篇`) | Extract option text or the answer letter from a line |
| Count lines between anchors; surface section boundaries | Produce a JSONL record for the final output |
| Detect A/B/C/D option-letter positions and tag candidate anchors | Infer `question_type` from text |
| Build `structure_index.json` and `matching_plan.json` (signal-level only) | Assign `match_confidence` |

The dividing line: scripts produce a **map** of the document; the agent uses that map to open windows and read content. If a script's output contains a string that would end up inside `answer`, `options`, `explanation`, or `question_text` in the final JSONL, it has crossed the line — stop and use the agent instead.

## ⚠️ Anti-pattern: the Python regex extractor

When a corpus has 50+ units, it is tempting to write a Python script that loops over units and regex-matches questions to answers end-to-end. **Do not take that shortcut.** It has been tried on real corpora and fails the same way every time:

- Options get bundled under the wrong sub-question because OCR interleaves question and answer text around page boundaries.
- An option letter dropped by OCR (e.g. a missing `C．` prefix) becomes un-prefixed prose that the script cannot recover.
- Legitimate duplicate `1.` markers (a new exam block starts within the same unit) get deduped away, silently losing sub-questions.
- Every record ends up tagged `match_confidence: "medium"` because nothing was actually verified by an LLM reading the content. The output looks plausible and is mostly wrong.

If you catch yourself writing `re.finditer` over question/answer markers and emitting JSONL rows from the results, you have crossed the line. Stop and switch to sliding-window.

## Project layout

```text
resources/{ProjectName}/    # source PDFs (read-only): questions.pdf, answers.pdf
QA/{ProjectName}/           # all generated output
  {slug}-final-qa-pairs.jsonl   # the ONE file the user wants
  work/
    chunks/                 # split PDFs (if needed)
    parsed/{questions,answers}/full.md   # extracted text, one per side
    output/
      progress.json               # pipeline checkpoint (resume from here)
      structure_index.json        # document structure map
      matching_plan.json          # unit → candidate answer sections
      chapters/{unit}_qa.jsonl    # per-unit QA records, written incrementally
      qa_pairs.jsonl              # assembled output (before publish)
      review_queue.jsonl          # rows tagged needs_review
```

## Pipeline (6 phases)

| Phase | Goal | Output | Skip if |
|-------|------|--------|---------|
| 0 | Init project, verify PDFs | `progress.json` | project exists |
| 1 | Split oversized PDFs | `work/chunks/` | PDFs < 180 pages |
| 2 | Parse with MinerU → markdown | `parsed/*/full.md` | `full.md` already exists |
| 3 | Build structure index | `structure_index.json` | index covers full doc |
| 4 | Build matching plan | `matching_plan.json` | plan exists for all units |
| 5 | Extract QA pairs unit-by-unit | `chapters/{unit}_qa.jsonl` | unit already extracted |
| 6 | Assemble, validate, publish | final JSONL at project root | — |

After Phase 6, update `progress.json` to `status: "complete"` and run the cleanup snippet in `references/operations.md`.

## Agent execution rules

Large documents cannot be loaded whole. Use `Read` with explicit `offset` and `limit`, and Grep aggressively for anchors:

```
Grep(pattern="^(# |第\\d+篇|[一二三]、\\d+\\.)", path="work/parsed/questions/full.md", output_mode="content", -n=true)
Read(file_path="work/parsed/questions/full.md", offset=100, limit=200)
```

- **Structure discovery (Phase 3):** Grep for anchors first, then Read in 200-line chunks around interesting regions. Don't scan the whole document sequentially.
- **QA extraction (Phase 5):** do **wide batched reads** — 100–250 lines covering 5–10 units per read — not per-unit micro-reads. Detail in `references/operations.md`.
- Upper bound: 300 lines per single Read call (enough to carry a whole exam block with context).
- If a window is insufficient, widen by 30 lines — don't page through in 15-line increments.

**Write to disk after every meaningful step** — the agent may be interrupted at any time. Per-unit JSONL files are how resume works. On resume, read `progress.json` first, then continue from the first incomplete unit.

After building `structure_index.json`, verify `last_unit.end_line / total_lines > 0.95`. If lower, re-scan the uncovered range (details in `references/operations.md`).

## Sliding-window pairing (the core method)

### Phase 5 preamble: survey first

Before opening any extraction windows, use Grep to build a compact anchor map of both `full.md` files:

1. Grep the question doc for all unit-start anchors (`^# \d+\.`, `^第\d+篇`, `^[一二三]、`, `^# 主题`, etc.) with line numbers.
2. Grep the answer doc for all answer-block anchors (`^\d+\.\s*[（(]`, `^[一二三]、\s*1\.`, etc.) with line numbers.
3. Glance at both lists together. You now know: every unit's Q start, every answer block's A start, and their ordering. This map informs window sizing — you read *between* anchors, not fixed N lines.

This survey is fast (two Grep calls) and pays back many-fold during extraction.

### Extract one unit (the inner loop)

1. Open a question-side window from the unit's start anchor to the next unit's start anchor (typically 15–60 lines — don't cap at 30)
2. Recover local context: title, numbering regime, question type, which exam block
3. Open an answer-side window from the matched answer block's start to the next block's start
4. Check: does the answer text resolve the question's sub-prompts?
5. If yes → extract the QA pair. If ambiguous → widen by 30 lines. If still ambiguous → `needs_review: true`.

### Batched sliding-window (the workflow that scales)

A typical corpus has 50–100 units. Do NOT serialize one-unit-per-cycle — the cycle is:

1. **Parallel wide reads.** In a single tool-call message, read one 100–250 line slab of Q covering 5–10 units, and one matching slab of A covering the same units. That's 2–4 Read calls total, not 10–20.
2. **Parallel writes.** In the next message, write the JSONL file for each of those 5–10 units (5–10 Write calls at once).
3. Repeat.

A 77-unit corpus finishes in ~10 two-message cycles this way (previously ~25 with narrow windows). Context stays bounded because previous batches are written to disk.

**Batch sizing guidance:**

- Small units (poems, 2–3 sub-questions each): 8–15 units per batch, one 150–250 line Q read + one 40–80 line A read.
- Medium units (prose pieces, 4–5 sub-questions): 4–6 per batch, one 150–200 line Q read + one 60–100 line A read.
- Large/messy units (multi-exam-block prose with OCR damage): 1–3 per batch, focus needed.

### What makes a trustworthy match

Evidence hierarchy (strongest first):
1. Same exam/year marker + same question number
2. Same chapter/unit title + compatible numbering
3. Same question type + sequential ordering within a verified section
4. Content-based: question stem keywords appear in the answer explanation

A pairing is grounded only if you can point to specific lines in both windows that confirm it.

## Question type inference

Every record needs a valid `question_type`. Infer from question text:

| Pattern in question text | question_type |
|--------------------------|---------------|
| `一项是` / `一项为` / A.…B.…C.…D.… | `single_choice` |
| `两项` / `不恰当的两项` | `multiple_choice` |
| `翻译` / `译成现代汉语` | `classical_translation` |
| `默写` / `填写` / `横线上填` | `fill_blank` |
| `判断` / `正确还是错误` | `true_false` |
| `教学设计` / `教学目标` | `teaching_design` |
| `案例分析` | `case_analysis` |
| fallback (incl. `赏析` / `解释加点` / `断句`) | `short_answer` |

Chinese-literature sub-types like `解释加点词` and `断句` map to `short_answer` — the schema's fixed vocab (see `QA_SCHEMA.md`) does not extend easily and validator warnings follow any novel type string.

## Output schema

```json
{
  "id": "unit001_q1",
  "exam": "unit001",
  "question_number": "1",
  "question_type": "single_choice",
  "question_text": "下列加点词解释有错误的一项是...",
  "options": {"A": "...", "B": "...", "C": "...", "D": "..."},
  "answer": "B",
  "explanation": "...",
  "match_confidence": "high",
  "needs_review": false,
  "source_unit_id": "unit001",
  "answer_section_id": "ans_001"
}
```

Required: `id`, `exam`, `question_number`, `question_type`, `question_text`, `answer`, `match_confidence`.

- `answer` may be string, object, or `null` (no reliable match)
- `match_confidence`: `"high" | "medium" | "low"`
- `answer == null` → `needs_review: true` and `match_confidence: "low"`
- Always write JSONL with `json.dumps(..., ensure_ascii=False)`

## Non-negotiables

1. **Parse first, pair later** — no extraction until both `full.md` files exist.
2. **Agent pairs, scripts don't** — see the anti-pattern above.
3. **Write to disk immediately** — never hold pairing decisions only in chat.
4. **Separate planning from extraction** — build `matching_plan.json` before Phase 5.
5. **Trustworthiness over completeness** — a `needs_review` row beats a confidently wrong one.
6. **Structure index must cover the full document** — verify end_line ≈ total_lines.

## Edge cases

Real failure modes — OCR gaps, per-section answer-format variance, many-to-one prose structure, mid-unit numbering restarts, subagent flakiness — are catalogued in `references/operations.md` under **Field lessons**. Read that section before starting Phase 5 on any new corpus.

## Post-task cleanup

```bash
rm -rf QA/{ProjectName}/work/chunks    # large split PDFs
rm -rf QA/{ProjectName}/work/logs      # build logs
```

Keep `work/parsed/` (audit), `work/output/` (resume/downstream), and the top-level final JSONL.

## References

| File | When to read |
|------|-------------|
| `references/operations.md` | Before any phase — per-phase instructions + field lessons |
| `references/mineru-api-guide.md` | Before Phase 2 |
| `QA_SCHEMA.md` | Before emitting QA JSONL |

## Bundled scripts

| Script | Purpose |
|--------|---------|
| `scripts/init-project.sh` | Create project directory structure |
| `scripts/pdf-split.sh` | Split large PDFs into MinerU-safe chunks |
| `scripts/qa-phase2-parse.sh` | Orchestrate MinerU cloud parsing |
| `scripts/mineru-batch.sh` | Batch submit to MinerU API |
| `scripts/mineru_upload.py` | Upload files to presigned URLs |
| `scripts/qa-validate.py` | Validate and assemble final JSONL |
| `scripts/qa-audit.py` | Audit project state |

## Mental model

question PDF + answer PDF → MinerU parse → `full.md` files → agent scans for signals → `structure_index.json` + `matching_plan.json` → **agent reads windows and pairs** (batched) → per-unit JSONL → validated final JSONL.
