"""Artifact families, immutable revisions, drafts, and generation jobs.

Storage layout per notebook::

    artifacts/<family-id>/artifact.json
    artifacts/<family-id>/revisions/<revision-id>.json
    artifacts/<family-id>/draft.json
    artifacts/<family-id>/state/<revision-id>.json

Notebook metadata carries family summaries only; Studio and per-app history
views read that same canonical collection.
"""

from __future__ import annotations

import hashlib
import json
import re
from datetime import datetime, timezone
from pathlib import Path
from threading import RLock
from typing import Any

from . import ai
from .artifact_schemas import (ArtifactError, ensure_ids, parse_content,
                               validate_citation_ids)
from .config import effective_settings
from .jobs import JobCancelled, register_handler
from .schema import ARTIFACT_SCHEMA, PROGRESS_SCHEMA, REVISION_SCHEMA, new_id
from .sources import context_for, retrieve_context
from .store import ConflictError, notebook_store, utc_now

TYPE_LABELS = {
    "study_guide": "Study guide",
    "quiz": "Practice quiz",
    "flashcards": "Flashcards",
    "slide_deck": "Slide deck",
    "image": "Infographic",
}
GENERATOR_TYPES = {"study_guide", "quiz", "flashcards", "slide_deck"}
CARD_COUNTS = {"fewer": 8, "standard": 16, "more": 28}
QUIZ_COUNTS = {"fewer": 5, "standard": 10, "more": 20}
QUESTION_TYPES = {"multiple_choice", "multiple_select", "fill_blank",
                  "short_answer", "essay"}
DIFFICULTIES = {"easy", "medium", "hard"}
DEPTHS = {"quick", "standard", "deep"}
GOALS = {"learn", "catch_up", "assessment"}
THEMES = {"chalk", "paper", "midnight"}

DEFAULT_OPTIONS: dict[str, dict[str, Any]] = {
    "study_guide": {"goal": "learn", "depth": "standard", "visuals": False,
                    "visual_count": 0},
    "quiz": {"difficulty": "medium", "count": "standard",
             "question_types": ["multiple_choice", "short_answer"]},
    "flashcards": {"difficulty": "medium", "count": "standard", "visuals": False},
    "slide_deck": {"language": "auto", "length": "default", "visuals": False,
                   "visual_count": 0},
}


def _clean_id(value: str) -> str:
    if not re.fullmatch(r"[a-f0-9-]{36}", str(value or "")):
        raise KeyError(value)
    return str(value)


def normalize_options(kind: str, options: dict[str, Any] | None) -> dict[str, Any]:
    base = dict(DEFAULT_OPTIONS.get(kind, {}))
    supplied = options if isinstance(options, dict) else {}
    for key, value in supplied.items():
        if key in base or key in {"instruction"}:
            base[key] = value
    if kind == "flashcards":
        if base.get("count") not in CARD_COUNTS:
            raise ArtifactError("Card count must be Fewer, Standard, or More")
        base["card_count"] = CARD_COUNTS[base["count"]]
        if base.get("difficulty") not in DIFFICULTIES:
            raise ArtifactError("Difficulty must be Easy, Medium, or Hard")
    if kind == "quiz":
        if base.get("count") not in QUIZ_COUNTS:
            raise ArtifactError("Question count must be Fewer, Standard, or More")
        base["question_count"] = QUIZ_COUNTS[base["count"]]
        if base.get("difficulty") not in DIFFICULTIES:
            raise ArtifactError("Difficulty must be Easy, Medium, or Hard")
        types = base.get("question_types")
        if not isinstance(types, list) or not types:
            raise ArtifactError("Select at least one question type")
        types = [item for item in types if item in QUESTION_TYPES]
        if not types:
            raise ArtifactError("Select at least one supported question type")
        base["question_types"] = types
    if kind == "study_guide":
        if base.get("goal") not in GOALS:
            raise ArtifactError("Goal must be Learn, Catch up, or Prepare for an assessment")
        if base.get("depth") not in DEPTHS:
            raise ArtifactError("Depth must be Quick, Standard, or Deep")
    if kind == "slide_deck":
        if base.get("length") not in {"short", "default"}:
            raise ArtifactError("Length must be Short or Default")
        if base.get("theme") and base["theme"] not in THEMES:
            base["theme"] = "chalk"
        base.setdefault("theme", "chalk")
    base["instruction"] = str(supplied.get("instruction", "") or "")[:4000]
    return base


def allocate_question_types(types: list[str], total: int) -> list[str]:
    """Even allocation in the user's selected order; remainder to the earliest."""
    if not types or total <= 0:
        return []
    base = total // len(types)
    remainder = total % len(types)
    allocation = []
    for index, kind in enumerate(types):
        allocation.extend([kind] * (base + (1 if index < remainder else 0)))
    return allocation


class ArtifactStore:
    def __init__(self) -> None:
        self._lock = RLock()

    def family_dir(self, notebook_id: str, family_id: str) -> Path:
        return notebook_store.notebook_dir(notebook_id) / "artifacts" / _clean_id(family_id)

    def family_path(self, notebook_id: str, family_id: str) -> Path:
        return self.family_dir(notebook_id, family_id) / "artifact.json"

    def revision_path(self, notebook_id: str, family_id: str, revision_id: str) -> Path:
        return self.family_dir(notebook_id, family_id) / "revisions" / f"{_clean_id(revision_id)}.json"

    def draft_path(self, notebook_id: str, family_id: str) -> Path:
        return self.family_dir(notebook_id, family_id) / "draft.json"

    def state_path(self, notebook_id: str, family_id: str, revision_id: str) -> Path:
        return self.family_dir(notebook_id, family_id) / "state" / f"{_clean_id(revision_id)}.json"

    def _write(self, path: Path, data: dict[str, Any]) -> None:
        path.parent.mkdir(parents=True, exist_ok=True)
        notebook_store._atomic_write(path, json.dumps(data, indent=2, ensure_ascii=False))

    def get_family(self, notebook_id: str, family_id: str) -> dict[str, Any]:
        path = self.family_path(notebook_id, family_id)
        if not path.exists():
            raise KeyError(family_id)
        return json.loads(path.read_text(encoding="utf-8"))

    def save_family(self, notebook_id: str, family: dict[str, Any]) -> dict[str, Any]:
        family["updated_at"] = utc_now()
        family["schema_version"] = ARTIFACT_SCHEMA
        self._write(self.family_path(notebook_id, family["family_id"]), family)
        self._sync_summary(notebook_id, family)
        return family

    def _sync_summary(self, notebook_id: str, family: dict[str, Any]) -> None:
        notebook = notebook_store.get_metadata(notebook_id)
        summaries = [item for item in notebook.get("artifacts", [])
                     if item.get("id") != family["family_id"]]
        current = self.get_revision_or_none(notebook_id, family["family_id"],
                                            family.get("current_revision_id", ""))
        summaries.append({
            "id": family["family_id"],
            "type": family["type"],
            "title": family.get("title", TYPE_LABELS.get(family["type"], "Artifact")),
            "status": family.get("status", "pending"),
            "current_revision_id": family.get("current_revision_id", ""),
            "latest_job_id": family.get("latest_job_id", ""),
            "revision_count": family.get("revision_count", 0),
            "source_count": family.get("source_count", 0),
            "created_at": family.get("created_at", ""),
            "updated_at": family.get("updated_at", ""),
            "error": (current or {}).get("error", ""),
        })
        notebook["artifacts"] = summaries
        notebook_store._set_workspace(notebook)
        notebook_store.save_notebook(notebook)

    def list(self, notebook_id: str, kind: str = "") -> list[dict[str, Any]]:
        notebook = notebook_store.get_metadata(notebook_id)
        items = list(notebook.get("artifacts", []))
        if kind:
            items = [item for item in items if item.get("type") == kind]
        return sorted(items, key=lambda item: item.get("updated_at", ""), reverse=True)

    def get_revision(self, notebook_id: str, family_id: str, revision_id: str) -> dict[str, Any]:
        path = self.revision_path(notebook_id, family_id, revision_id)
        if not path.exists():
            raise KeyError(revision_id)
        return json.loads(path.read_text(encoding="utf-8"))

    def get_revision_or_none(self, notebook_id: str, family_id: str,
                             revision_id: str) -> dict[str, Any] | None:
        if not revision_id:
            return None
        try:
            return self.get_revision(notebook_id, family_id, revision_id)
        except (KeyError, OSError, json.JSONDecodeError):
            return None

    def save_revision(self, notebook_id: str, revision: dict[str, Any]) -> dict[str, Any]:
        revision["updated_at"] = utc_now()
        revision["schema_version"] = REVISION_SCHEMA
        self._write(self.revision_path(notebook_id, revision["family_id"], revision["id"]),
                    revision)
        return revision

    def list_revisions(self, notebook_id: str, family_id: str) -> list[dict[str, Any]]:
        directory = self.family_dir(notebook_id, family_id) / "revisions"
        if not directory.exists():
            return []
        items = []
        for path in directory.glob("*.json"):
            try:
                items.append(json.loads(path.read_text(encoding="utf-8")))
            except (OSError, json.JSONDecodeError):
                continue
        return sorted(items, key=lambda item: item.get("created_at", ""), reverse=True)

    # -- creation --------------------------------------------------------
    def create_family(self, notebook_id: str, kind: str, options: dict[str, Any],
                      source_snapshot: dict[str, Any], title: str = "",
                      parent_family_id: str = "", parent_revision_id: str = "",
                      instruction: str = "") -> dict[str, Any]:
        family_id = new_id()
        now = utc_now()
        family = {
            "family_id": family_id,
            "notebook_id": notebook_id,
            "type": kind,
            "title": title or TYPE_LABELS.get(kind, "Artifact"),
            "title_is_auto": not bool(title),
            "current_revision_id": "",
            "latest_job_id": "",
            "status": "pending",
            "revision_count": 0,
            "source_count": len(source_snapshot.get("source_ids", [])),
            "options": options,
            "instruction": instruction,
            "parent_family_id": parent_family_id,
            "parent_revision_id": parent_revision_id,
            "created_at": now,
            "updated_at": now,
            "schema_version": ARTIFACT_SCHEMA,
        }
        self._write(self.family_path(notebook_id, family_id), family)
        self._sync_summary(notebook_id, family)
        return family

    def create_revision(self, notebook_id: str, family: dict[str, Any],
                        source_snapshot: dict[str, Any], options: dict[str, Any],
                        parent_revision_id: str = "", instruction: str = "") -> dict[str, Any]:
        revision = {
            "id": new_id(),
            "family_id": family["family_id"],
            "notebook_id": notebook_id,
            "type": family["type"],
            "parent_revision_id": parent_revision_id,
            "status": "pending",
            "title": family.get("title", ""),
            "content": {},
            "citations": [],
            "options": options,
            "instruction": instruction,
            "source_snapshot": source_snapshot,
            "model": "",
            "attempt": 1,
            "error": "",
            "removed_citations": [],
            "created_at": utc_now(),
            "updated_at": utc_now(),
            "published_at": "",
            "schema_version": REVISION_SCHEMA,
        }
        self.save_revision(notebook_id, revision)
        family["revision_count"] = family.get("revision_count", 0) + 1
        family["status"] = "pending"
        self.save_family(notebook_id, family)
        return revision

    def publish_revision(self, notebook_id: str, family_id: str,
                         revision_id: str) -> dict[str, Any]:
        with self._lock:
            family = self.get_family(notebook_id, family_id)
            revision = self.get_revision(notebook_id, family_id, revision_id)
            if revision.get("status") != "ready":
                raise ArtifactError("Only a ready revision can be published")
            revision["published_at"] = revision.get("published_at") or utc_now()
            self.save_revision(notebook_id, revision)
            family["current_revision_id"] = revision_id
            family["status"] = "ready"
            family["error"] = ""
            if family.get("title_is_auto", True) and revision.get("title"):
                family["title"] = str(revision["title"])[:200]
            self.save_family(notebook_id, family)
            return family

    def delete_family(self, notebook_id: str, family_id: str) -> None:
        with self._lock:
            family = self.get_family(notebook_id, family_id)
            directory = self.family_dir(notebook_id, family_id)
            import shutil
            shutil.rmtree(directory, ignore_errors=True)
            notebook_store.write_tombstone(notebook_id, "artifact", family_id,
                                           {"title": family.get("title", "")})
            notebook = notebook_store.get_metadata(notebook_id)
            notebook["artifacts"] = [item for item in notebook.get("artifacts", [])
                                     if item.get("id") != family_id]
            notebook_store._set_workspace(notebook)
            notebook_store.save_notebook(notebook)

    def delete_revision(self, notebook_id: str, family_id: str, revision_id: str) -> dict[str, Any]:
        """Remove one revision and its revision-scoped state; keep the family."""
        with self._lock:
            family = self.get_family(notebook_id, family_id)
            revisions = self.list_revisions(notebook_id, family_id)
            remaining = [item for item in revisions if item.get("id") != revision_id]
            if len(remaining) == len(revisions):
                raise KeyError(revision_id)
            if not remaining:
                raise ArtifactError("Deleting the last revision would delete the whole family. "
                                    "Delete the family instead.")
            self.revision_path(notebook_id, family_id, revision_id).unlink(missing_ok=True)
            self.state_path(notebook_id, family_id, revision_id).unlink(missing_ok=True)
            family["revision_count"] = len(remaining)
            if family.get("current_revision_id") == revision_id:
                ready = [item for item in remaining if item.get("status") == "ready"]
                family["current_revision_id"] = (ready or remaining)[0]["id"]
            current = next((item for item in remaining
                            if item.get("id") == family.get("current_revision_id")), remaining[0])
            family["status"] = current.get("status", "pending")
            family["error"] = current.get("error", "")
            self.save_family(notebook_id, family)
            return family

    def duplicate_family(self, notebook_id: str, family_id: str) -> dict[str, Any]:
        family = self.get_family(notebook_id, family_id)
        revision = self.get_revision(notebook_id, family_id,
                                     family.get("current_revision_id", ""))
        copy = self.create_family(notebook_id, family["type"], family.get("options", {}),
                                  revision.get("source_snapshot", {}),
                                  title=f"{family.get('title', '')} copy")
        new_revision = self.create_revision(notebook_id, copy,
                                            revision.get("source_snapshot", {}),
                                            family.get("options", {}))
        new_revision.update({"content": revision.get("content", {}),
                             "citations": revision.get("citations", []),
                             "status": "ready", "title": revision.get("title", ""),
                             "model": revision.get("model", "")})
        self.save_revision(notebook_id, new_revision)
        return self.publish_revision(notebook_id, copy["family_id"], new_revision["id"])

    # -- drafts ----------------------------------------------------------
    def save_draft(self, notebook_id: str, family_id: str, content: dict[str, Any],
                   options: dict[str, Any] | None = None) -> dict[str, Any]:
        family = self.get_family(notebook_id, family_id)
        draft = {"family_id": family_id, "type": family["type"], "content": content,
                 "options": options if options is not None else family.get("options", {}),
                 "updated_at": utc_now()}
        self._write(self.draft_path(notebook_id, family_id), draft)
        return draft

    def get_draft(self, notebook_id: str, family_id: str) -> dict[str, Any] | None:
        path = self.draft_path(notebook_id, family_id)
        if not path.exists():
            return None
        return json.loads(path.read_text(encoding="utf-8"))

    def publish_draft(self, notebook_id: str, family_id: str) -> dict[str, Any]:
        family = self.get_family(notebook_id, family_id)
        draft = self.get_draft(notebook_id, family_id)
        if not draft:
            raise ArtifactError("There is no draft to publish")
        current = self.get_revision_or_none(notebook_id, family_id,
                                            family.get("current_revision_id", ""))
        revision = self.create_revision(notebook_id, family,
                                        (current or {}).get("source_snapshot", {}),
                                        draft.get("options", {}),
                                        parent_revision_id=(current or {}).get("id", ""))
        revision.update({"content": draft["content"], "status": "ready",
                         "citations": (current or {}).get("citations", []),
                         "title": (current or {}).get("title", family.get("title", ""))})
        self.save_revision(notebook_id, revision)
        family = self.publish_revision(notebook_id, family_id, revision["id"])
        return {"family": family, "revision": revision}

    # -- user state and attempts ----------------------------------------
    def _empty_state(self, kind: str) -> dict[str, Any]:
        return {"state_version": PROGRESS_SCHEMA, "type": kind, "sections": {},
                "recall": {}, "cards": {}, "attempts": [], "updated_at": utc_now()}

    def get_state(self, notebook_id: str, family_id: str, revision_id: str) -> dict[str, Any]:
        path = self.state_path(notebook_id, family_id, revision_id)
        if not path.exists():
            family = self.get_family(notebook_id, family_id)
            return self._empty_state(family["type"])
        state = json.loads(path.read_text(encoding="utf-8"))
        state.setdefault("sections", {})
        state.setdefault("recall", {})
        state.setdefault("cards", {})
        state.setdefault("attempts", [])
        return state

    def save_state(self, notebook_id: str, family_id: str, revision_id: str,
                   state: dict[str, Any]) -> dict[str, Any]:
        path = self.state_path(notebook_id, family_id, revision_id)
        revised = state.get("_state_revision", 0)
        if path.exists():
            current = json.loads(path.read_text(encoding="utf-8"))
            if revised and current.get("_state_revision", 0) != revised:
                raise ConflictError("Study state changed since it was loaded. Reload and retry.")
        state.pop("_state_revision", None)
        state["updated_at"] = utc_now()
        state["state_version"] = PROGRESS_SCHEMA
        self._write(path, state)
        return state

    def create_attempt(self, notebook_id: str, family_id: str,
                       revision_id: str) -> dict[str, Any]:
        family = self.get_family(notebook_id, family_id)
        if family["type"] != "quiz":
            raise ArtifactError("Attempts are only available for quizzes")
        revision = self.get_revision(notebook_id, family_id, revision_id)
        if revision.get("status") != "ready":
            raise ArtifactError("This quiz revision is not ready")
        state = self.get_state(notebook_id, family_id, revision_id)
        attempt = {"id": new_id(), "revision_id": revision_id, "created_at": utc_now(),
                   "submitted_at": "", "answers": {}, "results": [],
                   "deterministic_correct": 0, "deterministic_total": 0,
                   "pending_marking": 0, "self_marked": 0, "ai_graded": False}
        state["attempts"].append(attempt)
        state["active_attempt_id"] = attempt["id"]
        self.save_state(notebook_id, family_id, revision_id, state)
        return attempt

    def submit_attempt(self, notebook_id: str, family_id: str, revision_id: str,
                       attempt_id: str, answers: dict[str, Any]) -> dict[str, Any]:
        revision = self.get_revision(notebook_id, family_id, revision_id)
        content = revision.get("content", {})
        questions = {item["id"]: item for item in content.get("questions", [])}
        state = self.get_state(notebook_id, family_id, revision_id)
        attempt = next((item for item in state["attempts"] if item["id"] == attempt_id), None)
        if attempt is None:
            raise KeyError(attempt_id)
        if attempt.get("submitted_at"):
            raise ArtifactError("This attempt was already submitted. Retake creates a new attempt.")
        results = []
        correct = total = pending = 0
        for question_id, question in questions.items():
            answer = answers.get(question_id, {})
            result = {"question_id": question_id, "type": question["type"],
                      "correct": None, "pending": False, "mark": "", "feedback": ""}
            if question["type"] == "multiple_choice":
                total += 1
                result["correct"] = list(answer.get("choices", [])) == list(question.get("correct_choices", []))
            elif question["type"] == "multiple_select":
                total += 1
                result["correct"] = set(answer.get("choices", [])) == set(question.get("correct_choices", []))
            elif question["type"] == "fill_blank":
                total += 1
                given = normalize_answer(str(answer.get("text", "")))
                result["correct"] = bool(given) and any(
                    normalize_answer(item) == given for item in question.get("accepted_answers", []))
            else:
                result["pending"] = True
                pending += 1
            if result["correct"]:
                correct += 1
            results.append(result)
        attempt.update({"answers": answers, "results": results,
                        "submitted_at": utc_now(), "deterministic_correct": correct,
                        "deterministic_total": total, "pending_marking": pending})
        self.save_state(notebook_id, family_id, revision_id, state)
        return attempt

    def mark_attempt_question(self, notebook_id: str, family_id: str, revision_id: str,
                              attempt_id: str, question_id: str, correct: bool,
                              source: str = "self") -> dict[str, Any]:
        state = self.get_state(notebook_id, family_id, revision_id)
        attempt = next((item for item in state["attempts"] if item["id"] == attempt_id), None)
        if attempt is None:
            raise KeyError(attempt_id)
        result = next((item for item in attempt["results"]
                       if item["question_id"] == question_id), None)
        if result is None:
            raise KeyError(question_id)
        result["correct"] = bool(correct)
        result["pending"] = False
        result["mark"] = source
        if source == "ai":
            attempt["ai_graded"] = True
        else:
            attempt["self_marked"] += 1
        attempt["pending_marking"] = sum(1 for item in attempt["results"] if item.get("pending"))
        self.save_state(notebook_id, family_id, revision_id, state)
        return attempt


def normalize_answer(value: str) -> str:
    return re.sub(r"[^a-z0-9]+", "", value.casefold())


artifact_store = ArtifactStore()


# -- prompt building ------------------------------------------------------
def _excerpt_blocks(snapshot: dict[str, Any]) -> str:
    blocks = []
    for excerpt in snapshot.get("excerpts", []):
        blocks.append(f"[{excerpt['id']}] {excerpt.get('source_title', 'Source')}\n"
                      f"{str(excerpt.get('text', ''))[:2500]}")
    return "\n\n---\n\n".join(blocks)


def content_schema_instructions(kind: str, options: dict[str, Any]) -> str:
    base = ("Return ONLY valid JSON matching this schema. Use double quotes. "
            "Citations are supplied excerpt IDs such as [\"SRC-abcd1234-P12\"]. "
            "Never invent an ID, page, quote, or source. If the sources do not "
            "cover something, say so in the content instead of citing.\n")
    if kind == "flashcards":
        return base + (
            '{"version":1,"cards":[{"front":"question","back":"answer",'
            '"explanation":"why, optional","citations":["SRC-..."]}]}\n'
            f"Create exactly {options['card_count']} cards at {options['difficulty']} difficulty. "
            "Do not number the fronts.")
    if kind == "quiz":
        return base + (
            '{"version":1,"difficulty":"medium","questions":[{"type":"multiple_choice|multiple_select|fill_blank|short_answer|essay",'
            '"prompt":"...","choices":[{"text":"..."}],"correct_choices":[0-based choice indexes as strings, e.g. \\"0\\"],'
            '"accepted_answers":["..."],"rubric":["..."],"explanation":"...","citations":["SRC-..."]}]}\n'
            f"Create exactly {options['question_count']} questions at {options['difficulty']} difficulty. "
            f"Allocate types in this order: {options['question_types']}. "
            "Multiple choice needs exactly 4 choices. Multiple select needs 4-6 choices with 2+ correct. "
            "Fill in the blank needs 1-3 accepted answers. Short answer and essay need a rubric. "
            "For math questions use show-your-work phrasing; otherwise use essay phrasing.")
    if kind == "study_guide":
        return base + (
            '{"version":1,"title":"...","overview":"...","learning_objectives":["..."],'
            '"concept_map":{"summary":"...","concepts":[{"name":"...","description":"...","prerequisites":["..."]}]},'
            '"core_concepts":[{"title":"...","body":"markdown","citations":["SRC-..."]}],'
            '"formula_sheet":[{"name":"...","expression":"...","notes":"..."}],'
            '"worked_examples":[{"title":"...","problem":"...","steps":[{"explanation":"...","expression":"..."}],"result":"...","citations":["SRC-..."]}],'
            '"common_mistakes":[{"mistake":"...","correction":"..."}],'
            '"recall_checks":[{"question":"...","answer":"...","citations":["SRC-..."]}],'
            '"mastery_checklist":["..."],"next_actions":["..."]}\n'
            f"Goal: {options['goal']}. Depth: {options['depth']}. Include recall checks between sections.")
    if kind == "slide_deck":
        return base + (
            '{"version":1,"title":"...","theme":"chalk","slides":[{"title":"...",'
            '"body":[{"type":"text","text":"..."},{"type":"bullets","items":["..."]}],'
            '"layout":"title|bullets|two_column|image_right","notes":"speaker notes",'
            '"citations":["SRC-..."]}]}\n'
            f"Length: {options['length']}. Language: {options['language']}. "
            "First slide is a title slide. Keep each slide body short enough to present.")
    if kind == "image":
        return base
    raise ArtifactError(f"Unsupported artifact type '{kind}'")


def build_artifact_prompt(kind: str, options: dict[str, Any], instruction: str,
                          snapshot: dict[str, Any]) -> str:
    grounding = _excerpt_blocks(snapshot)
    if not snapshot.get("source_ids") and not snapshot.get("transcript_run_ids"):
        grounding = ("No notebook sources were selected. This is an instruction-only "
                     "generation; do not claim source grounding and omit citations.")
    return f"""You are Verlium, creating a saved, source-grounded learning artifact.

TASK: {TYPE_LABELS.get(kind, kind)}
Topic / instructions from the user:
{instruction.strip() or "Follow the source material and the configured options."}

OPTIONS: {json.dumps({key: value for key, value in options.items() if key != "instruction"})}

{content_schema_instructions(kind, options)}

SOURCE EXCERPTS:
{grounding or "No excerpts were captured."}
"""


REPAIR_PREFIX = """Your previous response was rejected by strict schema validation.
Fix exactly what is wrong and return the complete corrected JSON object only.
Validation error: {error}
Previous response:
{previous}
"""


def capture_source_snapshot(notebook: dict[str, Any], source_ids: list[str] | None,
                            transcript_run_ids: list[str] | None,
                            query: str) -> dict[str, Any]:
    """Capture validated excerpts and content hashes before a job is accepted."""
    from .sources import resolve_scope

    _, excerpts, _ = retrieve_context(notebook, None, query, "", total_limit=16,
                                      source_ids=source_ids,
                                      transcript_run_ids=transcript_run_ids)
    sources, scopes, warnings = resolve_scope(notebook, source_ids, transcript_run_ids)
    hashes = {excerpt["id"]: hashlib.sha256(
        str(excerpt.get("text", "")).encode("utf-8")).hexdigest() for excerpt in excerpts}
    snapshot = {
        "source_ids": [source["id"] for source in sources],
        "transcript_run_ids": [f"{scope['session_id']}#{scope['run_id']}" for scope in scopes],
        "excerpts": [{key: excerpt.get(key) for key in
                      ("id", "source_id", "source_title", "text", "quote", "pdf_page",
                       "printed_page", "section", "session_id", "transcription_run_id")}
                     | {"kind": "transcript" if excerpt.get("session_id") else "source"}
                     for excerpt in excerpts],
        "content_hashes": hashes,
        "captured_at": utc_now(),
        "warnings": warnings,
    }
    return snapshot


# -- citation resolution ---------------------------------------------------
def resolve_citations(snapshot: dict[str, Any], ids: list[str],
                      tool_urls: list[str] | None = None) -> list[dict[str, Any]]:
    allowed_urls = set(tool_urls or [])
    by_id = {excerpt["id"]: excerpt for excerpt in snapshot.get("excerpts", [])}
    records = []
    seen = set()
    for raw in ids:
        citation_id = str(raw).strip()
        if citation_id in seen:
            continue
        excerpt = by_id.get(citation_id)
        if excerpt is None:
            if citation_id in allowed_urls:
                records.append({"id": citation_id, "source_id": "", "kind": "url",
                                "quote": "", "label": citation_id, "url": citation_id,
                                "pdf_page": None, "printed_page": "", "section": "",
                                "session_id": None, "transcription_run_id": None,
                                "segment_ids": [], "start_seconds": None, "end_seconds": None})
                seen.add(citation_id)
            continue
        location = []
        if excerpt.get("pdf_page"):
            location.append(f"PDF p. {excerpt['pdf_page']}")
        if excerpt.get("printed_page"):
            location.append(f"book p. {excerpt['printed_page']}")
        if excerpt.get("section"):
            location.append(str(excerpt["section"]))
        records.append({
            "id": citation_id,
            "source_id": excerpt.get("source_id", ""),
            "kind": excerpt.get("kind") or ("transcript" if excerpt.get("session_id") else "source"),
            "quote": str(excerpt.get("quote") or excerpt.get("text", ""))[:1800],
            "label": f"{excerpt.get('source_title', 'Source')} - " + (", ".join(location) or "excerpt"),
            "url": "",
            "pdf_page": excerpt.get("pdf_page") or None,
            "printed_page": excerpt.get("printed_page", ""),
            "section": excerpt.get("section", ""),
            "session_id": excerpt.get("session_id") or None,
            "transcription_run_id": excerpt.get("transcription_run_id") or None,
            "segment_ids": excerpt.get("segment_ids", []),
            "start_seconds": excerpt.get("start_seconds"),
            "end_seconds": excerpt.get("end_seconds"),
        })
        seen.add(citation_id)
    return records


# -- generation job -------------------------------------------------------
def register_jobs() -> None:
    register_handler("artifact", run_artifact_job)
    register_handler("image", run_image_job)


def _collect_citation_ids(kind: str, content: dict[str, Any]) -> list[str]:
    ids: list[str] = []
    if kind == "flashcards":
        for card in content.get("cards", []):
            ids.extend(card.get("citations", []))
    elif kind == "quiz":
        for question in content.get("questions", []):
            ids.extend(question.get("citations", []))
    elif kind == "study_guide":
        for section in content.get("core_concepts", []):
            ids.extend(section.get("citations", []))
        for example in content.get("worked_examples", []):
            ids.extend(example.get("citations", []))
        for check in content.get("recall_checks", []):
            ids.extend(check.get("citations", []))
    elif kind == "slide_deck":
        for slide in content.get("slides", []):
            ids.extend(slide.get("citations", []))
    return list(dict.fromkeys(item for item in ids if item))


def generate_revision(notebook_id: str, family_id: str, revision_id: str,
                      progress=None) -> dict[str, Any]:
    """Run one artifact generation attempt (used by the durable job handler)."""
    notebook = notebook_store.get_metadata(notebook_id)
    family = artifact_store.get_family(notebook_id, family_id)
    revision = artifact_store.get_revision(notebook_id, family_id, revision_id)
    kind = revision["type"]
    options = revision.get("options", {})
    snapshot = revision.get("source_snapshot", {})
    settings = effective_settings(notebook)
    revision["status"] = "generating"
    artifact_store.save_revision(notebook_id, revision)
    prompt = build_artifact_prompt(kind, options, revision.get("instruction", ""), snapshot)
    model = settings["apps_model"]
    reasoning_effort = ai.supported_reasoning_variant(
        model, settings.get("apps_reasoning_effort", ""))
    lecture = {**notebook}
    result: dict[str, Any] = {}
    try:
        result = ai.run_json(prompt, settings, lecture, model, variant=reasoning_effort)
        if progress:
            progress(65, "Validating generated material")
        content = parse_content(kind, result)
    except JobCancelled:
        raise
    except ArtifactError as first_error:
        if progress:
            progress(55, "Repairing model output")
        repair_prompt = prompt + "\n\n" + REPAIR_PREFIX.format(
            error=str(first_error),
            previous=json.dumps(result, ensure_ascii=False)[:6000])
        try:
            repaired = ai.run_json(repair_prompt, settings, lecture, model,
                                   variant=reasoning_effort)
            content = parse_content(kind, repaired)
            result = repaired
        except JobCancelled:
            raise
        except (ArtifactError, RuntimeError) as exc:
            revision.update({"status": "failed", "error": str(exc)[:2000]})
            artifact_store.save_revision(notebook_id, revision)
            family["status"] = "failed"
            family["error"] = revision["error"]
            artifact_store.save_family(notebook_id, family)
            raise ArtifactError(f"Generation failed after one repair attempt: {exc}") from None
    except RuntimeError as exc:
        revision.update({"status": "failed", "error": str(exc)[:2000]})
        artifact_store.save_revision(notebook_id, revision)
        family["status"] = "failed"
        family["error"] = revision["error"]
        artifact_store.save_family(notebook_id, family)
        raise
    content = ensure_ids(kind, content)
    allowed = {excerpt["id"] for excerpt in snapshot.get("excerpts", [])}
    content, removed = validate_citation_ids(kind, content, allowed)
    citations = resolve_citations(snapshot, _collect_citation_ids(kind, content),
                                  result.get("tool_provenance", []))
    revision.update({
        "content": content, "citations": citations, "status": "ready",
        "title": content.get("title") or family.get("title", ""),
        "model": model, "reasoning_effort": reasoning_effort,
        "error": "", "removed_citations": removed,
        "published_at": "",
    })
    artifact_store.save_revision(notebook_id, revision)
    if options.get("visuals"):
        if progress:
            progress(80, "Generating supporting visuals")
        _attach_visuals(notebook_id, family_id, revision_id, options, notebook)
    if progress:
        progress(95, "Publishing material")
    artifact_store.publish_revision(notebook_id, family_id, revision_id)
    return revision


def _attach_visuals(notebook_id: str, family_id: str, revision_id: str,
                    options: dict[str, Any], notebook: dict[str, Any]) -> None:
    """Bounded optional illustrations. Failure never destroys the parent artifact."""
    from .images import generate_image_asset

    limit = min(int(options.get("visual_count", 2) or 2), 4)
    revision = artifact_store.get_revision(notebook_id, family_id, revision_id)
    content = revision.get("content", {})
    try:
        assets = []
        for index in range(limit):
            prompt = (content.get("title") or "Study illustration") + f" illustration {index + 1}"
            asset = generate_image_asset(notebook_id, prompt,
                                         parent_artifact_id=family_id)
            assets.append(asset["id"])
        if assets:
            content["generated_image_ids"] = assets
            revision["content"] = content
            artifact_store.save_revision(notebook_id, revision)
    except Exception as exc:  # noqa: BLE001
        revision = artifact_store.get_revision(notebook_id, family_id, revision_id)
        revision["visual_error"] = str(exc)[:500]
        artifact_store.save_revision(notebook_id, revision)


def run_artifact_job(notebook_id: str, job_id: str, job: dict[str, Any]) -> None:
    from .jobs import jobs_store

    family_id = job.get("target_id", "")
    revisions = artifact_store.list_revisions(notebook_id, family_id)
    revision_id = str((job.get("input_snapshot") or {}).get("revision_id", ""))
    target = next((item for item in revisions if item.get("id") == revision_id), None)
    if target is None and not revision_id:
        target = next((item for item in revisions
                       if item.get("status") in {"pending", "generating"}), None)
    if target is None and not revision_id and revisions:
        target = revisions[0]
    if target is None:
        raise ArtifactError("The artifact revision to generate is missing")

    def progress(value: int, stage: str) -> None:
        jobs_store.raise_if_cancel_requested(notebook_id, job_id)
        jobs_store.update(notebook_id, job_id, progress=value, stage=stage)

    try:
        progress(15, "Preparing generation")
        generate_revision(notebook_id, family_id, target["id"], progress)
    except JobCancelled:
        target = artifact_store.get_revision(notebook_id, family_id, target["id"])
        target.update({"status": "cancelled", "error": "Generation was cancelled."})
        artifact_store.save_revision(notebook_id, target)
        family = artifact_store.get_family(notebook_id, family_id)
        family.update({"status": "cancelled", "error": "Generation was cancelled."})
        artifact_store.save_family(notebook_id, family)
        raise
    jobs_store.update(notebook_id, job_id, status="succeeded", progress=100,
                      stage="Ready", retryable=False)


def run_image_job(notebook_id: str, job_id: str, job: dict[str, Any]) -> None:
    from .images import ImageError, image_ready, request_image, store_asset
    from .jobs import jobs_store

    family_id = job.get("target_id", "")
    revisions = artifact_store.list_revisions(notebook_id, family_id)
    revision_id = str((job.get("input_snapshot") or {}).get("revision_id", ""))
    revision = next((item for item in revisions if item.get("id") == revision_id), None)
    if revision is None and not revision_id:
        revision = next((item for item in revisions
                         if item.get("status") in {"pending", "generating"}), None)
    if revision is None:
        raise ArtifactError("The infographic revision to generate is missing")
    options = revision.get("options", {})
    settings = effective_settings(notebook_store.get_metadata(notebook_id))
    if not image_ready(settings):
        raise ImageError("Configure the image API before requesting an infographic")
    jobs_store.raise_if_cancel_requested(notebook_id, job_id)
    jobs_store.update(notebook_id, job_id, progress=15, stage="Preparing infographic")
    try:
        model = settings["apps_model"]
        reasoning_effort = ai.supported_reasoning_variant(
            model, settings.get("apps_reasoning_effort", ""))
        source_context = _excerpt_blocks(revision.get("source_snapshot", {}))
        prepared = ai.run_json(
            "Return ONLY valid JSON with one string field named prompt. Rewrite the request as a "
            "self-contained image-generation prompt for a clear educational infographic. Preserve "
            "the requested format, style, detail, and factual source content. Do not include source "
            "IDs in the visual.\n\nREQUEST:\n" + str(options.get("prompt", ""))
            + "\n\nSOURCE MATERIAL:\n" + (source_context or "No source material selected."),
            settings, notebook_store.get_metadata(notebook_id), model,
            variant=reasoning_effort)
        image_prompt = str(prepared.get("prompt", "")).strip()
        if not image_prompt:
            raise ImageError("The Apps model did not prepare an infographic prompt")
        jobs_store.update(notebook_id, job_id, progress=45, stage="Requesting image")
        image = request_image(settings, image_prompt, options.get("size", ""))
        jobs_store.raise_if_cancel_requested(notebook_id, job_id)
        asset = store_asset(notebook_id, image, "Generated infographic")
    except JobCancelled:
        revision.update({"status": "cancelled", "error": "Generation was cancelled."})
        artifact_store.save_revision(notebook_id, revision)
        family = artifact_store.get_family(notebook_id, family_id)
        family.update({"status": "cancelled", "error": "Generation was cancelled."})
        artifact_store.save_family(notebook_id, family)
        raise
    except Exception as exc:
        revision.update({"status": "failed", "error": str(exc)[:2000]})
        artifact_store.save_revision(notebook_id, revision)
        family = artifact_store.get_family(notebook_id, family_id)
        family.update({"status": "failed", "error": str(exc)[:2000]})
        artifact_store.save_family(notebook_id, family)
        raise
    revision = artifact_store.get_revision(notebook_id, family_id, revision["id"])
    revision.update({"status": "ready", "title": options.get("title") or "Generated infographic",
                     "model": model, "reasoning_effort": reasoning_effort,
                     "content": {**asset, "prompt": options.get("prompt", ""),
                                  "prepared_prompt": image_prompt,
                                 "revised_prompt": image.get("revised_prompt", ""),
                                 "parent_artifact_id": options.get("parent_artifact_id", "")},
                     "citations": []})
    artifact_store.save_revision(notebook_id, revision)
    artifact_store.publish_revision(notebook_id, family_id, revision["id"])
    jobs_store.update(notebook_id, job_id, status="succeeded", progress=100,
                      stage="Ready", retryable=False)


register_jobs()
