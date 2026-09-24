"""Server-side PPTX export for slide-deck artifact revisions.

Constrained layouts keep the exported package readable in PowerPoint and
LibreOffice while the in-app deck remains the source of truth.
"""

from __future__ import annotations

import io
from typing import Any

from .artifact_schemas import ArtifactError


def _add_text_body(slide, blocks: list[dict[str, Any]]) -> None:
    top = 1.35
    for block in blocks:
        if block.get("type") == "bullets" and block.get("items"):
            shape = slide.shapes.add_textbox(0.7, top, 8.6, 0.5 + 0.42 * len(block["items"]))
            frame = shape.text_frame
            frame.word_wrap = True
            for index, item in enumerate(block["items"][:10]):
                paragraph = frame.paragraphs[0] if index == 0 else frame.add_paragraph()
                paragraph.text = f"• {item}"
                paragraph.font.size = 18
            top += 0.6 + 0.42 * min(len(block["items"]), 10)
        elif block.get("text"):
            shape = slide.shapes.add_textbox(0.7, top, 8.6, 1.2)
            frame = shape.text_frame
            frame.word_wrap = True
            frame.text = str(block["text"])[:1200]
            frame.paragraphs[0].font.size = 18
            top += 1.3


def build_pptx(content: dict[str, Any], citations: list[dict[str, Any]],
               asset_paths: dict[str, str]) -> bytes:
    try:
        from pptx import Presentation
        from pptx.util import Inches, Pt
    except ImportError as exc:  # pragma: no cover - dependency is pinned
        raise ArtifactError("PPTX export requires the python-pptx package") from exc

    slides = content.get("slides", [])
    if not slides:
        raise ArtifactError("The deck has no slides to export")
    presentation = Presentation()
    presentation.slide_width = Inches(10)
    presentation.slide_height = Inches(7.5)
    blank = presentation.slide_layouts[6]
    citation_labels = {item["id"]: item.get("label") or item["id"] for item in citations}

    for source_slide in slides:
        slide = presentation.slides.add_slide(blank)
        title_shape = slide.shapes.add_textbox(Inches(0.7), Inches(0.4), Inches(8.6), Inches(0.9))
        title_frame = title_shape.text_frame
        title_frame.word_wrap = True
        title_frame.text = str(source_slide.get("title", ""))[:200]
        title_frame.paragraphs[0].font.size = Pt(30)
        title_frame.paragraphs[0].font.bold = True
        _add_text_body(slide, source_slide.get("body", []))
        asset_id = source_slide.get("image_asset_id", "")
        asset_path = asset_paths.get(asset_id)
        if asset_path:
            try:
                slide.shapes.add_picture(asset_path, Inches(6.0), Inches(4.2), height=Inches(2.6))
            except (OSError, ValueError):
                pass
        notes = source_slide.get("notes", "")
        if notes:
            slide.notes_slide.notes_text_frame.text = str(notes)[:4000]
        labels = [citation_labels.get(item, item)
                  for item in source_slide.get("citations", []) if item]
        if labels:
            footer = slide.shapes.add_textbox(Inches(0.7), Inches(7.0), Inches(8.6), Inches(0.4))
            footer_frame = footer.text_frame
            footer_frame.word_wrap = True
            footer_frame.text = "Sources: " + "; ".join(labels)[:900]
            footer_frame.paragraphs[0].font.size = Pt(10)

    buffer = io.BytesIO()
    presentation.save(buffer)
    return buffer.getvalue()
