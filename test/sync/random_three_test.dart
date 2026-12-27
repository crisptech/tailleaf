import 'package:flutter_test/flutter_test.dart';

import 'random_steps.dart';

void main() {
  test('three devices, random edits and broken connections: 0 words lost', () => randomSteps(3),
      timeout: const Timeout(Duration(minutes: 9)));
}
