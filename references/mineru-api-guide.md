# MinerU API Guide

Use this file when Phase 2 parsing matters. It covers live API constraints, upload lessons, and the canonical parsing path for `qa-from-pdfs`.

Treat official MinerU docs as the source of truth and re-verify when the workflow depends on exact limits.

## Canonical parsing path

For `qa-from-pdfs`, Phase 2 uses the **MinerU Cloud batch API**:

1. obtain pre-signed upload URLs with `POST /api/v4/file-urls/batch`
2. upload each chunk via the pre-signed URL
3. poll `GET /api/v4/extract-results/batch/{batch_id}` until all files report `done`
4. download the returned result ZIPs, unpack markdown, and concatenate into `full.md`
5. record the run in `phase2_manifest.json`

This is the only documented Phase 2 method for this skill. `scripts/qa-phase2-parse.sh` wraps the flow.

## Current official facts to anchor on

Verified against official MinerU documentation via Context7 on **2026-04-17**.

### Standard extract task

Official docs for `POST /api/v4/extract/task` describe:

- **maximum file size:** 200MB
- **maximum page count:** 200 pages
- **daily high-priority quota:** 1,000 pages per account
- **direct file upload:** not supported on this endpoint

### Batch URL-based extract task

Official docs for `POST /api/v4/extract/task/batch` describe:

- **maximum 50 URLs per request**
- **maximum file size:** 200MB
- page limit is **not restated there** in the same way as the single-task docs, so do not assume a larger page limit unless you have separately verified it

### Batch local-file upload flow

Official docs for `POST /api/v4/file-urls/batch` describe:

- batch request for pre-signed upload URLs
- **maximum 50 files per request**
- after upload, extract tasks are submitted automatically
- upload URLs are valid for 24 hours

## Practical policy for this skill

Because limits vary across MinerU surfaces, this skill uses a **conservative chunking policy** unless current live docs have been verified for the exact path in use.

Recommended default:

- keep chunks under **190MB**
- keep chunks under **180 pages**

This leaves headroom below the documented 200-page standard-task limit and avoids surprises when the active endpoint is stricter than remembered.

## Why this matters

Do not hardcode old assumptions such as "600 pages is always safe". That may have been true for another plan or era, but the skill should not rely on stale memory.

---

## Upload lessons

### Use Python requests for pre-signed uploads

Direct `curl` uploads to some pre-signed OSS URLs may fail with HTTP 403. The bundled helper uses Python `requests` and is the safer default.

```python
import requests

with open(file_path, 'rb') as f:
    response = requests.put(presigned_url, data=f)
```

Do not set a custom `Content-Type` header unless the current API explicitly requires it.

### `file_urls` is an array of strings

For the batch local-file upload flow, the response contains direct URL strings, not nested objects.

Use:

- `data.batch_id`
- `data.file_urls[i]`

Not:

- `data.file_urls[i].url`

### Batch result polling endpoint

Use `GET /api/v4/extract-results/batch/{batch_id}` to inspect progress and download URLs.

The response contains per-file states such as:

- `waiting-file`
- `pending`
- `running`
- `done`
- `failed`
- `converting`

---

## OCR / language guidance

Common settings:

- `language: ch` for Chinese-dominant documents
- enable OCR only when needed or when the pages are scans
- start with the default/hybrid-style mode unless document quality clearly requires a more expensive vision-heavy route

If OCR quality is poor, re-run the smallest failing chunk rather than the whole corpus.

---

## Operational guidance for this skill

1. Verify the **current** MinerU surface before deciding chunk size.
2. If file size or page count is uncertain, inspect locally first.
3. If either PDF may exceed safe limits, split before upload.
4. Prefer conservative chunk sizes over one-shot uploads that may fail late.
5. Record the chosen limit assumptions in `QA/{ProjectName}/work/README.md` or the run logs if they materially affect the workflow.

## Skip-parse rule

If `work/parsed/questions/full.md` and `work/parsed/answers/full.md` already exist, do not re-run parsing. Refresh `phase2_manifest.json` with the current paths and continue from Phase 3. This is idempotent resumption, not an alternative method.

The `qa-phase2-parse.sh` script itself now honors this rule inside `--skip-parse`: if a non-empty `full.md` already exists for a side, it will skip the concat step as well (see the concat-loop lesson below).

---

## Field lessons (from real production runs)

### 1. The downloaded ZIP expands to `file/`, not the parsed dir directly

After MinerU completes, the helper downloads `file_result.zip` into `work/parsed/{questions|answers}/` and unpacks it. The unpacked layout is:

```
work/parsed/questions/
├── file_result.zip
└── file/
    ├── <uuid>_content_list.json
    ├── <uuid>_origin.pdf
    ├── full.md        ← the real markdown
    ├── images/
    └── layout.json
```

The skill expects `work/parsed/questions/full.md` at the parent level. For a single (un-chunked) PDF, this should just be a copy from `file/full.md`. Concatenation only matters when the PDF was chunked into multiple uploads.

### 2. Concatenation trap: self-referencing `cat` loops

If you concatenate chunk markdowns into a `full.md` that lives **inside the same directory you are scanning**, you MUST exclude the output file from the find. Otherwise:

```bash
# DANGEROUS — produces unbounded self-referencing cat loop
find "$src_dir" -name '*.md' | xargs cat > "$src_dir/full.md"
```

`>` truncates `full.md` first, but while `xargs cat` streams, it reaches `full.md`, starts reading the bytes just written, and appends them again — forever. Observed growth: 131 GB in ~3 min. The fix is either `! -path "$full_md"` in find, or writing to a temp file and `mv`-ing into place.

The bundled `concat_markdown` in `qa-phase2-parse.sh` now does both. If you write a custom concat, keep both guards.

### 3. `--skip-parse` must also skip concat on resume

Re-running concat on a valid existing `full.md` is not only wasteful — with an unpatched concat it is actively destructive (see lesson 2). The safe rule: if `full.md` is already present and non-empty, trust it and move on to Phase 3.

### 4. OCR + Chinese curriculum books works well on `hybrid` model

Wanwei (万唯中考·古诗词曲鉴赏) is a physical-book scan; `--ocr --language ch --model hybrid` returned clean markdown with preserved poem layouts, option letters (A/B/C/D), and the `# 七年级上册` / `# 八年级上册` unit headers we rely on for structure. No need to escalate to vision-heavy modes for this genre.

