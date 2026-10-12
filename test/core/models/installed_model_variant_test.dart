import 'package:flutter_test/flutter_test.dart';

import 'package:mobile_yolo/core/models/installed_model.dart';
import 'package:mobile_yolo/core/models/resolution_profile.dart';

void main() {
  test('every resolution profile maps to its own bundled variant', () {
    for (final p in ResolutionProfile.values) {
      expect(InstalledModel.builtInVariantFor(p.size), p.size);
    }
  });

  test('unknown sizes fall back to the default variant', () {
    expect(
      InstalledModel.builtInVariantFor(500),
      InstalledModel.builtInDefaultSize,
    );
  });

  test('variant asset paths follow the export naming', () {
    expect(
      InstalledModel.builtInAssetFor(416),
      'assets/models/yolo26n_int8_416.tflite',
    );
  });
}
