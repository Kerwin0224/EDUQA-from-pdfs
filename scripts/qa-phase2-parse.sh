#!/usr/bin/env bash
# qa-phase2-parse.sh — Phase 2 parser for qa-from-pdfs
#
# Responsibilities:
# - call the batch MinerU helper (cloud API)
# - concatenate markdown into parsed/questions/full.md and parsed/answers/full.md
# - write output/phase2_manifest.json
#
# This skill has one canonical Phase 2 method: MinerU cloud batch API.

set -euo pipefail

MODEL="hybrid"
OCR=false
LANGUAGE="ch"
SKIP_PARSE=false
PROJECT_ROOT="${QA_PROJECT_ROOT:-$(pwd)}"
PROJECT_NAME=""

if [[ -t 1 ]]; then
    GREEN='\033[0;32m'; YELLOW='\033[0;33m'; RED='\033[0;31m'
    CYAN='\033[0;36m'; NC='\033[0m'
else
    GREEN=''; YELLOW=''; RED=''; CYAN=''; NC=''
fi

log()   { echo -e "${CYAN}>>>${NC} $*"; }
warn()  { echo -e "${YELLOW}warn${NC}  $*" >&2; }
error() { echo -e "${RED}err${NC}  $*" >&2; exit 1; }
ok()    { echo -e "${GREEN}ok${NC}   $*"; }

usage() {
    cat <<EOF
Usage: qa-phase2-parse.sh <ProjectName> [options]

Options:
  --model <m>         MinerU model (default: hybrid)
  --ocr               Enable OCR
  --language <lang>   MinerU language code (default: ch)
  --project-root <p>  QA-Generation root (default: current directory)
  --skip-parse        Do not rerun parsing; only refresh phase2_manifest.json from existing outputs
  -h, --help          Show this help
EOF
    exit 0
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --model) MODEL="$2"; shift 2 ;;
        --ocr) OCR=true; shift ;;
        --language) LANGUAGE="$2"; shift 2 ;;
        --project-root) PROJECT_ROOT="$2"; shift 2 ;;
        --skip-parse) SKIP_PARSE=true; shift ;;
        -h|--help) usage ;;
        -*) error "Unknown option: $1" ;;
        *) if [[ -z "$PROJECT_NAME" ]]; then PROJECT_NAME="$1"; shift; else error "Unexpected argument: $1"; fi ;;
    esac
done

[[ -z "$PROJECT_NAME" ]] && error "ProjectName is required. Use -h for help."

SOURCE_DIR="${PROJECT_ROOT}/resources/${PROJECT_NAME}"
QUESTION_PDF="${SOURCE_DIR}/questions.pdf"
ANSWER_PDF="${SOURCE_DIR}/answers.pdf"

PROJECT_DIR="${PROJECT_ROOT}/QA/${PROJECT_NAME}"
WORK_DIR="${PROJECT_DIR}/work"
QUESTION_CHUNKS="${WORK_DIR}/chunks/questions"
ANSWER_CHUNKS="${WORK_DIR}/chunks/answers"
QUESTION_PARSED="${WORK_DIR}/parsed/questions"
ANSWER_PARSED="${WORK_DIR}/parsed/answers"
OUTPUT_DIR="${WORK_DIR}/output"
PHASE2_MANIFEST="${OUTPUT_DIR}/phase2_manifest.json"
PROGRESS_FILE="${OUTPUT_DIR}/progress.json"

[[ -d "$PROJECT_DIR" ]] || error "Project dir not found: $PROJECT_DIR (run init-project.sh first)"
mkdir -p "$QUESTION_PARSED" "$ANSWER_PARSED" "$OUTPUT_DIR"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BATCH_SCRIPT="${SCRIPT_DIR}/mineru-batch.sh"

run_parse() {
    [[ -x "$BATCH_SCRIPT" || -f "$BATCH_SCRIPT" ]] || error "Missing mineru-batch.sh at $BATCH_SCRIPT"

    local q_input="$QUESTION_CHUNKS"
    local a_input="$ANSWER_CHUNKS"

    if [[ ! -d "$QUESTION_CHUNKS" ]] || [[ -z "$(find "$QUESTION_CHUNKS" -maxdepth 1 -name '*.pdf' -type f -print -quit 2>/dev/null)" ]]; then
        q_input="$QUESTION_PDF"
    fi
    if [[ ! -d "$ANSWER_CHUNKS" ]] || [[ -z "$(find "$ANSWER_CHUNKS" -maxdepth 1 -name '*.pdf' -type f -print -quit 2>/dev/null)" ]]; then
        a_input="$ANSWER_PDF"
    fi

    [[ -e "$q_input" ]] || error "Question parse input not found: $q_input"
    [[ -e "$a_input" ]] || error "Answer parse input not found: $a_input"

    local ocr_flag=()
    if [[ "$OCR" == true ]]; then
        ocr_flag+=(--ocr)
    fi

    log "Phase 2: MinerU cloud batch parse"
    "$BATCH_SCRIPT" "$q_input" --output "$QUESTION_PARSED" --model "$MODEL" "${ocr_flag[@]}" --language "$LANGUAGE"
    "$BATCH_SCRIPT" "$a_input" --output "$ANSWER_PARSED" --model "$MODEL" "${ocr_flag[@]}" --language "$LANGUAGE"
}

concat_markdown() {
    # Concatenate all chunk markdown files into a single full.md.
    #
    # CRITICAL: the output file $full_md usually lives inside $src_dir, so we
    # MUST exclude it from the find results. Otherwise `cat` reads the output
    # file it is currently writing to, producing an unbounded self-referencing
    # loop (observed: 131GB in ~3 min).  We also write to a temp file and
    # atomically move into place so partial failures never leave a junk full.md.
    local src_dir="$1"
    local full_md="$2"

    local md_files
    md_files=$(find "$src_dir" -name '*.md' -type f ! -path "$full_md" | sort || true)
    [[ -n "$md_files" ]] || error "No markdown files found under $src_dir"

    local tmp_out
    tmp_out="$(mktemp "${full_md}.XXXXXX")"
    # shellcheck disable=SC2086
    echo "$md_files" | xargs cat > "$tmp_out"
    [[ -s "$tmp_out" ]] || { rm -f "$tmp_out"; error "Concatenated markdown is empty: $full_md"; }
    mv -f "$tmp_out" "$full_md"
}

update_progress_phase2() {
    [[ -f "$PROGRESS_FILE" ]] || return 0
    PROGRESS_FILE_ENV="$PROGRESS_FILE" \
    WORK_DIR_ENV="$WORK_DIR" \
    python3 - <<'PY'
import json
import os
from pathlib import Path

p = Path(os.environ["PROGRESS_FILE_ENV"])
data = json.loads(p.read_text(encoding="utf-8"))
data["current_phase"] = 2
data["last_completed_step"] = "phase2-parsed"
artifacts = data.setdefault("artifacts", {})
artifacts["phase2_manifest"] = f"{os.environ['WORK_DIR_ENV']}/output/phase2_manifest.json"
p.write_text(json.dumps(data, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY
}

write_manifest() {
    PROJECT_NAME_ENV="$PROJECT_NAME" \
    MODEL_ENV="$MODEL" \
    OCR_ENV="$OCR" \
    LANGUAGE_ENV="$LANGUAGE" \
    WORK_DIR_ENV="$WORK_DIR" \
    QUESTION_PDF_ENV="$QUESTION_PDF" \
    ANSWER_PDF_ENV="$ANSWER_PDF" \
    QUESTION_PARSED_ENV="$QUESTION_PARSED" \
    ANSWER_PARSED_ENV="$ANSWER_PARSED" \
    PHASE2_MANIFEST_ENV="$PHASE2_MANIFEST" \
    python3 - <<'PY'
import json
import os
from pathlib import Path

project = os.environ["PROJECT_NAME_ENV"]
model = os.environ["MODEL_ENV"]
ocr = os.environ["OCR_ENV"].lower() == "true"
language = os.environ["LANGUAGE_ENV"]
work_dir = Path(os.environ["WORK_DIR_ENV"])
question_pdf = Path(os.environ["QUESTION_PDF_ENV"])
answer_pdf = Path(os.environ["ANSWER_PDF_ENV"])
question_parsed = Path(os.environ["QUESTION_PARSED_ENV"]) / "full.md"
answer_parsed = Path(os.environ["ANSWER_PARSED_ENV"]) / "full.md"
phase2_manifest = Path(os.environ["PHASE2_MANIFEST_ENV"])

question_chunks = sorted(str(p) for p in (work_dir / "chunks" / "questions").glob("*.pdf"))
answer_chunks = sorted(str(p) for p in (work_dir / "chunks" / "answers").glob("*.pdf"))

manifest = {
    "project": project,
    "parser": {
        "tool": "qa-phase2-parse.sh",
        "model_version": model,
        "is_ocr": ocr,
        "language": language,
    },
    "inputs": {
        "question_pdf": str(question_pdf),
        "answer_pdf": str(answer_pdf),
    },
    "chunks": {
        "questions": question_chunks,
        "answers": answer_chunks,
    },
    "outputs": {
        "question_markdown": str(question_parsed),
        "answer_markdown": str(answer_parsed),
    },
    "status": "done" if question_parsed.exists() and answer_parsed.exists() else "pending",
}

phase2_manifest.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
PY
}

if [[ "$SKIP_PARSE" != true ]]; then
    run_parse
fi

# Idempotent resume: if full.md already exists and is non-empty, trust it and
# skip concat. Re-running concat is unnecessary and, historically, dangerous
# (the self-referencing bug — see concat_markdown()).
if [[ -d "$QUESTION_PARSED" ]]; then
    if [[ -s "$QUESTION_PARSED/full.md" ]]; then
        ok "Question full.md already exists ($(wc -l < "$QUESTION_PARSED/full.md") lines) — skipping concat"
    elif find "$QUESTION_PARSED" -name '*.md' -type f -print -quit >/dev/null 2>&1; then
        concat_markdown "$QUESTION_PARSED" "$QUESTION_PARSED/full.md"
    fi
fi
if [[ -d "$ANSWER_PARSED" ]]; then
    if [[ -s "$ANSWER_PARSED/full.md" ]]; then
        ok "Answer full.md already exists ($(wc -l < "$ANSWER_PARSED/full.md") lines) — skipping concat"
    elif find "$ANSWER_PARSED" -name '*.md' -type f -print -quit >/dev/null 2>&1; then
        concat_markdown "$ANSWER_PARSED" "$ANSWER_PARSED/full.md"
    fi
fi

write_manifest
update_progress_phase2

ok "Phase 2 manifest: $PHASE2_MANIFEST"
ok "Question markdown: $QUESTION_PARSED/full.md"
ok "Answer markdown: $ANSWER_PARSED/full.md"
