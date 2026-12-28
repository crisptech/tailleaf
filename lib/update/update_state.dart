/// A new version that this device can get. Simple values, for the screens.
class UpdateState {
  const UpdateState({required this.version, this.done, this.problem});

  final String version;

  /// From 0 to 1 while it is being fetched, otherwise null.
  final double? done;

  /// Why it could not be fetched.
  final String? problem;
}
