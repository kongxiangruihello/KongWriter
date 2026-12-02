"""Independent WordprocessingML fixtures for the native Swift DOCX implementation."""
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from hashlib import sha256
from xml.etree import ElementTree
from zipfile import ZipFile

from docx import Document
from Tools.docx_probe import Manuscript, Paragraph, Run, export_bytes, import_bytes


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
        print("Swift DOCX text, footnotes and complex-document compatibility passed.")


if __name__ == "__main__":
    main(sys.argv[1])
