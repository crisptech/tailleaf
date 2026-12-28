import 'package:flutter_test/flutter_test.dart';

import 'devices.dart';
import 'random_three_test.dart' as random_three;

void main() {
  setUpAll(() => sealedTests = true);
  group('encrypted', random_three.main);
}
