import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Settings that live in platform files, where nothing else would notice them
/// going missing.
void main() {
  group('Android backup', () {
    final manifest = File(
      'android/app/src/main/AndroidManifest.xml',
    ).readAsStringSync();

    test('is off: the sign-ins come back without the key they are encrypted '
        'with, and nothing can be saved any more', () {
      expect(manifest, contains('android:allowBackup="false"'));
    });

    test('is off for moving to a new phone too, which allowBackup does not '
        'cover from Android 12 on', () {
      expect(
        manifest,
        contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
      );
      final rules = File(
        'android/app/src/main/res/xml/data_extraction_rules.xml',
      ).readAsStringSync();
      for (final way in ['cloud-backup', 'device-transfer']) {
        final section = RegExp(
          '<$way>(.*?)</$way>',
          dotAll: true,
        ).firstMatch(rules)!.group(1)!;
        for (final domain in ['root', 'file', 'database', 'sharedpref']) {
          expect(section, contains('<exclude domain="$domain" path="." />'));
        }
      }
    });
  });

  test('iOS may add photos to the library, which "Save Image" in the share '
      'sheet does', () {
    // Without a reason to show, iOS ends the app instead of asking.
    final plist = File('ios/Runner/Info.plist').readAsStringSync();
    expect(
      RegExp(
        r'<key>NSPhotoLibraryAddUsageDescription</key>\s*<string>.+</string>',
      ).hasMatch(plist),
      isTrue,
    );
  });
}
