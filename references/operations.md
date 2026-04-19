# Operations Reference

Detailed per-phase execution instructions. Read this before starting any phase.

## Path variables

```bash
PROJECT_ROOT="/path/to/QA-Generation"
PROJECT_NAME="MyProject"
PROJECT_SLUG="myproject"  # lowercase, hyphenated

SOURCE_DIR="${PROJECT_ROOT}/resources/${PROJECT_NAME}"
PROJECT_DIR="${PROJECT_ROOT}/QA/${PROJECT_NAME}"
WORK_DIR="${PROJECT_DIR}/work"
PARSED_DIR="${WORK_DIR}/parsed"
OUTPUT_DIR="${WORK_DIR}/output"
FINAL="${PROJECT_DIR}/${PROJECT_SLUG}-final-qa-pairs.jsonl"
```

## Phase 0 — Initialize

```bash
scripts/init-project.sh ${PROJECT_NAME} \
  --questions /path/to/questions.pdf \
  --answers /path/to/answers.pdf
```

Then inspect both PDFs: file size, page count, scanned vs born-digital.

Write initial `progress.json`:
```json
{
  "project": "MyProject",
  "status": "initialized",
  "current_phase": 0,
  "units": {"total": null, "completed": [], "remaining": [], "failed": []},
  "matching": {"total_questions": null, "answered": 0, "unanswered": 0}
}
```

## Phase 1 — Split oversized PDFs

Skip if both PDFs are under 180 pages and 190MB.

```bash
scripts/pdf-split.sh resources/${PROJECT_NAME}/questions.pdf \
  --output QA/${PROJECT_NAME}/work/chunks/questions/
scripts/pdf-split.sh resources/${PROJECT_NAME}/answers.pdf \
  --output QA/${PROJECT_NAME}/work/chunks/answers/
```

## Phase 2 — Parse with MinerU

Read `references/mineru-api-guide.md` for API details.

```bash
scripts/qa-phase2-parse.sh ${PROJECT_NAME} --ocr --language ch
```

**Skip-parse rule**: If `parsed/questions/full.md` and `parsed/answers/full.md` already exist, skip parsing entirely. Just verify the files are non-empty and continue to Phase 3.

Output: `phase2_manifest.json` recording parser settings, input files, output paths.

## Phase 3 — Build structure index

Scan both `full.md` files to identify structural units.

**How to scan efficiently**: Read in 200-line chunks. For each chunk, identify:
- Question units: numbered entries (e.g., "1 狼…蒲松龄"), exam headers, chapter boundaries
- Answer sections: section headers, "参考答案" markers, title lines

```
Read(file_path="work/parsed/questions/full.md", offset=0, limit=200)
Read(file_path="work/parsed/questions/full.md", offset=200, limit=200)
... continue until end of file
```

For each question unit, record: `id`, `title`, `start_line`, `end_line`, `question_count_estimate`.
For each answer section, record: `id`, `title`, `start_line`, `end_line`.

**Completeness check**: After indexing, verify:
- Last question unit's `end_line` is within 50 lines of the document's total line count
- No gaps larger than 100 lines between consecutive units (gaps may contain instructional material — that's OK, but flag gaps > 200 lines for review)

Write `structure_index.json`:
```json
{
  "question_document": {"source_file": "...", "total_lines": 2867, "units": [...]},
  "answer_document": {"source_file": "...", "total_lines": 2996, "sections": [...]},
  "mapping": []
}
```

## Phase 4 — Build matching plan

For each question unit, rank candidate answer sections using these signals (strongest first):

| Signal | Weight |
|--------|--------|
| Same exam/year marker | +0.40 |
| Same chapter or title match | +0.25 |
| Same question type | +0.20 |
| Numbering compatibility | +0.10 |
| Lexical overlap (poem/passage names) | +0.05 |

Write `matching_plan.json`:
```json
{
  "project": "MyProject",
  "units": [
    {
      "unit_id": "unit001",
      "title": "1 狼",
      "question_count_estimate": 5,
      "candidates": [
        {"answer_section_id": "ans_001", "rank": 1, "score": 0.65, "title": "1狼"},
        {"answer_section_id": "ans_002", "rank": 2, "score": 0.20, "title": "2陋室铭"}
      ],
      "selected_candidate": "ans_001",
      "status": "planned"
    }
  ]
}
```

## Phase 5 — Extract QA pairs (sliding-window)

### Preamble: survey both documents before any extraction window opens

Before any Read for extraction, the agent must know the anchor layout of both `full.md` files. This is fast and saves many conservative windows later. Two Grep calls:

```
Grep(pattern="^(# \\d+[.．]|# 第\\d+篇|[一二三四五六七八九十]+、|# 主题[一二三四五六七八九十]|# 课标|# 课外|# 专题)",
     path="work/parsed/questions/full.md",
     output_mode="content", -n=true, head_limit=400)

Grep(pattern="^(\\d+[.．]\\s*[（(]|[一二三四五六七八九十]+、\\s*\\d+[.．])",
     path="work/parsed/answers/full.md",
     output_mode="content", -n=true, head_limit=400)
```

(Adapt the patterns to the actual corpus — the `matching_plan.json` already tells you what anchor shapes to expect.)

Read both grep outputs side by side. You now have a compact two-column map: `unit_N starts at Q line X, its answer block starts at A line Y`. This map is what lets you size windows correctly — you read *between anchors*, not a fixed N lines on either side.

**Scripts are permitted for this survey.** A script (or bundled Grep call) that only lists anchors and line numbers is exactly what survey scripts are for. What scripts must not do is pair the anchors together or extract content from between them — that is the agent's job.

### Per-unit extraction (inner loop)

For each unit in the current batch:

1. **Read question window**: from the unit's Q anchor to the next Q anchor. Use `offset=start_line, limit=end_line-start_line`. Don't cap at 30 lines — follow the natural unit boundary.

2. **Identify individual questions**: Find numbered sub-questions (1., 2., 3. etc.), their types, options.

3. **Read answer window**: from the unit's A anchor to the next A anchor.

4. **Pair each question to its answer**:
   - For choice questions: find "参考答案 X" or "故选X" patterns, or the letter following "N.(分)" in poetry-style one-line answers.
   - For short answer: find the answer text after the sub-question number (skip "三段式解析"/"据题精析"/"解题思路" boilerplate).
   - For translation: find the translated text after "参考答案" or `N.(X分)`.

5. **Write immediately**: Save `chapters/{unit_id}_qa.jsonl` after each unit.

6. **Update progress**: Mark unit as completed in `progress.json`.

**If answer window is insufficient**: Widen by 30 lines (not 15) and re-read. If still insufficient after one expansion, mark remaining questions as `needs_review` and move on — don't get stuck.

### The batched sliding-window workflow (critical for scale)

When a corpus has 50+ units, do NOT process one unit per conversation turn — you will run out of context and motivation long before the end, and the temptation to write an extractor will be enormous. Instead:

**Two-message cycle, 5–15 units per cycle:**

- **Message N — one or two wide reads.** In a single tool-call block, Read a 100–250 line Q slab covering 5–10 units, and one matching 40–150 line A slab covering the same units. That's **2–4 Read calls per message**, not 10–20. You see all of those units' question and answer content together.
- **Message N+1 — parallel writes.** In one tool-call block, issue a Write for each of the 5–10 units' JSONL files. They all hit disk together.
- **Message N+2** — start the next batch.

Three benefits:
1. **Wall-clock throughput**: 5–10 units finish per two-message cycle instead of 1–3.
2. **Context efficiency**: a single 200-line read replaces ten 20-line reads. You carry one coherent chunk of document in mind, not ten disconnected slivers.
3. **Resume-safety**: each JSONL file is a complete record of that unit. Mid-batch failure loses at most a handful.

A 77-unit corpus completes in **~10 two-message cycles** with this approach (down from ~25 with narrow 15–30 line windows). Total bytes read over the whole Phase 5 is typically 200–400 KB, not 2–4 MB of repeated micro-reads.

### Sizing the batch and the slab

Use the survey map from the preamble. Group adjacent units whose Q line ranges sum to ≤ 250 lines and whose A line ranges sum to ≤ 150 lines. That's your batch. Common shapes:

- **Small units** (poems, 2–3 sub-questions each, ~15–25 Q lines each, ~2–5 A lines each): batch 8–15 units, one 150–250 line Q read + one 40–80 line A read.
- **Medium units** (prose pieces, 4–5 sub-questions, ~50 Q lines, ~15 A lines): batch 4–6 units, one 150–250 line Q read + one 60–100 line A read.
- **Large or messy units** (multi-exam-block prose with OCR damage, >80 Q lines): batch 1–3 units so you can focus; widen reads as needed.

**If a slab would cross a major section boundary** (e.g. moving from 课标 to 课外): don't — stop the batch at the boundary and start a fresh batch in the new section. Mixing sections in one read confuses the answer-format detection (see Field lessons: *Per-section answer format variance*).

### Unit IDs with suffixes

If one logical unit contains multiple exam blocks that each have their own 1-5 sub-questions (common for classical prose with 一材多设问 repeat coverage), emit separate JSONL files per exam block: `prose_009a_qa.jsonl`, `prose_009b_qa.jsonl`, `prose_009c_qa.jsonl`. Each file's records use an `id` that embeds the suffix (`prose_009a_q1`, `prose_009b_q1`, ...). This keeps the matching plan 1-to-1 per exam block, which is the level at which answers actually align.

## Phase 6 — Assemble, validate, publish

```bash
python3 scripts/qa-validate.py \
  --input QA/${PROJECT_NAME}/work/output/chapters \
  --output QA/${PROJECT_NAME}/work/output/qa_pairs.jsonl \
  --validate
```

Then publish:
```bash
cp QA/${PROJECT_NAME}/work/output/qa_pairs.jsonl \
   QA/${PROJECT_NAME}/${PROJECT_SLUG}-final-qa-pairs.jsonl
```

Update `progress.json` to `status: "complete"`.

## Artifact contracts

These artifacts are the memory system. If they're missing or stale, the workflow is not resumable.

| Artifact | Location | Required by |
|----------|----------|-------------|
| `progress.json` | `work/output/` | All phases (resume checkpoint) |
| `phase2_manifest.json` | `work/output/` | Phase 2+ (parsing record) |
| `structure_index.json` | `work/output/` | Phase 3+ (document map) |
| `matching_plan.json` | `work/output/` | Phase 4+ (unit→section mapping) |
| `{unit}_qa.jsonl` | `work/output/chapters/` | Phase 5+ (per-unit QA records) |
| `review_queue.jsonl` | `work/output/` | Phase 6 (uncertain matches) |
| `qa_pairs.jsonl` | `work/output/` | Phase 6 (assembled internal output) |
| Final JSONL | project root | Delivery (user-facing file) |

## Field lessons (from real production runs)

1. **Numbered lines ≠ questions**: Teaching corpora contain numbered instructions, sublists, OCR noise like `l6.` — distinguish from actual question prompts
2. **Option parsing is a quality gate**: If A/B/C/D can't be cleanly split, downgrade confidence
3. **OCR drops answer letters**: "参考答案" on one line, letter on next line or missing. Recovery: search for "故选X" in 据题精析
4. **Duplicate OCR from facing pages**: Physical book scans produce near-identical content. Deduplicate during structure indexing
5. **Answer sections ≠ question units**: Many-to-many relationship. One answer section may cover multiple units
6. **Structure index must cover full document**: Partial coverage = entire sections without matching plans
7. **Trustworthy > complete**: A higher unanswered count with correct answers beats a lower count with wrong answers

### Per-section answer format variance

A single corpus commonly contains multiple answer-block shapes. Detect the section, then apply the matching parser mentally:

- **Poetry, standard curriculum** (e.g. 课标古诗词): ONE LINE per poem, subparts inline — `1.(1)(X分)...(2)(Y分)...(3)(Z分)...`. The poem number keys the block.
- **Poetry, extracurricular** (e.g. 课外古诗词, organized by 主题): MULTI-LINE block per item, header line `一、1.(X分)...` then `2.(Y分)...`, `3.(Z分)...` on their own lines. The Chinese ordinal keys the block.
- **Poetry, comparative** (e.g. 古诗词比较鉴赏): mixed. Usually `N.(X分)...(1)(a分)...(2)(b分)...` — one line per compare-item like standard poetry, but the number is the compare-set index.
- **Classical prose** (e.g. 课标文言文): MULTI-LINE block per prose piece, Chinese-ordinal header `一、1.(X分)`. The ordinal typically runs continuously across the whole section (up to `二十六、` and beyond in large corpora).

Agents should determine the section from surrounding headers (`# 课标古诗词曲鉴赏`, `# 课标文言文` etc.) before deciding which shape to expect. A single regex for all shapes will mis-parse at least one.

### Many-to-one prose structure (unit ID suffixes)

Some prose pieces carry multiple exam blocks in the question document — e.g. `第9篇桃花源记` with three separate exam-year blocks numbered `九、`, `十、`, `十一、`. The matching plan cannot be 1:1. Emit `prose_009a`, `prose_009b`, `prose_009c` as separate units, each with its own JSONL file and its own 1-5 sub-questions. The answer document will have three corresponding `九、1.`, `十、1.`, `十一、1.` blocks — map them by position within the prose piece's answer region.

### OCR failure modes and recovery patterns

These are real failures seen in the Wanwei run; each has a concrete recovery recipe:

| Failure mode | Signal | Recovery |
|-------------|--------|----------|
| Sub-question prompt dropped, options present | Q window shows `A．... B．... C．... D．...` with no prompt above | Synthesize a reasonable prompt from the 解析's hint ("本题考查一词多义" etc.), keep the A/B/C/D and the answer letter, set `needs_review: true` |
| Option letter dropped (e.g. no `C．` prefix) | Answer letter doesn't match `options` keys during validation | Recover the option text from the line that lost its prefix (it will be wedged between the previous option and the next). Add it to `options` under the missing key; set `needs_review: true` |
| Chinese ordinal dropped | `十、` becomes `$+$` or an empty marker | Fall back to position-based detection: the Nth unprefixed exam-intro line after the previous Chinese ordinal is ordinal N |
| Same numeric marker appears twice in one unit | Two `1.` lines in the Q window | Check whether the second `1.` begins a new exam block. If yes, split the unit (use ID suffixes). If no, dedupe — keep the first |
| Question/answer text interleaved across OCR page breaks | Options from unit N appear inside unit N+1's window | Read a wider window that spans the OCR boundary (start 10 lines earlier, end 10 lines later). Assign content based on the anchor that appears FIRST in the wider window |

### Answer window sanitization

Answer blocks commonly contain auxiliary content that must not appear in the final `answer` or `explanation` fields:

- `【解析】...` → **move** to `explanation`.
- `【参考译文】...` → **drop** unless the question type is `classical_translation` and this IS the answer.
- `# 万唯原创`, `# 解题思路`, `# 类题通法`, `# 知识拓展`, `# 审题指导`, `# 易错点拨`, `# 解题技巧` → skip; these are tutorial content aimed at the student.
- `示例一` / `示例二` / `示例三` → **preserve all of them** in the answer, concatenated. They are alternative acceptable answers, not duplicates.

### Trust-but-verify for `single_choice`

After assigning `question_type: "single_choice"` and extracting an `answer` letter, cross-check that the letter appears as a key in `options`. If it doesn't (e.g. `answer: "C"` but `options` only has `{A, B, D}`), two explanations are likely:

1. OCR dropped the option letter prefix (handle via the recovery recipe above).
2. Or — more common — the `options` dict was built from the wrong sub-question. The options may actually belong to a different sub-question earlier in the window. In that case, downgrade `question_type` to `short_answer`, clear `options` from the record, and preserve the original answer text as a short answer.

### Subagent delegation is fragile

Subagent batches can accelerate Phase 5, but they fail in predictable bursts — upstream 500 errors, rate limits, intermittent API issues all affect parallel subagent launches simultaneously. Treat subagents as an optimization, not a dependency:

- Always launch subagents with `run_in_background: true` so a failure doesn't block the main agent.
- If a subagent batch fails, the main agent falls back to processing those units itself using the batched sliding-window cycle.
- Never structure the workflow so that *all* remaining work is in subagent hands; the main agent must be prepared to finish any unit personally.

### Question type vocabulary

`QA_SCHEMA.md` defines a fixed type vocabulary. `qa-validate.py` warns on anything outside it. The fixed types include: `single_choice`, `multiple_choice`, `short_answer`, `fill_blank`, `true_false`, `classical_translation`, `essay`, `case_analysis`, `teaching_design`, `error_correction`, `sentence_correction`, `material_analysis`, `calculation`.

Chinese-literature instructional sub-types that do NOT have a dedicated schema slot — notably `解释加点词` (word-meaning explanations) and `断句` (classical punctuation) — should map to `short_answer`. Inventing a new type string ("word_meaning", "classical_punctuation") triggers validator warnings for every such record and does not help downstream consumers, since they cannot be expected to know an ad-hoc vocabulary.

