#!/bin/bash
# Initialize a new QA extraction project with proper directory structure

set -e

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

# Usage
usage() {
    cat << EOF
Usage: $0 PROJECT_NAME [OPTIONS]

Initialize a new QA extraction project with proper directory structure.

Arguments:
    PROJECT_NAME    Name of the project (e.g., Jiaozi, Yiben)

Options:
    --questions PATH    Path to questions PDF (will be copied to resources/)
    --answers PATH      Path to answers PDF (will be copied to resources/)
    --help             Show this help message

Example:
    $0 NewProject --questions /path/to/q.pdf --answers /path/to/a.pdf

Directory structure created:
    resources/NewProject/
        ├── questions.pdf
        └── answers.pdf
    QA/NewProject/
        ├── newproject-final-question-answer-pairs.jsonl
        └── work/
            ├── chunks/
            ├── parsed/
            │   ├── questions/
            │   └── answers/
            ├── output/
            │   └── chapters/
            └── logs/
EOF
    exit 1
}

# Parse arguments
if [ $# -lt 1 ]; then
    usage
fi

PROJECT_NAME="$1"
shift

QUESTIONS_PDF=""
ANSWERS_PDF=""

while [ $# -gt 0 ]; do
    case "$1" in
        --questions)
            QUESTIONS_PDF="$2"
            shift 2
            ;;
        --answers)
            ANSWERS_PDF="$2"
            shift 2
            ;;
        --help)
            usage
            ;;
        *)
            echo -e "${RED}Unknown option: $1${NC}"
            usage
            ;;
    esac
done

# Validate project name
if [[ ! "$PROJECT_NAME" =~ ^[a-zA-Z0-9_-]+$ ]]; then
    echo -e "${RED}Error: Project name must contain only letters, numbers, hyphens, and underscores${NC}"
    exit 1
fi

echo -e "${GREEN}Initializing project: ${PROJECT_NAME}${NC}\n"

# Create directory structure
echo "Creating directory structure..."

PROJECT_SLUG=$(echo "$PROJECT_NAME" | tr '[:upper:]' '[:lower:]' | tr '_' '-' | tr -cd 'a-z0-9-')
FINAL_DELIVERABLE="QA/${PROJECT_NAME}/${PROJECT_SLUG}-final-question-answer-pairs.jsonl"

mkdir -p "resources/${PROJECT_NAME}"
mkdir -p "QA/${PROJECT_NAME}/work/chunks/questions"
mkdir -p "QA/${PROJECT_NAME}/work/chunks/answers"
mkdir -p "QA/${PROJECT_NAME}/work/parsed/questions"
mkdir -p "QA/${PROJECT_NAME}/work/parsed/answers"
mkdir -p "QA/${PROJECT_NAME}/work/output/chapters"
mkdir -p "QA/${PROJECT_NAME}/work/logs"

echo -e "${GREEN}✓${NC} Directory structure created"

# Copy PDFs if provided
if [ -n "$QUESTIONS_PDF" ]; then
    if [ ! -f "$QUESTIONS_PDF" ]; then
        echo -e "${RED}Error: Questions PDF not found: $QUESTIONS_PDF${NC}"
        exit 1
    fi
    cp "$QUESTIONS_PDF" "resources/${PROJECT_NAME}/questions.pdf"
    echo -e "${GREEN}✓${NC} Copied questions PDF"
fi

if [ -n "$ANSWERS_PDF" ]; then
    if [ ! -f "$ANSWERS_PDF" ]; then
        echo -e "${RED}Error: Answers PDF not found: $ANSWERS_PDF${NC}"
        exit 1
    fi
    cp "$ANSWERS_PDF" "resources/${PROJECT_NAME}/answers.pdf"
    echo -e "${GREEN}✓${NC} Copied answers PDF"
fi

# Create working README inside work/ so the top level stays focused on the final deliverable
cat > "QA/${PROJECT_NAME}/work/README.md" << EOF
# ${PROJECT_NAME}

## Source files

- \`resources/${PROJECT_NAME}/questions.pdf\` - Exercise book / 习题册
- \`resources/${PROJECT_NAME}/answers.pdf\` - Answer book / 答案册

## User-facing deliverable

- \`${FINAL_DELIVERABLE}\`

## Process directory

- \`QA/${PROJECT_NAME}/work/chunks/\`
- \`QA/${PROJECT_NAME}/work/parsed/\`
- \`QA/${PROJECT_NAME}/work/output/\`
- \`QA/${PROJECT_NAME}/work/logs/\`

## Required control artifacts

- \`QA/${PROJECT_NAME}/work/output/progress.json\`
- \`QA/${PROJECT_NAME}/work/output/phase2_manifest.json\`
- \`QA/${PROJECT_NAME}/work/output/structure_index.json\`
- \`QA/${PROJECT_NAME}/work/output/matching_plan.json\`
- \`QA/${PROJECT_NAME}/work/output/review_queue.jsonl\`
- \`QA/${PROJECT_NAME}/work/output/qa_pairs.jsonl\`

## Processing checklist

- [ ] Phase 0: Initialize + verify current extraction limits
- [ ] Phase 1: Split oversized PDFs conservatively
- [ ] Phase 2: Extract markdown/text
- [ ] Phase 3: Build structure index
- [ ] Phase 4: Build matching plan
- [ ] Phase 5: Extract per-unit QA files
- [ ] Phase 6: Assemble + validate final JSONL

## Notes

- Date initialized: $(date +%Y-%m-%d)
- Keep \`resources/\` source-only.
- Keep process artifacts under \`QA/${PROJECT_NAME}/work/\`.
- Publish the one final user-facing dataset at \`${FINAL_DELIVERABLE}\`.
EOF

echo -e "${GREEN}✓${NC} Created work/README.md"

# Initialize artifact files required for resumable runs
cat > "QA/${PROJECT_NAME}/work/output/progress.json" << EOF
{
  "project": "${PROJECT_NAME}",
  "status": "initialized",
  "current_phase": 0,
  "current_unit": null,
  "last_completed_step": "workspace-initialized",
  "units": {
    "total": 0,
    "completed": [],
    "remaining": [],
    "failed": [],
    "last_completed": null
  },
  "matching": {
    "planned": 0,
    "extracted": 0,
    "low_confidence": 0,
    "unanswered": 0,
    "needs_review": 0
  },
  "artifacts": {
    "final_deliverable": "${FINAL_DELIVERABLE}",
    "assembled_output": "QA/${PROJECT_NAME}/work/output/qa_pairs.jsonl",
    "phase2_manifest": "QA/${PROJECT_NAME}/work/output/phase2_manifest.json",
    "structure_index": "QA/${PROJECT_NAME}/work/output/structure_index.json",
    "matching_plan": "QA/${PROJECT_NAME}/work/output/matching_plan.json",
    "review_queue": "QA/${PROJECT_NAME}/work/output/review_queue.jsonl"
  },
  "updated_at": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
}
EOF

cat > "QA/${PROJECT_NAME}/work/output/phase2_manifest.json" << EOF
{
  "project": "${PROJECT_NAME}",
  "parser": {
    "tool": null,
    "model_version": null,
    "is_ocr": null,
    "language": null
  },
  "inputs": {
    "question_pdf": "resources/${PROJECT_NAME}/questions.pdf",
    "answer_pdf": "resources/${PROJECT_NAME}/answers.pdf"
  },
  "chunks": {
    "questions": [],
    "answers": []
  },
  "outputs": {
    "question_markdown": "QA/${PROJECT_NAME}/work/parsed/questions/full.md",
    "answer_markdown": "QA/${PROJECT_NAME}/work/parsed/answers/full.md"
  },
  "status": "pending",
  "updated_at": "$(date -u +"%Y-%m-%dT%H:%M:%SZ")"
}
EOF

cat > "QA/${PROJECT_NAME}/work/output/matching_plan.json" << EOF
{
  "project": "${PROJECT_NAME}",
  "generated_at": null,
  "units": []
}
EOF

: > "QA/${PROJECT_NAME}/work/output/review_queue.jsonl"

echo -e "${GREEN}✓${NC} Initialized resumable control artifacts"

# Create .gitignore in QA directory
cat > "QA/${PROJECT_NAME}/.gitignore" << EOF
# Temporary files
*.tmp
*.log

# Large intermediate files
work/chunks/
work/parsed/
work/logs/

# Keep control artifacts and user-facing deliverable
!work/output/qa_pairs.jsonl
!work/output/phase2_manifest.json
!work/output/structure_index.json
!work/output/matching_plan.json
!work/output/review_queue.jsonl
!work/output/progress.json
!${PROJECT_SLUG}-final-question-answer-pairs.jsonl
EOF

echo -e "${GREEN}✓${NC} Created .gitignore"

# Summary
echo ""
echo -e "${GREEN}========================================${NC}"
echo -e "${GREEN}Project ${PROJECT_NAME} initialized!${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""
echo "Directory structure:"
echo "  resources/${PROJECT_NAME}/"
if [ -n "$QUESTIONS_PDF" ]; then
    echo "    ✓ questions.pdf"
else
    echo "    ⚠ questions.pdf (not provided)"
fi
if [ -n "$ANSWERS_PDF" ]; then
    echo "    ✓ answers.pdf"
else
    echo "    ⚠ answers.pdf (not provided)"
fi
echo ""
echo "  QA/${PROJECT_NAME}/"
echo "    ├── ${PROJECT_SLUG}-final-question-answer-pairs.jsonl"
echo "    └── work/"
echo "        ├── chunks/"
echo "        ├── parsed/"
echo "        ├── output/"
echo "        └── logs/"
echo ""

if [ -z "$QUESTIONS_PDF" ] || [ -z "$ANSWERS_PDF" ]; then
    echo -e "${YELLOW}Next steps:${NC}"
    echo "  1. Copy your PDF files to resources/${PROJECT_NAME}/"
    echo "  2. Start with Phase 1: Analyze & Split"
else
    echo -e "${YELLOW}Next steps:${NC}"
    echo "  1. Check PDF file sizes:"
    echo "     stat -f%z resources/${PROJECT_NAME}/*.pdf"
    echo ""
    echo "  2. Start Phase 1 if a file may exceed the currently verified MinerU limits:"
    echo "     # This skill defaults to conservative chunking (190MB / 180 pages) unless current docs verify otherwise."
    echo "     ./scripts/pdf-split.sh resources/${PROJECT_NAME}/questions.pdf \\"
    echo "         --output QA/${PROJECT_NAME}/work/chunks/questions/"
    echo ""
    echo "  3. Or skip to Phase 2 (if files are small enough):"
    echo "     ./scripts/mineru-batch.sh resources/${PROJECT_NAME}/ \\"
    echo "         --output QA/${PROJECT_NAME}/work/parsed/ --ocr --language ch"
fi

echo ""
echo -e "${GREEN}✓ Initialization complete!${NC}"
