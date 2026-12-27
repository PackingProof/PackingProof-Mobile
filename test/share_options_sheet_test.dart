import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:packing_proof_mobile/widgets/share_options_sheet.dart';

void main() {
  testWidgets('相册入口区分剪辑与原视频', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold()));
    final context = tester.element(find.byType(Scaffold));
    for (final (content, label) in [
      (ShareContent.clip, '保存剪辑到相册'),
      (ShareContent.original, '保存原视频到相册'),
    ]) {
      final option = showShareOptionsSheet(
        context,
        canSaveToGallery: true,
        content: content,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(await option, ShareOption.gallery);
    }
  });

  testWidgets('分享入口同时提供系统分享与保存到相册', (WidgetTester tester) async {
    ShareOption? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                selected = await showShareOptionsSheet(
                  context,
                  canSaveToGallery: true,
                );
              },
              child: const Text('打开分享'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开分享'));
    await tester.pumpAndSettle();

    expect(find.text('分享给其他应用'), findsOneWidget);
    expect(find.text('保存到本地相册'), findsOneWidget);

    final Icon appsIcon = tester.widget<Icon>(
      find.byIcon(Icons.ios_share_rounded),
    );
    final Icon galleryIcon = tester.widget<Icon>(
      find.byIcon(Icons.photo_library_outlined),
    );
    expect(appsIcon.color, isNotNull);
    expect(appsIcon.color, galleryIcon.color);

    await tester.tap(find.text('保存到本地相册'));
    await tester.pumpAndSettle();
    expect(selected, ShareOption.gallery);
  });

  testWidgets('平台不支持相册时隐藏保存选项', (WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  showShareOptionsSheet(context, canSaveToGallery: false),
              child: const Text('打开分享'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('打开分享'));
    await tester.pumpAndSettle();

    expect(find.text('分享给其他应用'), findsOneWidget);
    expect(find.text('保存到本地相册'), findsNothing);
  });
}
