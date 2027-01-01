import 'dart:typed_data';

import '../sync/sync_state.dart';
import 'note_index.dart';
import 'vault.dart';

/// What the screens need from the notes folder.
abstract interface class NoteStore {
  /// Fires after the files were changed by another program or another device.
  Stream<void> get changes;

  Future<List<NoteSummary>> list();
  Future<List<NoteSummary>> search(String query);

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

/// What the screens need from sync.
abstract interface class SyncControl {
  /// Null until sync has started.
  SyncState? get state;
  Stream<SyncState> get states;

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

  /// Syncs once while the app is not in front. Completes when that is done.
  Future<void> syncOnce();
  Future<void> stopOnce();
}
