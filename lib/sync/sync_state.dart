import '../update/update_state.dart';

/// What the screens show about sync. Simple values, so that it can be sent
/// between isolates.
class SyncState {
  const SyncState({
    this.network = true,
    this.local,
    this.usesLocal = false,
    this.devices = const [],
    this.code,
    this.codeEnds,
    this.problem,
    this.update,
    this.busy = false,
    this.looksAround = false,
    this.shared = const {},
  });

  /// False if this device can reach no other: Tailscale is not connected, and the network
  /// it is in is not used.
  final bool network;

  /// The network without Tailscale that this device is in.
  final LocalState? local;

  /// Whether this device may use any such network, here or elsewhere.
  final bool usesLocal;
  final List<DeviceState> devices;

  /// The code to type on the other device, while one is shown.
  final String? code;
  final DateTime? codeEnds;

  /// Why sync cannot run at all.
  final String? problem;

  /// A new version of the app that this device can get.
  final UpdateState? update;

  /// A phone whose app is closed exchanges something, so it must not fall asleep.
  final bool busy;

  /// Sync needs to know which network this device is in, apart from Tailscale.
  final bool looksAround;

  /// The notes that other people can read in a browser.
  final Set<String> shared;

  /// Whether a connected device has not said yet what it has.
  bool get comparing => devices.any((d) => d.comparing);

  bool get anyConnected => devices.any((d) => d.connected);

  bool get computerConnected => devices.any((d) => d.connected && !d.mobile);

  /// Notes still on their way.
  int get left => devices.fold(0, (sum, d) => sum + d.left);
}

class LocalState {
  const LocalState({required this.name, required this.isPrivate, required this.allowed});

  final String name;

  /// Whether Windows lets other devices reach this one there.
  final bool isPrivate;

  /// The owner wants Tailleaf to use it.
  final bool allowed;

  bool get isUsed => isPrivate && allowed;
}

class DeviceState {
  const DeviceState({
    required this.id,
    required this.name,
    required this.mobile,
    required this.connected,
    required this.left,
    this.comparing = false,
    this.seen,
    this.problem,
    this.outdated = false,
  });

  final String id;
  final String name;
  final bool mobile;
  final bool connected;
  final int left;

  /// Connected, but not known yet which notes differ.
  final bool comparing;

  /// When it was last connected.
  final DateTime? seen;
  final String? problem;

  /// Its version cannot stay connected to a phone whose app is closed.
  final bool outdated;
}
