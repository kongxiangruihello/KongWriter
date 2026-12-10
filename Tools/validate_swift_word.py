"""Independent WordprocessingML fixtures for the native Swift DOCX implementation."""
import json
from pathlib import Path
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
    assert reopened.paragraphs[0]._p.find(".//" + qn("w:bottom")) is not None
    assert reopened.paragraphs[1]._p.find(".//" + qn("w:footnoteReference")) is not None
    assert reopened.paragraphs[2].text == "Second page\n另起一行"
    assert reopened.paragraphs[2].paragraph_format.page_break_before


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
        print("Swift DOCX text, footnotes and complex-document compatibility passed.")


if __name__ == "__main__":
    main(sys.argv[1])
