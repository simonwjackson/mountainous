"""Run the native pending sweep SQL against the observed SQLite state transitions."""
import sqlite3
import sys
from pathlib import Path

with sqlite3.connect(':memory:') as db:
    db.executescript('''
        CREATE TABLE wanted_items(id,title_id,status);
        CREATE TABLE pending_releases(wanted_item_id,title_id,status,delay_until,last_decision_code);
        INSERT INTO wanted_items VALUES (1,'family','completed'),(2,'simon','wanted');
        INSERT INTO pending_releases VALUES
          (1,'family','needs_review','2026-12-03T05:26:46Z',NULL),
          (1,'family','waiting','2026-12-03T05:26:46Z',NULL),
          (1,'family','processing','2026-12-03T05:26:46Z',NULL),
          (1,'simon','needs_review','2026-12-03T05:26:46Z',NULL),
          (2,'simon','needs_review','2026-12-03T05:26:46Z',NULL),
          (1,'family','waiting','2026-12-03T07:26:46Z',NULL);
    ''')
    sql = Path(sys.argv[1]).read_text()
    if sql:
        for _ in range(2):
            db.execute(sql.replace('{}', '?'), ('2026-12-03T05:30:46Z',))
    actual = list(db.execute('SELECT status,last_decision_code FROM pending_releases ORDER BY rowid'))
    assert actual == [('expired', 'scope_completed')] * 2 + [
        ('processing', None), ('needs_review', None), ('needs_review', None), ('waiting', None)], actual
