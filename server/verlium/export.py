"""Portable conversation exports, with no external resources or provider calls."""
import io
import re
import zipfile
from html import escape


def word(text: str) -> bytes:
    text = re.sub(r"[\x00-\x08\x0b\x0c\x0e-\x1f]", "", text)
    content = "".join('<w:p><w:r><w:t xml:space="preserve">' + escape(line) + '</w:t></w:r></w:p>'
                      for line in text.splitlines())
    data = io.BytesIO()
    with zipfile.ZipFile(data, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr("[Content_Types].xml", """<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
        <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
        <Override PartName="/word/document.xml"
        ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>""")
        z.writestr("_rels/.rels", """<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument"
        Target="word/document.xml"/></Relationships>""")
        z.writestr("word/document.xml",
                   '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
                   f'<w:body>{content}</w:body></w:document>')
    return data.getvalue()


def pdf(text: str) -> bytes:
    import pymupdf
    story = pymupdf.Story(html="<p>" + escape(text).replace("\n", "<br/>") + "</p>",
                          user_css="body {font-family:sans-serif; font-size:11pt; line-height:1.5}")
    out = io.BytesIO()
    writer = pymupdf.DocumentWriter(out)
    page = pymupdf.paper_rect("a4")
    more = True
    while more:
        device = writer.begin_page(page)
        more, _ = story.place(page + (40, 42, -40, -42))
        story.draw(device)
        writer.end_page()
    writer.close()
    return out.getvalue()


def add_highlights(page, marks: list[dict]) -> int:
    """Map displayed, normalized regions back to the unrotated PDF coordinate system."""
    import pymupdf
    count = 0
    for mark in marks:
        if mark.get("page") != page.number + 1:
            continue
        box = mark.get("rect")
        if not isinstance(box, list) or len(box) != 4 or any(type(v) not in (int, float) or not 0 <= v <= 1 for v in box):
            continue
        l, t, r, b = box
        if r <= l or b <= t:
            continue
        w, h = page.rect.width, page.rect.height
        area = pymupdf.Rect(l*w, t*h, r*w, b*h) * page.derotation_matrix
        annot = page.add_highlight_annot(area)
        annot.set_info(title="Verlium", content=str(mark.get("content") or "")[:4000])
        annot.update()
        count += 1
    return count


def annotated_pdf(data: bytes, marks: list[dict], page_no: int | None = None) -> tuple[bytes, int]:
    """Render one preview, or save an annotated copy without writing to the original file."""
    import pymupdf
    with pymupdf.open(stream=data, filetype="pdf") as doc:
        if doc.needs_pass or doc.page_count == 0:
            raise ValueError("Choose a readable PDF without a password.")
        if page_no is not None:
            if not 1 <= page_no <= doc.page_count:
                raise ValueError("Page out of range.")
            page = doc[page_no-1]
            add_highlights(page, marks)
            scale = min(3, 1900 / max(page.rect.width, page.rect.height, 1))
            rendered = page.get_pixmap(matrix=pymupdf.Matrix(scale, scale), alpha=False)
            return rendered.tobytes("png"), doc.page_count
        pages = {m.get("page") for m in marks if type(m.get("page")) is int}
        for number in pages:
            if 1 <= number <= doc.page_count:
                add_highlights(doc[number-1], marks)
        return doc.tobytes(garbage=3, deflate=True), doc.page_count
