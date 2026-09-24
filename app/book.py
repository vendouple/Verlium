from __future__ import annotations

import json
import re
import hashlib
from collections import Counter
from pathlib import Path
from threading import RLock
from typing import Any

from .config import ROOT


STOPWORDS = {
    "the", "and", "that", "with", "from", "this", "then", "than", "into", "when",
    "where", "what", "which", "while", "have", "has", "had", "were", "was", "are",
    "for", "not", "but", "you", "your", "our", "they", "their", "there", "here",
    "function", "example", "figure", "chapter", "section", "solution", "using",
}
MIN_NATIVE_ALNUM = 20
OCR_DPI = 200
PAGE_CACHE_VERSION = 2


def tokens(text: str) -> list[str]:
    return [word for word in re.findall(r"[a-zA-Z]{3,}", text.casefold())
            if word not in STOPWORDS]


class BookIndex:
    def __init__(self) -> None:
        self._path: Path | None = None
        self._mtime = 0.0
        self._pages: list[dict[str, Any]] = []
        self._lock = RLock()

    def load(self, pdf_path: str) -> list[dict[str, Any]]:
        path = Path(pdf_path).expanduser().resolve()
        if not path.exists():
            raise FileNotFoundError(path)
        with self._lock:
            if self._path == path and self._mtime == path.stat().st_mtime and self._pages:
                return self._pages
            path_hash = hashlib.sha1(str(path).encode("utf-8")).hexdigest()[:10]
            cache = ROOT / ".cache" / f"{path.stem}-{path_hash}.pages-v{PAGE_CACHE_VERSION}.json"
            cache.parent.mkdir(parents=True, exist_ok=True)
            if cache.exists() and cache.stat().st_mtime >= path.stat().st_mtime:
                self._pages = json.loads(cache.read_text(encoding="utf-8"))
            else:
                self._pages = self._extract(path)
                temporary = cache.with_suffix(".tmp")
                temporary.write_text(json.dumps(self._pages, ensure_ascii=False), encoding="utf-8")
                temporary.replace(cache)
            self._path = path
            self._mtime = path.stat().st_mtime
            return self._pages

    @staticmethod
    def _extract(path: Path) -> list[dict[str, Any]]:
        try:
            import fitz
        except ImportError as exc:
            raise RuntimeError("Install PyMuPDF: pip install pymupdf") from exc

        pages: list[dict[str, Any]] = []
        current_section = ""
        ocr_engine = None
        with fitz.open(str(path)) as doc:
            for index, page in enumerate(doc):
                page_number = index + 1
                native_text = page.get_text("text").strip()
                text = native_text
                if BookIndex._alnum_count(native_text) < MIN_NATIVE_ALNUM:
                    if ocr_engine is None:
                        try:
                            ocr_engine = BookIndex._new_ocr_engine()
                        except Exception as exc:
                            raise RuntimeError(
                                f"OCR initialization failed for {path}, PDF page {page_number}: {exc}") from exc
                    try:
                        pixmap = page.get_pixmap(dpi=OCR_DPI, colorspace=fitz.csRGB, alpha=False)
                        result = ocr_engine(pixmap.tobytes("png"))
                        ocr_text = "\n".join(getattr(result, "txts", None) or ()).strip()
                    except Exception as exc:
                        raise RuntimeError(
                            f"OCR failed for {path}, PDF page {page_number}: {exc}") from exc
                    if BookIndex._alnum_count(ocr_text) > BookIndex._alnum_count(native_text):
                        text = ocr_text
                section_match = re.search(r"section\s+(\d+\.\d+)", text[:500], re.IGNORECASE)
                if section_match:
                    current_section = section_match.group(1)
                printed = BookIndex._printed_page(text)
                pages.append({
                    "id": f"BOOK-P{page_number}",
                    "pdf_page": page_number,
                    "printed_page": printed,
                    "section": current_section,
                    "text": text,
                    "token_counts": Counter(tokens(text)),
                })
        return pages

    @staticmethod
    def _alnum_count(text: str) -> int:
        return sum(character.isalnum() for character in text)

    @staticmethod
    def _new_ocr_engine():
        try:
            from rapidocr import RapidOCR
        except ImportError as exc:
            raise RuntimeError(
                "PDF OCR requires rapidocr==3.9.2 and onnxruntime==1.30.0") from exc
        return RapidOCR(params={"Global.log_level": "warning"})

    @staticmethod
    def _printed_page(text: str) -> str:
        first = text[:600].replace("\t", " ")
        match = re.search(r"^\s*(\d{1,4})\s+(?:chapter|Chapter)", first)
        if match:
            return match.group(1)
        match = re.search(r"section\s+\d+\.\d+[^\n]{0,180}?\s(\d{1,4})\s*(?:\n|$)",
                          first, re.IGNORECASE)
        return match.group(1) if match else ""

    def search(self, pdf_path: str, transcript: str, source_id: str,
               source_title: str, section: str = "", limit: int = 6) -> list[dict[str, Any]]:
        pages = self.load(pdf_path)
        query = Counter(tokens(transcript[-18000:]))
        scored = []
        for page in pages:
            if section and page["section"] and page["section"] != section:
                continue
            counts = page["token_counts"]
            overlap = sum(min(count, counts.get(word, 0)) for word, count in query.items())
            section_bonus = 20 if section and page["section"] == section else 0
            score = overlap + section_bonus
            if score:
                scored.append((score, page))
        scored.sort(key=lambda pair: pair[0], reverse=True)
        return [self._public_page(page, source_id, source_title)
                for _, page in scored[:limit]]

    @staticmethod
    def _public_page(page: dict[str, Any], source_id: str,
                     source_title: str) -> dict[str, Any]:
        text = page["text"]
        return {
            "id": f"SRC-{source_id[:8]}-P{page['pdf_page']}",
            "source_id": source_id,
            "source_title": source_title,
            "pdf_page": page["pdf_page"],
            "printed_page": page["printed_page"],
            "section": page["section"],
            "quote": text[:1800].strip(),
            "text": text[:5000],
        }


book_index = BookIndex()
