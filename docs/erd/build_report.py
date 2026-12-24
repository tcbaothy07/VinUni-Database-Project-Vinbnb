"""Build Vinbnb_Design_Document.pdf from design_document.md.

Figures come from html/*.html, the data dictionary from schema.json, and the
appendices from the SQL files, so the PDF cannot disagree with the scripts.

Run:  python3 docs/erd/build_report.py     (needs pandoc, playwright, pymupdf)
"""
import json
import re
import subprocess
import tempfile
from html import escape
from pathlib import Path

HERE = Path(__file__).parent
ROOT = HERE.parent.parent
OUT = HERE / "Vinbnb_Design_Document.pdf"
SCHEMA = json.loads((HERE / "schema.json").read_text())
fig_no = 0


def figure(m):
    global fig_no
    fig_no += 1
    slug, caption = m.group(1).split("|")
    svg = re.search(r"<svg.*?</svg>", (HERE / "html" / f"{slug}.html").read_text(), re.S).group(0)
    svg = re.sub(r"\n\s*", "\n", svg)
    return f'\n<figure>\n{svg}\n<figcaption>Figure {fig_no}. {escape(caption)}</figcaption>\n</figure>\n'


def dictionary():
    order = re.findall(r"^CREATE TABLE (\w+)", (ROOT / "sql/01_schema.sql").read_text(), re.M)
    assert sorted(order) == sorted(SCHEMA["tables"]), "schema.json is out of date"
    out = []
    for t in order:
        d = SCHEMA["tables"][t]
        out.append(f'<h3 class="dict">{t}</h3><table class="dict"><thead><tr><th>Column</th><th>Type</th>'
                   "<th>Null</th><th>Default</th><th>Key</th><th>References</th></tr></thead><tbody>")
        for c in d["columns"]:
            keys, refs = [], []
            if c["name"] in d["indexes"]["PRIMARY"]["columns"]:
                keys.append("PK")
            for f in d["foreign_keys"].values():
                if c["name"] in f["columns"]:
                    keys.append("FK")
                    refs.append(f'{f["ref_table"]}.{f["ref_columns"][f["columns"].index(c["name"])]}')
            for n, i in d["indexes"].items():
                if n != "PRIMARY" and i["unique"] and c["name"] in i["columns"]:
                    keys.append("UQ" if len(i["columns"]) == 1 else "UQ*")
            default = c["default"] if c["default"] is not None else ""
            if "auto_increment" in c["extra"]:
                default = "auto increment"
            if c["generated"]:
                default = "generated: DATEDIFF(check_out, check_in)"
            typ = escape(c["type"].replace("','", "', '"))
            out.append(f'<tr><td><code>{c["name"]}</code></td><td>{typ}</td><td>{"yes" if c["nullable"] else "no"}</td>'
                       f'<td>{escape(str(default))}</td><td>{", ".join(dict.fromkeys(keys))}</td><td>{", ".join(refs)}</td></tr>')
        out.append("</tbody></table>")
    out.append("<p>UQ* means the column is part of a unique key with several columns. "
               "CHECK constraints are written in full in Appendix B.</p>")
    return "\n".join(out)


def sql_block(sql):
    return "\n```sql\n" + sql.strip() + "\n```\n"


md = (HERE / "design_document.md").read_text()
md = re.sub(r"\{\{figure:(.+?)\}\}", figure, md)
md = md.replace("{{dictionary}}", dictionary())
md = md.replace("{{ddl}}", sql_block((ROOT / "sql/01_schema.sql").read_text()))
objects = (ROOT / "sql/03_objects.sql").read_text()
views = objects[objects.index("-- 1. v_property_catalog"):objects.index("-- SECTION 6: SCHEDULED EVENTS")]
views = "-- " + "-" * 77 + "\n" + views.rsplit("-- ====", 1)[0]
assert views.count("CREATE OR REPLACE VIEW") == len(SCHEMA["views"])
md = md.replace("{{views}}", sql_block(views))
assert "{{" not in md

CSS = """
@page { size: A4; margin: 20mm 18mm 18mm; }
@page wide { size: A4 landscape; margin: 14mm 14mm 14mm; }
* { box-sizing: border-box; }
body { font: 10pt/1.45 'Geist', system-ui, sans-serif; color: #22252f; margin: 0; }
h1, h2, h3 { line-height: 1.2; break-after: avoid; color: #2d3142; }
h1 { font-size: 18pt; margin: 9mm 0 3mm; padding-top: 2mm; border-top: 1.2pt solid #2d3142; }
h2 { font-size: 12.5pt; margin: 6mm 0 2mm; }
h3 { font-size: 10.5pt; margin: 4mm 0 1mm; }
h1.appendix { break-before: page; }
p { margin: 0 0 2.5mm; } ul, ol { margin: 0 0 3mm; padding-left: 5.5mm; } li { margin-bottom: 1mm; }
code { font: 0.88em 'Geist Mono', monospace; overflow-wrap: anywhere; }
a { color: #2e5aa8; }
blockquote { margin: 0 0 3mm; padding: 2mm 4mm; background: #f3f3f5; }
table { width: 100%; border-collapse: collapse; margin: 1mm 0 4mm; font-size: 8.7pt; line-height: 1.35; }
th { text-align: left; font-weight: 600; border-bottom: 1pt solid #2d3142; padding: 1.2mm 2mm 1.2mm 0; vertical-align: bottom; }
td { border-bottom: 0.4pt solid #cfd2da; padding: 1.2mm 2mm 1.2mm 0; vertical-align: top; }
thead { display: table-header-group; } tr { break-inside: avoid; } td:first-child code, th { white-space: nowrap; }
td code { overflow-wrap: normal; } table.dict { font-size: 7.8pt; table-layout: fixed; } table.dict th:nth-child(1) { width: 21%; } table.dict th:nth-child(2) { width: 27%; }
table.dict th:nth-child(3) { width: 6%; } table.dict th:nth-child(4) { width: 19%; } table.dict th:nth-child(5) { width: 9%; }
h3.dict { font-family: 'Geist Mono', monospace; }
.land { page: wide; } .land h1 { margin-top: 0; }
figure { margin: 3mm 0 4mm; break-inside: avoid; }
figure svg { width: 100%; height: auto; max-height: 162mm; display: block; } .land h1 ~ figure svg { max-height: 132mm; }
figcaption { font-size: 9pt; margin-top: 2.5mm; color: #4f5d75; }
pre { font: 7.2pt/1.4 'Geist Mono', monospace; white-space: pre-wrap; background: #f7f7f8; padding: 3mm; margin: 0; }
pre code { font-size: 1em; overflow-wrap: normal; } pre a { display: none; }
.kw { color: #2e5aa8; } .co { color: #6a7080; } .st { color: #a33a18; } .dt { color: #3d5a45; }
.cover { height: 250mm; display: flex; flex-direction: column; justify-content: center; break-after: page; }
.cover h1 { border: 0; font: 400 44pt/1.05 'Instrument Serif', serif; margin: 0 0 3mm; padding: 0; }
.cover .sub { font-size: 14pt; color: #4f5d75; margin-bottom: 14mm; } .cover table { width: 125mm; font-size: 10pt; }
nav#TOC { break-after: page; } nav#TOC ul { list-style: none; padding: 0; margin: 0; } nav#TOC ul ul { padding-left: 6mm; }
nav#TOC li { margin: 0.35mm 0; } nav#TOC a { color: inherit; text-decoration: none; display: flex; }
nav#TOC a::after { content: attr(data-page); margin-left: auto; padding-left: 4mm; }
"""
COVER = """<section class="cover"><h1>Vinbnb</h1>
<div class="sub">Design document: hotel booking and property management database</div>
<table><thead><tr><th>Team member</th><th>Student ID</th></tr></thead><tbody>
<tr><td>Vu Hoang Tue Anh</td><td>V202401619</td></tr><tr><td>Nguyen Tan Phuc</td><td>V202502033</td></tr>
<tr><td>Tran Cao Bao Thy</td><td>V202502523</td></tr><tr><td>Nguyen Thi Quynh Trang</td><td>V202502665</td></tr></tbody></table>
<p>COMP3030 Databases and Database Systems, Fall 2026<br>VinUniversity, December 25, 2026</p></section>"""

body = subprocess.run(["pandoc", "-f", "markdown-tex_math_dollars", "-t", "html5"],
                      input=md, capture_output=True, text=True, check=True).stdout

# Number the headings and build the contents list
nums, toc = [0, 0], []


def number(m):
    lvl, attrs, title = int(m.group(1)), m.group(2), m.group(3)
    if 'class="dict"' in attrs:
        return m.group(0)
    found = re.search(r'id="([^"]+)"', attrs)
    hid = found.group(1) if found else "sec-" + re.sub(r"\W+", "-", title.lower())
    if not found:   # pandoc moves the id to the div when a heading opens it
        attrs += f' id="{hid}"'
    if "appendix" in attrs:
        label = title
    elif lvl == 1:
        nums[0] += 1
        nums[1] = 0
        label = f"{nums[0]}. {title}"
    else:
        nums[1] += 1
        label = f"{nums[0]}.{nums[1]} {title}"
    toc.append((lvl, hid, label))
    return f"<h{lvl}{attrs}>{label}</h{lvl}>"


body = re.sub(r"<colgroup>.*?</colgroup>", "", body, flags=re.S)   # let the browser size columns
body = re.sub(r"<h([12])([^>]*)>(.*?)</h\1>", number, body, flags=re.S)


def html(pages):
    items = "".join(f'<li style="padding-left:{(l - 1) * 6}mm"><a href="#{i}" data-page="{pages.get(i, "")}"'
                    f'{" style='font-weight:600;margin-top:1.6mm'" if l == 1 else ""}>{t}</a></li>' for l, i, t in toc)
    return (f'<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><title>Vinbnb design document</title>'
            '<link href="https://fonts.googleapis.com/css2?family=Instrument+Serif:ital@0;1&family=Geist:ital,wght@0,400;0,500;0,600&'
            f'family=Geist+Mono:wght@400;500;600&display=swap" rel="stylesheet"><style>{CSS}</style></head><body>{COVER}'
            f'<nav id="TOC"><h1 style="border:0">Contents</h1><ul>{items}</ul></nav>{body}</body></html>')


def main():
    import pymupdf
    from playwright.sync_api import sync_playwright
    foot = ('<div style="width:100%;font:8px sans-serif;color:#666;padding:0 18mm;display:flex;justify-content:space-between">'
            '<span>Vinbnb design document</span><span class="pageNumber"></span></div>')
    with sync_playwright() as p, tempfile.TemporaryDirectory() as tmp:
        br = p.chromium.launch()
        pg = br.new_page()
        pages = {}
        for _ in range(2):   # first pass finds page numbers, second pass prints them
            src = Path(tmp) / "doc.html"
            src.write_text(html(pages))
            pg.goto(src.as_uri(), wait_until="networkidle")
            pg.evaluate("document.fonts.ready")
            pg.pdf(path=str(OUT), prefer_css_page_size=True, print_background=True, outline=True, tagged=True,
                   display_header_footer=True, header_template="<span></span>", footer_template=foot)
            doc = pymupdf.open(OUT)
            marks = [(" ".join(title.split()), page) for _, title, page in doc.get_toc()]
            pages = {}
            for _, hid, label in toc:
                plain = " ".join(re.sub(r"<[^>]+>", "", label).split()).replace("&amp;", "&")
                pages[hid] = next(pno for t, pno in marks if t == plain)
            n = doc.page_count
            doc.close()
        br.close()
    print(f"{OUT.name}: {n} pages, {fig_no} figures")


if __name__ == "__main__":
    main()
