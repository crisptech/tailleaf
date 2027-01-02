import '../update/update_state.dart';

/// What the screens show about sync. Simple values, so that it can be sent
/// between isolates.
class SyncState {
  const SyncState({
    this.network = true,
    this.devices = const [],
    this.code,
    this.codeEnds,
    this.problem,
    this.update,
    this.busy = false,
  });

  /// False if Tailscale is not connected on this device.
  final bool network;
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

  /// Whether a connected device has not said yet what it has.
  bool get comparing => devices.any((d) => d.comparing);

  bool get anyConnected => devices.any((d) => d.connected);

  bool get computerConnected => devices.any((d) => d.connected && !d.mobile);

  /// Notes still on their way.
  int get left => devices.fold(0, (sum, d) => sum + d.left);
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
