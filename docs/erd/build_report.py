"""Build Vinbnb_Design_Document.tex and Vinbnb_Design_Document.pdf via XeLaTeX/Tectonic.

Diagrams are generated as native vector TikZ directly from docs/erd/schema.json,
and SQL appendices are pulled from sql/01_schema.sql and sql/03_objects.sql, so
the compiled report always matches the database scripts.

Run:
  python docs/erd/build_report.py                  # generate .tex and compile PDF
  python docs/erd/build_report.py --tex-only       # generate .tex only
  python docs/erd/build_report.py --engine tectonic
"""
import argparse
import json
import re
import shutil
import subprocess
import tempfile
from pathlib import Path

HERE = Path(__file__).parent
ROOT = HERE.parent.parent
TEX_OUT = HERE / "Vinbnb_Design_Document.tex"
PDF_OUT = HERE / "Vinbnb_Design_Document.pdf"
SCHEMA = json.loads((HERE / "schema.json").read_text(encoding="utf-8"))

TEX_SPECIALS = {
    "\\": r"\textbackslash{}",
    "{": r"\{",
    "}": r"\}",
    "$": r"\$",
    "&": r"\&",
    "#": r"\#",
    "%": r"\%",
    "_": r"\_\allowbreak{}",
    "~": r"\textasciitilde{}",
    "^": r"\textasciicircum{}",
    "→": r"$\rightarrow$",
    "—": "---",
    "–": "--",
}

INLINE_RE = re.compile(
    r"`([^`]+)`"
    r"|<((?:https?://)[^>]+)>"
    r"|<u>(.*?)</u>"
    r"|\*\*([^*]+)\*\*"
    r"|\*([^*]+)\*"
    r"|\[([^\]]+)\]\(([^)]+)\)"
)

PREAMBLE = r"""\documentclass[11pt,a4paper]{article}

\usepackage[a4paper,margin=22mm,top=22mm,bottom=22mm]{geometry}
\usepackage{fontspec}
\usepackage{microtype}
\usepackage{graphicx}
\usepackage{booktabs}
\usepackage{xltabular}
\usepackage{array}
\usepackage{float}
\usepackage{caption}
\usepackage{xcolor}
\usepackage{listings}
\usepackage{upquote}
\usepackage{titlesec}
\usepackage{enumitem}
\usepackage{needspace}
\usepackage{xurl}
\usepackage{tikz}
\usetikzlibrary{positioning,calc,arrows.meta,shapes.geometric}
\usepackage[title]{appendix}
\usepackage[
  colorlinks=true,
  linkcolor=linkblue,
  urlcolor=linkblue,
  citecolor=linkblue,
  bookmarks=true,
  bookmarksnumbered=true
]{hyperref}

\definecolor{ink}{HTML}{111111}
\definecolor{muted}{HTML}{4A5260}
\definecolor{linkblue}{HTML}{1B3F73}
\definecolor{covernavy}{HTML}{1E325C}
\definecolor{coverred}{HTML}{9B342B}
\definecolor{sqlkw}{HTML}{1B3F73}
\definecolor{sqlstr}{HTML}{8C2D19}
\definecolor{sqlcom}{HTML}{5C6670}
\definecolor{erheader}{gray}{0.88}
\definecolor{ershade}{gray}{0.91}

\color{ink}
\setlength{\parindent}{1.4em}
\setlength{\parskip}{2pt}
\setlength{\emergencystretch}{1.8em}
\setlength{\LTpre}{4pt}
\setlength{\LTpost}{8pt}
\renewcommand{\arraystretch}{1.12}
\setlist{nosep,topsep=3pt,itemsep=2pt,leftmargin=1.8em}

\captionsetup{font=small,labelfont=bf,skip=5pt}
\captionsetup[table]{position=top,skip=4pt}
\captionsetup[figure]{position=bottom,skip=5pt}

\titleformat{\section}{\Large\bfseries}{\thesection}{0.8em}{}
\titleformat{\subsection}{\large\bfseries}{\thesubsection}{0.7em}{}
\titleformat{\subsubsection}{\normalsize\bfseries}{\thesubsubsection}{0.6em}{}
\titlespacing*{\section}{0pt}{14pt plus 3pt minus 2pt}{5pt}
\titlespacing*{\subsection}{0pt}{10pt plus 2pt minus 2pt}{4pt}
\titlespacing*{\subsubsection}{0pt}{7pt plus 2pt minus 1pt}{3pt}

\pagestyle{plain}

\newcommand{\code}[1]{{\ttfamily\small #1}}
\pdfstringdefDisableCommands{\def\code#1{#1}}

\lstdefinestyle{vinbnbsql}{
  language=SQL,
  basicstyle=\ttfamily\scriptsize,
  keywordstyle=\color{sqlkw}\bfseries,
  commentstyle=\color{sqlcom}\itshape,
  stringstyle=\color{sqlstr},
  aboveskip=4pt,
  belowskip=8pt,
  breaklines=true,
  breakatwhitespace=false,
  columns=fullflexible,
  keepspaces=true,
  showstringspaces=false,
  upquote=true,
  morekeywords={UNSIGNED,ENUM,JSON,GENERATED,ALWAYS,STORED,IF,BIGINT,TINYINT,DATETIME,VARBINARY,ENGINE,PARTITION,PARTITIONS,LESS,THAN,MAXVALUE,COLUMNS,RANGE,REPLACE,ALGORITHM,DEFINER,VIEW,CURRENT_TIMESTAMP,ON,UPDATE,RESTRICT,CASCADE,ACTION,ASCII,COLLATE},
  literate={—}{{---}}1 {–}{{--}}1 {→}{{$\rightarrow$}}1
}
\lstdefinestyle{vinbnblisting}{
  style=vinbnbsql,
  frame=tb,
  rulecolor=\color{black!35},
  framerule=0.5pt,
  xleftmargin=2pt,
  xrightmargin=2pt
}
\lstset{style=vinbnbsql}

\hypersetup{
  pdftitle={Vinbnb Database Design Document},
  pdfauthor={Vu Hoang Tue Anh, Nguyen Tan Phuc, Tran Cao Bao Thy, Nguyen Thi Quynh Trang},
  pdfsubject={COMP3030 Databases and Database Systems}
}

\begin{document}
"""

COVER = r"""\hypersetup{pageanchor=false}
\begin{titlepage}
\thispagestyle{empty}
\setlength{\parindent}{0pt}
\begin{tikzpicture}[remember picture, overlay]
  \draw[line width=1.1pt, draw=covernavy]
    ($(current page.north west)+(11mm,-11mm)$)
    rectangle
    ($(current page.south east)+(-11mm,11mm)$);
\end{tikzpicture}
\centering
\vspace*{-3mm}
{\large\color{covernavy} VINUNIVERSITY\par}
\vspace{3.5mm}
{\large\bfseries\color{covernavy} COLLEGE OF ENGINEERING AND COMPUTER SCIENCE\par}
\vspace{4.5mm}
{\color{covernavy}\rule{0.84\textwidth}{0.6pt}\par}

\vspace{9mm}
\includegraphics[width=82mm]{png/vinuni-logo-horizontal.png}\par

\vspace{13mm}
{\fontsize{21}{26}\selectfont\bfseries\color{coverred}\addfontfeature{LetterSpace=5} DATABASE DESIGN DOCUMENT\par}

\vspace{11mm}
{\fontsize{19}{26}\selectfont\bfseries Vinbnb: A Hotel Booking and Property\\Management Database System\par}

\vspace{10mm}
{\normalsize\itshape Submitted in partial fulfillment of the requirements for the course\par}
\vspace{3mm}
{\normalsize\bfseries COMP3030 - Databases and Database Systems\par}

\vspace{13mm}
{\large\bfseries\itshape\color{covernavy} Group 12\par}
\vspace{5mm}
{\renewcommand{\arraystretch}{1.35}%
\begin{tabular}{@{}p{56mm}l@{}}
\textbf{Vu Hoang Tue Anh} & \textbf{V202401619} \\
\textbf{Nguyen Tan Phuc} & \textbf{V202502033} \\
\textbf{Tran Cao Bao Thy} & \textbf{V202502523} \\
\textbf{Nguyen Thi Quynh Trang} & \textbf{V202502665} \\
\end{tabular}\par}

\vspace{13mm}
{\normalsize\itshape Under the supervision of\par}
\vspace{2.5mm}
{\normalsize\bfseries\color{covernavy} Dr. Le Duy Dung\par}

\vspace{7mm}
{\normalsize\itshape Teaching Assistants\par}
\vspace{2.5mm}
{\normalsize\bfseries\color{covernavy} Nguyen Xuan Tung, Nguyen Thi Ha Lan\par}

\vfill
{\normalsize\bfseries\color{covernavy} Hanoi, December 28, 2026\par}
\vspace*{4mm}
\end{titlepage}
\hypersetup{pageanchor=true}

\pagenumbering{roman}
{\small\setlength{\parskip}{0pt}\setlength{\parindent}{0pt}\tableofcontents}
\clearpage
\pagenumbering{arabic}
"""


def escape_tex(text: str) -> str:
    return "".join(TEX_SPECIALS.get(ch, ch) for ch in text)


def escape_tex_plain(text: str) -> str:
    """Escape text for TikZ node labels (no \allowbreak inside TikZ)."""
    specials = dict(TEX_SPECIALS)
    specials["_"] = r"\_"
    return "".join(specials.get(ch, ch) for ch in text)


def escape_code(text: str) -> str:
    """Escape text for monospace code spans and allow clean line breaks."""
    out = []
    n = len(text)
    for i, ch in enumerate(text):
        if ch == "_":
            out.append(r"\_\allowbreak{}")
        elif ch == "." and not ((i > 0 and text[i - 1] == ".") or (i + 1 < n and text[i + 1] == ".")):
            out.append(r".\allowbreak{}")
        elif ch == "/":
            out.append(r"/\allowbreak{}")
        else:
            out.append(TEX_SPECIALS.get(ch, ch))
    return "".join(out)


def smart_quotes(text: str) -> str:
    out = []
    opening = True
    for ch in text:
        if ch == '"':
            out.append("``" if opening else "''")
            opening = not opening
        else:
            out.append(ch)
    return "".join(out)


def render_inline(text: str) -> str:
    parts = []
    pos = 0
    for m in INLINE_RE.finditer(text):
        if m.start() > pos:
            parts.append(escape_tex(smart_quotes(text[pos:m.start()])))
        if m.group(1) is not None:
            parts.append(r"\code{" + escape_code(m.group(1)) + "}")
        elif m.group(2) is not None:
            parts.append(r"\url{" + m.group(2) + "}")
        elif m.group(3) is not None:
            parts.append(r"\underline{" + render_inline(m.group(3)) + "}")
        elif m.group(4) is not None:
            parts.append(r"\textbf{" + render_inline(m.group(4)) + "}")
        elif m.group(5) is not None:
            parts.append(r"\textit{" + render_inline(m.group(5)) + "}")
        elif m.group(6) is not None:
            parts.append(r"\href{" + m.group(7) + "}{" + render_inline(m.group(6)) + "}")
        pos = m.end()
    if pos < len(text):
        parts.append(escape_tex(smart_quotes(text[pos:])))
    return "".join(parts)


def strip_md(text: str) -> str:
    text = re.sub(r"`([^`]+)`", r"\1", text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"\1", text)
    text = re.sub(r"\*([^*]+)\*", r"\1", text)
    text = re.sub(r"</?u>", "", text)
    return text.strip()


def split_row(line: str) -> list[str]:
    return [cell.strip() for cell in line.strip().strip("|").split("|")]


def build_colspec(headers: list[str], rows: list[list[str]]) -> str:
    ncols = len(headers)
    max_lens = []
    for col in range(ncols):
        lengths = [len(strip_md(headers[col]))]
        for r in rows:
            if col < len(r):
                lengths.append(len(strip_md(r[col])))
        max_lens.append(max(lengths))

    fixed = [ml <= 16 for ml in max_lens]
    if all(fixed):
        fixed[-1] = False

    x_indices = [i for i, is_fixed in enumerate(fixed) if not is_fixed]
    num_x = len(x_indices)
    raw_weights = [max(14, max_lens[i]) ** 0.55 for i in x_indices]
    total = sum(raw_weights)
    weights = [round(w / total * num_x, 3) for w in raw_weights]
    if num_x > 1:
        weights[-1] = round(num_x - sum(weights[:-1]), 3)

    w_iter = iter(weights)
    specs = []
    for is_fixed in fixed:
        if is_fixed:
            specs.append("l")
        else:
            w = next(w_iter)
            if num_x == 1:
                specs.append(r">{\raggedright\arraybackslash}X")
            else:
                specs.append(rf">{{\hsize={w:.3f}\hsize\raggedright\arraybackslash}}X")
    return "@{}" + "".join(specs) + "@{}"


def render_table(headers: list[str], rows: list[list[str]], caption: str | None = None) -> str:
    ncols = len(headers)
    colspec = build_colspec(headers, rows)
    hdr_row = " & ".join(
        r"\textbf{" + render_inline(h) + "}" if h else "" for h in headers
    )
    body_rows = []
    for r in rows:
        padded = r + [""] * max(0, ncols - len(r))
        body_rows.append(" & ".join(render_inline(c) for c in padded[:ncols]) + r" \\")

    cap_block = []
    if caption:
        cap_block.append(rf"\caption{{{render_inline(caption)}}}\\")

    return "\n".join([
        r"\begingroup",
        r"\small",
        rf"\begin{{xltabular}}{{\linewidth}}{{{colspec}}}",
        *cap_block,
        r"\toprule",
        hdr_row + r" \\",
        r"\midrule",
        r"\endfirsthead",
        r"\toprule",
        hdr_row + r" \\",
        r"\midrule",
        r"\endhead",
        r"\midrule",
        rf"\multicolumn{{{ncols}}}{{r}}{{\footnotesize\textit{{Continued on next page}}}} \\",
        r"\endfoot",
        r"\bottomrule",
        r"\endlastfoot",
        *body_rows,
        r"\end{xltabular}",
        r"\endgroup",
    ])


# =============================================================================
# Vector TikZ Diagram Generators (monochrome Crow's Foot matching reference style)
# =============================================================================

def _crow_end(x: float, y: float, direction: str, card: str) -> list[str]:
    """Draw a Crow's Foot cardinality symbol ending at box edge (x, y).

    `direction` is the unit vector pointing OUTWARD from the box along the line:
    'E' (+x), 'W' (-x), 'N' (+y), 'S' (-y).
    `card` is one of: '1', '01', '0N', '1N'.
    """
    dx, dy = {"E": (1, 0), "W": (-1, 0), "N": (0, 1), "S": (0, -1)}[direction]
    px, py = -dy, dx  # perpendicular unit vector
    cmds = []

    def pt(along: float, perp: float) -> str:
        return f"({x + dx * along + px * perp:.3f},{y + dy * along + py * perp:.3f})"

    if card == "1":
        # Two perpendicular bars at 0.12 and 0.22 cm from edge
        cmds.append(f"\\draw[cfline] {pt(0.11, -0.11)} -- {pt(0.11, 0.11)};")
        cmds.append(f"\\draw[cfline] {pt(0.21, -0.11)} -- {pt(0.21, 0.11)};")
    elif card == "01":
        # Bar at 0.12, circle centered at 0.26
        cmds.append(f"\\draw[cfline] {pt(0.11, -0.11)} -- {pt(0.11, 0.11)};")
        cmds.append(f"\\filldraw[cfline,fill=white] {pt(0.27, 0.0)} circle (0.075);")
    elif card == "0N":
        # Crow's foot prongs from 0.22 into edge (0.0), circle centered at 0.32
        cmds.append(f"\\draw[cfline] {pt(0.22, 0.0)} -- {pt(0.0, 0.12)};")
        cmds.append(f"\\draw[cfline] {pt(0.22, 0.0)} -- {pt(0.0, -0.12)};")
        cmds.append(f"\\filldraw[cfline,fill=white] {pt(0.32, 0.0)} circle (0.075);")
    elif card == "1N":
        # Crow's foot prongs from 0.22 into edge (0.0), bar at 0.27
        cmds.append(f"\\draw[cfline] {pt(0.22, 0.0)} -- {pt(0.0, 0.12)};")
        cmds.append(f"\\draw[cfline] {pt(0.22, 0.0)} -- {pt(0.0, -0.12)};")
        cmds.append(f"\\draw[cfline] {pt(0.27, -0.11)} -- {pt(0.27, 0.11)};")
    return cmds


def _draw_cf_polyline(
    pts: list[tuple[float, float]],
    start_dir: str,
    start_card: str,
    end_dir: str,
    end_card: str,
    label: tuple[float, float, str] | None = None,
) -> list[str]:
    path = " -- ".join(f"({x:.3f},{y:.3f})" for x, y in pts)
    cmds = [f"\\draw[cfline] {path};"]
    cmds.extend(_crow_end(pts[0][0], pts[0][1], start_dir, start_card))
    cmds.extend(_crow_end(pts[-1][0], pts[-1][1], end_dir, end_card))
    if label:
        lx, ly, text = label
        cmds.append(
            f"\\node[font=\\sffamily\\fontsize{{6.8}}{{7.5}}\\selectfont\\itshape,fill=white,inner sep=1.2pt] "
            f"at ({lx:.3f},{ly:.3f}) {{{escape_tex_plain(text)}}};"
        )
    return cmds


def render_tikz_er_overview(caption: str) -> str:
    """Figure 1: Monochrome Conceptual ERD (15 entities, 13 FK relationships, 0 crossings)."""
    # Entity boxes: name -> (cx, cy, w, h, shaded, label_lines)
    boxes = {
        "AMENITIES":            (1.6, 7.6, 2.7, 0.72, False, "AMENITIES"),
        "PROPERTY_AMENITIES":   (1.6, 5.7, 2.7, 0.84, False, r"PROPERTY\_\\AMENITIES"),
        "PROPERTIES":           (1.6, 3.6, 2.7, 0.76, False, "PROPERTIES"),
        "DAILY_PROPERTY_STATS": (1.6, 1.5, 2.7, 0.84, False, r"DAILY\_PROPERTY\_\\STATS"),
        "USERS":                (5.7, 6.2, 2.4, 0.76, False, "USERS"),
        "ROOM_TYPES":           (5.7, 3.6, 2.4, 0.76, False, r"ROOM\_TYPES"),
        "ROOMS":                (5.7, 1.5, 2.4, 0.76, False, "ROOMS"),
        "BOOKINGS":             (9.7, 5.0, 2.4, 3.50, True,  "BOOKINGS"),
        "ROOM_AVAILABILITY":    (9.7, 1.5, 2.4, 0.92, True,  r"ROOM\_\\AVAILABILITY"),
        "PAYMENTS":             (13.6, 6.2, 2.5, 0.76, False, "PAYMENTS"),
        "REVIEWS":              (13.6, 4.9, 2.5, 0.76, False, "REVIEWS"),
        "BOOKING_NIGHTS":       (13.6, 3.4, 2.5, 0.84, False, r"BOOKING\_\\NIGHTS"),
        # Supporting (no FKs)
        "AUDIT_LOGS":           (3.2, -0.85, 2.7, 0.68, False, r"AUDIT\_LOGS"),
        "OUTBOX_EVENTS":        (7.6, -0.85, 2.8, 0.68, False, r"OUTBOX\_EVENTS"),
        "CONSUMER_INBOX":       (12.0, -0.85, 2.9, 0.68, False, r"CONSUMER\_INBOX"),
    }

    def edge(name: str, side: str, offset: float = 0.0) -> tuple[float, float]:
        cx, cy, w, h, _, _ = boxes[name]
        if side == "E":
            return (cx + w / 2, cy + offset)
        if side == "W":
            return (cx - w / 2, cy + offset)
        if side == "N":
            return (cx + offset, cy + h / 2)
        if side == "S":
            return (cx + offset, cy - h / 2)
        raise ValueError(side)

    lines = [
        r"\begin{figure}[H]",
        r"\centering",
        r"\resizebox{\linewidth}{!}{%",
        r"\begin{tikzpicture}[",
        r"  cfline/.style={line width=0.6pt, draw=black},",
        r"  ent/.style={draw=black, line width=0.65pt, rounded corners=2.5pt, fill=white, align=center, font=\sffamily\fontsize{7.5}{9}\selectfont},",
        r"  entshade/.style={ent, fill=ershade, font=\sffamily\bfseries\fontsize{7.8}{9.5}\selectfont}",
        r"]",
    ]

    # Dashed group box for standalone supporting tables
    lines.append(
        r"\draw[dashed, line width=0.5pt, draw=black!55, rounded corners=4pt] "
        r"(0.3,-1.45) rectangle (14.85,-0.15);"
    )
    lines.append(
        r"\node[anchor=west, font=\sffamily\fontsize{6.8}{8}\selectfont\color{muted}, fill=white, inner sep=2pt] "
        r"at (0.6,-0.15) {Supporting tables without foreign keys (log \& event pipeline)};"
    )

    # Draw entity nodes
    for name, (cx, cy, w, h, shaded, label) in boxes.items():
        style = "entshade" if shaded else "ent"
        lines.append(
            f"\\node[{style}, minimum width={w:.2f}cm, minimum height={h:.2f}cm] "
            f"({name}) at ({cx:.2f},{cy:.2f}) {{{label}}};"
        )

    # 1. AMENITIES (1) -- (0..N) PROPERTY_AMENITIES
    lines.extend(_draw_cf_polyline(
        [edge("AMENITIES", "S"), edge("PROPERTY_AMENITIES", "N")],
        "S", "1", "N", "0N",
    ))
    # 2. PROPERTIES (1) -- (0..N) PROPERTY_AMENITIES
    lines.extend(_draw_cf_polyline(
        [edge("PROPERTIES", "N"), edge("PROPERTY_AMENITIES", "S")],
        "N", "1", "S", "0N",
    ))
    # 3. PROPERTIES (1) -- (0..N) DAILY_PROPERTY_STATS
    lines.extend(_draw_cf_polyline(
        [edge("PROPERTIES", "S"), edge("DAILY_PROPERTY_STATS", "N")],
        "S", "1", "N", "0N",
    ))
    # 4. USERS (1) -- (0..N) PROPERTIES ("hosts")
    u_w = edge("USERS", "W")
    p_e_top = edge("PROPERTIES", "E", 0.20)
    lines.extend(_draw_cf_polyline(
        [u_w, (3.70, u_w[1]), (3.70, p_e_top[1]), p_e_top],
        "W", "1", "E", "0N",
        label=(3.70, 5.15, "hosts"),
    ))
    # 5. PROPERTIES (1) -- (0..N) ROOM_TYPES
    lines.extend(_draw_cf_polyline(
        [edge("PROPERTIES", "E", -0.10), edge("ROOM_TYPES", "W", -0.10)],
        "E", "1", "W", "0N",
    ))
    # 6. ROOM_TYPES (1) -- (0..N) ROOMS
    lines.extend(_draw_cf_polyline(
        [edge("ROOM_TYPES", "S"), edge("ROOMS", "N")],
        "S", "1", "N", "0N",
    ))
    # 7. USERS (1) -- (0..N) BOOKINGS ("books")
    lines.extend(_draw_cf_polyline(
        [edge("USERS", "E"), edge("BOOKINGS", "W", 1.20)],
        "E", "1", "W", "0N",
        label=(7.65, 6.45, "books"),
    ))
    # 8. ROOM_TYPES (1) -- (0..N) BOOKINGS
    lines.extend(_draw_cf_polyline(
        [edge("ROOM_TYPES", "E"), edge("BOOKINGS", "W", -1.40)],
        "E", "1", "W", "0N",
    ))
    # 9. ROOMS (1) -- (0..N) ROOM_AVAILABILITY
    lines.extend(_draw_cf_polyline(
        [edge("ROOMS", "E"), edge("ROOM_AVAILABILITY", "W")],
        "E", "1", "W", "0N",
    ))
    # 10. BOOKINGS (0..1) -- (0..N) ROOM_AVAILABILITY
    lines.extend(_draw_cf_polyline(
        [edge("BOOKINGS", "S"), edge("ROOM_AVAILABILITY", "N")],
        "S", "01", "N", "0N",
        label=(9.7, 2.62, "holds / books"),
    ))
    # 11. BOOKINGS (1) -- (0..N) PAYMENTS
    lines.extend(_draw_cf_polyline(
        [edge("BOOKINGS", "E", 1.20), edge("PAYMENTS", "W")],
        "E", "1", "W", "0N",
    ))
    # 12. BOOKINGS (1) -- (0..1) REVIEWS
    lines.extend(_draw_cf_polyline(
        [edge("BOOKINGS", "E", -0.10), edge("REVIEWS", "W")],
        "E", "1", "W", "01",
    ))
    # 13. BOOKINGS (1) -- (1..N) BOOKING_NIGHTS
    lines.extend(_draw_cf_polyline(
        [edge("BOOKINGS", "E", -1.45), edge("BOOKING_NIGHTS", "W", 0.15)],
        "E", "1", "W", "1N",
    ))
    # 14. ROOMS (1) -- (0..N) BOOKING_NIGHTS (routed cleanly below ROOM_AVAILABILITY)
    r_s = edge("ROOMS", "S")
    bn_s = edge("BOOKING_NIGHTS", "S")
    lines.extend(_draw_cf_polyline(
        [r_s, (r_s[0], 0.42), (bn_s[0], 0.42), bn_s],
        "S", "1", "S", "0N",
    ))

    lines.extend([
        r"\end{tikzpicture}%",
        r"}",
        rf"\caption{{{render_inline(caption)}}}",
        r"\end{figure}",
    ])
    return "\n".join(lines)


def render_tikz_gantt(caption: str) -> str:
    """Figure 3: Gantt chart of Activities 1 to 5 (Dec 14, 2026 to Jan 8, 2027)."""
    # (activity, deliverable, members, first day, last day); day 0 = Dec 14
    rows = [
        ("1. Conceptual and logical design", "Requirements, ERD, 3NF, design document", "Tue Anh, Phuc", 0, 14),
        ("2. Physical implementation", "DDL, seed, procedures, security, API, web UI", "All members", 5, 15),
        ("3. Verification and validation", "SQL, security, concurrency, API, browser tests", "All members", 7, 16),
        ("4. Performance testing and tuning", "Indexes, partitioning, before/after timings", "Bao Thy", 10, 17),
        ("5. Final submission and presentation", "Report, slide deck, live demo, Q\\&A", "All members", 15, 25),
    ]
    today = 15      # end of Dec 28
    x0, step, row_h = 6.3, 0.40, 0.98
    x = lambda day: x0 + day * step
    bottom = -len(rows) * row_h
    out = [
        r"\begin{figure}[H]", r"\centering", r"\resizebox{\linewidth}{!}{%",
        r"\begin{tikzpicture}[lab/.style={font=\sffamily\fontsize{7.4}{8.8}\selectfont, anchor=west, align=left, inner sep=0pt},",
        r"  day/.style={font=\sffamily\fontsize{6.4}{7.4}\selectfont, inner sep=1pt}]",
    ]
    for day, text in ((0, "Dec 14"), (5, "Dec 19"), (10, "Dec 24"), (15, "Dec 29"), (18, "Jan 1"), (21, "Jan 4"), (25, "Jan 8")):
        out.append(rf"  \draw[black!22, line width=0.4pt] ({x(day):.2f}, 0) -- ({x(day):.2f}, {bottom:.2f});")
        out.append(rf"  \node[day, anchor=south] at ({x(day) + step / 2:.2f}, 0.05) {{{text}}};")
    for i, (name, deliverable, members, first, last) in enumerate(rows):
        top, mid = -i * row_h, -(i + 0.5) * row_h
        out.append(rf"  \draw[black!35, line width=0.4pt] (0, {top:.2f}) -- ({x(26):.2f}, {top:.2f});")
        out.append(rf"  \node[lab] at (0, {mid:.2f}) {{\textbf{{{name}}}\\{deliverable}\\\textit{{{members}}}}};")
        lo, hi = mid - 0.2, mid + 0.2
        if first < today:
            out.append(rf"  \fill[covernavy] ({x(first):.2f}, {lo:.2f}) rectangle ({x(min(last + 1, today)):.2f}, {hi:.2f});")
        if last + 1 > today:
            end = 19 if last == 25 else last + 1     # submission first, then two Q&A days
            out.append(rf"  \draw[covernavy, fill=covernavy!18, line width=0.6pt] ({x(max(first, today)):.2f}, {lo:.2f}) rectangle ({x(end):.2f}, {hi:.2f});")
    diamond = lambda day, row: rf"  \node[diamond, fill=coverred, inner sep=1.7pt] at ({x(day) + step / 2:.2f}, {-(row + 0.5) * row_h:.2f}) {{}};"
    out += [diamond(14, 0), diamond(18, 4), diamond(21, 4), diamond(25, 4)]
    out.append(rf"  \draw[black!35, line width=0.4pt] (0, {bottom:.2f}) -- ({x(26):.2f}, {bottom:.2f});")
    out.append(rf"  \draw[coverred, dashed, line width=0.7pt] ({x(today):.2f}, 0) -- ({x(today):.2f}, {bottom:.2f});")
    ly = bottom - 0.38
    out += [
        rf"  \fill[covernavy] (0, {ly - 0.1:.2f}) rectangle (0.5, {ly + 0.1:.2f}); \node[lab] at (0.62, {ly:.2f}) {{Until Dec 28}};",
        rf"  \draw[covernavy, fill=covernavy!18, line width=0.6pt] (3.0, {ly - 0.1:.2f}) rectangle (3.5, {ly + 0.1:.2f}); \node[lab] at (3.62, {ly:.2f}) {{Planned}};",
        rf"  \node[diamond, fill=coverred, inner sep=1.7pt] at (5.6, {ly:.2f}) {{}}; \node[lab] at (5.82, {ly:.2f}) {{Course deadline or Q\&A session}};",
        rf"  \draw[coverred, dashed, line width=0.7pt] (11.0, {ly:.2f}) -- (11.6, {ly:.2f}); \node[lab] at (11.72, {ly:.2f}) {{End of Dec 28}};",
        r"\end{tikzpicture}%", r"}", rf"\caption{{{render_inline(caption)}}}", r"\end{figure}",
    ]
    return "\n".join(out)


def render_tikz_booking_state(caption: str) -> str:
    """Figure 2: Clean monochrome booking status lifecycle and room-night effect."""
    return "\n".join([
        r"\begin{figure}[H]",
        r"\centering",
        r"\resizebox{0.96\linewidth}{!}{%",
        r"\begin{tikzpicture}[",
        r"  state/.style={draw=black, line width=0.65pt, rounded corners=3pt, fill=white, align=center, minimum width=3.1cm, minimum height=1.05cm, font=\sffamily\fontsize{7.8}{9.5}\selectfont},",
        r"  mainstate/.style={state, fill=ershade},",
        r"  edge/.style={-{Stealth[length=2.1mm,width=1.5mm]}, line width=0.65pt, draw=black},",
        r"  lbl/.style={font=\sffamily\fontsize{6.8}{8}\selectfont, align=center, fill=white, inner sep=1.5pt}",
        r"]",
        r"  \node[mainstate] (P) at (0, 0) {\textbf{PENDING\_PAYMENT}\\{\scriptsize\color{muted}nights: HELD (15 min)}};",
        r"  \node[mainstate] (C) at (5.3, 0) {\textbf{CONFIRMED}\\{\scriptsize\color{muted}nights: BOOKED}};",
        r"  \node[state]     (D) at (10.5, 0) {\textbf{COMPLETED}\\{\scriptsize\color{muted}nights: BOOKED (past)}};",
        r"  \node[state]     (E) at (0, -2.35) {\textbf{EXPIRED}\\{\scriptsize\color{muted}nights: OPEN}};",
        r"  \node[state]     (X) at (5.3, -2.35) {\textbf{CANCELLED}\\{\scriptsize\color{muted}nights: OPEN}};",
        r"  \draw[edge] (P) -- node[lbl, above=2pt] {payment succeeds} (C);",
        r"  \draw[edge] (C) -- node[lbl, above=2pt] {after check-out} (D);",
        r"  \draw[edge] (P) -- node[lbl, left=2pt] {hold expires\\(\texttt{ev\_expire\_holds})} (E);",
        r"  \draw[edge] (P.south east) -- node[lbl, sloped, above=1pt] {cancel} (X.north west);",
        r"  \draw[edge] (C) -- node[lbl, right=2pt] {cancel before\\check-in day} (X);",
        r"\end{tikzpicture}%",
        r"}",
        rf"\caption{{{render_inline(caption)}}}",
        r"\end{figure}",
    ])


# =============================================================================
# Detailed Schema Box Renderer (Appendix A, Figures 4-7, matching reference)
# =============================================================================

def _short_type(col: dict) -> str:
    t = col["type"]
    if t.startswith("enum("):
        t = "enum"
    else:
        t = t.replace(" unsigned", "")
    if col["nullable"]:
        t += "?"
    return t


def _table_rows(table_name: str) -> list[tuple[str, str, str, bool]]:
    """Return [(tag, col_name, type_str, is_pk)] for a table from schema.json."""
    d = SCHEMA["tables"][table_name]
    pk_cols = set(d["indexes"]["PRIMARY"]["columns"])
    fk_cols = set()
    for fk in d["foreign_keys"].values():
        fk_cols.update(fk["columns"])
    rows = []
    for c in d["columns"]:
        name = c["name"]
        is_pk = name in pk_cols
        is_fk = name in fk_cols
        if is_pk and is_fk:
            tag = "PK,FK"
        elif is_pk:
            tag = "PK"
        elif is_fk:
            tag = "FK"
        else:
            tag = ""
        rows.append((tag, name, _short_type(c), is_pk))
    return rows


class SchemaCanvas:
    """Coordinate-exact TikZ builder for CampusFlow-style detailed ERD figures."""

    ROW_H = 0.34
    HDR_H = 0.44
    PAD_B = 0.10

    def __init__(self) -> None:
        self.cmds: list[str] = []
        self.tables: dict[str, tuple[float, float, float, float, dict[str, float]]] = {}
        self.pills: dict[str, tuple[float, float, float, float]] = {}

    def add_table(self, name: str, x: float, y_top: float, width: float = 4.55) -> None:
        """Draw a table box whose top-left corner is at (x, y_top)."""
        rows = _table_rows(name)
        total_h = self.HDR_H + len(rows) * self.ROW_H + self.PAD_B
        y_bot = y_top - total_h
        # Header fill & outline
        self.cmds.append(
            f"\\fill[erheader] ({x:.3f},{y_top - self.HDR_H:.3f}) rectangle ({x + width:.3f},{y_top:.3f});"
        )
        self.cmds.append(
            f"\\draw[line width=0.65pt] ({x:.3f},{y_bot:.3f}) rectangle ({x + width:.3f},{y_top:.3f});"
        )
        self.cmds.append(
            f"\\draw[line width=0.55pt] ({x:.3f},{y_top - self.HDR_H:.3f}) -- ({x + width:.3f},{y_top - self.HDR_H:.3f});"
        )
        self.cmds.append(
            f"\\node[font=\\sffamily\\bfseries\\fontsize{{7.8}}{{9}}\\selectfont] "
            f"at ({x + width/2:.3f},{y_top - self.HDR_H/2:.3f}) {{{escape_tex_plain(name)}}};"
        )
        col_y: dict[str, float] = {}
        for idx, (tag, cname, ctype, is_pk) in enumerate(rows):
            ry = y_top - self.HDR_H - (idx + 0.5) * self.ROW_H - 0.04
            col_y[cname] = ry
            if tag:
                self.cmds.append(
                    f"\\node[anchor=west, font=\\sffamily\\fontsize{{5.6}}{{7}}\\selectfont\\color{{muted}}, inner sep=0pt] "
                    f"at ({x + 0.10:.3f},{ry:.3f}) {{{tag}}};"
                )
            name_fmt = r"\bfseries " if is_pk else ""
            self.cmds.append(
                f"\\node[anchor=west, font=\\sffamily{name_fmt}\\fontsize{{6.9}}{{8}}\\selectfont, inner sep=0pt] "
                f"at ({x + 0.94:.3f},{ry:.3f}) {{{escape_tex_plain(cname)}}};"
            )
            self.cmds.append(
                f"\\node[anchor=east, font=\\sffamily\\fontsize{{6.6}}{{8}}\\selectfont\\color{{muted}}, inner sep=0pt] "
                f"at ({x + width - 0.10:.3f},{ry:.3f}) {{{escape_tex_plain(ctype)}}};"
            )
        self.tables[name] = (x, y_top, width, y_bot, col_y)

    def add_pill(self, key: str, label: str, cx: float, cy: float, w: float = 2.05, h: float = 0.48) -> None:
        """Draw a dashed external-reference pill centered at (cx, cy)."""
        self.cmds.append(
            f"\\node[draw=black, dashed, line width=0.6pt, rounded corners=4pt, fill=white, "
            f"minimum width={w:.2f}cm, minimum height={h:.2f}cm, "
            f"font=\\sffamily\\fontsize{{7.2}}{{8.5}}\\selectfont] "
            f"at ({cx:.3f},{cy:.3f}) {{{escape_tex_plain(label)}}};"
        )
        self.pills[key] = (cx, cy, w, h)

    def t_col(self, table: str, col: str, side: str) -> tuple[float, float]:
        x, _, w, _, col_y = self.tables[table]
        return (x + w if side == "E" else x, col_y[col])

    def t_edge(self, table: str, side: str, offset: float = 0.0) -> tuple[float, float]:
        x, y_top, w, y_bot, _ = self.tables[table]
        if side == "N":
            return (x + w / 2 + offset, y_top)
        if side == "S":
            return (x + w / 2 + offset, y_bot)
        if side == "E":
            return (x + w, (y_top + y_bot) / 2 + offset)
        if side == "W":
            return (x, (y_top + y_bot) / 2 + offset)
        raise ValueError(side)

    def p_edge(self, key: str, side: str, offset: float = 0.0) -> tuple[float, float]:
        cx, cy, w, h = self.pills[key]
        if side == "E":
            return (cx + w / 2, cy + offset)
        if side == "W":
            return (cx - w / 2, cy + offset)
        if side == "N":
            return (cx + offset, cy + h / 2)
        if side == "S":
            return (cx + offset, cy - h / 2)
        raise ValueError(side)

    def connect(
        self,
        pts: list[tuple[float, float]],
        start_dir: str,
        start_card: str,
        end_dir: str,
        end_card: str,
        label: tuple[float, float, str] | None = None,
    ) -> None:
        self.cmds.extend(_draw_cf_polyline(pts, start_dir, start_card, end_dir, end_card, label))

    def wrap_figure(self, caption: str, max_width: str = r"\linewidth") -> str:
        return "\n".join([
            r"\begin{figure}[H]",
            r"\centering",
            rf"\resizebox{{{max_width}}}{{!}}{{%",
            r"\begin{tikzpicture}[cfline/.style={line width=0.6pt, draw=black}]",
            *self.cmds,
            r"\end{tikzpicture}%",
            r"}",
            rf"\caption{{{render_inline(caption)}}}",
            r"\end{figure}",
        ])


def render_tikz_schema_catalog(caption: str) -> str:
    """Figure 4: Catalog (properties, amenities, property_amenities, room_types, rooms)."""
    c = SchemaCanvas()
    c.add_table("properties", 0.0, 8.6, width=4.65)
    c.add_pill("users", "users", 2.325, 9.65, w=2.0, h=0.46)
    c.add_table("property_amenities", 6.2, 8.6, width=4.55)
    c.add_table("amenities", 12.0, 8.6, width=4.15)

    c.add_table("room_types", 0.0, 3.8, width=4.65)
    c.add_table("rooms", 7.1, 3.46, width=4.55)

    # users (1) -- (0..N) properties
    c.connect([c.p_edge("users", "S"), c.t_edge("properties", "N")], "S", "1", "N", "0N",
              label=(2.95, 9.02, "host_id"))
    # properties (1) -- (0..N) property_amenities
    p_id = c.t_col("properties", "id", "E")
    pa_pid = c.t_col("property_amenities", "property_id", "W")
    c.connect([p_id, pa_pid], "E", "1", "W", "0N")
    # amenities (1) -- (0..N) property_amenities
    a_id = c.t_col("amenities", "id", "W")
    pa_aid = c.t_col("property_amenities", "amenity_id", "E")
    c.connect([a_id, (11.35, a_id[1]), (11.35, pa_aid[1]), pa_aid], "W", "1", "E", "0N")
    # properties (1) -- (0..N) room_types
    c.connect([c.t_edge("properties", "S"), c.t_edge("room_types", "N")], "S", "1", "N", "0N",
              label=(3.05, 4.42, "property_id"))
    # room_types (1) -- (0..N) rooms (composite FK room_type_id, property_id)
    rt_id = c.t_col("room_types", "id", "E")
    r_rt = c.t_col("rooms", "room_type_id", "W")
    c.connect([rt_id, (5.88, rt_id[1]), (5.88, r_rt[1]), r_rt], "E", "1", "W", "0N")
    c.cmds.append(
        r"\node[font=\sffamily\fontsize{6.2}{7.2}\selectfont\itshape, align=center, fill=white, inner sep=1.2pt] "
        r"at (5.88, 2.02) {(room\_type\_id,\\property\_id)};"
    )

    return c.wrap_figure(caption)


def render_tikz_schema_booking(caption: str) -> str:
    """Figure 5: Accounts, bookings, payments, and reviews."""
    c = SchemaCanvas()
    c.add_table("users", 0.0, 9.6, width=5.05)
    c.add_pill("room_types", "room_types", 2.525, 4.9, w=2.3, h=0.48)
    c.add_table("bookings", 6.35, 9.6, width=5.15)
    c.add_table("payments", 12.80, 9.6, width=4.80)
    c.add_table("reviews", 12.80, 4.8, width=4.80)

    # users (1) -- (0..N) bookings (user_id)
    u_id = c.t_col("users", "id", "E")
    b_uid = c.t_col("bookings", "user_id", "W")
    c.connect([u_id, (5.68, u_id[1]), (5.68, b_uid[1]), b_uid], "E", "1", "W", "0N")
    # room_types (1) -- (0..N) bookings (room_type_id)
    rt_e = c.p_edge("room_types", "E")
    b_rt = c.t_col("bookings", "room_type_id", "W")
    c.connect([rt_e, (5.68, rt_e[1]), (5.68, b_rt[1]), b_rt], "E", "1", "W", "0N")
    # bookings (1) -- (0..N) payments (booking_id)
    b_id = c.t_col("bookings", "id", "E")
    pay_bid = c.t_col("payments", "booking_id", "W")
    c.connect([b_id, (12.15, b_id[1]), (12.15, pay_bid[1]), pay_bid], "E", "1", "W", "0N")
    # bookings (1) -- (0..1) reviews (booking_id)
    b_mid = (b_id[0], b_id[1] - 0.34)
    rev_bid = c.t_col("reviews", "booking_id", "W")
    c.connect([b_mid, (12.15, b_mid[1]), (12.15, rev_bid[1]), rev_bid], "E", "1", "W", "01")

    return c.wrap_figure(caption)


def render_tikz_schema_inventory(caption: str) -> str:
    """Figure 6: Room-night inventory (room_availability and booking_nights)."""
    c = SchemaCanvas()
    c.add_table("room_availability", 0.0, 5.2, width=4.95)
    c.add_pill("rooms", "rooms", 7.15, 4.45, w=2.2, h=0.48)
    c.add_pill("bookings", "bookings", 7.15, 3.15, w=2.2, h=0.48)
    c.add_table("booking_nights", 9.35, 5.2, width=4.85)

    # rooms (1) -- (0..N) room_availability
    c.connect([c.p_edge("rooms", "W"), (5.55, 4.45), (5.55, c.t_col("room_availability", "room_id", "E")[1]),
               c.t_col("room_availability", "room_id", "E")], "W", "1", "E", "0N")
    # bookings (0..1) -- (0..N) room_availability
    c.connect([c.p_edge("bookings", "W"), (5.55, 3.15), (5.55, c.t_col("room_availability", "booking_id", "E")[1]),
               c.t_col("room_availability", "booking_id", "E")], "W", "01", "E", "0N")
    # rooms (1) -- (0..N) booking_nights
    c.connect([c.p_edge("rooms", "E"), (8.75, 4.45), (8.75, c.t_col("booking_nights", "room_id", "W")[1]),
               c.t_col("booking_nights", "room_id", "W")], "E", "1", "W", "0N")
    # bookings (1) -- (1..N) booking_nights
    c.connect([c.p_edge("bookings", "E"), (8.75, 3.15), (8.75, c.t_col("booking_nights", "booking_id", "W")[1]),
               c.t_col("booking_nights", "booking_id", "W")], "E", "1", "W", "1N")

    return c.wrap_figure(caption, max_width=r"0.96\linewidth")


def render_tikz_schema_events(caption: str) -> str:
    """Figure 7: Supporting tables (daily_property_stats, audit_logs, outbox_events, consumer_inbox)."""
    c = SchemaCanvas()
    c.add_pill("properties", "properties", 2.45, 9.45, w=2.3, h=0.48)
    c.add_table("daily_property_stats", 0.0, 8.35, width=4.90)
    c.add_table("audit_logs", 5.65, 8.35, width=4.85)
    c.add_table("outbox_events", 11.25, 8.35, width=5.00)
    c.add_table("consumer_inbox", 11.25, 4.75, width=5.00)

    # properties (1) -- (0..N) daily_property_stats
    c.connect([c.p_edge("properties", "S"), c.t_edge("daily_property_stats", "N")],
              "S", "1", "N", "0N", label=(3.25, 8.78, "property_id"))

    # Note under consumer_inbox / outbox_events
    c.cmds.append(
        r"\node[anchor=west, font=\sffamily\fontsize{6.6}{8}\selectfont\itshape\color{muted}, text width=10.2cm] "
        r"at (0.0, 4.15) {Note: \texttt{audit\_logs}, \texttt{outbox\_events}, and \texttt{consumer\_inbox} "
        r"deliberately have no foreign keys so logs and deduplication records survive parent updates or purges.};"
    )
    return c.wrap_figure(caption)


TIKZ_BUILDERS = {
    "er-overview": render_tikz_er_overview,
    "booking-state": render_tikz_booking_state,
    "gantt": render_tikz_gantt,
    "schema-catalog": render_tikz_schema_catalog,
    "schema-booking": render_tikz_schema_booking,
    "schema-inventory": render_tikz_schema_inventory,
    "schema-events": render_tikz_schema_events,
}


# =============================================================================
# Clean SQL Extractors (strip comment banners while preserving verbatim DDL)
# =============================================================================

def extract_clean_ddl() -> str:
    raw = (ROOT / "sql/01_schema.sql").read_text(encoding="utf-8")
    idx = raw.index("CREATE TABLE users")
    body = raw[idx:]
    cleaned_lines = []
    for line in body.splitlines():
        if line.strip().startswith("--"):
            continue
        cleaned_lines.append(line.rstrip())
    text = "\n".join(cleaned_lines)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    assert text.count("CREATE TABLE ") == len(SCHEMA["tables"]), "DDL table count mismatch"
    return text


def extract_clean_views() -> str:
    objects = (ROOT / "sql/03_objects.sql").read_text(encoding="utf-8")
    views = objects[objects.index("-- 1. v_property_catalog"):objects.index("-- SECTION 6: SCHEDULED EVENTS")]
    cleaned_lines = []
    for line in views.splitlines():
        if line.strip().startswith("--"):
            continue
        cleaned_lines.append(line.rstrip())
    text = "\n".join(cleaned_lines)
    text = re.sub(r"\n{3,}", "\n\n", text).strip()
    assert text.count("CREATE OR REPLACE VIEW") == len(SCHEMA["views"]), "View count mismatch"
    return text


def render_sql_listing(sql: str, caption: str | None = None) -> str:
    if caption:
        return "\n".join([
            rf"\begin{{lstlisting}}[style=vinbnblisting,caption={{{render_inline(caption)}}}]",
            sql.strip(),
            r"\end{lstlisting}",
        ])
    return "\n".join([
        r"\begin{lstlisting}[style=vinbnbsql]",
        sql.strip(),
        r"\end{lstlisting}",
    ])


def markdown_to_latex(md: str) -> tuple[str, int]:
    lines = md.splitlines()
    out: list[str] = []
    i = 0
    in_appendices = False
    fig_count = 0
    pending_table_caption: str | None = None
    pending_listing_caption: str | None = None

    while i < len(lines):
        line = lines[i]
        stripped = line.strip()

        if not stripped:
            i += 1
            continue

        if stripped == "{{pagebreak}}":
            out.append(r"\clearpage")
            i += 1
            continue

        m_tcap = re.fullmatch(r"\{\{table:(.+?)\}\}", stripped)
        if m_tcap:
            pending_table_caption = m_tcap.group(1)
            i += 1
            continue

        m_lcap = re.fullmatch(r"\{\{listing:(.+?)\}\}", stripped)
        if m_lcap:
            pending_listing_caption = m_lcap.group(1)
            i += 1
            continue

        m_tikz = re.fullmatch(r"\{\{tikz:([^|]+)\|(.+?)\}\}", stripped)
        if m_tikz:
            fig_count += 1
            key, cap = m_tikz.group(1), m_tikz.group(2)
            assert key in TIKZ_BUILDERS, f"Unknown TikZ diagram: {key}"
            out.append(TIKZ_BUILDERS[key](cap))
            i += 1
            continue

        if stripped == "{{ddl}}":
            out.append(render_sql_listing(extract_clean_ddl()))
            i += 1
            continue

        if stripped == "{{views}}":
            out.append(render_sql_listing(extract_clean_views()))
            i += 1
            continue

        if stripped.startswith("```"):
            code_lines = []
            i += 1
            while i < len(lines) and not lines[i].strip().startswith("```"):
                code_lines.append(lines[i])
                i += 1
            i += 1  # consume closing ```
            out.append(render_sql_listing("\n".join(code_lines), caption=pending_listing_caption))
            pending_listing_caption = None
            continue

        if stripped.startswith("# "):
            title = stripped[2:].strip()
            is_appendix = title.endswith("{.appendix}")
            is_unnumbered = title.endswith("{.unnumbered}")
            if is_appendix:
                title = title[: -len("{.appendix}")].strip()
                title = re.sub(r"^Appendix\s+[A-Z][.:]\s*", "", title)
                if not in_appendices:
                    out.append(r"\clearpage")
                    out.append(r"\begin{appendices}")
                    in_appendices = True
                else:
                    out.append(r"\clearpage")
                out.append(rf"\section{{{render_inline(title)}}}")
            elif is_unnumbered:
                title = title[: -len("{.unnumbered}")].strip()
                out.append(rf"\section*{{{render_inline(title)}}}")
                out.append(rf"\addcontentsline{{toc}}{{section}}{{{render_inline(title)}}}")
            else:
                out.append(rf"\section{{{render_inline(title)}}}")
            i += 1
            continue

        if stripped.startswith("## "):
            title = stripped[3:].strip()
            out.append(rf"\subsection{{{render_inline(title)}}}")
            i += 1
            continue

        if stripped.startswith("### "):
            title = stripped[4:].strip()
            out.append(rf"\subsubsection{{{render_inline(title)}}}")
            i += 1
            continue

        if stripped.startswith("> "):
            q_lines = []
            while i < len(lines) and lines[i].strip().startswith("> "):
                q_lines.append(lines[i].strip()[2:])
                i += 1
            out.append(r"\begin{quote}\small\noindent")
            out.append(render_inline(" ".join(q_lines)))
            out.append(r"\end{quote}")
            continue

        if stripped.startswith("|") and i + 1 < len(lines) and re.match(r"^\|[\s:|-]+\|$", lines[i + 1].strip()):
            headers = split_row(stripped)
            rows = []
            i += 2
            while i < len(lines) and lines[i].strip().startswith("|"):
                rows.append(split_row(lines[i]))
                i += 1
            out.append(render_table(headers, rows, caption=pending_table_caption))
            pending_table_caption = None
            continue

        if stripped.startswith("- "):
            items = []
            while i < len(lines) and lines[i].strip().startswith("- "):
                items.append(r"  \item " + render_inline(lines[i].strip()[2:]))
                i += 1
            out.append("\n".join([r"\begin{itemize}", *items, r"\end{itemize}"]))
            continue

        if re.match(r"^\[\d+\]\s+", stripped):
            items = []
            while i < len(lines) and re.match(r"^\[\d+\]\s+", lines[i].strip()):
                items.append(r"  \item " + render_inline(re.sub(r"^\[\d+\]\s+", "", lines[i].strip())))
                i += 1
            out.append("\n".join([
                r"{\small\begin{enumerate}[label={[\arabic*]},leftmargin=2.2em,itemsep=1.5pt]",
                *items,
                r"\end{enumerate}}",
            ]))
            continue

        if re.match(r"^\d+\.\s+", stripped):
            items = []
            while i < len(lines) and re.match(r"^\d+\.\s+", lines[i].strip()):
                items.append(r"  \item " + render_inline(re.sub(r"^\d+\.\s+", "", lines[i].strip())))
                i += 1
            out.append("\n".join([r"\begin{enumerate}", *items, r"\end{enumerate}"]))
            continue

        para = []
        while i < len(lines):
            s = lines[i].strip()
            if (
                not s
                or s.startswith(("#", "> ", "- ", "|", "{{", "```"))
                or re.match(r"^\d+\.\s+", s)
                or re.match(r"^\[\d+\]\s+", s)
            ):
                break
            para.append(s)
            i += 1
        out.append(render_inline(" ".join(para)))

    if in_appendices:
        out.append(r"\end{appendices}")

    body = "\n\n".join(out)
    assert "{{" not in body, "Unreplaced placeholder left in generated LaTeX"
    return body, fig_count


def build_tex() -> tuple[Path, int]:
    md = (HERE / "design_document.md").read_text(encoding="utf-8")
    body, fig_count = markdown_to_latex(md)
    full_tex = "\n".join([
        PREAMBLE,
        COVER,
        body,
        "",
        r"\end{document}",
        "",
    ])
    TEX_OUT.write_text(full_tex, encoding="utf-8")
    return TEX_OUT, fig_count


def resolve_engine(requested: str | None) -> str:
    if requested:
        return requested
    for candidate in ("xelatex", "tectonic", "lualatex"):
        if shutil.which(candidate):
            return candidate
    return "xelatex"


def compile_pdf(tex_path: Path, engine: str) -> None:
    exe = shutil.which(engine)
    if not exe:
        raise SystemExit(
            f"LaTeX engine '{engine}' not found in PATH.\n"
            f"Generated {tex_path} successfully."
        )

    with tempfile.TemporaryDirectory() as tmp:
        tmp_dir = Path(tmp)
        if engine == "tectonic":
            cmd = [exe, "--outdir", str(tmp_dir), str(tex_path)]
            passes = 1
        else:
            cmd = [
                exe,
                "-interaction=nonstopmode",
                "-halt-on-error",
                "-output-directory",
                str(tmp_dir),
                str(tex_path),
            ]
            passes = 2

        for run_idx in range(1, passes + 1):
            proc = subprocess.run(cmd, cwd=HERE, capture_output=True, text=True)
            if proc.returncode != 0:
                log_file = tmp_dir / f"{tex_path.stem}.log"
                tail = ""
                if log_file.exists():
                    tail = "\n".join(log_file.read_text(encoding="utf-8", errors="replace").splitlines()[-40:])
                else:
                    tail = proc.stdout[-2000:] + "\n" + proc.stderr[-2000:]
                raise SystemExit(f"{engine} failed on pass {run_idx}:\n{tail}")

        built_pdf = tmp_dir / f"{tex_path.stem}.pdf"
        shutil.copy2(built_pdf, PDF_OUT)


def main() -> None:
    parser = argparse.ArgumentParser(description="Build Vinbnb_Design_Document.tex / .pdf.")
    parser.add_argument("--tex-only", action="store_true", help="Generate .tex only.")
    parser.add_argument("--engine", default=None, choices=["xelatex", "tectonic", "lualatex"])
    args = parser.parse_args()

    tex_path, fig_count = build_tex()
    if args.tex_only:
        print(f"{tex_path.name}: generated ({fig_count} figures)")
        return

    engine = resolve_engine(args.engine)
    compile_pdf(tex_path, engine)
    print(f"{PDF_OUT.name}: compiled with {engine} ({fig_count} figures)")


if __name__ == "__main__":
    main()
