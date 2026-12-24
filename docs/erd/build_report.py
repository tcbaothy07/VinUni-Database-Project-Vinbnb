"""Build Vinbnb_Design_Document.tex and Vinbnb_Design_Document.pdf via XeLaTeX.

Figures come from png/*.png, the data dictionary from schema.json, and the
appendices from the SQL files, so the LaTeX report cannot disagree with the
database scripts.

Run:
  python3 docs/erd/build_report.py              # generate .tex and compile PDF with xelatex
  python3 docs/erd/build_report.py --tex-only   # generate Vinbnb_Design_Document.tex only
  python3 docs/erd/build_report.py --engine lualatex
"""
import argparse
import json
import re
import shutil
import subprocess
import sys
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
    r"|\[([^\]]+)\]\(([^)]+)\)"
)

PREAMBLE = r"""\documentclass[11pt,a4paper]{article}

\usepackage[a4paper,margin=22mm,top=24mm,bottom=24mm]{geometry}
\usepackage{fontspec}
\usepackage{microtype}
\usepackage{graphicx}
\usepackage{booktabs}
\usepackage{xltabular}
\usepackage{array}
\usepackage{pdflscape}
\usepackage{float}
\usepackage{caption}
\usepackage{xcolor}
\usepackage{listings}
\usepackage{upquote}
\usepackage{fancyhdr}
\usepackage{titlesec}
\usepackage{enumitem}
\usepackage{needspace}
\usepackage[title]{appendix}
\usepackage[
  colorlinks=true,
  linkcolor=accent,
  urlcolor=accent,
  citecolor=accent,
  bookmarks=true,
  bookmarksnumbered=true
]{hyperref}

\definecolor{ink}{HTML}{1E222B}
\definecolor{muted}{HTML}{555E6F}
\definecolor{accent}{HTML}{1F4E79}
\definecolor{codebg}{HTML}{F7F8FA}
\definecolor{rulegray}{HTML}{CFD4DC}
\definecolor{sqlstr}{HTML}{9E3316}
\definecolor{sqlcom}{HTML}{667080}

\color{ink}
\setlength{\parindent}{0pt}
\setlength{\parskip}{4.5pt}
\setlength{\LTpre}{6pt}
\setlength{\LTpost}{8pt}
\setlength{\headheight}{14pt}
\renewcommand{\arraystretch}{1.18}
\setlist{nosep,topsep=3pt,itemsep=2pt,leftmargin=1.6em}

\captionsetup{font=small,labelfont=bf,skip=6pt}

\titleformat{\section}{\Large\bfseries\color{ink}}{\thesection}{0.6em}{}
\titleformat{\subsection}{\large\bfseries\color{ink}}{\thesubsection}{0.6em}{}
\titlespacing*{\section}{0pt}{14pt plus 3pt minus 2pt}{6pt}
\titlespacing*{\subsection}{0pt}{10pt plus 2pt minus 2pt}{4pt}

\pagestyle{fancy}
\fancyhf{}
\fancyhead[L]{\footnotesize\color{muted}Vinbnb Design Document}
\fancyhead[R]{\footnotesize\color{muted}\nouppercase{\leftmark}}
\fancyfoot[C]{\footnotesize\color{muted}\thepage}
\renewcommand{\headrulewidth}{0.4pt}
\renewcommand{\headrule}{\hbox to\headwidth{\color{rulegray}\leaders\hrule height \headrulewidth\hfill}}
\renewcommand{\footrulewidth}{0pt}

\newcommand{\code}[1]{{\ttfamily #1}}
\pdfstringdefDisableCommands{\def\code#1{#1}}
\newcommand{\dicthead}[1]{\noindent\textbf{\ttfamily\normalsize #1}\par\vspace{3pt}}

\lstdefinestyle{vinbnbsql}{
  language=SQL,
  basicstyle=\ttfamily\scriptsize,
  keywordstyle=\color{accent}\bfseries,
  commentstyle=\color{sqlcom}\itshape,
  stringstyle=\color{sqlstr},
  backgroundcolor=\color{codebg},
  frame=single,
  rulecolor=\color{rulegray},
  framerule=0.4pt,
  xleftmargin=3pt,
  xrightmargin=3pt,
  aboveskip=6pt,
  belowskip=8pt,
  breaklines=true,
  breakatwhitespace=false,
  columns=fullflexible,
  keepspaces=true,
  showstringspaces=false,
  upquote=true,
  literate={—}{{---}}1 {–}{{--}}1 {→}{{$\rightarrow$}}1
}
\lstset{style=vinbnbsql}

\hypersetup{
  pdftitle={Vinbnb Design Document},
  pdfauthor={Vu Hoang Tue Anh, Nguyen Tan Phuc, Tran Cao Bao Thy, Nguyen Thi Quynh Trang},
  pdfsubject={COMP3030 Databases and Database Systems}
}

\begin{document}
"""

COVER = r"""\hypersetup{pageanchor=false}
\begin{titlepage}
\thispagestyle{empty}
\vspace*{18mm}
{\small\textsc{VinUniversity}\hfill\textsc{COMP3030 Databases and Database Systems}\par}
\vspace{2mm}
{\color{rulegray}\hrule height 0.6pt}

\vspace{24mm}
{\small\textsc{\color{accent}Group 12}\par}
\vspace{2mm}
{\fontsize{34}{40}\selectfont\bfseries Vinbnb\par}
\vspace{4mm}
{\Large\color{muted}Design document: hotel booking and property management database\par}

\vspace{18mm}
\begin{tabular}{@{}p{70mm}l@{}}
\toprule
\textbf{Team member} & \textbf{Student ID} \\
\midrule
Vu Hoang Tue Anh & V202401619 \\
Nguyen Tan Phuc & V202502033 \\
Tran Cao Bao Thy & V202502523 \\
Nguyen Thi Quynh Trang & V202502665 \\
\bottomrule
\end{tabular}

\vfill
{\color{rulegray}\hrule height 0.6pt}
\vspace{4mm}
{\small\color{muted}
Instructor: Dr. Le Duy Dung\\
Group 12 --- COMP3030 Databases and Database Systems, Fall 2026\\
VinUniversity, December 25, 2026\par}
\end{titlepage}
\hypersetup{pageanchor=true}

\pagenumbering{roman}
{\small\setlength{\parskip}{0pt}\tableofcontents}
\clearpage
\pagenumbering{arabic}
"""


def escape_tex(text: str) -> str:
    return "".join(TEX_SPECIALS.get(ch, ch) for ch in text)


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
    """Convert straight ASCII double quotes into balanced LaTeX quotes."""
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
            parts.append(r"\href{" + m.group(6) + "}{" + render_inline(m.group(5)) + "}")
        pos = m.end()
    if pos < len(text):
        parts.append(escape_tex(smart_quotes(text[pos:])))
    return "".join(parts)


def strip_md(text: str) -> str:
    text = re.sub(r"`([^`]+)`", r"\1", text)
    text = re.sub(r"\*\*([^*]+)\*\*", r"\1", text)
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

    fixed = [ml <= 18 for ml in max_lens]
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


def render_table(headers: list[str], rows: list[list[str]]) -> str:
    ncols = len(headers)
    colspec = build_colspec(headers, rows)
    hdr_row = " & ".join(
        r"\textbf{" + render_inline(h) + "}" if h else "" for h in headers
    )
    body_rows = []
    for r in rows:
        padded = r + [""] * max(0, ncols - len(r))
        body_rows.append(" & ".join(render_inline(c) for c in padded[:ncols]) + r" \\")

    return "\n".join([
        r"\begingroup",
        r"\small",
        rf"\begin{{xltabular}}{{\linewidth}}{{{colspec}}}",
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


def render_figure(slug: str, caption: str, in_landscape: bool, has_heading_in_land: bool) -> str:
    png_path = HERE / "png" / f"{slug}.png"
    assert png_path.exists(), f"Missing diagram PNG: {png_path}. Run build_diagrams.py --png first."
    cap = render_inline(caption)
    if in_landscape:
        max_h = r"0.68\textwidth" if has_heading_in_land else r"0.82\textwidth"
        return "\n".join([
            r"\begin{center}",
            rf"\includegraphics[width=\linewidth,height={max_h},keepaspectratio]{{png/{slug}.png}}",
            rf"\captionof{{figure}}{{{cap}}}",
            r"\end{center}",
        ])
    return "\n".join([
        r"\begin{figure}[H]",
        r"\centering",
        rf"\includegraphics[width=\linewidth,height=0.72\textheight,keepaspectratio]{{png/{slug}.png}}",
        rf"\caption{{{cap}}}",
        r"\end{figure}",
    ])


def render_dictionary() -> str:
    order = re.findall(r"^CREATE TABLE (\w+)", (ROOT / "sql/01_schema.sql").read_text(encoding="utf-8"), re.M)
    assert sorted(order) == sorted(SCHEMA["tables"]), "schema.json is out of date"
    colspec = (
        r"@{}>{\raggedright\arraybackslash}p{0.19\linewidth}"
        r">{\raggedright\arraybackslash}p{0.27\linewidth}"
        r"l"
        r">{\raggedright\arraybackslash}X"
        r"l"
        r">{\raggedright\arraybackslash}p{0.16\linewidth}@{}"
    )
    out = []
    for table_name in order:
        d = SCHEMA["tables"][table_name]
        out.extend([
            r"\noindent\begin{minipage}{\linewidth}",
            rf"\dicthead{{{escape_code(table_name)}}}",
            r"\footnotesize",
            rf"\begin{{tabularx}}{{\linewidth}}{{{colspec}}}",
            r"\toprule",
            r"\textbf{Column} & \textbf{Type} & \textbf{Null} & \textbf{Default} & \textbf{Key} & \textbf{References} \\",
            r"\midrule",
        ])
        for c in d["columns"]:
            keys, refs = [], []
            if c["name"] in d["indexes"]["PRIMARY"]["columns"]:
                keys.append("PK")
            for f in d["foreign_keys"].values():
                if c["name"] in f["columns"]:
                    keys.append("FK")
                    refs.append(f'{f["ref_table"]}.{f["ref_columns"][f["columns"].index(c["name"])]}')
            for n, idx in d["indexes"].items():
                if n != "PRIMARY" and idx["unique"] and c["name"] in idx["columns"]:
                    keys.append("UQ" if len(idx["columns"]) == 1 else "UQ*")
            default = c["default"] if c["default"] is not None else ""
            if "auto_increment" in c["extra"]:
                default = "auto increment"
            if c["generated"]:
                default = "generated: DATEDIFF(check_out, check_in)"
            typ = c["type"].replace("','", "', '")
            row = " & ".join([
                r"\code{" + escape_code(c["name"]) + "}",
                escape_code(typ),
                "yes" if c["nullable"] else "no",
                escape_code(str(default)),
                escape_tex(", ".join(dict.fromkeys(keys))),
                (r"\code{" + escape_code(", ".join(refs)) + "}") if refs else "",
            ])
            out.append(row + r" \\")
        out.extend([
            r"\bottomrule",
            r"\end{tabularx}",
            r"\end{minipage}\par\vspace{8pt}",
            "",
        ])
    out.append(
        r"UQ* means the column is part of a unique key with several columns. "
        r"CHECK constraints are written in full in Appendix B."
    )
    return "\n".join(out)


def render_sql_listing(sql: str) -> str:
    return "\n".join([
        r"\begin{lstlisting}[language=SQL]",
        sql.strip(),
        r"\end{lstlisting}",
    ])


def extract_views_sql() -> str:
    objects = (ROOT / "sql/03_objects.sql").read_text(encoding="utf-8")
    views = objects[objects.index("-- 1. v_property_catalog"):objects.index("-- SECTION 6: SCHEDULED EVENTS")]
    views = "-- " + "-" * 77 + "\n" + views.rsplit("-- ====", 1)[0]
    assert views.count("CREATE OR REPLACE VIEW") == len(SCHEMA["views"])
    return views


def markdown_to_latex(md: str) -> tuple[str, int]:
    lines = md.splitlines()
    out: list[str] = []
    i = 0
    in_landscape = False
    has_heading_in_land = False
    in_appendices = False
    fig_count = 0

    while i < len(lines):
        line = lines[i]
        stripped = line.strip()

        if not stripped:
            i += 1
            continue

        if stripped == "::: land":
            in_landscape = True
            has_heading_in_land = False
            out.append(r"\begin{landscape}")
            i += 1
            continue

        if stripped == ":::" and in_landscape:
            in_landscape = False
            has_heading_in_land = False
            out.append(r"\end{landscape}")
            i += 1
            continue

        m_fig = re.fullmatch(r"\{\{figure:([^|]+)\|(.+?)\}\}", stripped)
        if m_fig:
            fig_count += 1
            out.append(render_figure(m_fig.group(1), m_fig.group(2), in_landscape, has_heading_in_land))
            i += 1
            continue

        if stripped == "{{dictionary}}":
            out.append(render_dictionary())
            i += 1
            continue

        if stripped == "{{ddl}}":
            out.append(render_sql_listing((ROOT / "sql/01_schema.sql").read_text(encoding="utf-8")))
            i += 1
            continue

        if stripped == "{{views}}":
            out.append(render_sql_listing(extract_views_sql()))
            i += 1
            continue

        if stripped.startswith("# "):
            title = stripped[2:].strip()
            is_appendix = title.endswith("{.appendix}")
            if is_appendix:
                title = title[: -len("{.appendix}")].strip()
                title = re.sub(r"^Appendix\s+[A-Z]\.\s*", "", title)
                if not in_appendices:
                    out.append(r"\clearpage")
                    out.append(r"\begin{appendices}")
                    in_appendices = True
                else:
                    out.append(r"\clearpage")
            if in_landscape:
                has_heading_in_land = True
            out.append(rf"\section{{{render_inline(title)}}}")
            i += 1
            continue

        if stripped.startswith("## "):
            title = stripped[3:].strip()
            if in_landscape:
                has_heading_in_land = True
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
            out.append(r"\begin{quote}\small")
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
            out.append(render_table(headers, rows))
            continue

        if stripped.startswith("- "):
            items = []
            while i < len(lines) and lines[i].strip().startswith("- "):
                items.append(r"  \item " + render_inline(lines[i].strip()[2:]))
                i += 1
            out.append("\n".join([r"\begin{itemize}", *items, r"\end{itemize}"]))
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
                or s.startswith(("#", ":::", "> ", "- ", "|", "{{"))
                or re.match(r"^\d+\.\s+", s)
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
            f"Generated {tex_path} successfully.\n"
            f"Install TeX Live / MiKTeX / TinyTeX (xelatex) or Tectonic and re-run, "
            f"or upload {tex_path.name} together with docs/erd/png/ to Overleaf."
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
            passes = 2  # pass 1 writes .toc/.aux; pass 2 resolves TOC & longtable widths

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
    parser = argparse.ArgumentParser(description="Build Vinbnb_Design_Document.tex / .pdf with XeLaTeX.")
    parser.add_argument("--tex-only", action="store_true", help="Generate Vinbnb_Design_Document.tex without compiling PDF.")
    parser.add_argument("--engine", default=None, choices=["xelatex", "tectonic", "lualatex"], help="LaTeX engine (auto-detects xelatex, tectonic, or lualatex).")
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
