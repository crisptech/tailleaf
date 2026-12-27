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

Not measured yet: two real devices over a real Tailscale network, and sync of the other apps.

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

Not measured yet: an Android phone, battery, network connections, and typing and search in the
other apps.
