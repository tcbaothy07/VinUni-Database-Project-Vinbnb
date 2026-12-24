# ERD and design document

| File | Content |
|---|---|
| `Vinbnb_Design_Document.pdf` | The document to submit |
| `design_document.md` | Its text |
| `png/`, `html/` | The 7 diagrams |
| `schema.json` | Tables, keys and checks read from a live MySQL 8.4 |

Rebuild after changing `sql/01_schema.sql` (load `01_schema.sql` and `03_objects.sql` into MySQL first):

```bash
pip install playwright pymupdf && playwright install chromium   # once; pandoc is also needed
MYSQL_CMD="docker exec -i <container> mysql -uroot -p<password>" python3 docs/erd/extract_schema.py
python3 docs/erd/build_diagrams.py --png
python3 docs/erd/build_report.py
```

`build_diagrams.py` stops if a table or column is missing, or if two connectors cross.
The test results and row counts quoted in `design_document.md` are typed by hand, so check them after a schema change.
