from __future__ import annotations

import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

from app import book


class BookOcrTests(unittest.TestCase):
    def test_scanned_pdf_is_readable_with_installed_ocr_engine(self):
        import fitz
        from PIL import Image, ImageDraw, ImageFont

        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "scanned.pdf"
            image = Image.new("RGB", (1600, 170), "white")
            font = ImageFont.truetype("C:/Windows/Fonts/arial.ttf", 58) if Path(
                "C:/Windows/Fonts/arial.ttf").exists() else ImageFont.load_default(size=58)
            ImageDraw.Draw(image).text((40, 38), "Notebook optical recognition test", font=font, fill="black")
            import io
            buffer = io.BytesIO()
            image.save(buffer, format="PNG")
            with fitz.open() as document:
                page = document.new_page(width=800, height=85)
                page.insert_image(page.rect, stream=buffer.getvalue())
                document.save(path)
            with patch.object(book, "ROOT", Path(directory)):
                pages = book.BookIndex().load(str(path))
            self.assertIn("optical recognition test", " ".join(pages[0]["text"].lower().split()))

    def document(self, texts):
        pages = []
        for text in texts:
            page = MagicMock()
            page.get_text.return_value = text
            page.get_pixmap.return_value.tobytes.return_value = b"png-page"
            pages.append(page)
        document = MagicMock()
        document.__enter__.return_value = pages
        document.__exit__.return_value = False
        return document, pages

    def test_mixed_pdf_only_ocrs_sparse_pages_and_reuses_engine(self):
        native = "This searchable page contains enough native text to avoid optical recognition."
        document, pages = self.document([native, "", "page 3"])
        engine = MagicMock()
        engine.side_effect = [MagicMock(txts=["Scanned", "calculus"]), MagicMock(txts=[])]
        with patch.dict("sys.modules", {"fitz": MagicMock(open=MagicMock(return_value=document), csRGB="RGB")}), \
                patch.object(book.BookIndex, "_new_ocr_engine", return_value=engine) as create:
            result = book.BookIndex._extract(Path("mixed.pdf"))
        create.assert_called_once()
        self.assertEqual(engine.call_count, 2)
        self.assertEqual(result[0]["text"], native)
        self.assertEqual(result[1]["text"], "Scanned\ncalculus")
        self.assertEqual(result[2]["text"], "page 3")
        pages[0].get_pixmap.assert_not_called()
        pages[1].get_pixmap.assert_called_once_with(dpi=200, colorspace="RGB", alpha=False)
        pages[1].get_pixmap.return_value.tobytes.assert_called_once_with("png")

    def test_better_sparse_native_text_wins_over_ocr(self):
        document, _ = self.document(["x = 1"])
        engine = MagicMock(return_value=MagicMock(txts=["x"]))
        with patch.dict("sys.modules", {"fitz": MagicMock(open=MagicMock(return_value=document), csRGB="RGB")}), \
                patch.object(book.BookIndex, "_new_ocr_engine", return_value=engine):
            result = book.BookIndex._extract(Path("sparse.pdf"))
        self.assertEqual(result[0]["text"], "x = 1")

    def test_ocr_failure_reports_page_and_closes_document(self):
        document, _ = self.document([""])
        engine = MagicMock(side_effect=RuntimeError("inference failed"))
        with patch.dict("sys.modules", {"fitz": MagicMock(open=MagicMock(return_value=document), csRGB="RGB")}), \
                patch.object(book.BookIndex, "_new_ocr_engine", return_value=engine):
            with self.assertRaisesRegex(RuntimeError, r"PDF page 1"):
                book.BookIndex._extract(Path("scan.pdf"))
        document.__exit__.assert_called_once()

    def test_versioned_cache_is_atomic_and_skips_repeat_ocr(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "scan.pdf"
            path.write_bytes(b"pdf")
            index = book.BookIndex()
            pages = [{"id": "BOOK-P1", "pdf_page": 1, "printed_page": "", "section": "",
                      "text": "OCR text", "token_counts": {"ocr": 1}}]
            with patch.object(book, "ROOT", Path(directory)), patch.object(
                    index, "_extract", return_value=pages) as extract:
                self.assertEqual(index.load(str(path)), pages)
                index._pages = []
                self.assertEqual(index.load(str(path)), pages)
            extract.assert_called_once()
            cache = next((Path(directory) / ".cache").glob("*.pages-v2.json"))
            self.assertEqual(json.loads(cache.read_text(encoding="utf-8"))[0]["text"], "OCR text")
            self.assertFalse(list((Path(directory) / ".cache").glob("*.tmp")))


if __name__ == "__main__":
    unittest.main()
