"""OOXML experiment on synthetic files. Requires python-docx 1.2.0."""
from dataclasses import dataclass
from io import BytesIO
import os
from pathlib import Path
from tempfile import NamedTemporaryFile

from docx import Document
from docx.opc.constants import CONTENT_TYPE, RELATIONSHIP_TYPE
from docx.opc.packuri import PackURI
from docx.opc.part import XmlPart
from docx.oxml import OxmlElement, parse_xml
from docx.oxml.ns import qn


@dataclass(frozen=True)
class Run:
    text: str = ""
    bold: bool = False
    note_id: int | None = None


@dataclass(frozen=True)
class Paragraph:
    style: str
    runs: tuple[Run, ...]


@dataclass(frozen=True)
class Manuscript:
    paragraphs: tuple[Paragraph, ...]
    notes: tuple[tuple[int, str], ...]


def element(tag, **attributes):
    node = OxmlElement("w:" + tag)
    for name, value in attributes.items():
        node.set(qn("w:" + name), str(value))
    return node


def export_bytes(manuscript):
    document = Document()
    for paragraph in manuscript.paragraphs:
        target = document.add_paragraph(style=paragraph.style)
        for source_run in paragraph.runs:
            run = target.add_run(source_run.text)
            if source_run.bold:
                run.bold = True
            if source_run.note_id is not None:
                run._r.append(element("footnoteReference", id=source_run.note_id))

    if manuscript.notes:
        root = element("footnotes")
        for note_id, kind in ((-1, "separator"), (0, "continuationSeparator")):
            note = element("footnote", id=note_id, type=kind)
            paragraph = element("p")
            run = element("r")
            run.append(element(kind))
            paragraph.append(run)
            note.append(paragraph)
            root.append(note)
        for note_id, text in manuscript.notes:
            note = element("footnote", id=note_id)
            paragraph = element("p")
            marker = element("r")
            marker.append(element("footnoteRef"))
            paragraph.append(marker)
            run = element("r")
            body = element("t")
            body.set("{http://www.w3.org/XML/1998/namespace}space", "preserve")
            body.text = text
            run.append(body)
            paragraph.append(run)
            note.append(paragraph)
            root.append(note)
        part = XmlPart(PackURI("/word/footnotes.xml"), CONTENT_TYPE.WML_FOOTNOTES, root, document.part.package)
        document.part.relate_to(part, RELATIONSHIP_TYPE.FOOTNOTES)

    output = BytesIO()
    document.save(output)
    return output.getvalue()


def import_bytes(data):
    document = Document(BytesIO(data))
    notes = {}
    footnote_parts = [
        relationship
        for relationship in document.part.rels.values()
        if relationship.reltype == RELATIONSHIP_TYPE.FOOTNOTES
    ]
    if footnote_parts:
        if len(footnote_parts) != 1 or footnote_parts[0].is_external:
            raise ValueError("Expected one internal footnotes relationship")
        root = parse_xml(footnote_parts[0].target_part.blob)
        for note in root.findall(qn("w:footnote")):
            if note.get(qn("w:type"), "normal") != "normal":
                continue
            note_id = int(note.get(qn("w:id")))
            if note_id in notes:
                raise ValueError(f"Duplicate footnote {note_id}")
            notes[note_id] = "".join(node.text or "" for node in note.iter(qn("w:t")))

    paragraphs = []
    for paragraph in document.paragraphs:
        runs = []
        for run in paragraph.runs:
            reference = run._r.find(qn("w:footnoteReference"))
            note_id = None if reference is None else int(reference.get(qn("w:id")))
            if note_id is not None and note_id not in notes:
                raise ValueError(f"Missing footnote {note_id}")
            runs.append(Run(run.text, run.bold is True, note_id))
        paragraphs.append(Paragraph(paragraph.style.name, tuple(runs)))
    return Manuscript(tuple(paragraphs), tuple(notes.items()))


def save_new_file(path: Path, data: bytes):
    """Commit a completely written temporary file only if the destination is vacant."""
    with NamedTemporaryFile(dir=path.parent) as staging:
        staging.write(data)
        staging.flush()
        os.fsync(staging.fileno())
        os.link(staging.name, path)
