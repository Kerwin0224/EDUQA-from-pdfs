#!/usr/bin/env python3
"""Audit a qa-from-pdfs project state."""

from __future__ import annotations

import argparse
import json
from pathlib import Path


def main():
    parser = argparse.ArgumentParser(description="Audit a qa-from-pdfs project state")
    parser.add_argument("--project-dir", help="Path like QA/Jiaozi")
    parser.add_argument("--project-name", help="Project name like Jiaozi")
    parser.add_argument("--project-root", default=".", help="QA-Generation root when using --project-name")
    args = parser.parse_args()

    if args.project_dir:
        project_dir = Path(args.project_dir)
        project_name = project_dir.name
    elif args.project_name:
        project_dir = Path(args.project_root) / "QA" / args.project_name
        project_name = args.project_name
    else:
        parser.error("Provide --project-dir or --project-name")

    work_dir = project_dir / "work"
    output_dir = work_dir / "output"
    parsed_dir = work_dir / "parsed"

    question_md = parsed_dir / "questions" / "full.md"
    answer_md = parsed_dir / "answers" / "full.md"

    artifacts = {
        "progress": output_dir / "progress.json",
        "phase2_manifest": output_dir / "phase2_manifest.json",
        "structure_index": output_dir / "structure_index.json",
        "matching_plan": output_dir / "matching_plan.json",
        "review_queue": output_dir / "review_queue.jsonl",
        "assembled_output": output_dir / "qa_pairs.jsonl",
    }
    top_level_final = next(iter(sorted(project_dir.glob('*-final-question-answer-pairs.jsonl'))), None)
    if top_level_final:
        artifacts["user_facing_final_output"] = top_level_final

    result = {
        "project": project_name,
        "project_dir": str(project_dir),
        "work_dir_exists": work_dir.exists(),
        "parsed": {
            "question_markdown": str(question_md) if question_md.exists() else None,
            "answer_markdown": str(answer_md) if answer_md.exists() else None,
        },
        "artifacts": {k: {"path": str(v), "exists": v.exists()} for k, v in artifacts.items()},
        "warnings": [],
        "next_actions": [],
    }

    if not work_dir.exists():
        result["warnings"].append("work/ directory is missing — initialize the project with scripts/init-project.sh")
        result["next_actions"].append("run init-project.sh to create the canonical work/ layout")

    if question_md.exists() and answer_md.exists() and not artifacts["phase2_manifest"].exists():
        result["warnings"].append("parsed markdown exists but phase2_manifest.json is missing")
        result["next_actions"].append("synthesize phase2_manifest.json and continue from pairing")

    if artifacts["assembled_output"].exists() and not artifacts["matching_plan"].exists():
        result["warnings"].append("qa_pairs.jsonl exists without matching_plan.json")
        result["next_actions"].append("treat qa_pairs.jsonl as provisional and rebuild pairing outputs")

    if artifacts["assembled_output"].exists() and not artifacts["review_queue"].exists():
        result["warnings"].append("qa_pairs.jsonl exists without review_queue.jsonl")
        result["next_actions"].append("surface unresolved uncertainty explicitly before trusting assembled output")

    if not question_md.exists() or not answer_md.exists():
        result["warnings"].append("parsed markdown is incomplete or missing")
        result["next_actions"].append("finish or rerun parsing before pairing")

    if work_dir.exists() and not top_level_final:
        result["warnings"].append("work/ layout exists but no top-level user-facing final output was found")
        result["next_actions"].append("publish a descriptive top-level final QA file")

    print(json.dumps(result, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
