import 'package:flutter_test/flutter_test.dart';

import 'random_steps.dart';

void main() {
  test('two devices, random edits and broken connections: 0 words lost', () => randomSteps(2),
      timeout: const Timeout(Duration(minutes: 9)));
}
