"""Independent WordprocessingML fixtures for the native Swift DOCX implementation."""
import json
from pathlib import Path
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
from shutil import copyfile
from hashlib import sha256
from xml.etree import ElementTree
from zipfile import ZipFile

from docx import Document
from docx.enum.style import WD_STYLE_TYPE
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.opc.constants import RELATIONSHIP_TYPE
from docx.opc.packuri import PackURI
from docx.opc.part import Part
from docx.shared import Pt
from Tools.docx_probe import Manuscript, Paragraph, Run, export_bytes, import_bytes


def scramble_word_central_directory(path):
    """Move the main part first in the ZIP index while keeping its local record in place."""
    data = path.read_bytes()
    end = data.rindex(b"PK\x05\x06")
    start = struct.unpack_from("<I", data, end + 16)[0]
    records = []
    cursor = start
    while cursor < end:
        assert data[cursor:cursor + 4] == b"PK\x01\x02"
        name_size, extra_size, comment_size = struct.unpack_from("<HHH", data, cursor + 28)
        stop = cursor + 46 + name_size + extra_size + comment_size
        name = data[cursor + 46:cursor + 46 + name_size]
        records.append((name, data[cursor:stop]))
        cursor = stop
    assert cursor == end
    main = b"word/document.xml"
    records.sort(key=lambda item: item[0] != main)
    path.write_bytes(data[:start] + b"".join(record for _, record in records) + data[end:])
    with ZipFile(path) as package:
        entries = package.infolist()
        assert entries[0].filename == main.decode()
        assert entries[0].header_offset > min(entry.header_offset for entry in entries[1:])
        assert package.testzip() is None


def verify_citation(executable, source, directory, *, existing_notes):
    edited = directory / ("附脚注引用.docx" if existing_notes else "新脚注引用.docx")
    copyfile(source, edited)
    result = subprocess.run([executable, "--verify-word-citation", edited])
    if result.returncode:
        # These are generated fixtures. Report their structural references when a parser rejects one.
        with ZipFile(edited) as package:
            for name in ("word/document.xml", "word/_rels/document.xml.rels", "word/footnotes.xml"):
                if name in package.namelist():
                    print(name, package.read(name)[:3500].decode("utf-8", errors="replace"), flush=True)
        result.check_returncode()
    word = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    changed = {"word/document.xml", "word/footnotes.xml"}
    if not existing_notes:
        changed.update({"[Content_Types].xml", "word/_rels/document.xml.rels"})

    with ZipFile(source) as original, ZipFile(edited) as saved:
        assert saved.testzip() is None
        for name in original.namelist():
            if name not in changed:
                assert original.read(name) == saved.read(name), name
        body = ElementTree.fromstring(saved.read("word/document.xml"))
        notes = ElementTree.fromstring(saved.read("word/footnotes.xml"))
        paragraph = body.find(f".//{word}p")
        text_before, marker, text_after = paragraph.findall(word + "r")
        assert len(text_before.find(word + "t").text) == 1
        assert text_after.find(word + "t") is not None
        reference = marker.find(word + "footnoteReference")
        note_id = reference.attrib[word + "id"]
        new_note = next(note for note in notes if note.attrib[word + "id"] == note_id)
        assert ["".join(p.itertext()).strip() for p in new_note.findall(word + "p")] == [
            "某某：《引文出处》，第 29 页。", "版本说明。"
        ]
        if existing_notes:
            previous = ElementTree.fromstring(original.read("word/footnotes.xml"))
            def canonical(note):
                return ElementTree.canonicalize(ElementTree.tostring(note), strip_text=True)

            assert {canonical(note) for note in previous} <= {canonical(note) for note in notes}
        else:
            relations = ElementTree.fromstring(saved.read("word/_rels/document.xml.rels"))
            assert any(item.get("Type", "").endswith("/footnotes") and item.get("Target") == "footnotes.xml"
                       for item in relations)
            types = ElementTree.fromstring(saved.read("[Content_Types].xml"))
            assert any(item.get("PartName") == "/word/footnotes.xml" for item in types)


def verify_paragraph_settings(executable, source, directory):
    edited = directory / "段落设置.docx"
    copyfile(source, edited)
    subprocess.run([executable, "--verify-word-paragraph", edited], check=True)
    word = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
    word15 = "{http://schemas.microsoft.com/office/word/2012/wordml}"
    with ZipFile(source) as original, ZipFile(edited) as saved:
        for name in original.namelist():
            if name not in {"word/document.xml", "word/styles.xml"}:
                assert original.read(name) == saved.read(name), name
        body = ElementTree.fromstring(saved.read("word/document.xml")).find(word + "body")
        paragraphs = body.findall(word + "p")
        old = ElementTree.fromstring(original.read("word/document.xml")).find(word + "body")
        assert ElementTree.tostring(paragraphs[1]) == ElementTree.tostring(old.findall(word + "p")[1])
        properties = paragraphs[0].find(word + "pPr")
        assert properties.find(word + "jc").get(word + "val") == "right"
        assert properties.find(word + "outlineLvl").get(word + "val") == "2"
        assert properties.find(word15 + "collapsed").get(word15 + "val") == "1"
        assert properties.find(word + "pBdr") is not None
        assert properties.find(word + "pStyle") is not None
        assert properties.find(word + "ind").attrib == {word + "leftChars": "200", word + "right": "240",
                                                        word + "hangingChars": "100"}
        spacing = properties.find(word + "spacing")
        assert spacing.get(word + "beforeLines") == "50"
        assert spacing.get(word + "line") == "460"
        assert spacing.get(word + "lineRule") == "exact"
        assert properties.find(word + "keepNext").get(word + "val") == "1"
        assert properties.find(word + "autoSpaceDE").get(word + "val") == "0"
        assert properties.find(word + "textAlignment").get(word + "val") == "baseline"
        tab = properties.find(f"{word}tabs/{word}tab")
        assert tab.get(word + "pos") == "720" and tab.get(word + "leader") == "dot"
        styles = ElementTree.fromstring(saved.read("word/styles.xml"))
        normal = next(s for s in styles.findall(word + "style") if s.get(word + "styleId") == "Normal")
        assert normal.find(f"{word}pPr/{word}jc").get(word + "val") == "right"
    assert Document(edited).paragraphs[0].alignment == WD_ALIGN_PARAGRAPH.RIGHT


def verify_columns(executable, directory):
    from docx.enum.section import WD_SECTION
    from docx.enum.text import WD_BREAK

    word = Document()
    first = word.sections[0]
    first.page_width, first.page_height = Pt(432), Pt(540)
    first.left_margin = first.right_margin = first.top_margin = first.bottom_margin = Pt(48)
    first.footer_distance = Pt(18)
    footer = first.footer.paragraphs[0]
    footer.add_run("P")
    for key, label in [("PAGE", "of"), ("NUMPAGES", "S"), ("SECTIONPAGES", "")]:
        if key == "NUMPAGES":
            for kind in ["begin", "separate", "end"]:
                field = OxmlElement("w:fldChar")
                field.set(qn("w:fldCharType"), kind)
                footer.add_run()._r.append(field)
                if kind == "begin":
                    for value in (" NUM", "PAGES "):
                        code = OxmlElement("w:instrText")
                        code.text = value
                        footer.add_run()._r.append(code)
                if kind == "separate":
                    footer.add_run("999")
        else:
            field = OxmlElement("w:fldSimple")
            field.set(qn("w:instr"), key)
            footer._p.append(field)
        footer.add_run(label)

    def columns(section, count, widths=()):
        node = section._sectPr.find(qn("w:cols"))
        node.clear()
        node.set(qn("w:num"), str(count))
        node.set(qn("w:space"), "480")
        node.set(qn("w:sep"), "1")
        if widths:
            node.set(qn("w:equalWidth"), "0")
            for width in widths:
                col = OxmlElement("w:col")
                col.set(qn("w:w"), str(width * 20))
                col.set(qn("w:space"), "480")
                node.append(col)

    word.add_paragraph("WideTitle")
    columns(word.add_section(WD_SECTION.CONTINUOUS), 2, [120, 192])
    p = word.add_paragraph("LeftBlock")
    p.add_run().add_break(WD_BREAK.COLUMN)
    p.add_run("RightBlock")
    note = OxmlElement("w:footnoteReference")
    note.set(qn("w:id"), "5")
    p.add_run()._r.append(note)
    xml = b'<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:footnote w:id="5"><w:p><w:r><w:footnoteRef/><w:t> ColumnNote</w:t></w:r></w:p></w:footnote></w:footnotes>'
    part = Part(PackURI("/word/footnotes.xml"),
                "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml", xml, word.part.package)
    word.part.relate_to(part, RELATIONSHIP_TYPE.FOOTNOTES)
    columns(word.add_section(WD_SECTION.CONTINUOUS), 1)
    word.add_paragraph("WideAgain")
    second = word.add_section(WD_SECTION.ODD_PAGE)
    columns(second, 2)
    start = OxmlElement("w:pgNumType")
    start.set(qn("w:start"), "7")
    second._sectPr.append(start)
    p = word.add_paragraph("ManualLeft")
    p.add_run().add_break(WD_BREAK.COLUMN)
    p.add_run("ManualRight")
    p.add_run().add_break(WD_BREAK.COLUMN)
    p.add_run("BeforePageBreak")
    word.add_paragraph("AutoOne").paragraph_format.page_break_before = True
    for label in ["Two", "Three", "Four", "Five", "Six", "Seven", "Eight"]:
        word.add_paragraph("Auto" + label)
    source = directory / "论文分栏与页数.docx"
    word.save(source)
    before = sha256(source.read_bytes()).digest()
    subprocess.run([executable, "--verify-word-columns", source], check=True)
    assert sha256(source.read_bytes()).digest() == before


def verify_page_flow(executable, directory):
    from docx.enum.section import WD_SECTION
    from docx.enum.text import WD_BREAK
    from io import BytesIO
    import base64

    word = Document()
    section = word.sections[0]
    section.page_width, section.page_height = Pt(396), Pt(432)
    section.left_margin = section.right_margin = section.top_margin = section.bottom_margin = Pt(48)
    section.header_distance = section.footer_distance = Pt(18)
    word.settings.odd_and_even_pages_header_footer = True
    section.different_first_page_header_footer = True
    for part, label in [(section.first_page_footer, "First"), (section.footer, "Odd"),
                        (section.even_page_footer, "Even")]:
        p = part.paragraphs[0]
        p.alignment = WD_ALIGN_PARAGRAPH.RIGHT
        p.add_run(label + " ")
        field = OxmlElement("w:fldSimple")
        field.set(qn("w:instr"), " PAGE ")
        p._p.append(field)
    page = OxmlElement("w:pgNumType")
    page.set(qn("w:fmt"), "upperRoman")
    section._sectPr.append(page)

    p = word.add_paragraph()
    p.paragraph_format.keep_with_next = True
    p.paragraph_format.keep_together = True
    p.paragraph_format.line_spacing = Pt(21)
    p.paragraph_format.space_after = Pt(12)
    run = p.add_run("排版“测试”与《论语》")
    run.font.size = Pt(12.5)
    space = OxmlElement("w:spacing")
    space.set(qn("w:val"), "15")
    run._r.get_or_add_rPr().append(space)
    word.add_section(WD_SECTION.CONTINUOUS).different_first_page_header_footer = False
    p = word.add_paragraph()
    png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC")
    picture = p.add_run().add_picture(BytesIO(png), width=Pt(72), height=Pt(52))._inline
    picture.tag = qn("wp:anchor")
    pos = OxmlElement("wp:positionH")
    align = OxmlElement("wp:align")
    align.text = "right"
    pos.append(align)
    picture.insert(0, pos)
    picture.insert(2, OxmlElement("wp:wrapSquare"))
    p.add_run("Wrapped text " + "书稿正文，注意标点。" * 6)
    p = word.add_paragraph()
    p.add_run().add_break(WD_BREAK.PAGE)
    p.add_run().add_break(WD_BREAK.PAGE)
    p.add_run("Table begins")
    table = word.add_table(rows=33, cols=2)
    table.rows[0]._tr.get_or_add_trPr().append(OxmlElement("w:tblHeader"))
    for i, row in enumerate(table.rows):
        row.cells[0].text = f"R{i:03d}" if i else "KeyTitle"
        row.cells[1].text = f"V{i:03d}" if i else "ValueTitle"
    word.add_paragraph("AfterTable")
    word.add_section(WD_SECTION.ODD_PAGE)
    word.add_paragraph("LastSection")
    source = directory / "分节与图表.docx"
    word.save(source)
    before = sha256(source.read_bytes()).digest()
    subprocess.run([executable, "--verify-word-flow", source], check=True)
    assert sha256(source.read_bytes()).digest() == before


def verify_word_preview(executable, directory):
    word = Document()
    section = word.sections[0]
    section.page_width = Pt(504)
    section.page_height = Pt(684)
    section.left_margin = Pt(90)
    section.right_margin = Pt(54)
    footer = section.footer.paragraphs[0]
    footer.add_run("KongWriter fixture ")
    for kind in ("begin", "separate", "end"):
        if kind == "separate":
            instruction = OxmlElement("w:instrText")
            instruction.text = " PAGE "
            footer.add_run()._r.append(instruction)
        field = OxmlElement("w:fldChar")
        field.set(qn("w:fldCharType"), kind)
        footer.add_run()._r.append(field)
        if kind == "separate":
            footer.add_run("99")
    base = word.styles.add_style("Paper title base", WD_STYLE_TYPE.PARAGRAPH)
    base.font.size = Pt(28)
    base.font.bold = True
    base.paragraph_format.alignment = WD_ALIGN_PARAGRAPH.CENTER
    base.paragraph_format.space_after = Pt(18)
    title_style = word.styles.add_style("Paper title derived", WD_STYLE_TYPE.PARAGRAPH)
    title_style.base_style = base
    title_style._element.get_or_add_rPr().get_or_add_rFonts().set(qn("w:eastAsia"), "黑体")
    title = word.add_paragraph("论文标题", style=title_style)
    border = OxmlElement("w:pBdr")
    bottom = OxmlElement("w:bottom")
    for key, value in {"val": "single", "sz": "4", "color": "4472C4"}.items():
        bottom.set(qn(f"w:{key}"), value)
    border.append(bottom)
    properties = title._p.get_or_add_pPr()
    properties.append(border)
    # A run-properties element at the end of pPr is common in Word-authored papers.
    properties.append(OxmlElement("w:rPr"))

    abstract = word.add_paragraph("摘要 First page")
    abstract.paragraph_format.first_line_indent = Pt(24)
    abstract.paragraph_format.line_spacing = 1.5

    note_style = word.styles.add_style("Paper footnote", WD_STYLE_TYPE.PARAGRAPH)
    note_style.font.size = Pt(9)
    note = OxmlElement("w:footnoteReference")
    note.set(qn("w:id"), "3")
    abstract.add_run()._r.append(note)
    footnotes = f"""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:footnote w:id="3"><w:p><w:pPr><w:pStyle w:val="{note_style.style_id}"/></w:pPr>
      <w:r><w:footnoteRef/></w:r><w:r><w:rPr><w:i/></w:rPr><w:t xml:space="preserve"> Fixture footnote</w:t></w:r>
      </w:p></w:footnote></w:footnotes>"""
    footnote_part = Part(
        PackURI("/word/footnotes.xml"),
        "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml",
        footnotes.encode(),
        word.part.package,
    )
    word.part.relate_to(footnote_part, RELATIONSHIP_TYPE.FOOTNOTES)

    second = word.add_paragraph("Second page")
    second.paragraph_format.page_break_before = True
    source = directory / "论文排版.docx"
    word.save(source)
    with ZipFile(source, "a") as package:
        package.writestr("word/", b"")
    scramble_word_central_directory(source)
    before = sha256(source.read_bytes()).hexdigest()
    subprocess.run([executable, "--verify-docx-preview", source], check=True)
    assert sha256(source.read_bytes()).hexdigest() == before

    editable = directory / "原格式保存测试.docx"
    copyfile(source, editable)
    subprocess.run([executable, "--verify-word-edit", editable], check=True)
    with ZipFile(source) as original, ZipFile(editable) as saved:
        assert saved.testzip() is None
        assert set(original.namelist()) == set(saved.namelist())
        for name in original.namelist():
            if name != "word/document.xml":
                assert original.read(name) == saved.read(name), name
    reopened = Document(editable)
    assert reopened.paragraphs[0].text == "修改后的论文标题"
    assert reopened.paragraphs[0].style.style_id == title_style.style_id
    assert reopened.paragraphs[0].alignment == WD_ALIGN_PARAGRAPH.LEFT
    assert reopened.paragraphs[1].alignment is None
    assert reopened.paragraphs[0]._p.get_or_add_pPr().find(qn("w:rPr")) is not None
    assert [run.text for run in reopened.paragraphs[0].runs] == ["修改", "后的", "论文标题"]
    assert reopened.paragraphs[0].runs[1].underline is True
    assert reopened.paragraphs[0].runs[1].font.size.pt == 18
    assert str(reopened.paragraphs[0].runs[1].font.color.rgb) == "17365D"
    assert reopened.paragraphs[0].runs[1]._r.find("./" + qn("w:rPr") + "/" + qn("w:highlight")).get(qn("w:val")) == "yellow"
    assert reopened.paragraphs[0]._p.find(".//" + qn("w:bottom")) is not None
    assert reopened.paragraphs[1]._p.find(".//" + qn("w:footnoteReference")) is not None
    assert reopened.paragraphs[2].text == "Second page"
    assert reopened.paragraphs[3].text == "另起一行"
    assert reopened.paragraphs[2].paragraph_format.page_break_before
    verify_citation(executable, source, directory, existing_notes=True)
    verify_paragraph_settings(executable, source, directory)


def main(executable):
    with TemporaryDirectory() as directory:
        directory = Path(directory)
        source = directory / "論語講稿.docx"
        output = directory / "正文-編輯稿.docx"
        word = Document()
        word.add_heading("第一章　学而", level=1)
        paragraph = word.add_paragraph()
        paragraph.add_run("曾子曰").bold = True
        paragraph.add_run("吾日三省吾身").italic = True
        word.add_paragraph("")
        word.add_paragraph("典籍 Café 𠮷。")
        word.save(source)
        before = sha256(source.read_bytes()).hexdigest()
        subprocess.run([executable, "--roundtrip-docx", source, output], check=True)
        result = Document(output)
        assert [p.text for p in result.paragraphs] == [p.text for p in word.paragraphs]
        assert result.paragraphs[0].style.style_id == "Heading1"
        assert result.paragraphs[1].runs[0].bold
        assert result.paragraphs[1].runs[1].italic
        assert sha256(source.read_bytes()).hexdigest() == before
        verify_citation(executable, source, directory, existing_notes=False)

        annotated = directory / "附注講稿.docx"
        annotated.write_bytes(export_bytes(Manuscript(
            (Paragraph("Normal", (Run("原文"), Run(note_id=7))),),
            ((7, "第一段史料注释。\n第二段古籍出处。"),),
        )))
        diagnostic = subprocess.check_output([executable, "--inspect-docx", annotated], text=True)
        assert json.loads(diagnostic) == []
        exported_note = directory / "腳注往返.docx"
        subprocess.run([executable, "--roundtrip-docx", annotated, exported_note], check=True)
        notes = import_bytes(exported_note.read_bytes())
        assert notes.notes == ((1, "第一段史料注释。第二段古籍出处。"),)
        namespace = {"w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main"}
        with ZipFile(exported_note) as package:
            root = ElementTree.fromstring(package.read("word/footnotes.xml"))
            normal = [note for note in root.findall("w:footnote", namespace)
                      if note.get("{" + namespace["w"] + "}type") is None]
            assert len(normal) == 1
            assert len(normal[0].findall("w:p", namespace)) == 2
        assert [run.note_id for run in notes.paragraphs[0].runs if run.note_id] == [1]
        complex_document = Document()
        complex_document.add_table(rows=1, cols=1).cell(0, 0).text = "表格"
        complex_path = directory / "不支持的表格.docx"
        complex_document.save(complex_path)
        report = subprocess.check_output([executable, "--inspect-docx", complex_path], text=True)
        assert any("表格" in issue for issue in json.loads(report))
        verify_word_preview(executable, directory)
        verify_page_flow(executable, directory)
        verify_columns(executable, directory)
        from Tools.validate_paper import verify_paper
        verify_paper(executable, directory)
        empty = Document()
        empty.add_paragraph()
        path = directory / "empty-paragraph.docx"
        empty.save(path)
        subprocess.run([executable, "--verify-stability", path], check=True, timeout=420)
        paragraphs = Document(path).paragraphs
        assert [p.text for p in paragraphs] == ["甲乙续", "第二\n末行"]
        assert paragraphs[1].alignment == WD_ALIGN_PARAGRAPH.RIGHT
        assert paragraphs[0].runs[0].bold
        positions = []
        for r in paragraphs[0].runs:
            positions.append("注" if r._r.find(qn("w:footnoteReference")) is not None else r.text)
        assert "".join(positions) == "甲注乙注续"
        print("Swift DOCX text, footnotes and complex-document compatibility passed.")


if __name__ == "__main__":
    main(sys.argv[1])
