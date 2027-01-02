# Measurements

Raw results are in `bench/results`, the scripts in `bench`.

## Start, memory and size against other apps, 2026-12-26

Windows 11, Intel i5-12600K, NVIDIA RTX 4060, 32 GB. The same 1,000 generated notes in each app, and
each app opens the same note at start. 10 rounds, one app after the other in a random order, medians.
The files were already in memory from an earlier start.

| | Tailleaf | Obsidian 1.15.1 | Joplin 3.7.27 | Notion 7.48.0 |
|---|---|---|---|---|
| Note on screen after start | **0.34 s** | 0.63 s | 5.4 s | not measured |
| Slowest and fastest start | 0.33 to 0.37 s | 0.61 to 0.67 s | 5.0 to 5.8 s | not measured |
| Processor time, start and a few seconds after | **0.5 s** | 2.1 s | 7.4 s | not measured |
| Memory | **54 MB** | 201 MB | 652 MB | 596 MB, sign-in page only |
| Size on disk | **29 MB** | 384 MB | 694 MB | 337 MB |

- Tailleaf and Obsidian were measured again after the editor began to hide Markdown. Before that,
  Tailleaf took 0.33 s and 52 MB. Joplin and Notion are from the earlier session of the same day.
- "On screen" is when the picture of the window first looks as it does at the end.
- Memory is private working set of all processes, 4 to 9 seconds after start.
- Each app was watched for a fixed time: Tailleaf 4 s, Obsidian 5 s, Joplin 7 s, Notion 9 s. A longer
  time adds a little processor time.
- Joplin: 8 of 10 rounds count. One did not start, one was still changing at the end.
- Notion needs an account, so only its sign-in page could be measured, 3 times.
- Tailleaf ran in a window placed outside the screen, the others on a hidden desktop, where a Flutter
  window cannot be photographed. A repeat on the visible screen is still to be done.

Tailleaf with sync built in was measured again on 2026-12-27, the same way but alone, 10 rounds: note on
screen after 0.31 s (0.30 to 0.33), processor time 0.56 s, memory 59 MB, size 29 MB. Before sync, on the day
before: 0.34 s, 0.53 s, 54 MB, 29 MB. No device was paired.

The finished 0.1.0 was measured in turns with Obsidian on the same day, 5 rounds each: Tailleaf 0.30 s
(0.30 to 0.34) and 59 MB, Obsidian 0.58 s (0.55 to 0.59) and 200 MB. Typing in a 100 KB note took 1.8 to
2.8 ms per key (95th percentile, 2 runs), scrolling 1.1 to 1.7 ms.

The finished 0.2.0 in turns with Obsidian, again 5 rounds each: Tailleaf 0.33 s (0.33 to 0.39), 60 MB and
29.5 MB on the disk, Obsidian 0.60 s (0.60 to 0.70), 199 MB and 384 MB. Both were slower than earlier that day.
In turns with 0.1.0, 12 rounds each, both versions of Tailleaf start in 0.326 s. The new one uses 1 MB more memory
and 0.1 MB more disk.

## Sync, 2026-12-27

| Measurement | Result |
|---|---|
| Save on one device to finished file on the other, two apps on one PC | 25 ms median, 37 ms slowest of 30 |
| 1,000 notes to a new device, two apps on one PC | 4.5 s |
| 1,002 notes to the phone app in an Android 15 emulator, connecting included | 6.4 s |
| Random merges of two texts, words lost | 0 in 100,000 |
| 2 or 3 devices, 5,268 random edits, 3,020 broken connections or restarts, words lost | 0 |

- The delay varies between runs, from 16 to 31 ms median. The app itself waits 0.4 s after a key before it
  saves.
- In the test with broken connections, devices create, change, rename and delete notes with the same few
  names while messages arrive in random order. At the end all devices must have the same files. Run it with
  `flutter test test/sync`, and more of it with `--dart-define=ROUNDS=100 --dart-define=SEED=1`.

0.2.0 against 0.1.0, the same day, before the updater was added:

| Measurement | 0.1.0 | 0.2.0 |
|---|---|---|
| 1,000 notes to the emulator while Android restarts the screen 3 times: double entries in the sync book, 2 runs and 3 runs | 6 and 4 | **0, 0 and 0** |
| 150 syncs broken off twice at random moments: notes in the trash that nobody deleted | 2 | **0** |
| 1,000 notes to a slow device (30 ms per file): first notes on the screen after | 6.9 s | **1.3 s** |
| The same: longest time without news on the screen | 15 s | **about 1 s** |
| 1,000 notes to the emulator, median of 3 runs in turns | **2.8 s** | 3.4 s |

- Showing the notes while they arrive costs time, so 0.2.0 is slower in the last row
  (2.8 to 3.0 s against 3.3 to 3.5 s).
- The trash was compared with only the order of the list put back to 0.1.0. It stops at its first failure.

## Updates, 2026-12-27

| Measurement | Result |
|---|---|
| Windows: from the click on Update to the new version on the screen | 1.5 to 1.8 s, 6 runs |
| Android 15 emulator: updates in a row on the same notes | 2, with 1,000 notes and the pairing kept |
| 19 MB from one app to another on one PC, while a new note goes the same way | 3.9 s, and the note arrives after 22 ms |
| Changed offers and files that were accepted, among them one for each byte of the signature | 0 |

Trial versions with their own key, on generated notes. The emulator's times say little about a phone.

Not measured yet: two real devices over a real Tailscale network, and sync of the other apps.

## Updates from a release server, 2026-12-28

Trial versions with their own key, on Windows, from a server on the same PC. One run each.

| Case | Result |
|---|---|
| Window closed, icon next to the clock | installed after 30 s, 0.9 s without the app, back with its window hidden |
| Quit | installed, the app stays closed |
| Installer cannot replace a file of the app | the old version comes back after 30 s, and does not try that version again by itself |
| Started hidden, but Windows shows no icons | the window appears |
| Typing and quitting at once, words kept | 0 of 6 in 0.4.0, 6 of 6 now |

## Connections, 2026-12-27

Windows, all apps open at the same time for 10 minutes with a note, each with a scratch profile. Tailleaf
was paired and synced over the real Tailscale address the whole time, 58 changes in each direction.

| App | TCP connections outside the Tailscale network | Hosts its browser engine asked for |
|---|---|---|
| Tailleaf 0.1.0 | **0**, see below | has no browser engine |
| Joplin 3.7.27 | **0** | none |
| Obsidian 1.15.1 | 1 | 3 |
| Notion 7.48.0, sign-in page only | 7 | 7 |

- The hosts of Obsidian: `releases.obsidian.md`, `raw.githubusercontent.com`, `a.nel.cloudflare.com`.
- Since 0.5.0 Tailleaf asks `github.com` for new versions at the start and once an hour, unless **Update by
  itself** is switched off. This was measured before that.
- Joplin had its search for updates switched off and no sync set up, so its 0 is the best case.
- The list of connections was read about 26 times per second, with one gap of 1.0 s. A connection that
  opens and closes in between is missed. For the others the log of their browser engine fills that in.
- Only which connections there were, not what was in them. UDP was not logged.
- Again: `powershell -File bench/connections.ps1`.

## 10,000 notes in Tailleaf, 2026-12-26

Without a window, so the time to show the result comes on top.

| Action | Median | 95th percentile | Runs |
|---|---|---|---|
| Search, after each letter typed | 52 ms | 71 ms | 295 |
| Save a note | 7.9 ms | 9.6 ms | 100 |
| Open a note | 0.2 ms | 0.3 ms | 100 |
| List all notes | 26 ms | 29 ms | 20 |
| Look for files changed by other programs | 849 ms | 919 ms | 10 |
| Read all notes the first time | 5.5 s | | 1 |

The last two run in the background.

## Encrypted notes, 2026-12-28

Safety, with 99 generated notes:

| Measurement | Result |
|---|---|
| 48 folders being encrypted or made readable, app killed 85 times at random moments: notes lost or changed | 0 |
| The same: files with readable text left in an encrypted folder | 0 |
| 3,284 search phrases (lines, names, passphrase, recovery key) found in any file after encrypting | 0. In the readable folder: in every file |
| 179 encrypted files that were changed, cut short or swapped: opened without a complaint | 0 |

Speed on the same PC, median, without a window:

| Action | 1,000 notes | 1,000 encrypted | 10,000 notes | 10,000 encrypted |
|---|---|---|---|---|
| Unlock, until the list is there | | 0.40 s | | 0.90 s |
| Search, after each letter typed | 14.6 ms | 16.5 ms | 33.5 ms | 38.7 ms |
| Save a note | 5.9 ms | 6.8 ms | 5.9 ms | 6.4 ms |
| Open a note | 0.10 ms | 0.17 ms | 0.08 ms | 0.14 ms |
| List all notes | 1.2 ms | 1.1 ms | 15 ms | 53 ms |
| Encrypt all notes, once | | 6.8 s | | 59 s |

- Unlocking takes long on purpose: 256 MB of memory for each try (128 MB on a phone) make guessing slow.
- Notes that are not encrypted start as before: 0.31 s against 0.33 s with 0.3.0, 59 MB against 60 MB, 7 runs
  each in turns. The app is 1.4 MB larger.
- Not measured: unlocking on a real phone.
- Again: `bench/encrypt_folder.dart` and `bench/vault_speed.dart` with a passphrase.

## Pictures, 2026-12-31

Windows, 0.8.0, made-up photos. Adding goes from the file on the disk until it is drawn in the note.

| What is added | Stored as | Visible after |
|---|---|---|
| Screenshot, 1080 x 1400 | 75 KB PNG | 49 ms |
| Photo, 12 megapixels, 2 MB | 0.6 MB JPEG | 92 to 112 ms |
| Photo, 24 megapixels | 1.1 MB JPEG | 172 ms |
| Photo saved as PNG, 6 megapixels | 1.1 MB JPEG | 511 ms |
| Empty file, text named .png | refused | |

Typing in a 100 KB note, 95th percentile of a frame in ms, over three places in the note and two runs in turns:

| | Typing | Slowest frame | Scrolling |
|---|---|---|---|
| 0.7.0 | 4.1 to 5.3 | 6.9 | 1.3 to 1.5 |
| 0.8.0, no pictures | 4.2 to 5.1 | 7.0 | 1.1 to 1.5 |
| 0.8.0, 20 pictures | 3.9 to 4.9 | 20 | 0.9 to 1.4 |
| 0.8.0, 50 pictures | 4.5 to 5.9 | 22 | 1.2 to 1.4 |

- The slowest frames come once, when the first pictures appear.
- Only pictures near the screen are kept ready to draw, 64 MB at most unless those in view need more. In the note with
  50 pictures it was 17 MB.
- Start, 23 pairs in turns with 0.7.0 and 1,000 notes: 2 ms later in the median of the pairs. Memory 53 MB and
  processor time are the same, the size on the disk is 31.4 MB against 31.3 MB.
- The index changed once more after that. The finished build starts in 0.30 s (12 runs). It was not compared again:
  in a shared folder 0.7.0 now reads all notes again at each start.
- Android emulator, app closed: 20 of 20 notes with a new picture of 0.5 MB arrived, each run over within 1.2 s. The
  pictures were then deleted on the computer and came back from the phone identical.
- Not measured: a real phone and a real network, and Ctrl+V with a real clipboard.
- Again: `bench/picture_speed.dart`, and `bench/editor_frames.dart` with `TAILLEAF_BENCH_PICTURES=20`.

## Tables, 2027-01-01

Windows, a made-up 100 KB note full of tables, the first one 200 rows by 5 columns. 0.8.0 showed them as plain text.
Medians of 5 rounds in turns, in ms. Typing is the 95th percentile of a frame.

| | Opening | Typing, start | Middle | End | Scrolling | Memory |
|---|---|---|---|---|---|---|
| 0.8.0, tables as text | 118 | 3.9 | 4.2 | 4.0 | 0.9 | 146 MB |
| 0.9.0, tables drawn | **45** | 5.6 | 4.2 | 4.4 | 1.6 | **132 MB** |
| 0.8.0, normal text | 139 | 5.7 | 5.2 | 5.8 | 1.5 | 160 MB |
| 0.9.0, normal text | 135 | 5.7 | 5.8 | 5.6 | 1.3 | 162 MB |

- The aim was 5 ms at all three places. At the start, inside the largest table, it was missed: each key there looks at all
  1,000 cells. Typing in a table still takes no longer than in normal text.
- After these runs, rows that stay where they are were left out of that work. In 3 more rounds in turns this saved 0.2 ms
  per key at each place.
- Other programs were running, so all numbers are higher than in the sections below.
- 20,000 random edits lost no letter and broke no table, and after 1,500 edits every cursor position is where a newly
  opened note has it.
- Start with 1,000 notes, 20 pairs in turns with 0.8.0: 3 ms later in the median of the pairs, the same processor time and
  memory (53 MB), 31.7 MB on the disk against 31.4 MB.
- Again: `bench/editor_frames.dart` with `TAILLEAF_BENCH_TABLES=yes`.

## Stay connected, 2027-01-01

The phone app in an Android 16 emulator, with the app closed, the screen off and Android's deep sleep (Doze) forced. The computer's side ran on
the same PC, so the delay of a real network comes on top.

| Measurement | Result |
|---|---|
| Note from the computer until the phone confirmed it, 30 notes | 37 ms median, 55 ms 95th percentile, 68 ms longest |
| Note typed on the phone and the app left at once, 30 times, until it was a file on the computer | 200 ms median, 1.0 s 95th percentile, 1.9 s longest |
| 30 minutes without changes: processor time of the app | 0.26 s, so 0.5 s an hour |
| The same: messages | 6 questions of the computer and 6 answers, 37 bytes each |
| The same: processor held awake by the app | 0 s |
| The same: memory (PSS) | 81 MB |
| Computer off for 10 minutes: processor time of the app | below 10 ms |
| Computer back after that, with the app left while it was off | connected 0.2 s after its sync started |
| App killed by Android, allowed to run in the background | connected again within 12 s, one engine |
| Network off for 15 s | connected 7 s after it was switched on |

- An open app sends a sign of life every 12 seconds, as before. That is 300 an hour against 12.
- 24 random runs with a phone that is opened, left, killed and cut off in any order, and a computer that restarts: 872 words, 0 lost,
  with 66 kills, 62 restarts and 83 frozen connections. Run them with `flutter test --dart-define=ROUNDS=14 --dart-define=SEED=50
  test/sync/rest_random_test.dart`.
- 0.10.0 and this version, each once as the computer and once as the phone: 240 of 240 words on both, and the notes are the same.
- With the switch off, the phone app starts in 750 ms like 0.10.0 (749 ms, 16 starts each in turns). Both say something every
  12 seconds while open, end the connection when left, and are silent after that.
- Windows, 1,000 notes, 24 starts in turns with 0.10.0: 318 ms against 327 ms, the same processor time (453 ms) and memory (63 MB).
- In the test with the app left at once, 1 of 30 words never got from the keyboard to the app. Keys of a real or simulated
  keyboard can get lost in the first second after coming back. Flutter's own text field does the same (4 of 30), Android's
  does not. The keyboard on the screen is not there yet at that moment.
- Not measured: a real phone, its battery, and a real network.

## Without Tailscale, 2027-01-02

Two complete apps without screens on one computer, over its loopback, so the delay of a real network comes on top. Six rounds for each
connection, in turns (`bench/home_network.dart`, raw numbers in `bench/results/2027-01-02-home-network-windows.jsonl`). The new connection
encrypts by itself, over Tailscale that is the work of Tailscale.

| Median of 6 rounds | New connection | As over Tailscale |
|---|---|---|
| First sync of 1,000 notes | 6.2 s | 6.6 s |
| Edit until it is a file on the other device, median of 30 | 13 ms | 13 ms |
| The same, 95th percentile | 26 ms | 23 ms |

- The times of the first sync went from 5.4 to 12.8 s, because other programs were running. So the difference means "about the same".
- Android 16 emulator without Tailscale: 30 notes until the phone confirmed each, 24 ms median, 94 ms 95th percentile, 235 ms longest.
  App closed and phone in deep sleep, 20 notes: 20 ms median, 36 ms longest.
- The same phone at rest for 30 minutes, connected without Tailscale: 0.03 s of processor time (0.26 s in 0.11.0), awake for it 0 s, memory (PSS)
  80 MB. A note after that arrived in 38 ms (median of 5).
- Wi-Fi off and on again: connected 4.4 s after the phone had an address.
- Listening in on the connection while pairing and syncing: no word of a note, no name, no key and no code in what was sent. Of ten ways
  to change, repeat, hold back or cut messages, none got through, and both devices ended up the same. The same with six random orders,
  60 attacks: the devices were connected again at most 13 s after the last one.
- 36 random runs over both networks, with devices that get new addresses, leave the house, sleep, restart and are killed: 1,282 words,
  0 lost (`test/sync/local_random_test.dart`).
- 0.11.0 and this version, each as the computer and as the phone, over the connection of Tailscale: 774 words, 0 lost. After updating both, still paired,
  0 lost.
- Neither of the new things used, 1,000 notes, 10 starts in turns with 0.11.0: note on screen after 400 ms against 399.5 ms, memory 134 MB in
  both (private bytes), no open port in either. The PC was busier than in the older tables.
- Not measured: a real Wi-Fi and a real phone.

## Shared notes, 2027-01-02

| Measurement | Result |
|---|---|
| Page of a note with 100 KB, 360 requests | 10 ms median of the medians, 239 ms longest |
| A change until an open page shows it, 30 changes | 30 of 30, 1.7 s median, 2.8 s longest |
| 200 senseless connections at once | no save of a note took 1 s |

- 20,000 made-up notes full of HTML and script: none of it got into a page as more than text.
- Other notes, notes of other people, deleted ones, strange paths and used codes: all refused.
- Looked at in a browser at the size of a phone and of a desktop, light, dark and with text at 200%. Not tried: a real iPhone.

## Links and tags, 2027-01-01

Windows, release build, 10,000 made-up notes with three links and two tags each, and one note that all others link to. In ms,
the worse of two runs. A game was running on the same PC (about 40% busy), so a quiet PC should be faster.

| | Median | 95th percentile |
|---|---|---|
| List of notes while typing a link, per key | 0.06 | 1.5 |
| List of tags while typing one, per key | 0.01 | 0.01 |
| The same, once after a note changed | 6.8 | 9.0 |
| Linked from | 0.21 | 0.45 |
| Linked from, for the note with 9,999 links to it | 53 | 66 |
| All notes with a tag | 0.63 | 4.6 |
| A tag and a common word | 37 | 44 |
| The same word alone, as in 0.9.0 | 67 | 85 |
| Changing the index of 0.9.0, once | 1,222 | 1,226 |

Typing in a 100 KB note, medians of 8 rounds in turns, 95th percentile of a frame in ms:

| | Opening | Start | Middle | End | Scrolling |
|---|---|---|---|---|---|
| 0.9.0 | 162 | 3.0 | 2.8 | 3.0 | 1.9 |
| 0.10.0 | 160 | 3.1 | 3.0 | 3.0 | 1.9 |
| 0.10.0, 15 of 100 longer words are links or tags | 204 | 3.5 | 3.3 | 3.3 | 2.2 |

- Start with 1,000 notes, 20 pairs in turns with 0.9.0: 3 ms earlier in the median of the pairs, 78 ms less processor time,
  0.4 MB more memory (63 MB), 31.9 MB on the disk against 31.7 MB.
- 20,000 random edits in tables with links and tags lost no letter.
- Sync with links and tags in the notes: 80 random runs with two and three devices, 2,491 edits, 1,454 cut connections,
  0 words lost.
- 0.9.0 and this version edited the same lines with links at the same time, each once as the computer and once as the
  phone: 240 of 240 words on both, and the notes are the same.
- After links and tags were used in a private folder, no file of the app had any of them in it.
- Not measured: a real phone and its keyboard. In the Android emulator it was only looked at.
- Again: `bench/link_speed.dart`, and `bench/editor_frames.dart` with `TAILLEAF_BENCH_LINKS=yes`.

## Private folder, 2027-01-01

- Sync of the sealed notes: 1,002 random runs with two and three devices, 25,208 edits, devices locked and unlocked at random,
  6,463 cut connections. 0 words lost, and all devices ended up the same.
- Stopped at each step of moving a note in, and while making the folder and changing its passphrase: 0 notes lost.
- After a note was moved in, all files of the app were searched for its title, its text, the secret word and the PIN: 0 hits on
  Windows and in the Android emulator.
- The pictures of the app's screens are the same with no private folder and with two. Enter in the search takes 495 ms
  without one, 497 ms with three and another word, and 481 ms with the right word (medians, half of them between 230 and
  600 ms). It always does the same slow work, in the background.
- Android emulator, app closed and folder locked: 20 of 20 private notes arrived. This was a slow test build: 0.3 s if the
  app was still in memory, 4.8 s if Android had ended it.
- With 0.8.0 on the other side, normal notes sync as before in both directions, 0 words lost.
- Not measured: a real phone, its keyboard and its fingerprint reader.

## Editor frame time, 2026-12-26

Time to build and draw the frame that shows one change, in milliseconds. Windows 11, Intel
i5-12600K, release build, Flutter 3.50.4, generated Markdown note (seed 1). Up to 200 keys at each
place in the note, stopped after 12 seconds, and 300 scroll steps. Each row is one run.

| Editor | Note | Action | Frames | Median | 95th percentile | Slowest |
|---|---|---|---|---|---|---|
| Flutter `TextField` | 100 KB | Typing at the start | 37 | 297.7 | 308.5 | 313.7 |
| Flutter `TextField` | 100 KB | Typing in the middle | 36 | 299.8 | 324.0 | 341.9 |
| Flutter `TextField` | 100 KB | Typing at the end | 37 | 294.4 | 307.6 | 314.6 |
| Flutter `TextField` | 100 KB | Scrolling | 300 | 12.3 | 14.7 | 17.8 |
| Tailleaf | 100 KB | Typing at the start | 200 | 3.3 | 4.2 | 5.5 |
| Tailleaf | 100 KB | Typing in the middle | 200 | 3.3 | 4.2 | 6.0 |
| Tailleaf | 100 KB | Typing at the end | 200 | 3.4 | 4.2 | 5.5 |
| Tailleaf | 100 KB | Scrolling | 300 | 0.9 | 1.2 | 1.8 |
| Tailleaf, Markdown shown | 100 KB | Typing at the start | 200 | 3.5 | 4.5 | 7.5 |
| Tailleaf, Markdown shown | 100 KB | Typing in the middle | 200 | 3.5 | 4.3 | 6.2 |
| Tailleaf, Markdown shown | 100 KB | Typing at the end | 200 | 3.5 | 4.4 | 6.5 |
| Tailleaf, Markdown shown | 100 KB | Scrolling | 300 | 0.8 | 1.1 | 5.3 |
| Tailleaf | 1 MB | Typing at the start | 116 | 51.9 | 59.7 | 63.1 |
| Tailleaf | 1 MB | Typing in the middle | 122 | 48.6 | 53.7 | 60.6 |
| Tailleaf | 1 MB | Typing at the end | 126 | 46.2 | 52.7 | 59.3 |
| Tailleaf | 1 MB | Scrolling | 300 | 1.7 | 2.4 | 3.2 |

The 100 KB rows for Tailleaf use Flutter's older renderer (Skia), which the app now runs on Windows.
They show the median of three runs that took turns, and the slowest frame of all three. In an earlier
session the newer renderer (Impeller) took up to 5.1 ms for
typing and 2.0 ms for scrolling (95th percentile). It also needed 533 ms to show a note after a start,
against 289 ms (medians of 7 each). The other rows were measured with Impeller.

The limit is 16 ms for a 100 KB note. Tailleaf meets it. Notes of 1 MB do not, yet.

Not measured yet: an Android phone, battery, and typing and search in the
other apps.
