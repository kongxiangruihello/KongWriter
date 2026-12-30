"""DOCX layout acceptance samples generated independently of the Swift reader."""
from base64 import b64decode
from hashlib import sha256
from io import BytesIO
from subprocess import run

from docx import Document
from docx.enum.section import WD_SECTION
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.oxml import OxmlElement
from docx.oxml.ns import qn
from docx.opc.constants import RELATIONSHIP_TYPE
from docx.opc.packuri import PackURI
from docx.opc.part import Part
from docx.shared import Pt


def prop(parent, name, **attrs):
    node = OxmlElement("w:" + name)
    for k, v in attrs.items():
        node.set(qn("w:" + k), str(v))
    parent.append(node)
    return node


def sheet():
    doc = Document()
    s = doc.sections[0]
    s.page_width = Pt(450)
    s.page_height = Pt(540)
    s.left_margin = s.right_margin = s.top_margin = s.bottom_margin = Pt(45)
    return doc


def objects():
    doc = sheet()
    # The default Word template may explicitly disable punctuation compression.
    control = doc.settings.element.find(qn("w:characterSpacingControl"))
    if control is None:
        control = prop(doc.settings.element, "characterSpacingControl")
    control.set(qn("w:val"), "compressPunctuation")
    grid = doc.sections[0]._sectPr.find(qn("w:docGrid"))
    grid.set(qn("w:type"), "linesAndChars")
    grid.set(qn("w:linePitch"), "400")
    grid.set(qn("w:charSpace"), "1024")
    p = doc.add_paragraph()
    for key in ["snapToGrid", "autoSpaceDE", "autoSpaceDN", "kinsoku"]:
        prop(p._p.get_or_add_pPr(), key, val="1")
    font = p.add_run("学A史8。“孔子”")._r.get_or_add_rPr().get_or_add_rFonts()
    font.set(qn("w:eastAsia"), "楷体_GB2312")
    p = doc.add_paragraph("BeforePic")
    png = b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC")
    p.add_run().add_picture(BytesIO(png), width=Pt(24), height=Pt(24))
    p.add_run("AfterPic")
    p = doc.add_paragraph()
    for y in (0, 6):
        box = p.add_run().add_picture(BytesIO(png), width=Pt(42), height=Pt(28))._inline
        box.tag = qn("wp:anchor")
        box.set("distT", "25400")
        box.set("distB", "50800")
        box.set("distL", "63500")
        for axis, offset in [("H", 280), ("V", y)]:
            pos = OxmlElement("wp:position" + axis)
            pos.set("relativeFrom", "column" if axis == "H" else "paragraph")
            amount = OxmlElement("wp:posOffset")
            amount.text = str(offset * 12700)
            pos.append(amount)
            box.insert(0, pos)
        wrap = OxmlElement("wp:wrapSquare")
        wrap.set("wrapText", "left")
        box.append(wrap)
    p.add_run("Floating text " * 9)
    table = doc.add_table(rows=4, cols=3)
    props = table._tbl.tblPr
    node = props.find(qn("w:tblW"))
    node.set(qn("w:type"), "dxa")
    node.set(qn("w:w"), "6000")
    prop(props, "jc", val="center")
    lines = prop(props, "tblBorders")
    for edge in ("top", "left", "right", "bottom", "insideV", "insideH"):
        prop(lines, edge, val="dashed" if edge == "insideV" else "single", sz="12", color="0000FF")
    title = table.cell(0, 0).merge(table.cell(0, 1))
    title.text = "WideCell"
    title.paragraphs[0].alignment = WD_ALIGN_PARAGRAPH.CENTER
    prop(title._tc.get_or_add_tcPr(), "shd", fill="00FF00")
    table.cell(0, 2).text = "TopCell"
    left = table.cell(1, 0).merge(table.cell(2, 0))
    left.text = "Vertical"
    prop(left._tc.get_or_add_tcPr(), "vAlign", val="center")
    for i in (1, 2):
        table.cell(i, 1).text = f"Band{i}"
        table.cell(i, 2).text = f"End{i}"
    table.cell(3, 0).text = "ShortCell"
    table.cell(3, 1).text = "\n".join(f"Line{i:03d}" for i in range(80))
    table.cell(3, 2).text = "OtherCell"
    doc.add_paragraph("AfterTable")
    return doc


def notes():
    doc = sheet()
    section = doc.sections[0]
    rule = prop(section._sectPr, "footnotePr")
    prop(rule, "numRestart", val="eachPage")
    prop(rule, "numFmt", val="upperRoman")
    prop(section._sectPr, "footnoteColumns", val="2")
    body = ['<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">',
            '<w:footnote w:id="-1" w:type="separator"><w:p><w:pPr><w:ind w:left="200" w:right="2200"/>'
            '<w:spacing w:after="140"/></w:pPr><w:r><w:separator/></w:r></w:p></w:footnote>']
    for i in range(1, 7):
        if i in (4, 6):
            section = doc.add_section(WD_SECTION.NEW_PAGE)
            rule = section._sectPr.find(qn("w:footnotePr"))
            rule.find(qn("w:numRestart")).set(qn("w:val"), "eachSect")
            rule.find(qn("w:numFmt")).set(qn("w:val"), "decimalEnclosedCircle")
        p = doc.add_paragraph(f"Reference{i}")
        if i == 3:
            p.paragraph_format.page_break_before = True
        prop(p.add_run()._r, "footnoteReference", id=i)
        extra = "".join(f'<w:p><w:r><w:t>Long{i:03d}</w:t></w:r></w:p>' for i in range(85)) if i == 6 else ""
        body.append(f'<w:footnote w:id="{i}"><w:p><w:r><w:footnoteRef/><w:t>Note{i}</w:t></w:r></w:p>{extra}</w:footnote>')
    body.append("</w:footnotes>")
    part = Part(PackURI("/word/footnotes.xml"),
                "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml",
                "".join(body).encode(), doc.part.package)
    doc.part.relate_to(part, RELATIONSHIP_TYPE.FOOTNOTES)
    return doc


def chinese_flow():
    doc = sheet()
    section = doc.sections[0]
    section.left_margin, section.right_margin = Pt(60), Pt(30)
    grid = section._sectPr.find(qn("w:docGrid"))
    grid.set(qn("w:type"), "lines")
    grid.set(qn("w:linePitch"), "400")
    control = doc.settings.element.find(qn("w:characterSpacingControl"))
    if control is None:
        control = prop(doc.settings.element, "characterSpacingControl")
    control.set(qn("w:val"), "compressPunctuation")
    for n, text in enumerate(["甲A史8《〈论语〉导读》", "第二条出处"], start=1):
        p = doc.add_paragraph(text)
        for key in ["snapToGrid", "autoSpaceDE", "autoSpaceDN", "kinsoku"]:
            prop(p._p.get_or_add_pPr(), key, val="1")
        prop(p.add_run()._r, "footnoteReference", id=n)
    extra = "".join(f"<w:p><w:r><w:t>Long{i:03d}</w:t></w:r></w:p>" for i in range(38))
    xml = f"""<w:footnotes xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
    <w:footnote w:id="1"><w:p><w:r><w:footnoteRef/><w:t>SourceOne</w:t></w:r></w:p>{extra}</w:footnote>
    <w:footnote w:id="2"><w:p><w:r><w:footnoteRef/><w:t>SourceTwo</w:t></w:r></w:p></w:footnote>
    </w:footnotes>"""
    part = Part(PackURI("/word/footnotes.xml"),
                "application/vnd.openxmlformats-officedocument.wordprocessingml.footnotes+xml",
                xml.encode(), doc.part.package)
    doc.part.relate_to(part, RELATIONSHIP_TYPE.FOOTNOTES)
    heading = doc.add_paragraph("经学与思想史")
    heading.paragraph_format.keep_with_next = True
    heading.paragraph_format.page_break_before = True
    paragraph = doc.add_paragraph("阅读《论语》时，应当注意“学”的不同语境。对照（集注）与历代注疏，追问其义。" * 50)
    paragraph.paragraph_format.widow_control = True
    prop(paragraph._p.get_or_add_pPr(), "kinsoku", val="1")
    return doc


def verify_paper(executable, directory):
    failures = []
    for key, sample in [("objects", objects()), ("notes", notes()), ("chinese", chinese_flow())]:
        path = directory / (key + ".docx")
        sample.save(path)
        original = sha256(path.read_bytes()).digest()
        if run([executable, "--verify-paper", path, key], timeout=90).returncode:
            failures.append(key)
        assert sha256(path.read_bytes()).digest() == original
    assert not failures, failures
    print("Academic layout and original document integrity passed.")
