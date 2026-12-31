import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mornye/services/runtime_profile.dart';
import 'package:mornye/theme/material_motion.dart';

void main() {
  group('RuntimeProfile.applyOverride', () {
    RuntimeProfile highEndAndroid() => RuntimeProfile.android(
      arm32Only: false,
      lowRam: false,
      ramMiB: 8192,
      processors: 8,
      sdk: 35,
      chip: PhoneChip.fast,
    );

    test('auto and unknown values preserve the detected profile', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final base = highEndAndroid();
      final auto = base.applyOverride('auto');
      final unknown = base.applyOverride('somethingElse');

      expect(auto.imageCacheMaximumSize, base.imageCacheMaximumSize);
      expect(auto.imageCacheMaximumSizeBytes, base.imageCacheMaximumSizeBytes);
      expect(auto.enableBackdropBlur, base.enableBackdropBlur);
      expect(auto.motion, base.motion);
      expect(unknown.imageCacheMaximumSizeBytes, base.imageCacheMaximumSizeBytes);
    });

    test('balanced caps image cache at 48 MiB / 600 and disables blur', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final base = highEndAndroid();
      final balanced = base.applyOverride('balanced');

      expect(balanced.imageCacheMaximumSize, 600);
      expect(balanced.imageCacheMaximumSizeBytes, 48 << 20);
      expect(balanced.enableBackdropBlur, isFalse);
      expect(balanced.disableOverscrollEffects, isFalse);
      expect(balanced.motion, isNot(MaterialMotionTier.high));
    });

    test('batterySaver forces 24 MiB / 400, no blur, low motion', () {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);

      final base = highEndAndroid();
      final saver = base.applyOverride('batterySaver');

      expect(saver.imageCacheMaximumSize, 400);
      expect(saver.imageCacheMaximumSizeBytes, 24 << 20);
      expect(saver.enableBackdropBlur, isFalse);
      expect(saver.disableOverscrollEffects, isTrue);
      expect(saver.motion, MaterialMotionTier.low);
      expect(saver.lowEnd, isTrue);
    });
  });
}
