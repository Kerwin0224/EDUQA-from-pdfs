#!/usr/bin/env python3
"""qa-validate.py — Validate, assemble, and format QA JSONL output.

Usage:
    # Assemble chapter QA files into JSONL + validate
    python3 qa-validate.py --input ./output/chapters --output qa_pairs.jsonl --validate

    # Validate an existing JSONL file
    python3 qa-validate.py --validate-only qa_pairs.jsonl

    # Show summary statistics
    python3 qa-validate.py --stats qa_pairs.jsonl
"""

import json
import sys
import os
import argparse
from collections import Counter, defaultdict
from pathlib import Path

REQUIRED_FIELDS = ["id", "exam", "question_number", "question_type", "question_text", "answer", "match_confidence"]
OPTIONAL_FIELDS = ["options", "explanation", "score"]
VALID_TYPES = {
    "single_choice", "multiple_choice", "fill_blank", "true_false",
    "short_answer", "essay", "calculation",
    "case_analysis", "teaching_design", "classical_translation",
    "error_correction", "sentence_correction", "material_analysis",
}
VALID_CONFIDENCE = {"high", "medium", "low"}


def load_jsonl(path: str) -> list[dict]:
    """Load a JSONL file into a list of dicts."""
    items = []
    with open(path, "r", encoding="utf-8") as f:
        for line_num, line in enumerate(f, 1):
            line = line.strip()
            if not line:
                continue
            try:
                items.append(json.loads(line))
            except json.JSONDecodeError as e:
                print(f"  ERROR: Invalid JSON at line {line_num}: {e}", file=sys.stderr)
    return items


def assemble_from_dir(input_dir: str) -> list[dict]:
    """Find and assemble all per-unit QA files from the output directory."""
    items = []
    input_path = Path(input_dir)
    qa_jsonl_files = sorted(input_path.glob("*_qa.jsonl"))

    if not qa_jsonl_files:
        print(f"  No *_qa.jsonl files found in {input_dir}", file=sys.stderr)
        return items

    for qa_file in qa_jsonl_files:
        print(f"  Loading {qa_file.name}...")
        items.extend(load_jsonl(str(qa_file)))

    return items


def validate(items: list[dict]) -> dict:
    """Validate QA items and return a report."""
    report = {
        "total": len(items),
        "errors": [],
        "warnings": [],
        "stats": defaultdict(int),
    }

    ids = set()
    chapters = Counter()
    types = Counter()
    confidence = Counter()
    unanswered = 0
    needs_review = 0

    for i, item in enumerate(items):
        prefix = f"Item {i} (id={item.get('id', 'MISSING')})"

        # Check required fields
        for field in REQUIRED_FIELDS:
            if field not in item:
                report["errors"].append(f"{prefix}: missing required field '{field}'")
            elif field != "answer" and not item[field] and item[field] != 0:
                report["errors"].append(f"{prefix}: empty required field '{field}'")

        # Check ID uniqueness
        item_id = item.get("id", "")
        if item_id in ids:
            report["errors"].append(f"{prefix}: duplicate id '{item_id}'")
        ids.add(item_id)

        # Check question_type
        qtype = item.get("question_type", "")
        if qtype and qtype not in VALID_TYPES:
            report["warnings"].append(f"{prefix}: invalid question_type '{qtype}', expected one of {VALID_TYPES}")
        types[qtype] += 1

        # Check options for choice questions
        if qtype in ("single_choice", "multiple_choice"):
            opts = item.get("options")
            if opts is None:
                report["warnings"].append(f"{prefix}: choice question missing 'options' field")
            elif not isinstance(opts, dict) or len(opts) == 0:
                report["warnings"].append(f"{prefix}: choice question has empty or invalid options")
            else:
                answer = item.get("answer")
                if isinstance(answer, str) and answer and qtype == "single_choice" and answer not in opts:
                    report["warnings"].append(
                        f"{prefix}: answer '{answer}' is not present in options keys {sorted(opts.keys())}"
                    )
                if isinstance(answer, str) and qtype == "multiple_choice":
                    invalid_letters = [ch for ch in answer if ch.strip() and ch not in opts]
                    if invalid_letters:
                        report["warnings"].append(
                            f"{prefix}: multi-choice answer '{answer}' contains letters not in options keys {sorted(opts.keys())}"
                        )

        # Check match_confidence (now required)
        conf = item.get("match_confidence", "")
        if conf:
            if conf not in VALID_CONFIDENCE:
                report["warnings"].append(f"{prefix}: invalid match_confidence '{conf}'")
            confidence[conf] += 1
        else:
            report["errors"].append(f"{prefix}: missing required field 'match_confidence'")

        answer = item.get("answer")
        if answer is None:
            unanswered += 1
        elif isinstance(answer, str) and not answer.strip():
            unanswered += 1
            report["warnings"].append(f"{prefix}: answer is an empty string")

        if item.get("needs_review") is True or conf == "low":
            needs_review += 1

        # Track exam/unit
        unit = item.get("exam", "unknown")
        chapters[unit] += 1

    report["stats"]["chapters"] = dict(chapters)
    report["stats"]["types"] = dict(types)
    report["stats"]["confidence"] = dict(confidence)
    report["stats"]["unanswered"] = unanswered
    report["stats"]["needs_review"] = needs_review

    return report


def write_jsonl(items: list[dict], output_path: str):
    """Write items as JSONL."""
    os.makedirs(os.path.dirname(output_path) or ".", exist_ok=True)
    with open(output_path, "w", encoding="utf-8") as f:
        for item in items:
            f.write(json.dumps(item, ensure_ascii=False) + "\n")
    print(f"  Written {len(items)} items to {output_path}")


def print_report(report: dict):
    """Print a validation report."""
    print(f"\n{'='*60}")
    print(f"QA Validation Report")
    print(f"{'='*60}")
    print(f"Total items: {report['total']}")

    if report["stats"].get("chapters"):
        print(f"\nUnits ({len(report['stats']['chapters'])}):")
        for ch, count in sorted(report["stats"]["chapters"].items()):
            print(f"  {ch}: {count} questions")

    if report["stats"].get("types"):
        print(f"\nQuestion types:")
        for qtype, count in sorted(report["stats"]["types"].items()):
            print(f"  {qtype}: {count}")

    if report["stats"].get("confidence"):
        print(f"\nMatch confidence:")
        for conf, count in sorted(report["stats"]["confidence"].items()):
            print(f"  {conf}: {count}")

    unanswered = report["stats"].get("unanswered", 0)
    needs_review = report["stats"].get("needs_review", 0)
    print(f"\nUnanswered: {unanswered}")
    print(f"Needs review: {needs_review}")

    if report["errors"]:
        print(f"\nERRORS ({len(report['errors'])}):")
        for err in report["errors"][:20]:  # Show first 20
            print(f"  {err}")
        if len(report["errors"]) > 20:
            print(f"  ... and {len(report['errors']) - 20} more")

    if report["warnings"]:
        print(f"\nWarnings ({len(report['warnings'])}):")
        for warn in report["warnings"][:20]:
            print(f"  {warn}")
        if len(report["warnings"]) > 20:
            print(f"  ... and {len(report['warnings']) - 20} more")

    if not report["errors"] and not report["warnings"]:
        print("\nAll checks passed!")

    # Low confidence summary
    low_conf = report["stats"].get("confidence", {}).get("low", 0)
    if low_conf > 0:
        print(f"\nNOTE: {low_conf} items have low match confidence — review recommended")

    print(f"{'='*60}\n")

    return len(report["errors"]) == 0


def main():
    parser = argparse.ArgumentParser(description="Validate and assemble QA JSONL files")
    parser.add_argument("--input", "-i", help="Input directory containing per-unit *_qa.jsonl files")
    parser.add_argument("--output", "-o", help="Output JSONL file path")
    parser.add_argument("--validate", "-v", action="store_true", help="Run validation")
    parser.add_argument("--validate-only", metavar="JSONL", help="Validate an existing JSONL file")
    parser.add_argument("--stats", metavar="JSONL", help="Show statistics for a JSONL file")

    args = parser.parse_args()

    if args.stats:
        items = load_jsonl(args.stats)
        report = validate(items)
        print_report(report)
        return

    if args.validate_only:
        items = load_jsonl(args.validate_only)
        report = validate(items)
        success = print_report(report)
        sys.exit(0 if success else 1)

    if not args.input:
        parser.error("--input is required for assembly mode")

    # Assemble from directory
    print("Assembling QA files...")
    items = assemble_from_dir(args.input)
    print(f"Loaded {len(items)} items total")

    if args.validate:
        print("\nValidating...")
        report = validate(items)
        print_report(report)

    if args.output:
        write_jsonl(items, args.output)
    else:
        # Default output
        write_jsonl(items, os.path.join(args.input, "qa_pairs.jsonl"))


if __name__ == "__main__":
    main()
