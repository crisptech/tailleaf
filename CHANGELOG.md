# Changelog

## 0.1.0 (2026-12-27)

- Sync between your own devices over Tailscale, without a server or an account. Pair two devices once
  with a code of 12 letters. From save to file on the other device it takes about 25 ms on one computer.
- Notes changed on both devices while apart are joined. In tests with 5,268 random edits and 3,020 broken
  connections, no word was lost.
- A change from another device shows up in the open note while you type, and the cursor stays in place.
- App for Android, with the same notes, editor and search, and formatting buttons above the keyboard.
- Links open with a tap, or with Ctrl+click on Windows. Only web and mail addresses are ever opened.
- Deleted notes are listed in the settings and can be put back at any time.
- Bold and italic can be switched on before typing.
- The line below the notes says whether the devices are in sync.
- Screen readers find tick boxes, headings and links in a note.
- Installer for Windows that needs no administrator.
- The settings show whether the drive with the notes is encrypted (Windows).
- The window opens where it was closed, and its frame follows the theme of the app.
- Notes app for Windows: note list, editor, search in all notes, settings, light and dark theme.
- Notes are plain Markdown files and save themselves. A crash while saving cannot damage a note.
- Changes made by other programs show up. If both sides changed a note, the changes are joined.
- Deleted notes go to a trash folder and can be brought back with Undo.
- Notes look finished while you write: headings, bold, lists, tick boxes, quotes and code are drawn
  without their Markdown symbols. The files stay plain Markdown.
- Tap or click a box to tick it. Enter continues lists, quotes and tasks.
- Ctrl+B and Ctrl+I for bold and italic. Ctrl+/ or the `<>` button shows the Markdown itself.
- Typing stays smooth in long notes: under 5 ms per key in a 100 KB note, against 308 ms with a
  standard Flutter text field (95th percentile, Windows).
- Starts in 0.31 s with 1,000 notes and uses 59 MB of memory. Obsidian: 0.63 s and 201 MB.
