# Tailleaf

Notes that sync straight between your Windows PC and your Android phone, in your own Wi-Fi or over your
Tailscale network. No cloud and no account.

**Status: test version. Everything planned for version 1 is there, and it has not been used on real
phones for long yet. Keep a copy of notes that matter.**

## What it does

- Write a note on one device and read it on the other. Each device has its own full copy, so it also
  works without a connection.
- While both apps are open, each save shows up on the other device at once, also in a note that is open
  there.
- The phone also syncs while the app is closed, about every 15 minutes, or at once if you let it
  [stay connected](#stay-connected).
- [Share a note](#share-a-note) with someone who has no Tailleaf. They read it in a browser.
- Notes changed on both devices while they were apart are joined. If both changed the same words, both
  versions stay in the note, and the second one says which device it came from.
- Notes look finished while you write them: headings, bold, lists, tick boxes, quotes and code, without
  the `#` and `**` around them. Type the Markdown as usual, or select text and press Ctrl+B.
- Tap a box to tick it. Enter continues a list, Enter on an empty item ends it.
- Pictures in notes: paste a screenshot or a copied picture file with Ctrl+V, or right-click and choose **Add picture**.
  On the phone, press the picture button above the keyboard. Click or tap a picture to see it large. They sync
  like notes. See [Pictures](#pictures).
- Tables that look like tables, and that you type into. See [Tables](#tables).
- Links between notes, and tags. Type `[[` for a list of your notes, or `#` for your tags. See
  [Links and tags](#links-and-tags).
- On the phone, buttons above the keyboard make headings, bold, italic, lists, tick boxes, tables and links to notes, and
  add pictures.
- Tap a link to open it. On Windows, hold Ctrl and click. To change its address, show the Markdown.
- One button shows the Markdown itself, for example to change the address of a link.
- Notes save themselves.
- Every note is a plain `.md` file, with its pictures in the folder `Pictures` next to it. On Windows they are in a
  normal folder (`Documents\Tailleaf`, or one you choose), on Android inside the app.
- Search all notes as you type. The words it found stand out.
- Change a file with another program and it shows up here, and on your other devices.
- Deleted notes go to a `.trash` folder inside the notes folder, with Undo. **Settings, Show
  deleted notes** brings them back later. Nothing empties that folder by itself.
- On Windows, closing the window keeps Tailleaf running as an icon next to the clock, so notes go on syncing.
  Click the icon to open it, right-click it for a new note or to quit. **Settings, Keep running when closed**
  switches this off.
- Encrypt the notes on a device with a passphrase, if you like, and open them on the phone with your
  fingerprint. See [Encrypted notes](#encrypted-notes).
- Keep some notes in a hidden private folder that only a secret word opens. See [Private folder](#private-folder).
- Light and dark theme.

| Key | Does |
|---|---|
| Ctrl+N | New note |
| Ctrl+F | Search. Enter opens the first result, Esc clears |
| Ctrl+B, Ctrl+I | Bold, italic |
| Ctrl+/ | Show or hide the Markdown |
| Ctrl+L | Lock encrypted notes, close the private folder |
| Tab, Shift+Tab | In a table: next cell, cell before |
| Ctrl+, | Settings |
| Alt+Left | Back to the note whose link you followed |
| Ctrl+V | Paste text, a screenshot or copied picture files |

## Install

- Windows 10 or 11: run `Tailleaf-<version>-setup.exe`. It needs no administrator. Windows may warn
  about an unknown publisher, because the installer is not signed.
- Android 7 or later, 64-bit: open `Tailleaf-<version>.apk` on the phone and allow the installation.
- To sync away from home, [Tailscale](https://tailscale.com) on both, signed in to the same network. If your devices
  are in the same Wi-Fi or network, you [do not need it](#without-tailscale).

### Updates

Tailleaf looks for new releases on GitHub when it starts and then once an hour. There is nothing to set up.
Versions before 0.5.0 cannot do this, so install this one by hand once.

- On Windows it fetches a new version and installs it half a minute after you close the window, or when you
  quit. If the window was closed, it stays closed and notes go on syncing. To have the new version at once,
  press **Update** in the line below the notes.
- Notes that are encrypted and unlocked would be locked by that. So with those it waits until you lock them
  or quit.
- On Android a line below the notes offers the new version, and **Update** fetches it. The first time, Android
  shows a switch that lets Tailleaf install apps. It may also ask you to confirm. Open the app again afterwards.
- Google Play Protect may offer to scan the new version. That sends the app, not your notes, to Google. Under
  **More details** you can install it without.
- Notes, settings and paired devices stay. Tailleaf refuses files that are older, damaged or not signed by the
  maker of the app, wherever they come from.
- **Settings, Check now** looks for a new version at once, on the computer and on the phone.
- **Settings, Update by itself** switches all of this off. Tailleaf then asks no server, unless you press
  **Check now**.

Tailleaf is not affiliated with or endorsed by Tailscale.

## Pair two devices

1. Connect Tailscale on both. Or have both in the same Wi-Fi, press the devices button below the note list on each, and
   then **Use this network**.
2. On one device, press the devices button, then **Show a code**.
3. On the other, press the same button, then **Enter a code**, and type it.

That is needed once. The line below the notes then says whether the devices are in sync. More devices can be added
the same way; pair each one with each other one.

## Without Tailscale

If your devices are in the same Wi-Fi or network, they can sync without Tailscale: notes, pictures, the private folder,
[Stay connected](#stay-connected) and updates from the computer.

- It is off until you press **Use this network** on both devices. Devices that are paired already stay paired.
- Away from home the devices wait, and go on when they are back. With Tailscale connected as well, they sync everywhere.
- Everything is encrypted, with new keys for each connection. The code makes sure that nobody in the network gets in between.
- All devices need version 0.12.0 or later for this.
- **Windows** asks once whether Tailleaf may be reached in private networks. Allow it. Windows also has to call the network
  "private". If it says "public", Tailleaf tells you, with a button to the right page of the Windows settings.
- Guest Wi-Fi often keeps devices apart. Then it cannot work.
- Each new network of a computer has to be allowed once. Tailleaf listens in no other.

## Share a note

The button with two people above a note lets others read it in a browser, on an iPhone too. They need no Tailleaf.

1. Type a name and press **Share with them**. You get a link.
2. Send it. Whoever opens it first and presses **Open** can read the note in that browser from then on. A link works once, and
   for 7 days. For a second device of the same person, make a **New link**.
3. The page follows your changes within about 3 seconds while it is open. Nobody can change anything there.

**Settings, People** shows who reads what. **Remove** works at once. From the phone you can share too, while it is connected to
your computer.

- Your computer shows the page. So it has to be on, and encrypted notes have to be unlocked there.
- Each person sees only the notes you picked for them. A link to another note is only a link if they may read that one too.
- Notes in the private folder cannot be shared. Moving a shared note there, or deleting it, ends the sharing.
- What someone has read, they can copy.
- **In the same Wi-Fi:** they need nothing but the link. That page is **not encrypted**, because browsers warn of pages
  that encrypt without a public address. Someone else in your Wi-Fi with the right tools could read it along. Syncing between your own
  devices is always encrypted.
- If your router gives the computer another address, send a new link. A fixed address in the router prevents that.
- **From anywhere:** the other person needs Tailscale, and you have to
  [share your computer](https://tailscale.com/docs/features/sharing) with them there. This way is encrypted.

Sharing your computer in Tailscale lets that person try every open port of it. To limit them to the page, put this into the
[policy file](https://tailscale.com/docs/reference/syntax/policy-file) of your Tailscale network, in place of the rule that
allows everything:

```json
"grants": [
  { "src": ["autogroup:member"], "dst": ["*"], "ip": ["*"] },
  { "src": ["autogroup:shared"], "dst": ["*"], "ip": ["tcp:47880", "tcp:18880", "tcp:25770", "tcp:39570"] }
]
```

Tailleaf uses the first of these four ports that is free. If you have rules of your own, keep them and make sure that none
begins with `"src": ["*"]`, because that includes people you share with.

## Pictures

- A picture stands on a line of its own, as wide as the text. Backspace behind it takes it out in one step, and
  Undo brings it back.
- Pictures are made smaller when you add them: no side is longer than 2560 pixels, which is usually well under 1 MB.
  The original stays where it was. Everything the camera wrote into the file is left out, such as the place where the
  photo was taken.
- On the phone, Tailleaf opens Android's own photo picker. It needs no permission and sees only the pictures you
  choose.
- To see pictures, all devices need 0.8.0 or later. Older ones show a line of text instead and keep syncing.
- Taking a picture out of a note, or deleting the note, leaves its file in the folder `Pictures`.
- Pictures from web addresses are not loaded, because that would tell the website that you opened the note. They are
  shown as they are typed.
- Moving GIFs show their first picture. Which kinds of files Windows can read, such as HEIC from some phones, depends
  on the extensions installed there.

## Tables

- On Windows, right-click and choose **Add table**. On the phone, press the table button above the keyboard. Inside a
  table, the same places add and remove rows and columns, or the whole table.
- Tab goes to the next cell and adds a row after the last one. Enter goes to the cell below, and ends the table
  in an empty last row.
- Typing a table in Markdown works as well: a row such as `| Name | Price |`, then `|---|---|` and Enter. `:---:` centers a
  column and `---:` puts it on the right.
- Bold, links, code and strikethrough work in cells. Long text wraps inside its cell.
- A table is never wider than the note, so many columns get narrow on a phone.
- If both devices changed different cells or rows, both changes stay. If both changed the same words, the other version
  stands below the table.
- Rows need at least one `|`. Cells copied from Excel do not become a table, and tables inside lists or quotes are
  shown as they are typed.

## Links and tags

- Type `[[` and a list of your notes appears. Keep typing to narrow it, then press Enter or tap one. The link button above the
  phone's keyboard does the same, and so does **Link to a note** in the right-click menu on Windows.
- Tap the link to open the note. On Windows, hold Ctrl and click. **Back** at the top, Alt+Left, or Android's own Back
  returns to the note you came from.
- A link to a note that does not exist yet begins one with that title. Nothing is saved until you type in it.
- If other notes link to the open one, a button at the top says how many, and lists them.
- Write `#recipe` anywhere in a note to tag it. After `#` and one letter, the tags you already have are offered.
- Tap a tag, or Ctrl+click it, to see all notes with it. `#` in the search box lists all tags, and `#recipe cake` finds the notes
  with that tag and that word. `#recipe` also finds `#recipe/quick`.

Know about them:

- A link shows the title the note had when you made the link. If the title changes, the link still works but its words
  stay. Tailleaf does not rewrite your other notes.
- Renaming the file of a note in another program can break the links to it.
- A tag needs a letter, so `#1` is none. Nothing in code is a link or a tag.
- There are no links to a heading inside a note, no graph, and no way to rename a tag in all notes at once.
- In the files, a link is `[[Name]]` or `[[Name|shown words]]` and a tag is `#tag`, as some other Markdown programs write them.
  Devices with an older version show them as plain text.

## Stay connected

**Settings, Stay connected** on the phone keeps it connected to your computers while the app is closed. A note saved
on one is then on the other at once, pictures and the private folder included. It is off until you switch it on.

- Android demands a notification for this. It is silent, says "Connected" or "Waiting for your computer", names no note,
  is not shown on the lock screen, and has a **Turn off** button.
- Android asks two things: whether Tailleaf may show the notification, and whether it may always run in the background.
  Without the first, the notification is hidden and everything else works. Without the second, notes come at once
  until Android ends the app, and after that only once you have opened it again.
- It comes back by itself after a restart of the phone, after an update of the app, and when the computer is back.
- All devices need version 0.11.0 or later. With an older computer the phone goes on syncing every 15 minutes, and
  the settings say so.
- It stays connected to computers, not to other phones.
- **Encrypted notes:** 5 minutes after you leave the app, only its screen is locked. You need your passphrase or fingerprint
  to see anything, but the key stays in the memory of the phone so that syncing can go on. The lock below the notes and
  a restart of the phone remove the key, and syncing stops until you unlock. Leave this switch off if you want the key
  gone after 5 minutes.
- It uses some battery. How much is not measured yet, because only a real phone in daily use can show it. Android says it
  under **Settings, Battery**. Between two notes the phone sends nothing by itself, and the computer asks every
  5 minutes whether it is still there.
- Some phones end apps in the background anyway. Then it goes on every 15 minutes.

## Encrypted notes

**Settings, Encryption, Encrypt notes** encrypts everything Tailleaf keeps on this device: text, pictures, titles, file
names, the search index, what it remembers about syncing, and deleted notes. From then on it asks for your
passphrase when it starts.

- Each device is encrypted on its own, with its own passphrase and key. Turn it on for all of them. They go on
  syncing without being paired again.
- You get a recovery key. It opens the notes on this device if you forget the passphrase. Keep it in a
  password manager or on paper. Without both, nobody can open this device's copy of the notes.
- The notes lock when you quit, when the computer sleeps, and with Ctrl+L or the lock below the notes. The
  phone locks 5 minutes after you leave the app. Locked notes do not sync, also not while the app is closed. They
  catch up when you unlock them. With [Stay connected](#stay-connected), only the screen locks. Closing the window on Windows does
  not lock them if Tailleaf goes on next to the clock.
- On a phone with Android 9 or later and a fingerprint set up, **Settings, Unlock with fingerprint** saves you the
  typing. The passphrase is still needed every two weeks, after another fingerprint was added to the phone, and
  while Android blocks fingerprints after too many wrong ones. Everyone whose fingerprint is set up on the phone
  can open the notes. The PIN of the phone cannot.
- Other programs cannot open encrypted notes. The files are in the folder `Encrypted`. Back them up together
  with `Tailleaf.key`, which is locked with your passphrase.
- **Turn off** makes Markdown files of all notes again, and puts their pictures back.

What it does not do: readable copies from before can remain in backups, and on the disk until it is written
over. It does not protect against a harmful program that runs while the notes are open. The number of
notes, their sizes and when they were changed can still be seen.

For the fingerprint, the app keeps the key of the notes, encrypted with a key in the Android Keystore that only
works for an accepted fingerprint. The passphrase itself is never kept.

The notes are encrypted with XChaCha20-Poly1305 and the passphrase is stretched with Argon2id, both from
[libsodium](https://libsodium.org). The index is encrypted by
[SQLite3 Multiple Ciphers](https://utelle.github.io/SQLite3MultipleCiphers/).

## Private folder

**Settings, Make a private folder** makes a second, encrypted place for notes that nobody who uses your device should
find. You choose a secret word, and a PIN or a passphrase.

- To open it, type the secret word in the search box and press Enter. Then the lock appears. Any other word is only a
  search. No button, number or message says whether there is such a folder, and **Make a private folder** always makes
  another one, each with its own key.
- Inside, everything works as usual: search, pictures, tables and deleted notes. **Private** stands at the top. **Move notes
  here** takes normal notes in and removes the readable ones on all your devices.
- Links and tags inside only know the notes inside, and outside nothing of them is offered or counted. If other notes link to
  one that you move in, Tailleaf says so first, because its name still stands in them.
- It syncs to your paired devices even while it is locked there. They carry the encrypted notes without being
  able to read them. Open it there with the same word and the same PIN or passphrase.
- It closes with Ctrl+L, when you close the window, when the computer sleeps, and after 5 minutes without a key or a
  click. On the phone it closes one minute after you leave the app, when the screen goes off, and with the back button,
  and the list of open apps shows an empty page instead.
- In its own settings you can change the word and the passphrase, for all devices, and open it with your fingerprint
  after the secret word.

Know before you use it:

- It is hidden from people who use your device or look over your shoulder. Somebody who searches the disk can see
  that there are encrypted files, how many, how large and when they changed, but not what is in them.
- A PIN is weak against somebody who copies those files, because a fast computer can try out every PIN. Use a
  passphrase against that.
- Without the word and the PIN, passphrase or recovery key, nobody can open it. Nobody can help with that.
- All devices need 0.9.0 or later. Older ones get nothing. They keep a readable copy of a note that you moved in among their
  deleted notes, so update them first.
- It is kept with the data of the app, not in the notes folder. On the phone, removing the app removes it. A backup of
  the notes folder does not contain it.
- If your normal notes are encrypted, it syncs while those are unlocked.
- A note that was readable before can remain in backups, and on the disk until it is written over.

Every version of a private note goes to the other devices as a letter: the name on it is a random-looking code, and a
signature proves that it came from somebody with the key. The encryption is the one of [encrypted notes](#encrypted-notes).

## Good to know

- Both devices have to be on at the same time to exchange notes, because no server keeps them.
- While the app is closed, the phone syncs about every 15 minutes, or at once if it may [stay connected](#stay-connected).
  **Settings, Sync while closed** switches both off.
  Android picks the moment: with the phone lying unused, or an app that is rarely opened, it can take hours. Some
  phones stop apps in the background on their own. Open the app to sync at once.
- After **Force stop** in the settings of Android, nothing syncs until you open the app again.
- The button for devices below the notes says when each device was last connected.
- A deleted note is deleted on all devices, and goes to the trash on each. If someone went on writing in
  it on another device, it stays.
- Removing the app from the phone removes the notes on that phone.
- The paired devices belong to the notes folder. Another folder has to be paired again.

## Privacy

- Your notes go to your paired devices and nowhere else. There is no account and no tracking.
- Once an hour the app asks GitHub for the latest version of Tailleaf. GitHub sees your internet address and
  the word "Tailleaf", nothing about you or your notes. **Settings, Update by itself** switches it off. **Check now** there asks once.
- Without that question it talks to your paired devices only. [Measured](docs/bench/README.md) for 10 minutes
  on Windows while it synced: 0 connections outside the Tailscale network.
- It listens only on the Tailscale address and in networks that you allowed, and only if a device is paired, the pairing
  screen is open or a note is shared.
- To find each other in such a network, devices ask all others in it. Question and answer name nobody: only a paired
  device can tell who it is.
- Tailscale encrypts the connection, and without it Tailleaf does. On top of that, paired devices prove to each other with a secret
  key who they are, so other computers in the same network cannot read notes.
- People you share a note with see that note in a browser and nothing else. Your computer keeps no password of theirs.
- The notes on the disk are readable files unless you [encrypt them](#encrypted-notes). Phones encrypt their
  storage. The settings on Windows say whether the drive is encrypted.
- Android does not copy the notes into its cloud backup.

## Speed so far

On Windows, with the same 1,000 notes in each app:

| | Tailleaf | Obsidian | Joplin |
|---|---|---|---|
| Note on screen after start | 0.31 s | 0.63 s | 5.4 s |
| Memory | 59 MB | 201 MB | 652 MB |
| Size on disk | 31 MB | 384 MB | 694 MB |

From saving a note to the finished file on another device it takes about 25 ms on one computer. Over a
real network, its delay comes on top.

How it is measured, what is not measured yet, and more numbers: [docs/bench](docs/bench/README.md).

## Build from source

Needs [Flutter](https://flutter.dev) 3.50, Visual Studio with C++ for Windows, and the Android SDK with
its NDK for Android. The Android build also needs `make` and `bash` on the `PATH`. On Windows, the NDK
(`prebuilt\windows-x86_64\bin`) and Git (`bin`) have them, and `tool/release.ps1` finds them by itself.

```powershell
flutter test
flutter build windows
flutter build apk --split-per-abi
```

`tool/release.ps1` makes the installer, the Android app and the signed `Tailleaf.update`, and needs Inno
Setup. If the project is in your user folder, it builds from a temporary drive letter, so that your name is not in
the apps. The app accepts updates signed with the key in `lib/update/key.dart`, from the releases named in
`lib/update/updater.dart`: put yours there.

## License

MIT, see [LICENSE](LICENSE). `lib/editor/flutter/` is derived from Flutter and keeps
[its BSD license](lib/editor/flutter/LICENSE).
