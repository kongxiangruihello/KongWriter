from hashlib import sha256
from io import BytesIO
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest import TestCase
from xml.etree import ElementTree as ET
from zipfile import ZipFile

from Tools.docx_probe import Manuscript, Paragraph, Run, export_bytes, import_bytes, save_new_file


class DocxProbeTests(TestCase):
    def setUp(self):
        self.manuscript = Manuscript((
            Paragraph("Heading 1", (Run("第一章　經與史"),)),
            Paragraph("Normal", (Run("  論語 Café 𠮷", True), Run(note_id=7), Run(" 次註"), Run(note_id=12))),
            Paragraph("Normal", ()),
        ), ((7, "  第一條註釋 "), (12, "Second note")))

    def test_round_trip_after_edit(self):
        source = export_bytes(self.manuscript)
        imported = import_bytes(source)
        self.assertEqual(imported, self.manuscript)
        edited = Manuscript(
            imported.paragraphs + (Paragraph("Normal", (Run("新增段落"),)),), imported.notes
        )
        self.assertEqual(import_bytes(export_bytes(edited)), edited)

    def test_archive_relationships_and_note_ids(self):
        w = "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}"
        with ZipFile(BytesIO(export_bytes(self.manuscript))) as archive:
            self.assertIsNone(archive.testzip())
            types = ET.fromstring(archive.read("[Content_Types].xml"))
            declarations = {node.get("PartName"): node.get("ContentType") for node in types}
            self.assertTrue(declarations["/word/footnotes.xml"].endswith(".footnotes+xml"))
            relationships = ET.fromstring(archive.read("word/_rels/document.xml.rels"))
            self.assertEqual([r.get("Target") for r in relationships if r.get("Type").endswith("/footnotes")],
                             ["footnotes.xml"])
            document = ET.fromstring(archive.read("word/document.xml"))
            references = [int(node.get(w + "id")) for node in document.iter(w + "footnoteReference")]
            notes = ET.fromstring(archive.read("word/footnotes.xml"))
            self.assertEqual(references, [7, 12])
            self.assertEqual([int(n.get(w + "id")) for n in notes if n.get(w + "type") is None], references)

    def test_missing_note_is_rejected(self):
        invalid = Manuscript(self.manuscript.paragraphs, ((7, "First note"),))
        with self.assertRaisesRegex(ValueError, "Missing footnote 12"):
            import_bytes(export_bytes(invalid))

    def test_original_and_aliases_are_never_overwritten(self):
        data = export_bytes(self.manuscript)
        with TemporaryDirectory() as directory:
            source = Path(directory) / "original.docx"
            alias = Path(directory) / "alias.docx"
            copy = Path(directory) / "export.docx"
            save_new_file(source, data)
            alias.symlink_to(source)
            original_digest = sha256(source.read_bytes()).digest()
            for destination in (source, alias):
                with self.assertRaises(FileExistsError):
                    save_new_file(destination, b"different content")
            save_new_file(copy, data)
            self.assertEqual(sha256(source.read_bytes()).digest(), original_digest)
            self.assertEqual(import_bytes(copy.read_bytes()), self.manuscript)
