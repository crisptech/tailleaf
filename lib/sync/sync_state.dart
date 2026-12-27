/// What the screens show about sync. Simple values, so that it can be sent
/// between isolates.
class SyncState {
  const SyncState({
    this.network = true,
    this.devices = const [],
    this.code,
    this.codeEnds,
    this.problem,
  });

  /// False if Tailscale is not connected on this device.
  final bool network;
  final List<DeviceState> devices;

  /// The code to type on the other device, while one is shown.
  final String? code;
  final DateTime? codeEnds;

  /// Why sync cannot run at all.
  final String? problem;

  bool get anyConnected => devices.any((d) => d.connected);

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
    this.seen,
    this.problem,
  });

  final String id;
  final String name;
  final bool mobile;
  final bool connected;
  final int left;

  /// When it was last connected.
  final DateTime? seen;
  final String? problem;
}
