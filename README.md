# qa-from-pdfs

A Claude skill that turns a **paired question-PDF + answer-PDF** into a **validated QA JSONL** — one row per question, with trustworthy question↔answer alignment, resume-safe artifacts on disk, and one obvious user-facing final file.

Built for the case where:

- The two PDFs have very different densities (sparse question pages, dense answer pages)
- Questions span page boundaries
- One answer section may cover many pages of questions
- Page count is large (100+ pages) or unknown ahead of time
- You want a production-style pipeline with resume points, not a one-shot extraction

Typical corpora: 习题册 + 答案册, textbook + answer key, exam bank + official solutions, board-exam prep material.

## What this skill does

Convert two PDFs into a single JSONL where each record is a grounded QA pair:

```json
{
  "id": "unit001_q1",
  "exam": "unit001",
  "question_number": "1",
  "question_type": "single_choice",
  "question_text": "...",
  "options": {"A": "...", "B": "...", "C": "...", "D": "..."},
  "answer": "B",
  "explanation": "...",
  "match_confidence": "high",
  "needs_review": false,
  "source_unit_id": "unit001",
  "answer_section_id": "ans_001"
}
```

See [`QA_SCHEMA.md`](./QA_SCHEMA.md) for the full schema.

## The method (hard rule)

**Pairing is done by the agent reading markdown in windows — never by a script.** Scripts in this repo do infrastructure only (init project, call MinerU, build signal indexes, validate and assemble the final JSONL). They produce a *map* of the document; the agent reads windows from that map and makes the pairing decisions.

This rule exists because the obvious shortcut — "write a Python regex extractor that loops over units and pairs them end-to-end" — has been tried on real corpora and fails the same way every time: options get bundled under wrong sub-questions, dropped option letters go unrecovered, duplicate numeric markers get deduped away, and every record ends up tagged `match_confidence: "medium"` because nothing was actually verified.

Full rationale and the positive pattern (batched sliding-window) are in [`SKILL.md`](./SKILL.md).

## Pipeline

| Phase | Goal | Output |
|-------|------|--------|
| 0 | Init project, verify PDFs | `progress.json` |
| 1 | Split oversized PDFs | `work/chunks/` |
| 2 | Parse with MinerU → markdown | `parsed/{questions,answers}/full.md` |
| 3 | Build structure index | `structure_index.json` |
| 4 | Build matching plan | `matching_plan.json` |
| 5 | Agent extracts QA pairs via batched sliding-window | `chapters/{unit}_qa.jsonl` |
| 6 | Assemble, validate, publish | `{slug}-final-qa-pairs.jsonl` |

## Install

Drop the repo into your Claude skills directory and the skill is available:

```bash
git clone <this-repo-url> ~/.claude/skills/qa-from-pdfs
```

Then invoke it from Claude Code with `/qa-from-pdfs` or simply describe the task ("take these two PDFs and pair them into a QA dataset") — the skill's description is tuned to trigger on that intent.

## Prerequisites

- **Claude Code** (or any agent that supports Claude skills)
- **Python 3.8+** with `requests` and `pyyaml`
- **MinerU API token** — get one at <https://mineru.net/apiManage/token>, then:
  ```bash
  mkdir -p ~/.config/mineru
  echo 'YOUR_TOKEN' > ~/.config/mineru/token
  chmod 600 ~/.config/mineru/token
  ```

No other API keys are required. The token is read only from the file above — nothing is hardcoded in the repo.

## Directory layout produced by a run

```text
resources/{ProjectName}/          # your input PDFs (read-only)
  questions.pdf
  answers.pdf

QA/{ProjectName}/
  {slug}-final-qa-pairs.jsonl     # the ONE file the run is optimized to deliver
  work/
    parsed/{questions,answers}/full.md
    output/
      progress.json               # resume checkpoint
      structure_index.json
      matching_plan.json
      chapters/{unit}_qa.jsonl    # per-unit records, written incrementally
      qa_pairs.jsonl
      review_queue.jsonl
```

## Repo contents

- [`SKILL.md`](./SKILL.md) — the agent-facing skill specification (the file Claude reads)
- [`QA_SCHEMA.md`](./QA_SCHEMA.md) — JSONL schema with examples
- [`references/operations.md`](./references/operations.md) — per-phase runbook and field lessons
- [`references/mineru-api-guide.md`](./references/mineru-api-guide.md) — MinerU API notes and known traps
- `scripts/` — infrastructure scripts (init, PDF split, MinerU wrapper, validator, audit)
- `agents/openai.yaml` — OpenAI agent metadata
- `evals/` — evaluation harness scaffold

## Contributing

This skill has been battle-tested on at least three corpora (Jiaozi, Yiben, Wanwei). Field lessons from each run live in `references/operations.md`. If you run it on a new corpus and discover a new failure mode, that file is the right place to document it.

## License

MIT — see [`LICENSE`](./LICENSE).
