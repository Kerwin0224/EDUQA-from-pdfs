#!/usr/bin/env bash
# mineru-batch.sh — Batch submit PDF chunks to MinerU API and collect results
# Usage: mineru-batch.sh <input_dir_or_file> --output <dir> [--model <m>] [--ocr] [--language <lang>]
#
# Submits all PDF files in a directory (or a single file) to MinerU,
# waits for all tasks to complete, and downloads/extracts the results.

set -euo pipefail

# ─── Configuration ─────────────────────────────────────────────
TOKEN_FILE="${MINERU_TOKEN_FILE:-$HOME/.config/mineru/token}"
BASE_URL="${MINERU_API_BASE:-https://mineru.net/api/v4}"
POLL_INTERVAL="${MINERU_POLL_INTERVAL:-10}"
MAX_POLL="${MINERU_MAX_POLL:-720}"  # 2 hours max

# ─── Defaults ──────────────────────────────────────────────────
MODEL="hybrid"
OCR=false
LANGUAGE="ch"
OUTPUT_DIR=""
EXTRACT=true
ENABLE_FORMULA=true
ENABLE_TABLE=true

# ─── Colors ────────────────────────────────────────────────────
if [[ -t 1 ]]; then
    GREEN='\033[0;32m'; YELLOW='\033[0;33m'; RED='\033[0;31m'
    CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
else
    GREEN=''; YELLOW=''; RED=''; CYAN=''; BOLD=''; NC=''
fi

log()   { echo -e "${CYAN}>>>${NC} $*"; }
warn()  { echo -e "${YELLOW}warn${NC}  $*" >&2; }
error() { echo -e "${RED}err${NC}  $*" >&2; exit 1; }
ok()    { echo -e "${GREEN}ok${NC}   $*"; }

# ─── Check dependencies ───────────────────────────────────────
for cmd in curl jq; do
    command -v "$cmd" &>/dev/null || error "$cmd is required but not installed"
done

# ─── Check token ───────────────────────────────────────────────
if [[ ! -f "$TOKEN_FILE" ]]; then
    error "Token not found at $TOKEN_FILE\n  Get one at: https://mineru.net/apiManage/token\n  Then: mkdir -p ~/.config/mineru && echo 'YOUR_TOKEN' > $TOKEN_FILE && chmod 600 $TOKEN_FILE"
fi
TOKEN=$(cat "$TOKEN_FILE")
AUTH_HEADER="Authorization: Bearer $TOKEN"

# ─── Parse args ────────────────────────────────────────────────
INPUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --output) OUTPUT_DIR="$2"; shift 2 ;;
        --model) MODEL="$2"; shift 2 ;;
        --ocr) OCR=true; shift ;;
        --no-formula) ENABLE_FORMULA=false; shift ;;
        --no-table) ENABLE_TABLE=false; shift ;;
        --language) LANGUAGE="$2"; shift 2 ;;
        --no-extract) EXTRACT=false; shift ;;
        -h|--help)
            echo "Usage: mineru-batch.sh <input_dir_or_file> --output <dir> [options]"
            echo ""
            echo "Options:"
            echo "  --output <dir>     Output directory (required)"
            echo "  --model <m>        Model: hybrid (default), pipeline, vlm"
            echo "  --ocr              Enable OCR mode"
            echo "  --no-formula       Disable formula recognition"
            echo "  --no-table         Disable table recognition"
            echo "  --language <lang>  Document language (default: ch)"
            echo "  --no-extract       Don't auto-extract zips"
            exit 0 ;;
        -*) error "Unknown option: $1" ;;
        *) INPUT="$1"; shift ;;
    esac
done

[[ -z "$INPUT" ]] && error "No input provided. Usage: mineru-batch.sh <dir_or_file> --output <dir>"
[[ -z "$OUTPUT_DIR" ]] && error "Output directory required (--output)"

# ─── Collect input files ──────────────────────────────────────
FILES=()
if [[ -d "$INPUT" ]]; then
    while IFS= read -r f; do
        FILES+=("$f")
    done < <(find "$INPUT" -maxdepth 1 -name "*.pdf" -type f | sort)
elif [[ -f "$INPUT" ]]; then
    FILES+=("$INPUT")
else
    error "Input not found: $INPUT"
fi

[[ ${#FILES[@]} -eq 0 ]] && error "No PDF files found in $INPUT"

log "Found ${#FILES[@]} PDF file(s) to process"

# ─── Upload all files via batch endpoint ───────────────────────
log "Requesting upload URLs..."

# Build batch upload request
UPLOAD_BODY=$(jq -n \
    --argjson ocr "$OCR" \
    --arg model "$MODEL" \
    --argjson formula "$ENABLE_FORMULA" \
    --argjson table "$ENABLE_TABLE" \
    --arg language "$LANGUAGE" \
    '{files: []}')

for i in "${!FILES[@]}"; do
    FILENAME=$(basename "${FILES[$i]}")
    UPLOAD_BODY=$(echo "$UPLOAD_BODY" | jq \
        --arg name "$FILENAME" \
        --argjson ocr "$OCR" \
        --arg model "$MODEL" \
        --argjson formula "$ENABLE_FORMULA" \
        --argjson table "$ENABLE_TABLE" \
        --arg language "$LANGUAGE" \
        '.files += [{
            name: $name,
            is_ocr: $ocr,
            model_version: $model,
            enable_formula: $formula,
            enable_table: $table,
            language: $language
        }]')
done

RESP=$(curl -s -X POST "$BASE_URL/file-urls/batch" \
    -H "$AUTH_HEADER" \
    -H "Content-Type: application/json" \
    -d "$UPLOAD_BODY")

RESP_CODE=$(echo "$RESP" | jq -r '.code // 0')
if [[ "$RESP_CODE" != "0" ]]; then
    RESP_MSG=$(echo "$RESP" | jq -r '.msg // "unknown error"')
    error "Batch upload request failed ($RESP_CODE): $RESP_MSG"
fi

BATCH_ID=$(echo "$RESP" | jq -r '.data.batch_id')
UPLOAD_URLS=()
for i in "${!FILES[@]}"; do
    URL=$(echo "$RESP" | jq -r ".data.file_urls[$i]")
    UPLOAD_URLS+=("$URL")
done

ok "Got batch ID: $BATCH_ID"

# ─── Upload files ─────────────────────────────────────────────
log "Uploading files..."
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
UPLOAD_SCRIPT="$SCRIPT_DIR/mineru_upload.py"

if [[ ! -f "$UPLOAD_SCRIPT" ]]; then
    error "Upload script not found: $UPLOAD_SCRIPT"
fi

for i in "${!FILES[@]}"; do
    FILENAME=$(basename "${FILES[$i]}")
    log "  Uploading $FILENAME..."

    # Use Python requests library for reliable OSS presigned URL upload
    HTTP_CODE=$(python3 "$UPLOAD_SCRIPT" "${FILES[$i]}" "${UPLOAD_URLS[$i]}")

    if [[ "$HTTP_CODE" == "200" ]]; then
        ok "  Uploaded $FILENAME (HTTP $HTTP_CODE)"
    else
        error "  Upload failed for $FILENAME (HTTP $HTTP_CODE)"
    fi
done

ok "All files uploaded. Waiting for extraction..."

# ─── Poll for results ─────────────────────────────────────────
attempt=0
while [[ $attempt -lt $MAX_POLL ]]; do
    ((attempt++))

    RESULT=$(curl -s "$BASE_URL/extract-results/batch/$BATCH_ID" \
        -H "$AUTH_HEADER")

    ITEMS=$(echo "$RESULT" | jq -c '.data.extract_result[]')
    TOTAL=$(echo "$ITEMS" | wc -l | tr -d ' ')
    DONE=$(echo "$RESULT" | jq '[.data.extract_result[] | select(.state == "done")] | length')
    FAILED=$(echo "$RESULT" | jq '[.data.extract_result[] | select(.state == "failed")] | length')

    log "Progress: $DONE/$TOTAL done, $FAILED failed (attempt $attempt/$MAX_POLL)"

    # Check if all done
    if [[ "$DONE" -eq "$TOTAL" ]]; then
        ok "All tasks completed!"
        break
    fi

    # Check for failures
    if [[ "$FAILED" -gt 0 ]]; then
        FAILED_INFO=$(echo "$ITEMS" | jq -r 'select(.state == "failed") | .name // "unknown"')
        warn "Failed tasks: $FAILED_INFO"
    fi

    # Check if all done or failed
    REMAINING=$(( TOTAL - DONE - FAILED ))
    if [[ "$REMAINING" -eq 0 ]]; then
        ok "All tasks finished (some failed)."
        break
    fi

    sleep "$POLL_INTERVAL"
done

if [[ $attempt -ge $MAX_POLL ]]; then
    error "Timed out after $((MAX_POLL * POLL_INTERVAL)) seconds"
fi

# ─── Download and extract results ─────────────────────────────
mkdir -p "$OUTPUT_DIR"

ITEM_INDEX=0
echo "$ITEMS" | while IFS= read -r item; do
    STATE=$(echo "$item" | jq -r '.state')
    NAME=$(echo "$item" | jq -r '.name // "file"')
    ITEM_INDEX=$((ITEM_INDEX + 1))

    if [[ "$STATE" != "done" ]]; then
        warn "Skipping $NAME (state: $STATE)"
        continue
    fi

    ZIP_URL=$(echo "$item" | jq -r '.full_zip_url')
    BASENAME="${NAME%.*}"
    ZIP_FILE="$OUTPUT_DIR/${BASENAME}_result.zip"

    log "Downloading $NAME..."
    curl -s -o "$ZIP_FILE" "$ZIP_URL"
    ok "Downloaded: $ZIP_FILE"

    if [[ "$EXTRACT" == true ]]; then
        EXTRACT_DIR="$OUTPUT_DIR/$BASENAME"
        mkdir -p "$EXTRACT_DIR"
        unzip -qo "$ZIP_FILE" -d "$EXTRACT_DIR"
        ok "Extracted to: $EXTRACT_DIR"

        # Show markdown file location if found
        MD_FILE=$(find "$EXTRACT_DIR" -name "*.md" -type f | head -1)
        if [[ -n "$MD_FILE" ]]; then
            ok "Markdown: $MD_FILE"
        fi
    fi
done

ok "Batch extraction complete. Results in: $OUTPUT_DIR"
