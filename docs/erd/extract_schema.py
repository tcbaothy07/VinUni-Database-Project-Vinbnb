"""Read the live `vinbnb` schema from MySQL and write schema.json.

The diagrams and the data dictionary are generated from schema.json, so they
always match sql/01_schema.sql as MySQL actually created it.

Usage (after loading sql/01_schema.sql and sql/03_objects.sql):
    MYSQL_CMD="docker exec -i <container> mysql -uroot -p<password>" \
        python3 docs/erd/extract_schema.py
"""
import json
import os
import shlex
import subprocess
from pathlib import Path

CMD = shlex.split(os.environ.get("MYSQL_CMD", "mysql -uroot -p"))
OUT = Path(__file__).with_name("schema.json")

QUERIES = {
    "columns": """
        SELECT JSON_OBJECT('table', table_name, 'name', column_name, 'type', column_type,
          'nullable', is_nullable = 'YES', 'default', column_default, 'extra', extra,
          'generated', NULLIF(generation_expression, ''))
        FROM information_schema.columns c
        JOIN information_schema.tables t USING (table_schema, table_name)
        WHERE table_schema = 'vinbnb' AND t.table_type = 'BASE TABLE'
        ORDER BY table_name, ordinal_position""",
    "indexes": """
        SELECT JSON_OBJECT('table', table_name, 'name', index_name, 'unique', non_unique = 0,
          'column', column_name, 'expression', expression, 'seq', seq_in_index)
        FROM information_schema.statistics WHERE table_schema = 'vinbnb'
        ORDER BY table_name, index_name, seq_in_index""",
    "foreign_keys": """
        SELECT JSON_OBJECT('table', k.table_name, 'name', k.constraint_name,
          'column', k.column_name, 'ref_table', k.referenced_table_name,
          'ref_column', k.referenced_column_name, 'on_delete', r.delete_rule,
          'on_update', r.update_rule)
        FROM information_schema.key_column_usage k
        JOIN information_schema.referential_constraints r
          ON r.constraint_schema = k.constraint_schema AND r.constraint_name = k.constraint_name
        WHERE k.table_schema = 'vinbnb' AND k.referenced_table_name IS NOT NULL
        ORDER BY k.table_name, k.constraint_name, k.ordinal_position""",
    "checks": """
        SELECT JSON_OBJECT('table', t.table_name, 'name', c.constraint_name, 'clause', c.check_clause)
        FROM information_schema.check_constraints c
        JOIN information_schema.table_constraints t
          ON t.constraint_schema = c.constraint_schema AND t.constraint_name = c.constraint_name
        WHERE c.constraint_schema = 'vinbnb' ORDER BY t.table_name, c.constraint_name""",
    "views": """
        SELECT JSON_OBJECT('name', table_name) FROM information_schema.views
        WHERE table_schema = 'vinbnb' ORDER BY table_name""",
}


def rows(sql):
    out = subprocess.run(CMD + ["-N", "-B", "--raw", "--default-character-set=utf8mb4", "vinbnb"],
                         input=sql, capture_output=True, text=True)
    if out.returncode:
        raise SystemExit(out.stderr)
    return [json.loads(line) for line in out.stdout.splitlines() if line.strip()]


raw = {k: rows(q) for k, q in QUERIES.items()}
tables = {}
for c in raw["columns"]:
    t = tables.setdefault(c.pop("table"), {"columns": [], "indexes": {}, "foreign_keys": {}, "checks": []})
    c["nullable"] = bool(c["nullable"])
    t["columns"].append(c)
for i in raw["indexes"]:
    ix = tables[i["table"]]["indexes"].setdefault(i["name"], {"unique": bool(i["unique"]), "columns": []})
    ix["columns"].append(i["column"] or f"({i['expression']})")
for f in raw["foreign_keys"]:
    fk = tables[f["table"]]["foreign_keys"].setdefault(
        f["name"], {"columns": [], "ref_table": f["ref_table"], "ref_columns": [],
                    "on_delete": f["on_delete"], "on_update": f["on_update"]})
    fk["columns"].append(f["column"])
    fk["ref_columns"].append(f["ref_column"])
for c in raw["checks"]:
    tables[c["table"]]["checks"].append({"name": c["name"], "clause": c["clause"]})

OUT.write_text(json.dumps({"tables": tables, "views": [v["name"] for v in raw["views"]]}, indent=1) + "\n")
print(f"{OUT.name}: {len(tables)} tables, {sum(len(t['columns']) for t in tables.values())} columns, "
      f"{sum(len(t['foreign_keys']) for t in tables.values())} foreign keys, "
      f"{sum(len(t['checks']) for t in tables.values())} checks, {len(raw['views'])} views")
