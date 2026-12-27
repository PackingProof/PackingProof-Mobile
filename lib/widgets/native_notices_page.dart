import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Group the original text in small blocks so long SDK notices are laid out
/// only as they enter the viewport.
List<String> _noticeBlocks(String document) {
  final lines = document.split('\n');
  return [
    for (var i = 0; i < lines.length; i += 32)
      lines.skip(i).take(32).join('\n'),
  ];
}

class NativeNoticesPage extends StatelessWidget {
  const NativeNoticesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final ios = defaultTargetPlatform == TargetPlatform.iOS;
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('第三方声明'),
          bottom: TabBar(
            tabs: [
              Tab(text: ios ? 'iOS 组件' : 'Android 组件'),
              const Tab(text: '通用许可与字体'),
            ],
          ),
        ),
        body: SafeArea(
          child: TabBarView(
            children: [
              _NoticeText(asset: ios ? 'ios' : 'android'),
              const _NoticeText(asset: 'common'),
            ],
          ),
        ),
      ),
    );
  }
}

class _NoticeText extends StatefulWidget {
  const _NoticeText({required this.asset});

  final String asset;

  @override
  State<_NoticeText> createState() => _NoticeTextState();
}

class _NoticeTextState extends State<_NoticeText> {
  late final Future<List<String>> _blocks = _load();

  Future<List<String>> _load() async {
    final text = await rootBundle.loadString(
      'assets/licenses/${widget.asset}.txt',
      cache: false,
    );
    return compute(_noticeBlocks, text);
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<List<String>>(
    future: _blocks,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return const Center(child: Text('无法读取第三方声明，请返回后重试'));
      }
      final blocks = snapshot.data;
      if (blocks == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return Scrollbar(
        child: ListView.builder(
          key: PageStorageKey(widget.asset),
          primary: false,
          padding: const EdgeInsets.all(16),
          itemCount: blocks.length,
          itemBuilder: (context, index) => Text(
            blocks[index],
            style: const TextStyle(fontSize: 14, height: 1.5),
          ),
        ),
      );
    },
  );
}
