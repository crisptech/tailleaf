"""Makes a scratch Joplin profile open "First note" at start. Usage: select_joplin_note.py <database>"""
import json
import sqlite3
import sys

db = sqlite3.connect(sys.argv[1])
note, folder = db.execute("SELECT id, parent_id FROM notes WHERE title = 'First note'").fetchone()
values = {
    "activeFolderId": folder,
    "notesParent": json.dumps({"type": "Folder", "selectedItemId": folder}),
    "lastSelectedNoteIds": json.dumps({folder: [note]}),
}
with db:
    for item in values.items():
        db.execute("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?)", item)
print(db.execute("SELECT count(*) FROM notes").fetchone()[0], "notes, start note set")
db.close()