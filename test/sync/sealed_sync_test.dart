import 'package:flutter_test/flutter_test.dart';

import 'devices.dart';
import 'half_done_test.dart' as half_done;
import 'pictures_sync_test.dart' as pictures;
import 'random_two_test.dart' as random_two;
import 'replica_test.dart' as replica;

/// The rules of sync do not depend on how the notes are kept.
void main() {
  setUpAll(() => sealedTests = true);
  group('encrypted', () {
    replica.main();
    half_done.main();
    random_two.main();
    pictures.main();
  });
}
