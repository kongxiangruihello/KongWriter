"""Independent WordprocessingML fixtures for the native Swift DOCX implementation."""
import json
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from hashlib import sha256

from docx import Document
from Tools.docx_probe import Manuscript, Paragraph, Run, export_bytes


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
            ((7, "这是独立探针建立的史料注释。"),),
        )))
        diagnostic = subprocess.check_output([executable, "--inspect-docx", annotated], text=True)
        assert "脚注（1）" in json.loads(diagnostic)
        print("Swift DOCX interchange with python-docx and read-only footnote policy passed.")


if __name__ == "__main__":
    main(sys.argv[1])
