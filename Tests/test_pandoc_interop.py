import json
import shutil
import subprocess
from unittest import TestCase, skipUnless

from Tools.docx_probe import Manuscript, Paragraph, Run, export_bytes, import_bytes


PANDOC = shutil.which("pandoc")


@skipUnless(PANDOC, "Pandoc is required for independent DOCX interoperability tests")
class PandocInteropTests(TestCase):
    def test_import_of_external_docx(self):
        markdown = (
            "# 經與史\n\n"
            "**論語**正文[^first]。另有一註[^second]。\n\n"
            "[^first]: 首條註釋\n"
            "[^second]: 第二條註釋\n"
        )
        external = subprocess.run(
            [PANDOC, "-f", "markdown", "-t", "docx"],
            input=markdown.encode(), capture_output=True, check=True,
        ).stdout
        imported = import_bytes(external)
        self.assertEqual(imported.paragraphs[0].style, "Heading 1")
        self.assertEqual(imported.paragraphs[0].runs[0].text, "經與史")
        runs = imported.paragraphs[1].runs
        self.assertEqual(runs[0], Run("論語", bold=True))
        notes = dict(imported.notes)
        note_texts = [notes[run.note_id].strip() for run in runs if run.note_id is not None]
        self.assertEqual(note_texts, ["首條註釋", "第二條註釋"])

    def test_export_can_be_read_by_pandoc(self):
        manuscript = Manuscript((
            Paragraph("Heading 1", (Run("經與史"),)),
            Paragraph("Normal", (Run("論語", bold=True), Run("正文"), Run(note_id=9), Run("。"))),
        ), ((9, "首條註釋"),))
        result = subprocess.run(
            [PANDOC, "-f", "docx", "-t", "json"],
            input=export_bytes(manuscript), capture_output=True, check=True,
        )
        title, paragraph = json.loads(result.stdout)["blocks"]
        self.assertEqual((title["t"], title["c"][0]), ("Header", 1))
        items = paragraph["c"]
        self.assertEqual([item["t"] for item in items], ["Strong", "Str", "Note", "Str"])
        self.assertEqual(items[0]["c"][0]["c"], "論語")
        self.assertEqual(items[2]["c"][0]["c"][0]["c"], "首條註釋")
