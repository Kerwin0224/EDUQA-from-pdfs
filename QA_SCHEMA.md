# QA Extraction JSONL Schema

## Design stance

Use a **stable core schema** with **optional provenance fields**.

The core schema keeps downstream consumers simple. The provenance fields make the extraction pipeline auditable and resumable.

## Core required fields

```json
{
  "id": "string",
  "exam": "string",
  "question_number": "string",
  "question_type": "string",
  "question_text": "string",
  "answer": "any|null",
  "match_confidence": "high|medium|low"
}
```

### Field meanings

- `id`: globally unique identifier inside the dataset
- `exam`: exam / paper / chapter scope identifier
- `question_number`: the visible number or sub-number, such as `1`, `16`, `17(1)`
- `question_type`: semantic type, such as `single_choice`, `case_analysis`, `teaching_design`
- `question_text`: the full question content, including materials, options, and subprompts when appropriate
- `answer`: string, object, or `null` when no reliable answer was found
- `match_confidence`: confidence in the question-answer pairing, not in the OCR itself

## Common recommended fields

```json
{
  "options": {"A": "...", "B": "..."},
  "explanation": "string|null",
  "score": 3,
  "source_unit_id": "2012_h2_choice",
  "answer_section_id": "ans_2012_h2",
  "match_method": "chapter+number",
  "needs_review": false
}
```

These are optional but strongly recommended for production runs.

## Recommended type vocabulary

Common values:

- `single_choice`
- `multiple_choice`
- `fill_blank`
- `true_false`
- `short_answer`
- `essay`
- `case_analysis`
- `teaching_design`
- `classical_translation`
- `error_correction`
- `sentence_correction`
- `material_analysis`
- `calculation`

Do not invent many near-duplicate labels unless the downstream use case truly needs them.

## Answer field guidance

### Simple answer

Use a string for:

- objective answers (`"B"`)
- short textual answers
- full paragraph answers when no internal structure is needed

### Structured answer

Use an object for:

- multi-part teaching design responses
- case analyses split by dimension
- answers with several named subparts

### Missing answer

Use `null` when:

- the question was extracted correctly
- no reliable answer could be matched
- the record is surfaced for later review

If `answer` is `null`, strongly consider setting `needs_review: true`.

---

## Valid JSONL examples

### Example 1 — single choice

```jsonl
{"id":"2012_h2_q1","exam":"2012_h2","question_number":"1","question_type":"single_choice","question_text":"教学泰戈尔的《金色花》时，教师推荐另外几篇有关母爱的作品，建议学生比较阅读。下列作品中不适合推荐的是（）。\nA. 冰心《纸船》\nB. 孙犁《芦花荡》\nC. 孟郊《游子吟》\nD. 史铁生《秋天的怀念》","options":{"A":"冰心《纸船》","B":"孙犁《芦花荡》","C":"孟郊《游子吟》","D":"史铁生《秋天的怀念》"},"answer":"B","explanation":"题干要求选择与母爱主题不匹配的作品。《芦花荡》主要是抗战叙事，不属于母爱主题作品。","score":3,"source_unit_id":"2012_h2_choice","answer_section_id":"ans_2012_h2","match_method":"chapter+number","match_confidence":"high","needs_review":false}
```

### Example 2 — short answer

```jsonl
{"id":"2012_h2_q16","exam":"2012_h2","question_number":"16","question_type":"short_answer","question_text":"作者写蝉，先抑后扬，抑在哪里？扬在何处？一抑一扬表达了作者怎样的思想感情？","answer":"先写蝉的聒噪令人心烦，又写病蝉的微小和病弱，这是抑。之后转向蝉短暂却努力活着的生命状态，这是扬。全文借此表达即使生命短暂也应认真面对和珍惜生命的感悟。","explanation":null,"score":10,"source_unit_id":"2012_h2_subjective","answer_section_id":"ans_2012_h2_subjective","match_method":"local-sequential","match_confidence":"high","needs_review":false}
```

### Example 3 — teaching design with structured answer

```jsonl
{"id":"2012_h2_q17","exam":"2012_h2","question_number":"17","question_type":"teaching_design","question_text":"根据上述材料，确定本篇课文的教学目标并说明确定的依据。","answer":{"objectives":["有感情地朗读课文并整体把握内容。","理解文本主题与表达手法。","能够结合文本特点设计学习活动。"],"basis":["课程标准对阅读与表达能力的要求。","教材文本的主题、体裁与教学重点。","学生现有认知基础与学习难点。"]},"explanation":null,"score":20,"source_unit_id":"2012_h2_subjective","answer_section_id":"ans_2012_h2_subjective","match_method":"same-exam+same-type","match_confidence":"high","needs_review":false}
```

### Example 4 — unanswered but preserved record

```jsonl
{"id":"2012_h2_q11","exam":"2012_h2","question_number":"11","question_type":"single_choice","question_text":"阅读《孔乙己》的教学实录（节选），按要求答题。对画线部分的分析，不准确的是（）。","options":{"A":"...","B":"...","C":"...","D":"..."},"answer":null,"explanation":null,"source_unit_id":"2012_h2_choice","answer_section_id":"ans_2012_h2","match_method":"candidate-found-but-no-local-answer","match_confidence":"low","needs_review":true}
```

---

## Schema rules

1. Use **one JSON object per line**.
2. Write JSONL with `json.dumps(..., ensure_ascii=False)`.
3. Preserve `answer: null` when no reliable match exists; do not silently drop the question.
4. Keep `id` unique across the full output.
5. For choice questions, `options` should usually be present and the answer should usually be one of the option keys.
6. Extra fields are allowed if they improve provenance and do not break downstream consumption.

## Suggested ID pattern

Use a deterministic pattern such as:

```text
{exam}_q{question_number}
```

If numbering restarts within the same exam, extend the ID with unit/type context, for example:

```text
{exam}_{source_unit_id}_q{question_number}
```

If duplicate visible numbers still collide after unit/type disambiguation, add a deterministic suffix:

```text
{exam}_{source_unit_id}_q{question_number}_2
```

and mark the record `needs_review: true`.

## Validation stance

The bundled validator should treat:

- missing core fields as errors
- invalid JSON as errors
- duplicate IDs as errors
- `answer: null` as a review-worthy condition, not as a structural error
