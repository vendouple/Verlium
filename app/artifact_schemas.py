"""Versioned Pydantic schemas for generated learning artifacts.

Model output is validated strictly; a single bounded repair attempt is allowed
before the revision fails recoverably.  Invalid JSON never renders as a broken
artifact.
"""

from __future__ import annotations

from typing import Annotated, Any, Literal

from pydantic import BaseModel, ConfigDict, Field, ValidationError


class ArtifactError(RuntimeError):
    """Recoverable generation/validation error, safe to show the user."""


class ArtifactModel(BaseModel):
    model_config = ConfigDict(extra="ignore", str_strip_whitespace=True)


CitationIds = Annotated[list[str], Field(default_factory=list, max_length=40)]


class StudyGuideConcept(ArtifactModel):
    name: str = Field(min_length=1, max_length=200)
    description: str = Field(default="", max_length=4000)
    prerequisites: list[str] = Field(default_factory=list, max_length=20)


class StudyGuideConceptMap(ArtifactModel):
    summary: str = Field(default="", max_length=2000)
    concepts: list[StudyGuideConcept] = Field(default_factory=list, max_length=40)


class StudyGuideSection(ArtifactModel):
    id: str = Field(default="", max_length=80)
    title: str = Field(min_length=1, max_length=200)
    body: str = Field(default="", max_length=8000)
    citations: CitationIds = Field(default_factory=list)


class FormulaEntry(ArtifactModel):
    name: str = Field(min_length=1, max_length=200)
    expression: str = Field(default="", max_length=1000)
    notes: str = Field(default="", max_length=1000)


class WorkedExampleStep(ArtifactModel):
    explanation: str = Field(min_length=1, max_length=4000)
    expression: str = Field(default="", max_length=2000)


class WorkedExample(ArtifactModel):
    title: str = Field(min_length=1, max_length=200)
    problem: str = Field(min_length=1, max_length=4000)
    steps: list[WorkedExampleStep] = Field(default_factory=list, max_length=30)
    result: str = Field(default="", max_length=2000)
    citations: CitationIds = Field(default_factory=list)


class CommonMistake(ArtifactModel):
    mistake: str = Field(min_length=1, max_length=2000)
    correction: str = Field(default="", max_length=2000)


class RecallCheck(ArtifactModel):
    id: str = Field(default="", max_length=80)
    question: str = Field(min_length=1, max_length=2000)
    answer: str = Field(default="", max_length=4000)
    citations: CitationIds = Field(default_factory=list)


class StudyGuideContent(ArtifactModel):
    version: Literal[1] = 1
    title: str = Field(default="", max_length=200)
    overview: str = Field(default="", max_length=4000)
    learning_objectives: list[str] = Field(default_factory=list, max_length=30)
    concept_map: StudyGuideConceptMap = Field(default_factory=StudyGuideConceptMap)
    core_concepts: list[StudyGuideSection] = Field(default_factory=list, max_length=40)
    formula_sheet: list[FormulaEntry] = Field(default_factory=list, max_length=40)
    worked_examples: list[WorkedExample] = Field(default_factory=list, max_length=20)
    common_mistakes: list[CommonMistake] = Field(default_factory=list, max_length=30)
    recall_checks: list[RecallCheck] = Field(default_factory=list, max_length=40)
    mastery_checklist: list[str] = Field(default_factory=list, max_length=40)
    next_actions: list[str] = Field(default_factory=list, max_length=20)


QuizQuestionType = Literal["multiple_choice", "multiple_select", "fill_blank",
                           "short_answer", "essay"]


class QuizChoice(ArtifactModel):
    id: str = Field(default="", max_length=40)
    text: str = Field(min_length=1, max_length=2000)


class QuizQuestion(ArtifactModel):
    id: str = Field(default="", max_length=80)
    type: QuizQuestionType
    prompt: str = Field(min_length=1, max_length=4000)
    choices: list[QuizChoice] = Field(default_factory=list, max_length=8)
    correct_choices: list[str] = Field(default_factory=list, max_length=8)
    accepted_answers: list[str] = Field(default_factory=list, max_length=10)
    rubric: list[str] = Field(default_factory=list, max_length=10)
    explanation: str = Field(default="", max_length=4000)
    citations: CitationIds = Field(default_factory=list)


class QuizContent(ArtifactModel):
    version: Literal[1] = 1
    difficulty: Literal["easy", "medium", "hard"] = "medium"
    questions: list[QuizQuestion] = Field(default_factory=list, max_length=40)


class Flashcard(ArtifactModel):
    id: str = Field(default="", max_length=80)
    front: str = Field(min_length=1, max_length=2000)
    back: str = Field(min_length=1, max_length=4000)
    explanation: str = Field(default="", max_length=4000)
    citations: CitationIds = Field(default_factory=list)


class FlashcardContent(ArtifactModel):
    version: Literal[1] = 1
    cards: list[Flashcard] = Field(default_factory=list, max_length=60)


class SlideBlock(ArtifactModel):
    type: Literal["text", "bullets"] = "text"
    text: str = Field(default="", max_length=2000)
    items: list[str] = Field(default_factory=list, max_length=12)


class Slide(ArtifactModel):
    id: str = Field(default="", max_length=80)
    title: str = Field(min_length=1, max_length=200)
    body: list[SlideBlock] = Field(default_factory=list, max_length=10)
    layout: Literal["title", "bullets", "two_column", "image_right"] = "bullets"
    notes: str = Field(default="", max_length=4000)
    citations: CitationIds = Field(default_factory=list)
    image_asset_id: str = Field(default="", max_length=80)


class SlideDeckContent(ArtifactModel):
    version: Literal[1] = 1
    title: str = Field(default="", max_length=200)
    theme: str = Field(default="chalk", max_length=40)
    language: str = Field(default="auto", max_length=20)
    slides: list[Slide] = Field(default_factory=list, max_length=40)


class ImageContent(ArtifactModel):
    version: Literal[1] = 1
    prompt: str = Field(default="", max_length=2000)
    model: str = Field(default="", max_length=200)
    size: str = Field(default="", max_length=20)
    asset_path: str = Field(default="", max_length=400)
    mime: str = Field(default="", max_length=80)
    width: int = 0
    height: int = 0
    parent_artifact_id: str = Field(default="", max_length=80)
    label: str = "Generated infographic"


CONTENT_SCHEMAS: dict[str, type[ArtifactModel]] = {
    "study_guide": StudyGuideContent,
    "quiz": QuizContent,
    "flashcards": FlashcardContent,
    "slide_deck": SlideDeckContent,
    "image": ImageContent,
}


def content_schema(kind: str) -> type[ArtifactModel]:
    try:
        return CONTENT_SCHEMAS[kind]
    except KeyError:
        raise ArtifactError(f"Unsupported artifact type '{kind}'") from None


def parse_content(kind: str, data: Any) -> dict[str, Any]:
    """Validate model output into the stored content shape."""
    schema = content_schema(kind)
    if not isinstance(data, dict):
        raise ArtifactError("The model returned a JSON value that was not an object")
    if kind == "quiz":
        data = _normalize_quiz_content(data)
    try:
        model = schema.model_validate(data)
    except ValidationError as exc:
        detail = exc.errors()[0] if exc.errors() else {}
        location = ".".join(str(part) for part in detail.get("loc", ())[:3]) or "content"
        raise ArtifactError(f"Invalid {kind.replace('_', ' ')} content at {location}: "
                            f"{detail.get('msg', 'validation failed')}") from None
    return model.model_dump(mode="json")


def _normalize_quiz_content(data: dict[str, Any]) -> dict[str, Any]:
    """Canonicalize common model variants without weakening quiz validation."""
    normalized = dict(data)
    questions = data.get("questions")
    if not isinstance(questions, list):
        return normalized
    normalized["questions"] = []
    for raw_question in questions:
        if not isinstance(raw_question, dict):
            normalized["questions"].append(raw_question)
            continue
        question = dict(raw_question)
        if "choices" not in question and isinstance(question.get("options"), list):
            question["choices"] = question["options"]
        choices = question.get("choices")
        if isinstance(choices, list):
            question["choices"] = [
                {"text": choice} if isinstance(choice, str) else choice
                for choice in choices
            ]
        if "correct_choices" not in question:
            answer = question.get("correct_choice", question.get("correct_answer"))
            if answer is not None:
                question["correct_choices"] = answer if isinstance(answer, list) else [answer]
        if isinstance(question.get("correct_choices"), list):
            question["correct_choices"] = [str(item) for item in question["correct_choices"]]
        normalized["questions"].append(question)
    return normalized


def validate_citation_ids(kind: str, content: dict[str, Any],
                          allowed: set[str]) -> tuple[dict[str, Any], list[str]]:
    """Strip citation IDs that were not part of the captured source snapshot."""
    removed: list[str] = []

    def clean(ids: Any) -> list[str]:
        result = []
        for item in ids or []:
            text = str(item).strip()
            if not text:
                continue
            if text in allowed:
                result.append(text)
            else:
                removed.append(text)
        return result

    if kind == "study_guide":
        for section in content.get("core_concepts", []):
            section["citations"] = clean(section.get("citations"))
        for example in content.get("worked_examples", []):
            example["citations"] = clean(example.get("citations"))
        for check in content.get("recall_checks", []):
            check["citations"] = clean(check.get("citations"))
    elif kind == "quiz":
        for question in content.get("questions", []):
            question["citations"] = clean(question.get("citations"))
    elif kind == "flashcards":
        for card in content.get("cards", []):
            card["citations"] = clean(card.get("citations"))
    elif kind == "slide_deck":
        for slide in content.get("slides", []):
            slide["citations"] = clean(slide.get("citations"))
    return content, list(dict.fromkeys(removed))


def ensure_ids(kind: str, content: dict[str, Any]) -> dict[str, Any]:
    """Give every addressable item a stable ID so progress can key off it."""
    if kind == "study_guide":
        for index, section in enumerate(content.get("core_concepts", []), 1):
            section["id"] = section.get("id") or f"concept-{index}"
        for index, check in enumerate(content.get("recall_checks", []), 1):
            check["id"] = check.get("id") or f"recall-{index}"
    elif kind == "quiz":
        for index, question in enumerate(content.get("questions", []), 1):
            question["id"] = question.get("id") or f"q{index}"
            for choice_index, choice in enumerate(question.get("choices", []), 1):
                choice["id"] = choice.get("id") or f"q{index}c{choice_index}"
            choice_ids = [choice["id"] for choice in question.get("choices", [])]
            choice_text = {choice.get("text", "").casefold(): choice["id"]
                           for choice in question.get("choices", [])}
            resolved = []
            for raw in question.get("correct_choices", []):
                answer = str(raw).strip()
                if answer in choice_ids:
                    resolved.append(answer)
                elif answer.isdigit() and int(answer) < len(choice_ids):
                    resolved.append(choice_ids[int(answer)])
                elif answer.casefold() in choice_text:
                    resolved.append(choice_text[answer.casefold()])
                else:
                    resolved.append(answer)
            question["correct_choices"] = list(dict.fromkeys(resolved))
    elif kind == "flashcards":
        for index, card in enumerate(content.get("cards", []), 1):
            card["id"] = card.get("id") or f"card-{index}"
    elif kind == "slide_deck":
        for index, slide in enumerate(content.get("slides", []), 1):
            slide["id"] = slide.get("id") or f"slide-{index}"
    return content
