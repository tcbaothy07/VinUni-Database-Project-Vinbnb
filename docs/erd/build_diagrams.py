"""Build the Vinbnb diagram set as HTML + PNG (diagram-design skill, default skin).

  01-er-overview        conceptual ERD, 10 entities, 12 relationships
  02-schema-catalog     physical schema: properties, amenities, room types, rooms
  03-schema-booking     physical schema: users, bookings, payments, reviews
  04-schema-inventory   physical schema: room_availability, booking_nights
  05-schema-events      physical schema: outbox, inbox, audit log, daily stats
  06-booking-state      booking status machine and its effect on inventory
  07-gantt              project plan, Activities 1-5

Columns, types and keys come from schema.json (see extract_schema.py). The build
stops if a table or column is missing from the set, if two connectors cross, or
if a connector runs through a table it does not belong to.

Run:  python3 docs/erd/build_diagrams.py            HTML only
      python3 docs/erd/build_diagrams.py --png      HTML + PNG (needs playwright)
"""
import json
import re
import sys
from pathlib import Path
from xml.sax.saxutils import escape as esc

HERE = Path(__file__).parent
SCHEMA = json.loads((HERE / "schema.json").read_text())["tables"]

PAPER, INK, MUTED, ACCENT = "#f5f5f5", "#2d3142", "#4f5d75", "#bf4520"
SANS, MONO = "'Geist', sans-serif", "'Geist Mono', monospace"


# --------------------------------------------------------------- primitives
def path_d(pts, r=8):
    """Orthogonal polyline with rounded elbows."""
    d = [f"M {pts[0][0]},{pts[0][1]}"]
    for (x0, y0), (x1, y1), (x2, y2) in zip(pts, pts[1:], pts[2:]):
        sx0, sy0 = (x1 > x0) - (x1 < x0), (y1 > y0) - (y1 < y0)
        sx1, sy1 = (x2 > x1) - (x2 < x1), (y2 > y1) - (y2 < y1)
        q = min(r, (abs(x1 - x0) + abs(y1 - y0)) / 2, (abs(x2 - x1) + abs(y2 - y1)) / 2)
        d.append(f"L {x1 - sx0 * q:g},{y1 - sy0 * q:g} Q {x1},{y1} {x1 + sx1 * q:g},{y1 + sy1 * q:g}")
    d.append(f"L {pts[-1][0]},{pts[-1][1]}")
    return " ".join(d)


def connector(pts, accent=False, dashed=False, arrow=True):
    col, sw = (ACCENT, "1.4") if accent else (MUTED, "1.1")
    m = f' marker-end="url(#arrow{"-accent" if accent else ""})"' if arrow else ""
    da = ' stroke-dasharray="5,4"' if dashed else ""
    return f'<path d="{path_d(pts)}" fill="none" stroke="{col}" stroke-width="{sw}"{da}{m}/>'


def text(x, y, s, size=10, fill=INK, font=MONO, anchor="start", weight=None, spacing=None, italic=False):
    a = f' text-anchor="{anchor}"' if anchor != "start" else ""
    w = f' font-weight="{weight}"' if weight else ""
    sp = f' letter-spacing="{spacing}"' if spacing else ""
    it = ' font-style="italic"' if italic else ""
    return f'<text x="{x:g}" y="{y:g}" fill="{fill}" font-size="{size}" font-family="{font}"{a}{w}{sp}{it}>{esc(s)}</text>'


def tag(cx, cy, s, accent=False, size=9):
    """Small label on an opaque mask, centred on (cx, cy)."""
    w = round(len(s) * size * 0.66 + 8)
    return (f'<rect x="{cx - w / 2:g}" y="{cy - 6:g}" width="{w}" height="12" rx="2" fill="{PAPER}"/>'
            + text(cx, cy + 3, s, size, ACCENT if accent else MUTED, anchor="middle", weight=500, spacing="0.04em"))


# --------------------------------------------------------- geometry checks
def segments(pts):
    return list(zip(pts, pts[1:]))


def cross(a, b):
    (ax0, ay0), (ax1, ay1) = a
    (bx0, by0), (bx1, by1) = b
    return (max(min(ax0, ax1), min(bx0, bx1)) <= min(max(ax0, ax1), max(bx0, bx1))
            and max(min(ay0, ay1), min(by0, by1)) <= min(max(ay0, ay1), max(by0, by1)))


def check_geometry(slug, routes, boxes):
    """routes: [(name, points)], boxes: {name: (x, y, w, h)}."""
    for i, (na, pa) in enumerate(routes):
        for nb, pb in routes[i + 1:]:
            if any(cross(s, t) for s in segments(pa) for t in segments(pb)):
                raise SystemExit(f"{slug}: connector {na} touches {nb}")
        for box, (x, y, w, h) in boxes.items():
            for (x0, y0), (x1, y1) in segments(pa):
                if (max(min(x0, x1), x + 1) < min(max(x0, x1), x + w - 1) + (x0 == x1)
                        and max(min(y0, y1), y + 1) < min(max(y0, y1), y + h - 1) + (y0 == y1)
                        and (x0 != x1 or x + 1 < x0 < x + w - 1) and (y0 != y1 or y + 1 < y0 < y + h - 1)):
                    raise SystemExit(f"{slug}: connector {na} runs through {box}")
    names = list(boxes)
    for i, a in enumerate(names):
        for b in names[i + 1:]:
            ax, ay, aw, ah = boxes[a]
            bx, by, bw, bh = boxes[b]
            if ax < bx + bw and bx < ax + aw and ay < by + bh and by < ay + ah:
                raise SystemExit(f"{slug}: {a} overlaps {b}")


# ------------------------------------------------------------ physical table
ROW, HEAD, TW = 24, 28, 300


def short_type(col):
    t = col["type"]
    if t.startswith("enum"):
        t = f"enum({len(re.findall(chr(39) + '[^' + chr(39) + ']*' + chr(39), t))} values)"
    if col["generated"]:
        t += " gen"
    return t + (" null" if col["nullable"] else "")


class Table:
    """A table drawn from schema.json. `only` makes a stub that shows some columns."""

    def __init__(self, name, x, y, only=None, home="", notes=(), focal=False):
        self.name, self.x, self.y, self.home, self.focal = name, x, y, home, focal
        self.meta = SCHEMA[name]
        cols = self.meta["columns"]
        self.cols = [c for c in cols if only is None or c["name"] in only]
        self.hidden = len(cols) - len(self.cols)
        self.notes = [self.note(n) for n in notes]

    def note(self, n):
        """An index name is looked up; anything else must start with a real CHECK name."""
        ix = self.meta["indexes"].get(n)
        if ix:
            s = f"{n} ({', '.join(ix['columns'])})"
            return s if len(s) <= 51 else n
        name = n.split(" ")[0].rstrip(":")
        known = set(self.meta["indexes"]) | {c["name"] for c in self.meta["checks"]}
        if name.startswith(("uq_", "idx_", "chk_")) and name not in known:
            raise SystemExit(f"{self.name}: unknown index or check {name}")
        if len(n) > 51:
            raise SystemExit(f"{self.name}: note too long: {n}")
        return n

    @property
    def h(self):
        n = len(self.cols) + (1 if self.hidden else 0)
        return HEAD + ROW * n + (24 + 16 * len(self.notes) if self.notes else 0)

    @property
    def box(self):
        return (self.x, self.y, TW, self.h)

    def cy(self, col):
        return self.y + HEAD + ROW * [c["name"] for c in self.cols].index(col) + ROW // 2

    def chips(self, col):
        out = []
        if col in self.meta["indexes"]["PRIMARY"]["columns"]:
            out.append("PK")
        if any(col in f["columns"] for f in self.meta["foreign_keys"].values()):
            out.append("FK")
        if any(i["unique"] and i["columns"] == [col] for n, i in self.meta["indexes"].items() if n != "PRIMARY"):
            out.append("UQ")
        return out

    def svg(self):
        x, y, w, h = self.x, self.y, TW, self.h
        tint = "rgba(191,69,32,0.10)" if self.focal else "rgba(45,49,66,0.06)"
        stub = bool(self.hidden)
        dash = ' stroke-dasharray="4,3"' if stub else ""
        o = [f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="6" fill="#ffffff" stroke="{MUTED if stub else INK}" stroke-width="1"{dash}/>',
             f'<path d="M {x},{y + HEAD} V {y + 6} Q {x},{y} {x + 6},{y} H {x + w - 6} Q {x + w},{y} {x + w},{y + 6} V {y + HEAD} Z" fill="{tint}"/>',
             f'<line x1="{x}" y1="{y + HEAD}" x2="{x + w}" y2="{y + HEAD}" stroke="rgba(45,49,66,0.22)" stroke-width="1"/>',
             text(x + 12, y + 19, self.name, 13, INK, SANS, weight=600),
             text(x + w - 12, y + 18, self.home if stub else "TABLE", 8, MUTED, anchor="end", spacing="0.08em")]
        for i, c in enumerate(self.cols):
            ry = y + HEAD + ROW * i
            if i % 2:
                o.append(f'<rect x="{x + 1}" y="{ry}" width="{w - 2}" height="{ROW}" fill="rgba(45,49,66,0.025)"/>')
            chips = self.chips(c["name"])
            o.append(text(x + 12, ry + 16, c["name"], 12, INK, SANS, weight=600 if "PK" in chips else None))
            cx = x + 136
            for chip in chips:
                o.append(f'<rect x="{cx}" y="{ry + 6}" width="20" height="12" rx="2" fill="none" stroke="rgba(45,49,66,0.40)" stroke-width="0.8"/>'
                         + text(cx + 10, ry + 15, chip, 8, INK, anchor="middle"))
                cx += 24
            o.append(text(x + w - 12, ry + 16, short_type(c), 9, MUTED, anchor="end"))
        if stub:
            ry = y + HEAD + ROW * len(self.cols)
            o.append(text(x + 12, ry + 16, f"+ {self.hidden} more columns", 9, MUTED))
        if self.notes:
            iy = y + h - 24 - 16 * len(self.notes)
            o.append(f'<line x1="{x}" y1="{iy}" x2="{x + w}" y2="{iy}" stroke="rgba(45,49,66,0.16)" stroke-width="0.8"/>')
            o.append(text(x + 12, iy + 14, "INDEXES AND RULES", 8, MUTED, spacing="0.14em"))
            for j, n in enumerate(self.notes):
                o.append(text(x + 12, iy + 30 + 16 * j, n, 9, MUTED))
        return "\n".join(o)


def fk(child, col, side, parent, pcol, pside, via, dy=0, lab=None, dashed=False):
    """Connector from a child column row to a parent column row. Label = ON DELETE rule."""
    f = next((f for f in child.meta["foreign_keys"].values()
              if col in f["columns"] and f["ref_table"] == parent.name), None)
    if f is None and not dashed:
        raise SystemExit(f"no foreign key {child.name}.{col} -> {parent.name}")
    x0 = child.x if side == "L" else child.x + TW
    x1 = parent.x if pside == "L" else parent.x + TW
    y0, y1 = child.cy(col), parent.cy(pcol) + dy
    rule = f["on_delete"] if f else "NO FK"
    return {"name": f"{child.name}.{col}", "pts": [(x0, y0), (via, y0), (via, y1), (x1, y1)],
            "accent": rule == "CASCADE", "dashed": dashed, "label": (lab[0], lab[1], rule)}


# ----------------------------------------------------------------- ER entity
EW, EH = 230, 132


class Entity:
    def __init__(self, name, x, y, rows, focal=False):
        self.name, self.x, self.y, self.rows, self.focal = name, x, y, rows, focal
        have = {c["name"] for c in SCHEMA[name]["columns"]}
        for n, _ in rows:
            for part in re.split(r",\s*", n.lstrip("#→ ")):
                if part not in have:
                    raise SystemExit(f"{name}: unknown attribute {part}")

    @property
    def box(self):
        return (self.x, self.y, EW, EH)

    def svg(self):
        x, y = self.x, self.y
        stroke, head = (ACCENT, "rgba(191,69,32,0.10)") if self.focal else (INK, "rgba(45,49,66,0.06)")
        o = [f'<rect x="{x}" y="{y}" width="{EW}" height="{EH}" rx="6" fill="#ffffff" stroke="{stroke}" stroke-width="{1.4 if self.focal else 1}"/>',
             f'<path d="M {x},{y + 36} V {y + 6} Q {x},{y} {x + 6},{y} H {x + EW - 6} Q {x + EW},{y} {x + EW},{y + 6} V {y + 36} Z" fill="{head}"/>',
             f'<line x1="{x}" y1="{y + 36}" x2="{x + EW}" y2="{y + 36}" stroke="rgba(45,49,66,0.22)" stroke-width="1"/>',
             text(x + 14, y + 24, self.name, 15, INK, SANS, weight=600)]
        for i, (n, t) in enumerate(self.rows):
            ty = y + 56 + 20 * i
            o.append(text(x + 14, ty, n, 11))
            o.append(text(x + EW - 14, ty, t, 10, MUTED, anchor="end"))
        return "\n".join(o)


# ---------------------------------------------------------------- documents
def legend(y, width, items):
    o = [f'<line x1="40" y1="{y}" x2="{width - 40}" y2="{y}" stroke="rgba(45,49,66,0.14)" stroke-width="0.8"/>']
    x = 40
    for kind, s in items:
        sy = y + 14
        if kind in ("focal", "table", "stub"):
            st, fl, da = {"focal": (ACCENT, "rgba(191,69,32,0.10)", ""), "table": (INK, "#ffffff", ""),
                          "stub": (MUTED, "#ffffff", ' stroke-dasharray="3,2"')}[kind]
            o.append(f'<rect x="{x}" y="{sy}" width="16" height="10" rx="2" fill="{fl}" stroke="{st}" stroke-width="1"{da}/>')
        elif kind in ("fk", "cascade", "logical", "line"):
            c, da, m = {"fk": (MUTED, "", "arrow"), "cascade": (ACCENT, "", "arrow-accent"),
                        "logical": (MUTED, ' stroke-dasharray="5,4"', "arrow"), "line": (MUTED, "", None)}[kind]
            me = f' marker-end="url(#{m})"' if m else ""
            o.append(f'<line x1="{x}" y1="{sy + 5}" x2="{x + 22}" y2="{sy + 5}" stroke="{c}" stroke-width="1.2"{da}{me}/>')
        tx = x if kind == "text" else x + 30
        o.append(text(tx, sy + 9, s, 10, MUTED, SANS))
        x = tx + round(len(s) * 5.2) + 28
    if x > width:
        raise SystemExit(f"legend too wide: {x} > {width}")
    return "\n".join(o)


def page(slug, title, desc, width, height, body):
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="UTF-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0">
  <title>{esc(title)}</title>
  <link href="https://fonts.googleapis.com/css2?family=Instrument+Serif:ital@0;1&amp;family=Geist:wght@400;500;600&amp;family=Geist+Mono:wght@400;500;600&amp;display=swap" rel="stylesheet">
  <style>
    * {{ box-sizing: border-box; margin: 0; padding: 0; }}
    body {{ font-family: 'Geist', system-ui, sans-serif; background: {PAPER}; color: {INK}; padding: 2.5rem 2rem; }}
    .frame {{ max-width: {width + 40}px; margin: 0 auto; }}
    .diagram-container {{ width: 100%; overflow-x: auto; }}
    h1 {{ font-family: 'Instrument Serif', serif; font-size: 1.75rem; font-weight: 400; margin-bottom: 1.25rem; }}
    svg {{ width: 100%; min-width: {width}px; display: block; }}
    @media print {{ .diagram-container {{ overflow-x: visible; }} svg {{ min-width: 0; }} }}
  </style>
</head>
<body>
  <div class="frame">
    <h1>{esc(title)}</h1>
    <div class="diagram-container">
      <svg viewBox="0 0 {width} {height}" xmlns="http://www.w3.org/2000/svg" role="img" aria-labelledby="{slug}-title {slug}-desc">
        <title id="{slug}-title">{esc(title)}</title>
        <desc id="{slug}-desc">{esc(desc)}</desc>
        <defs>
          <marker id="arrow" markerWidth="8" markerHeight="6" refX="7" refY="3" orient="auto"><polygon points="0 0, 8 3, 0 6" fill="{MUTED}"/></marker>
          <marker id="arrow-accent" markerWidth="8" markerHeight="6" refX="7" refY="3" orient="auto"><polygon points="0 0, 8 3, 0 6" fill="{ACCENT}"/></marker>
        </defs>
        <rect width="100%" height="100%" fill="{PAPER}"/>
{body}
      </svg>
    </div>
  </div>
</body>
</html>
"""


DRAWN = {}   # table -> columns drawn in its home diagram


def schema_page(slug, title, desc, width, height, tables, edges, items):
    check_geometry(slug, [(e["name"], e["pts"]) for e in edges], {t.name: t.box for t in tables})
    for t in tables:
        if not t.hidden:
            DRAWN[t.name] = len(t.cols)
        if t.y + t.h > height - 56 or t.x + TW > width:
            raise SystemExit(f"{slug}: {t.name} does not fit ({t.y + t.h} > {height - 56})")
    body = [connector(e["pts"], e["accent"], e["dashed"]) for e in edges]
    body += [t.svg() for t in tables]
    body += [tag(*e["label"], accent=e["accent"]) for e in edges]
    body.append(legend(height - 40, width, items))
    return page(slug, title, desc, width, height, "\n".join(body))


# ============================================================= 01 ER overview
def er_overview():
    slug, c1, c2, c3, c4, r1, r2, r3 = "er", 40, 390, 740, 1090, 24, 236, 448
    es = [
        Entity("amenities", c1, r1, [("# id", ""), ("code", "unique"), ("name", "unique")]),
        Entity("properties", c2, r1, [("# id", ""), ("→ host_id", "users"), ("name, city", ""), ("status", "")]),
        Entity("room_types", c3, r1, [("# id", ""), ("→ property_id", "properties"), ("name, capacity", ""), ("base_price", "")]),
        Entity("rooms", c4, r1, [("# id", ""), ("→ room_type_id", "room_types"), ("→ property_id", "room_types"), ("room_number", "")]),
        Entity("users", c1, r2, [("# id", ""), ("email", "unique"), ("role", ""), ("status", "")]),
        Entity("bookings", c3, r2, [("# id", ""), ("→ user_id", "users"), ("→ room_type_id", "room_types"), ("check_in, check_out, status", "")]),
        Entity("room_availability", c4, r2, [("# room_id, stay_date", "one row"), ("price", "per room"), ("status", "per night"), ("→ booking_id", "bookings")], focal=True),
        Entity("reviews", c2, r3, [("# id", ""), ("→ booking_id", "unique"), ("rating", "1 to 5"), ("comment", "")]),
        Entity("payments", c3, r3, [("# id", ""), ("→ booking_id", "bookings"), ("amount, status", ""), ("transaction_ref", "unique")]),
        Entity("booking_nights", c4, r3, [("# booking_id, stay_date", ""), ("→ booking_id", "bookings"), ("→ room_id", "rooms"), ("price", "snapshot")]),
    ]
    # name, points, [(x, y, text)] cardinalities, (x, y, verb)
    rel = [
        ("has amenity", [(270, 90), (390, 90)], [(292, 79, "0..N"), (368, 79, "0..N")], (330, 103, "has")),
        ("offers", [(620, 90), (740, 90)], [(635, 79, "1"), (718, 79, "0..N")], (680, 103, "offers")),
        ("groups", [(970, 90), (1090, 90)], [(985, 79, "1"), (1068, 79, "0..N")], (1030, 103, "groups")),
        ("hosts", [(270, 276), (450, 276), (450, 156)], [(285, 265, "1"), (472, 170, "0..N")], (360, 265, "hosts")),
        ("books", [(270, 324), (740, 324)], [(285, 313, "1"), (718, 313, "0..N")], (505, 337, "makes")),
        ("reserved as", [(855, 156), (855, 236)], [(867, 170, "1"), (877, 224, "0..N")], (826, 196, "sold as")),
        ("has nights", [(1205, 156), (1205, 236)], [(1217, 170, "1"), (1227, 224, "0..N")], (1172, 196, "opens")),
        ("holds", [(970, 302), (1090, 302)], [(992, 291, "0..1"), (1068, 291, "0..N")], (1030, 315, "holds")),
        ("reviewed by", [(800, 368), (800, 408), (505, 408), (505, 448)], [(788, 382, "1"), (527, 436, "0..1")], (652, 397, "reviewed in")),
        ("paid by", [(855, 368), (855, 448)], [(867, 382, "1"), (877, 436, "0..N")], (824, 420, "paid by")),
        ("priced as", [(910, 368), (910, 408), (1205, 408), (1205, 448)], [(922, 382, "1"), (1227, 436, "1..N")], (1050, 397, "priced by")),
        ("stayed in", [(1320, 90), (1360, 90), (1360, 514), (1320, 514)], [(1332, 79, "1"), (1341, 503, "0..N")], (1337, 408, "used")),
    ]
    check_geometry(slug, [(n, p) for n, p, _, _ in rel], {e.name: e.box for e in es})
    body = [connector(p, arrow=False) for _, p, _, _ in rel] + [e.svg() for e in es]
    for _, _, cards, (vx, vy, verb) in rel:
        body.append(text(vx, vy + 3, verb, 11, MUTED, SANS, anchor="middle", italic=True))
        body += [text(x, y + 4, t, 11, INK, anchor="middle", weight=600) for x, y, t in cards]
    body.append(text(c1, r3 + 14, "NOT DRAWN HERE", 9, MUTED, spacing="0.12em"))
    for i, s in enumerate(["property_amenities resolves the", "M:N between properties and amenities.",
                           "daily_property_stats, audit_logs,", "outbox_events and consumer_inbox are", "supporting tables (Figure 5)."]):
        body.append(text(c1, r3 + 36 + 18 * i, s, 11, MUTED, SANS))
    body.append(legend(612, 1400, [("focal", "Inventory core: prevents double booking"), ("table", "Entity"),
                                   ("line", "Relationship, min..max at each end"), ("text", "# primary key"), ("text", "→ foreign key")]))
    return page(slug, "Vinbnb entity-relationship diagram",
                "Ten core entities. Users host properties and make bookings; properties offer room types that group rooms; "
                "each room has one availability row per night; bookings hold availability rows and own nights, payments and one review.",
                1400, 652, "\n".join(body))


# ========================================================= 02-05 physical ERD
FKL = ("fk", "Foreign key, labelled with ON DELETE")
CAS = ("cascade", "ON DELETE CASCADE")
STB = ("stub", "Table detailed in another figure")
NUL = ("text", "Columns are NOT NULL unless marked null")


def catalog():
    am = Table("amenities", 56, 24, notes=["uq_amenities_code", "uq_amenities_name"])
    pa = Table("property_amenities", 56, 244, notes=["idx_property_amenities_amenity (amenity_id)"])
    us = Table("users", 56, 440, only=["id", "role"], home="FIGURE 3")
    pr = Table("properties", 496, 100, notes=["idx_properties_status_city", "idx_properties_host"])
    rt = Table("room_types", 936, 24, notes=["uq_room_types_id_property", "uq_room_types_property_name", "idx_room_types_price_cap",
                                             "chk_room_types_capacity: capacity > 0", "chk_room_types_base_price: base_price >= 0"], focal=True)
    ro = Table("rooms", 936, 396, notes=["uq_rooms_property_number", "idx_rooms_type_property", "FK (room_type_id, property_id) is composite"])
    ed = [fk(pa, "amenity_id", "L", am, "id", "L", 28, lab=(64, 224)),
          fk(pa, "property_id", "R", pr, "id", "L", 426, lab=(392, 273)),
          fk(pr, "host_id", "L", us, "id", "R", 460, lab=(408, 469)),
          fk(rt, "property_id", "L", pr, "id", "R", 866, lab=(902, 77)),
          fk(ro, "room_type_id", "R", rt, "id", "R", 1264, lab=(1228, 376))]
    return schema_page("catalog", "Physical schema: catalog",
                       "Tables amenities, property_amenities, properties, room_types and rooms with columns, types, keys and delete rules.",
                       1292, 712, [am, pa, us, pr, rt, ro], ed, [FKL, CAS, STB, NUL])


def booking():
    us = Table("users", 56, 24, notes=["uq_users_email (email), case-insensitive", "idx_users_role_status"])
    rt = Table("room_types", 56, 420, only=["id", "property_id"], home="FIGURE 2")
    bk = Table("bookings", 496, 24, notes=["uq_bookings_user_idempotency", "idx_bookings_user_created", "idx_bookings_status_hold", "idx_bookings_created_status",
                                           "idx_bookings_room_type_dates", "chk_bookings_dates: check_out > check_in",
                                           "chk_bookings_pending_hold: hold needs an expiry"])
    pay = Table("payments", 936, 24, notes=["uq_payments_one_settled: paid at most once", "idx_payments_booking_status",
                                            "idx_payments_paid_at", "chk_payments_paid_at: settled needs paid_at"])
    rv = Table("reviews", 936, 424, notes=["uq_reviews_booking: one review per booking", "chk_reviews_rating: 1 to 5"])
    ed = [fk(bk, "user_id", "L", us, "id", "R", 426, lab=(462, 101)),
          fk(bk, "room_type_id", "L", rt, "id", "R", 440, lab=(398, 449)),
          fk(pay, "booking_id", "L", bk, "id", "R", 896, dy=-8, lab=(846, 45)),
          fk(rv, "booking_id", "L", bk, "id", "R", 836, dy=8, lab=(888, 477))]
    return schema_page("booking", "Physical schema: accounts, bookings and payments",
                       "Tables users, bookings, payments and reviews with columns, types, keys and delete rules.",
                       1292, 712, [us, rt, bk, pay, rv], ed, [FKL, STB, NUL, ("text", "gen = generated column")])


def inventory():
    ro = Table("rooms", 56, 236, only=["id", "room_type_id"], home="FIGURE 2")
    ra = Table("room_availability", 496, 24, focal=True,
               notes=["idx_room_avail_date_status", "idx_room_avail_booking", "chk_room_avail_booking_status:",
                      "  HELD, BOOKED need a booking", "  OPEN, CLOSED have none"])
    bn = Table("booking_nights", 496, 364, notes=["idx_booking_nights_room_date (room_id, stay_date)", "idx_booking_nights_stay_date (stay_date, room_id)",
                                                  "chk_booking_nights_price: price >= 0"])
    bk = Table("bookings", 936, 236, only=["id", "status"], home="FIGURE 3")
    ed = [fk(ra, "room_id", "L", ro, "id", "R", 426, dy=-8, lab=(462, 53)),
          fk(bn, "room_id", "L", ro, "id", "R", 426, dy=8, lab=(462, 417)),
          fk(ra, "booking_id", "R", bk, "id", "L", 866, dy=-8, lab=(832, 149)),
          fk(bn, "booking_id", "R", bk, "id", "L", 866, dy=8, lab=(832, 393))]
    return schema_page("inventory", "Physical schema: room-night inventory",
                       "Tables room_availability and booking_nights, both between rooms and bookings.",
                       1292, 624, [ro, ra, bn, bk], ed, [FKL, CAS, STB, NUL])


def events():
    ob = Table("outbox_events", 64, 24, notes=["uq_outbox_aggregate_version", "idx_outbox_created_at", "chk_outbox_version: aggregate_version > 0"])
    ci = Table("consumer_inbox", 64, 344, notes=["idx_consumer_inbox_processed", "PK blocks processing an event twice"])
    al = Table("audit_logs", 424, 24, notes=["idx_audit_table_record", "idx_audit_changed_by (changed_by, changed_at)",
                                             "PARTITION BY RANGE COLUMNS (changed_at)", "19 partitions: 18 months + p_future",
                                             "No FK: not allowed on partitioned tables"])
    st = Table("daily_property_stats", 784, 24, notes=["idx_daily_stats_date", "chk_dps_revenue: revenue >= 0", "chk_dps_occupancy: 0 to 100"], focal=True)
    pr = Table("properties", 784, 388, only=["id"], home="FIGURE 2")
    ed = [fk(ci, "event_id", "L", ob, "event_id", "L", 32, lab=(58, 318), dashed=True),
          fk(st, "property_id", "R", pr, "id", "R", 1116, lab=(1082, 352))]
    return schema_page("events", "Physical schema: events, audit and reporting",
                       "Tables outbox_events, consumer_inbox, audit_logs and daily_property_stats. Only daily_property_stats has a foreign key.",
                       1148, 580, [ob, ci, al, st, pr], ed,
                       [CAS, ("logical", "Logical reference, no foreign key"), STB, NUL])


# ========================================================== 06 state machine
def state():
    W, H, sw, sh = 1080, 420, 220, 72
    st = {"PENDING_PAYMENT": (110, 60, "nights HELD"), "CONFIRMED": (450, 60, "nights BOOKED"), "COMPLETED": (790, 60, "nights stay BOOKED"),
          "EXPIRED": (110, 260, "nights back to OPEN"), "CANCELLED": (450, 260, "nights back to OPEN")}
    routes = [("start", [(54, 96), (110, 96)]), ("pay", [(330, 96), (450, 96)]), ("done", [(670, 96), (790, 96)]),
              ("expire", [(180, 132), (180, 260)]), ("cancel1", [(280, 132), (280, 196), (500, 196), (500, 260)]),
              ("cancel2", [(600, 132), (600, 260)])]
    check_geometry("state", routes, {n: (x, y, sw, sh) for n, (x, y, _) in st.items()})
    b = [connector(p) for _, p in routes]
    b.append(f'<circle cx="48" cy="96" r="6" fill="{INK}"/>')
    for n, (x, y, sub) in st.items():
        f = n == "CONFIRMED"
        b.append(f'<rect x="{x}" y="{y}" width="{sw}" height="{sh}" rx="8" fill="{"rgba(191,69,32,0.08)" if f else "#ffffff"}" stroke="{ACCENT if f else INK}" stroke-width="{1.4 if f else 1}"/>')
        b.append(text(x + sw / 2, y + 32, n, 14, INK, SANS, anchor="middle", weight=600))
        b.append(text(x + sw / 2, y + 52, sub, 11, MUTED, anchor="middle"))
    for x, y, s, an in [(390, 84, "payment ok", "middle"), (730, 84, "after check_out", "middle"), (170, 200, "hold passes", "end"), (170, 216, "15 minutes", "end"),
                        (390, 186, "guest cancels", "middle"), (612, 192, "cancel before", "start"), (612, 208, "check-in day, refund", "start"), (76, 84, "book", "middle")]:
        b.append(text(x, y, s, 11, MUTED, anchor=an))
    b.append(text(790, 280, "Terminal states cannot change.", 12, INK, SANS, weight=600))
    b.append(text(790, 300, "trg_bookings_before_update rejects", 11, MUTED, SANS))
    b.append(text(790, 316, "every transition not drawn here.", 11, MUTED, SANS))
    b.append(legend(H - 40, W, [("fk", "Allowed transition"), ("table", "Booking status, with the effect on room_availability"), ("focal", "Paid stay")]))
    return page("state", "Booking status machine",
                "PENDING_PAYMENT becomes CONFIRMED, EXPIRED or CANCELLED. CONFIRMED becomes COMPLETED or CANCELLED. The other three are terminal.",
                W, H, "\n".join(b))


# =================================================================== 07 Gantt
GANTT = [  # activity, task, owner, first day, last day (December 2026)
    ("Activity 1  Conceptual and logical design", [("Topic, requirements, README", "All", 11, 13), ("ERD, 3NF, data dictionary, design document", "Tue Anh", 14, 25)]),
    ("Activity 2  Physical implementation", [("DDL, procedures, triggers, views, events", "Phuc", 19, 22), ("Seed data, accounts and grants", "Bao Thy", 21, 23),
                                             ("Backend API, Redis, Debezium, Kafka", "Tue Anh", 24, 24), ("Web UI and dashboard", "Quynh Trang", 25, 26)]),
    ("Activity 3  Verification and validation", [("Constraint, procedure and grant tests", "Phuc, Bao Thy, Tue Anh", 21, 26), ("End-to-end and concurrency tests", "Quynh Trang, Tue Anh", 25, 27)]),
    ("Activity 4  Performance testing", [("Large seed, EXPLAIN before and after", "Bao Thy", 25, 26)]),
    ("Activity 5  Final presentation", [("Report, slides, demo rehearsal", "All", 26, 28)]),
]
MILESTONES = [(13, "Topic"), (18, "Peer review"), (25, "Design document"), (27, "Final submission"), (28, "Presentation")]


def gantt():
    X0, D, W = 400, 40, 1160   # first day column, px per day, width
    def px(day):
        return X0 + (day - 11) * D
    b, y = [], 64
    for d in range(11, 29):
        b.append(text(px(d) + D / 2, 50, str(d), 10, MUTED, anchor="middle"))
    b.append(text(X0, 30, "DECEMBER 2026", 9, MUTED, spacing="0.14em"))
    rows = []
    for act, tasks in GANTT:
        h = 28 + 32 * len(tasks)
        b.append(f'<rect x="24" y="{y}" width="{W - 48}" height="{h}" rx="6" fill="rgba(45,49,66,0.03)" stroke="rgba(45,49,66,0.12)" stroke-width="0.8"/>')
        b.append(text(36, y + 19, act, 12, INK, SANS, weight=600))
        for i, t in enumerate(tasks):
            rows.append((y + 28 + 32 * i, *t))
        y += h + 8
    for d, _ in MILESTONES:
        c = ACCENT if d == 25 else MUTED
        b.append(f'<line x1="{px(d) + D}" y1="58" x2="{px(d) + D}" y2="{y + 4}" stroke="{c}" stroke-width="{1.4 if d == 25 else 0.9}" stroke-dasharray="4,4"/>')
    for ry, name, who, a, z in rows:
        f = name.startswith("ERD")
        b.append(text(48, ry + 13, name, 11, INK, SANS))
        b.append(text(48, ry + 25, who, 9, MUTED))
        b.append(f'<rect x="{px(a) + 2}" y="{ry + 4}" width="{(z - a + 1) * D - 4}" height="20" rx="4" fill="{"#f0d9d1" if f else "#d5d8de"}" stroke="{ACCENT if f else MUTED}" stroke-width="1"/>')
    # milestone names, staggered so neighbours do not collide
    for (d, s), dy in zip(MILESTONES, [20, 20, 20, 36, 20]):
        b.append(text(px(d) + D - (0 if d == 28 else 4), y + dy, s, 10, ACCENT if d == 25 else MUTED, SANS, anchor="end", weight=600 if d == 25 else None))
    H = y + 92
    b.append(legend(H - 40, W, [("focal", "This deliverable"), ("table", "Task, with its owner under the name"), ("text", "Dashed line = end of a milestone day")]))
    return page("gantt", "Project plan, December 11 to 28", "Gantt chart of Activities 1 to 5 with owners and five milestones.", W, H, "\n".join(b))


# ====================================================================== main
PAGES = {"01-er-overview": er_overview, "02-schema-catalog": catalog, "03-schema-booking": booking,
         "04-schema-inventory": inventory, "05-schema-events": events, "06-booking-state": state, "07-gantt": gantt}


def main():
    (HERE / "html").mkdir(exist_ok=True)
    for slug, fn in PAGES.items():
        (HERE / "html" / f"{slug}.html").write_text(fn())
    missing = {t for t in SCHEMA if DRAWN.get(t) != len(SCHEMA[t]["columns"])}
    if missing:
        raise SystemExit(f"tables not fully drawn: {sorted(missing)}")
    print(f"{len(PAGES)} diagrams; all {len(DRAWN)} tables and {sum(DRAWN.values())} columns drawn; no crossing connectors")
    if "--png" in sys.argv:
        from playwright.sync_api import sync_playwright
        (HERE / "png").mkdir(exist_ok=True)
        with sync_playwright() as p:
            br = p.chromium.launch()
            pg = br.new_page(viewport={"width": 1500, "height": 1000}, device_scale_factor=2)
            for slug in PAGES:
                pg.goto((HERE / "html" / f"{slug}.html").resolve().as_uri(), wait_until="networkidle")
                pg.evaluate("document.fonts.ready")
                pg.locator("svg").first.screenshot(path=HERE / "png" / f"{slug}.png")
            br.close()
        print("PNG written")


if __name__ == "__main__":
    main()
