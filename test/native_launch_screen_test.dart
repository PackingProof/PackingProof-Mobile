import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  const android = 'android/app/src/main/res';
  const assets = 'ios/Runner/Assets.xcassets';

  test('两端原生启动图复用同一应用图标并居中显示', () {
    final icon = File('assets/images/app-icon.png').readAsBytesSync();
    for (final path in [
      '$android/drawable-nodpi/launch_icon.png',
      '$assets/LaunchImage.imageset/LaunchImage@2x.png',
    ]) {
      expect(File(path).readAsBytesSync(), orderedEquals(icon), reason: path);
    }
    final storyboard = File(
      'ios/Runner/Base.lproj/LaunchScreen.storyboard',
    ).readAsStringSync();
    expect(storyboard, contains('image="LaunchImage"'));
    expect(storyboard, contains('firstAttribute="centerX"'));
    expect(storyboard, contains('firstAttribute="centerY"'));
    expect(storyboard, contains('name="LaunchBackground"'));

    final legacy = File(
      '$android/drawable/launch_background.xml',
    ).readAsStringSync();
    expect(legacy, contains('@drawable/launch_icon'));
    expect(legacy, contains('android:gravity="center"'));
    final modern = File('$android/values-v31/styles.xml').readAsStringSync();
    expect(modern, contains('android:windowSplashScreenAnimatedIcon'));
    expect(modern, contains('@drawable/launch_splash_icon'));
    expect(
      File('$android/drawable-v31/launch_splash_icon.xml').readAsStringSync(),
      contains('@drawable/launch_icon'),
    );
  });

  test('原生启动页的浅色和深色背景与应用首屏一致', () {
    final catalog =
        jsonDecode(
              File(
                '$assets/LaunchBackground.colorset/Contents.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final colors = catalog['colors'] as List<dynamic>;
    for (final night in [false, true]) {
      final value = night ? '101412' : 'FFFFFF';
      final directory = night ? 'values-night' : 'values';
      expect(
        File('$android/$directory/styles.xml').readAsStringSync(),
        contains('<color name="launch_background">#$value</color>'),
      );
      final entry = colors.singleWhere(
        (item) => (item['appearances']?.first['value'] == 'dark') == night,
      );
      final rgb = entry['color']['components'] as Map<String, dynamic>;
      expect(
        ['red', 'green', 'blue'].map((key) => rgb[key].substring(2)).join(),
        value,
      );
    }
  });
}
