#!/usr/bin/env bash
# pdf-split.sh — Split large PDFs into MinerU-safe chunks
# Usage: pdf-split.sh <input.pdf> [--output <dir>] [--max-pages <n>] [--max-size-mb <n>]
#
# Outputs chunk file paths to stdout (one per line) for piping.
# If no split is needed, prints the original file path.

set -euo pipefail

# ─── Defaults ──────────────────────────────────────────────────
OUTPUT_DIR=""
MAX_PAGES=180
MAX_SIZE_MB=190  # Leave margin for 200MB limit

# ─── Colors ────────────────────────────────────────────────────
if [[ -t 2 ]]; then
    GREEN='\033[0;32m'; YELLOW='\033[0;33m'; RED='\033[0;31m'
    CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'
else
    GREEN=''; YELLOW=''; RED=''; CYAN=''; BOLD=''; NC=''
fi

log()   { echo -e "${CYAN}>>>${NC} $*" >&2; }
warn()  { echo -e "${YELLOW}warn${NC}  $*" >&2; }
error() { echo -e "${RED}err${NC}  $*" >&2; exit 1; }
ok()    { echo -e "${GREEN}ok${NC}   $*" >&2; }

# ─── Parse args ────────────────────────────────────────────────
INPUT=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --output) OUTPUT_DIR="$2"; shift 2 ;;
        --max-pages) MAX_PAGES="$2"; shift 2 ;;
        --max-size-mb) MAX_SIZE_MB="$2"; shift 2 ;;
        -h|--help)
            echo "Usage: pdf-split.sh <input.pdf> [--output <dir>] [--max-pages <n>] [--max-size-mb <n>]"
            echo ""
            echo "Splits large PDFs into chunks within MinerU limits."
            echo "Prints chunk file paths to stdout (one per line)."
            echo ""
            echo "Options:"
            echo "  --output <dir>      Output directory (default: ./pdf_chunks/<basename>/)"
            echo "  --max-pages <n>     Max pages per chunk (default: 180)"
            echo "  --max-size-mb <n>   Max MB per chunk (default: 190)"
            exit 0 ;;
        -*) error "Unknown option: $1" ;;
        *) INPUT="$1"; shift ;;
    esac
done

[[ -z "$INPUT" ]] && error "No input file. Usage: pdf-split.sh <input.pdf> [options]"
[[ ! -f "$INPUT" ]] && error "File not found: $INPUT"

BASENAME=$(basename "$INPUT" .pdf)
FILE_SIZE=$(stat -f%z "$INPUT" 2>/dev/null || stat -c%s "$INPUT" 2>/dev/null)
SIZE_MB=$(( (FILE_SIZE + 1048576 - 1) / 1048576 ))
MAX_SIZE_BYTES=$((MAX_SIZE_MB * 1048576))

# Default output dir
if [[ -z "$OUTPUT_DIR" ]]; then
    OUTPUT_DIR="./pdf_chunks/${BASENAME}"
fi

# ─── Get page count ───────────────────────────────────────────
get_page_count() {
    if command -v qpdf &>/dev/null; then
        qpdf --show-npages "$INPUT" 2>/dev/null && return
    fi
    if python3 -c "import PyPDF2" &>/dev/null; then
        python3 -c "from PyPDF2 import PdfReader; print(len(PdfReader('$INPUT').pages))" 2>/dev/null && return
    fi
    if python3 -c "import pikepdf" &>/dev/null; then
        python3 -c "import pikepdf; print(len(pikepdf.open('$INPUT').pages))" 2>/dev/null && return
    fi
    echo "0"
}

TOTAL_PAGES=$(get_page_count)

log "File: $INPUT"
log "Size: ${SIZE_MB}MB | Pages: ${TOTAL_PAGES:-unknown}"

# ─── Check if splitting needed ────────────────────────────────
NEEDS_SPLIT=false
if [[ $FILE_SIZE -gt $MAX_SIZE_BYTES ]]; then
    NEEDS_SPLIT=true
    log "Exceeds size limit (${MAX_SIZE_MB}MB) — splitting required"
fi
if [[ "$TOTAL_PAGES" -gt 0 ]] && [[ $TOTAL_PAGES -gt $MAX_PAGES ]]; then
    NEEDS_SPLIT=true
    log "Exceeds page limit (${MAX_PAGES} pages) — splitting required"
fi

if [[ "$NEEDS_SPLIT" == false ]]; then
    ok "No splitting needed."
    echo "$INPUT"
    exit 0
fi

# ─── Determine splitting method ───────────────────────────────
if [[ "$TOTAL_PAGES" -eq 0 ]]; then
    error "Cannot determine page count. Install qpdf or PyPDF2:\n  brew install qpdf\n  pip install PyPDF2"
fi

# Calculate chunks
NUM_CHUNKS_BY_PAGES=$(( (TOTAL_PAGES + MAX_PAGES - 1) / MAX_PAGES ))
NUM_CHUNKS_BY_SIZE=$(( (FILE_SIZE + MAX_SIZE_BYTES - 1) / MAX_SIZE_BYTES ))
if [[ $NUM_CHUNKS_BY_SIZE -lt 1 ]]; then
    NUM_CHUNKS_BY_SIZE=1
fi
if [[ $NUM_CHUNKS_BY_PAGES -lt 1 ]]; then
    NUM_CHUNKS_BY_PAGES=1
fi
NUM_CHUNKS=$NUM_CHUNKS_BY_PAGES
if [[ $NUM_CHUNKS_BY_SIZE -gt $NUM_CHUNKS ]]; then
    NUM_CHUNKS=$NUM_CHUNKS_BY_SIZE
fi
PAGES_PER_CHUNK=$(( TOTAL_PAGES / NUM_CHUNKS ))
# Guard against very small totals
if [[ $PAGES_PER_CHUNK -lt 1 ]]; then
    PAGES_PER_CHUNK=1
fi
# Ensure last chunk isn't tiny — redistribute if needed
REMAINDER=$(( TOTAL_PAGES - PAGES_PER_CHUNK * NUM_CHUNKS ))

log "Splitting into $NUM_CHUNKS chunks (~${PAGES_PER_CHUNK} pages each)"
log "Chunk drivers: pages=$NUM_CHUNKS_BY_PAGES size=$NUM_CHUNKS_BY_SIZE"

# ─── Split with qpdf ─────────────────────────────────────────
split_with_qpdf() {
    mkdir -p "$OUTPUT_DIR"

    for i in $(seq 1 $NUM_CHUNKS); do
        START=$(( (i - 1) * PAGES_PER_CHUNK + 1 ))
        if [[ $i -eq $NUM_CHUNKS ]]; then
            END=$TOTAL_PAGES
        else
            END=$(( i * PAGES_PER_CHUNK ))
        fi

        OUT_FILE="$OUTPUT_DIR/${BASENAME}_part$(printf '%03d' $i).pdf"
        qpdf "$INPUT" --pages . "$START-$END" -- "$OUT_FILE" 2>/dev/null

        # Verify
        PART_PAGES=$(qpdf --show-npages "$OUT_FILE" 2>/dev/null || echo "?")
        ok "Chunk $i: pages $START-$END ($PART_PAGES pages) → $(basename "$OUT_FILE")"
        echo "$OUT_FILE"
    done
}

# ─── Split with PyPDF2 ───────────────────────────────────────
split_with_pypdf2() {
    mkdir -p "$OUTPUT_DIR"

    python3 << PYEOF
import PyPDF2, os

reader = PyPDF2.PdfReader("$INPUT")
total = len(reader.pages)
num_chunks = $NUM_CHUNKS
pages_per = $PAGES_PER_CHUNK
output_dir = "$OUTPUT_DIR"
basename = "$BASENAME"

for i in range(num_chunks):
    start = i * pages_per
    end = (i + 1) * pages_per if i < num_chunks - 1 else total

    writer = PyPDF2.PdfWriter()
    for j in range(start, end):
        writer.add_page(reader.pages[j])

    out_path = os.path.join(output_dir, f"{basename}_part{i+1:03d}.pdf")
    with open(out_path, 'wb') as f:
        writer.write(f)
    print(out_path)
PYEOF
}

# ─── Split with pikepdf ──────────────────────────────────────
split_with_pikepdf() {
    mkdir -p "$OUTPUT_DIR"

    python3 << PYEOF
import pikepdf, os

src = pikepdf.open("$INPUT")
total = len(src.pages)
num_chunks = $NUM_CHUNKS
pages_per = $PAGES_PER_CHUNK
output_dir = "$OUTPUT_DIR"
basename = "$BASENAME"

for i in range(num_chunks):
    start = i * pages_per
    end = (i + 1) * pages_per if i < num_chunks - 1 else total

    out_path = os.path.join(output_dir, f"{basename}_part{i+1:03d}.pdf")
    with pikepdf.new() as dst:
        for j in range(start, end):
            dst.pages.append(src.pages[j])
        dst.save(out_path)
    print(out_path)
PYEOF
}

# ─── Execute split ────────────────────────────────────────────
if command -v qpdf &>/dev/null; then
    split_with_qpdf
elif python3 -c "import PyPDF2" &>/dev/null; then
    split_with_pypdf2
elif python3 -c "import pikepdf" &>/dev/null; then
    split_with_pikepdf
else
    error "No PDF splitting tool available. Install one:\n  brew install qpdf\n  pip install PyPDF2\n  pip install pikepdf"
fi

ok "Split complete. $NUM_CHUNKS chunks in $OUTPUT_DIR"
