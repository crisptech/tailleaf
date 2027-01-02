import 'dart:typed_data';

import '../sync/local_network.dart';
import '../share/sharing.dart';
import '../sync/sync_state.dart';
import 'note_index.dart';
import 'vault.dart';

/// What the screens need from the notes folder.
abstract interface class NoteStore {
  /// Fires after the files were changed by another program or another device.
  Stream<void> get changes;

  Future<List<NoteSummary>> list();
  Future<List<NoteSummary>> search(String query);

  /// The notes that link to the one at [path], the last changed first.
  Future<List<NoteSummary>> linkedFrom(String path);

  /// All tags, the most used first.
  Future<List<NoteTag>> tags();

  /// Compares the files with the index. True if anything changed.
  Future<bool> refresh();
  Future<OpenNote> open(String path);
  Future<OpenNote> create(String text);
  Future<SaveResult> save(OpenNote note, String text);
  Future<OpenNote> nameAfterTitle(OpenNote note);
  Future<String> delete(String path);
  Future<String> restore(String trashed, String path);

  /// The deleted notes, the last one first.
  Future<List<TrashedNote>> trash();

  /// Everything about a note, to put it into a private folder.
  Future<MovingNote> take(String path);

  /// Stores a picture and returns the line of a note that shows it.
  Future<String> addPicture(Uint8List bytes);

  /// The file of a picture, or null if it is not on this device yet.
  Future<Uint8List?> picture(String path);
  Future<void> stop();

  /// Whether the notes are encrypted on the disk.
  bool get isSealed;
  Future<Protection> protection();

  /// Encrypts notes that another program put into the folder of an encrypted vault.
  Future<void> sealStrays();

  /// The note that was open last. Only for encrypted notes.
  Future<String?> lastNote();
  Future<void> setLastNote(String? path);

  /// Null if this store does not sync.
  SyncControl? get sync;
}

/// What only a private folder has.
abstract interface class PrivateStore implements NoteStore {
  /// Which one it is.
  String get box;

  /// Fires when there is something new for the other devices.
  Stream<void> get written;

  /// Takes in what came from them.
  Future<void> readLetters();

  /// Takes in a note from outside, and returns the letter that it went with. When this
  /// completes, it was read back from the disk.
  Future<String> moveIn(MovingNote note);
}

/// What the screens need from sync.
abstract interface class SyncControl {
  /// Null until sync has started.
  SyncState? get state;
  Stream<SyncState> get states;

  /// Fires with the private folder that something came for.
  Stream<String> get letters;

  /// Another private folder was made, or the open one has something to send.
  Future<void> lettersChanged();

  /// Removes [note], which is in a private folder now, here and on all devices. False
  /// if it was changed meanwhile. Call [movedAway] after the last one.
  Future<bool> moveAway(MovingNote note, String letter);
  Future<void> movedAway();

  /// Makes this device ready to pair, and ends that.
  Future<void> openPairing();
  Future<void> closePairing();
  Future<void> showCode();
  Future<void> hideCode();

  /// Pairs with the device that shows [code]. Returns the name of that device.
  Future<String> enterCode(String code);

  /// Makes [enterCode] give up at once.
  Future<void> cancelEntering();
  Future<void> removeDevice(String id);

  /// Brings the new version of the app here. Returns the checked file.
  Future<String> fetchUpdate();

  /// Where new versions appear on this computer, or null.
  Future<void> setUpdateFolder(String? folder);

  /// Where new versions are published, or null to ask no server.
  Future<void> setUpdateWeb(String? web);

  /// Asks [web] for a new version now. [states] has it afterwards, if there is one.
  /// Throws a [VaultException] if there was no answer.
  Future<void> checkForUpdate(String web);

  /// The app came to the front, or left it.
  Future<void> wake();
  Future<void> sleep();

  /// The app was left, but stays connected to computers without keeping the phone awake.
  Future<void> rest();

  /// Whether the app will [rest] when it is left. Computers have to know before, because
  /// they may be off at that moment.
  Future<void> stay(bool on);

  /// The phone has another network now, or none.
  Future<void> networkChanged();

  /// The networks that this device is in, apart from Tailscale.
  Future<void> setNetworks(List<LocalNetwork> networks);

  /// Whether sync may use the network that this device is in now without Tailscale.
  Future<void> useNetwork(bool on);

  /// Does something about the notes that other people may read, and says how things are
  /// then. [path] is the note in question. On a phone the computer does it.
  Future<Sharing> share(ShareStep step, {String? person, String? name, String? path});

  /// Syncs once while the app is not in front. Completes when that is done.
  Future<void> syncOnce();
  Future<void> stopOnce();
}
