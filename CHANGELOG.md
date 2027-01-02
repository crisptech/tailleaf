# Changelog

## 0.12.0 (2027-01-02)

- **No Tailscale needed at home.** If your devices are in the same Wi-Fi or network, press the devices button, then **Use this network**
  on both. Everything works there: pairing, notes, pictures, the private folder, Stay connected and updates from the computer. Paired
  devices stay paired, and with Tailscale they go on syncing everywhere. Both devices need this version. See
  [Without Tailscale](README.md#without-tailscale).
- It is off until you switch it on, and Windows asks once whether Tailleaf may be reached in private networks.
- **Share a note.** The new button with two people above a note gives you a link for someone else. They read the note in a browser,
  on an iPhone too, and see your changes within about 3 seconds. They cannot change it. **Settings, People** shows who reads
  what, and removes them at once. Your computer has to be on. Read [what to know first](README.md#share-a-note): in the
  same Wi-Fi that page is not encrypted.
- Measured: an edit reaches the other device as fast as over Tailscale, and the first sync of 1,000 notes is no slower (6.2 s against
  6.6 s on one computer). In the Android emulator, 30 notes took 24 ms each, longest 235 ms. An open page showed 30 of 30 changes, each
  within 2.9 s. Start time and memory are the same as in 0.11.0.
- Tested: 36 random runs over both networks with changing addresses, 0 of 1,282 words lost. Listening in gave away no word, name or code.
  Not tried yet on a real Wi-Fi and a real iPhone. More in [docs/bench](docs/bench/README.md).

## 0.11.0 (2027-01-02)

- **Settings, Stay connected** on the phone: notes come and go at once while the app is closed, also with the phone in your pocket.
  Off until you switch it on. All devices need this version. Read [how it works](README.md#stay-connected) first.
- Android demands a notification for it. It is silent, never names a note, is not shown on the lock screen, and has a **Turn off**
  button. It comes back by itself after a restart of the phone, an update of the app, or when the computer was off.
- Encrypted notes: with the switch on, only the screen locks after 5 minutes and sync goes on. **Lock** and a restart of the phone
  still remove the key. With the switch off, everything locks as before.
- In the Android emulator, asleep, a note from the computer was on the phone after 37 ms (median of 30, the longest 68 ms). In 30
  minutes without changes the app used 0.3 s of processor time and never held the phone awake. The battery of a real phone is
  not measured yet.
- In 24 random runs with the app killed, the computer restarted and connections frozen, none of 872 words was lost. With the switch off,
  nothing changes.

## 0.10.0 (2027-01-01)

- Links between notes. Type `[[` and pick a note from the list, or press the new link button above the phone's keyboard. Tap the link
  to open the note (Ctrl+click on Windows), and go **Back** with the button at the top, Alt+Left or Android's Back. A link to a
  note that does not exist yet begins one with that title.
- **Linked from**: if other notes link to the open one, a button at the top says how many, and lists them.
- Tags. Write `#recipe` in a note, tap it to see all notes with it, or type `#` in the search box to list all your tags.
  `#recipe cake` finds the notes with that tag and that word. See [Links and tags](README.md#links-and-tags) for what they
  do not do.
- Moving a note into the private folder tells you first if other notes link to it. Nothing outside ever shows the
  links and tags inside.
- With 10,000 notes, the lists and "Linked from" need under 1 ms, and the first start after the update takes about 1.2 s longer,
  once. Typing and starting are as fast as in 0.9.0. 20,000 random edits lost no letter, and 80 random runs of sync no word.
- Fixed: after Ctrl+N with the cursor in another note, you had to click before you could type.

## 0.9.0 (2027-01-01)

- Tables look like tables: borders, a bold first row, aligned columns, and text that wraps in its cell. Type straight
  into a cell. Tab goes to the next one, Enter to the one below, and both add a row at the end. Right-click, or press
  the table button above the phone's keyboard, to add a table, rows and columns. Tables typed by hand work too.
- If two devices changed different cells or rows of a table, both changes stay. If both changed the same words, the
  other version stands below the table, not in the middle of it.
- The note list shows the words of a table without the lines between them.
- A 100 KB note full of tables opens in 45 ms, 0.8.0 took 118 ms to show it as plain text. Typing in a table takes no longer
  than in normal text. 20,000 random edits lost no letter.
- A hidden private folder. **Settings, Make a private folder**, then type your secret word in the search box and press
  Enter to open it with a PIN, a passphrase or your fingerprint. It syncs to your other devices even while it is locked
  there, and closes by itself. Nothing in the app shows whether there is one. All devices need this version. Read
  [what it protects against](README.md#private-folder) first. In 1,002 random runs of sync with 25,208 edits no word was lost,
  and in the Android emulator 20 of 20 private notes arrived with the app closed.
- Fixed: after Enter in the search box, shortcuts such as Ctrl+N and Ctrl+L did nothing until you clicked somewhere.
- A right click moves the cursor to the place you clicked. Before, the menu worked on the place where it was.
- The keyboard of the phone no longer learns what you type in the search box.

## 0.8.0 (2026-12-31)

- Pictures in notes. On Windows, paste a screenshot or a copied picture file with Ctrl+V, or right-click and choose
  **Add picture**. On the phone, press the picture button above the keyboard, which opens Android's own photo picker
  and needs no permission. Click or tap a picture to see it large.
- Pictures sync like notes, also while the phone app is closed, and are encrypted if your notes are. Install this
  version on all devices: older ones show a line of text instead, and sync goes on as before.
- Pictures are made smaller when you add them (longest side 2560 pixels), and what the camera wrote into the file is
  left out, such as the place. The original stays where it was.
- On Windows a photo of 12 megapixels is in the note after about 0.1 seconds. Typing in a long note with 20 pictures is
  as fast as before without any, and the app starts as fast as 0.7.0. In the Android emulator, notes with a new
  picture arrived in 20 of 20 runs with the app closed.

## 0.7.0 (2026-12-31)

- The phone syncs while Tailleaf is closed, about every 15 minutes, also after a restart. Android picks the moment,
  and it can take hours while the phone lies unused. **Settings, Sync while closed** switches it off. Encrypted
  notes that are locked wait until you unlock them. In the Android emulator, a new note on the computer arrived in
  20 of 20 runs with the app closed, each within 0.8 seconds. With 0.6.0 it waited until the app was opened.
- Two new permissions on Android, which it grants without asking: to see whether there is a network, and to go on
  after a restart.

## 0.6.0 (2026-12-31)

- Encrypted notes open with your fingerprint on the phone. Switch it on in **Settings, Unlock with fingerprint**. It
  needs Android 9 or later. The passphrase is still asked for every two weeks, and after another fingerprint was
  added to the phone. It is never stored.
- **Settings, Check now** looks for a new version at once, on Windows and Android. It also works with **Update by
  itself** switched off.
- After a wrong passphrase you can type again at once. Before, the keyboard closed.
- Fixed: after pairing, every note showed the time of pairing as its date on the other device, so the list there
  was not sorted by date. Notes now keep their dates. Dates that are already wrong are put right once, when both
  devices have this version. In a test, 12 of 12 dates were wrong before and 0 after.
- Search marks the words it found, starts the excerpt near them, and says how many notes it found.
- **Cancel** works while a pairing code is being tried. Before, a wrong code kept you waiting for about 16 s.
- On a phone the settings fill the screen and have a Back button.
- Switches that are off are easier to see (contrast 6.8:1, was 1.3:1), and dialogs in the dark theme have an edge.
- Lines in the note list are set apart. Dates follow the order of your country, such as Nov 14 or 14 Nov.
- If the clock of the phone was set back, the lock screen says so instead of "two weeks".

## 0.5.1 (2026-12-29)

- Fixed: sync stopped without a word when Tailleaf on the computer had to use another network port than before,
  for example because Windows keeps blocks of ports for virtual machines. The phone now looks for the computer on
  all ports of the app. Nothing has to be paired again. In a test, 0.5.0 did not find the computer in 40 s, and
  this version found it in under 7 s on each of 6 other ports. If the app was open all the time, it can take half
  a minute or more. After opening it again, it took 8 s.
- Fixed: sync could not start when Windows kept all four ports of the app. There are four more now, far apart.
  Update both devices, because 0.5.0 only knows the first four.

## 0.5.0 (2026-12-28)

- Tailleaf updates itself. It looks for new releases on GitHub when it starts and then once an hour, with nothing
  to set up. On Windows it installs them after you close the window, or when you quit, and comes back next to the
  clock if it was there. On Android it offers them, and you confirm. A download that breaks off goes on
  by itself. **Settings, Update by itself** switches it
  off, and then the app asks no server. In a test on Windows with a closed window, the app was away for 0.9 s while
  the new version was installed. Install this version by hand: earlier ones do not look on GitHub.
- The settings no longer ask for a folder for updates. One that you chose before goes on working.
- Fixed: text typed in the last 0.4 s before Tailleaf quit was lost on Windows. In a test that typed and quit at
  once, 0.4.0 kept it in 0 of 6 tries, this version in 6 of 6.
- Fixed: a damaged part of a new version made the next try fail as well.

## 0.4.0 (2026-12-28)

- Encrypted notes. **Settings, Encryption, Encrypt notes** encrypts everything Tailleaf keeps on a device:
  text, titles, file names, the search index, what it remembers about syncing, and deleted notes. Tailleaf then
  asks for a passphrase when it starts. You also get a recovery key, in case you forget the passphrase.
  Turn it on for each device: every device has its own passphrase and its own key, and the key never leaves it.
- Encrypted notes lock when you quit, when the computer sleeps, and when you choose **Lock** (Ctrl+L, the
  button below the notes, or the icon next to the clock). The phone locks 5 minutes after you leave the app.
  Locked notes do not sync.
- Turning it on checks each encrypted note before the readable one is removed. In a test the app was killed
  85 times while it encrypted or decrypted 99 notes: no note was lost, and nothing readable was left over.
  You can turn it off again and get the Markdown files back.
- Unlocking 1,000 notes takes 0.4 s on a PC. Notes that are not encrypted start as fast as before (0.31 s).
- Fixed: the open note had a black background in the list while the mouse was on it.

## 0.3.0 (2026-12-28)

- Windows: Tailleaf has an icon next to the clock. Closing the window keeps the app running there, so notes go
  on syncing. The icon says whether everything is in sync. Click it to open Tailleaf, right-click it for a new
  note or to quit. **Settings, Keep running when closed** switches this off. In a test on one PC, a note from
  another device was there 0.3 s after it was saved, with the window closed. Start time and memory are the
  same as in 0.2.0.
- Windows: if something keeps the app from ending after you quit, it ends itself after 3 seconds.

## 0.2.0 (2026-12-27)

- Updates inside the app. When there is a new version, a line below the notes says so, with a button that
  installs it. On Windows, choose the folder where new versions appear once, under **Settings, Updates**.
  The phone gets them from the paired PC over Tailscale, so the app still contacts no server. Every update is
  checked for the signature of its maker first. On Windows it takes about 2 seconds.
- Fixed on Android: when the system restarted the screen, for example after a new wallpaper, a second copy
  of the app could work on the same notes. Now there is always only one.
- Fixed: if the app was stopped while notes arrived, a note that nobody had deleted could move to the trash
  of the other device, and stay there until the two connected again. Its text was not lost.
- The app stays where it was when the system restarts the screen, open dialogs included.
- Notes and progress show up about once a second while many notes arrive. With a slow phone, simulated on a
  PC, the first notes show after 1.3 s instead of 6.9 s.
- Fixed: a device that was removed in the middle of a sync could still bring a few notes.
- The app says "comparing" until both devices know which notes differ, and only then "in sync".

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
