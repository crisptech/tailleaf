/// The version of this app, the same as in pubspec.yaml. A test compares them.
const appVersion = String.fromEnvironment('TAILLEAF_VERSION', defaultValue: '0.10.0');

/// Counts up with each release. Only a higher one is an update.
const appBuild = int.fromEnvironment('TAILLEAF_BUILD', defaultValue: 12);
