import 'package:flutter/material.dart';

import '../models/courier_rules.dart';

class SkuBlacklistScreen extends StatefulWidget {
  const SkuBlacklistScreen({super.key, required this.initial});
  final List<SkuRule> initial;
  @override
  State<SkuBlacklistScreen> createState() => _SkuBlacklistScreenState();
}

class _SkuBlacklistScreenState extends State<SkuBlacklistScreen> {
  late final rules = [...widget.initial];

  Future<void> edit([SkuRule? item]) async {
    var type = item?.type ?? SkuMatch.prefix;
    var value = item?.value ?? '';
    final updated = await showDialog<SkuRule>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          final invalid =
              type == SkuMatch.regex &&
              value.isNotEmpty &&
              CourierRules.compile(value) == null;
          final duplicate = rules.any(
            (r) =>
                r != item &&
                r.type == type &&
                r.value.toUpperCase() == value.toUpperCase(),
          );
          return AlertDialog(
            scrollable: true,
            title: Text(item == null ? '添加规则' : '编辑规则'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  spacing: 8,
                  children: [
                    for (final option in SkuMatch.values)
                      ChoiceChip(
                        showCheckmark: false,
                        label: Text(option.label),
                        selected: type == option,
                        onSelected: (_) => update(() => type = option),
                      ),
                  ],
                ),
                const SizedBox(height: 12),
                TextFormField(
                  initialValue: value,
                  autocorrect: false,
                  onChanged: (v) => update(() => value = v.trim()),
                  decoration: InputDecoration(
                    labelText: type == SkuMatch.regex ? '正则表达式' : '匹配内容',
                    errorText: invalid
                        ? '无效的正则表达式'
                        : duplicate
                        ? '规则已存在'
                        : null,
                  ),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: invalid || duplicate || value.isEmpty
                    ? null
                    : () => Navigator.pop(context, SkuRule(type, value)),
                child: const Text('确定'),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || updated == null) return;
    setState(() {
      if (item == null) {
        rules.add(updated);
      } else {
        rules[rules.indexOf(item)] = updated;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text('SKU 黑名单'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, rules),
            child: const Text('保存'),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('匹配的商品码将被忽略，不影响已识别的面单'),
            const SizedBox(height: 16),
            for (final rule in rules)
              Card(
                elevation: 0,
                color: colors.surfaceContainerLow,
                child: ListTile(
                  leading: Text(
                    rule.type.label,
                    style: TextStyle(
                      color: colors.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  title: Text(rule.value),
                  onTap: () => edit(rule),
                  trailing: IconButton(
                    tooltip: '删除规则',
                    icon: const Icon(Icons.delete_outline_rounded),
                    onPressed: () => setState(() => rules.remove(rule)),
                  ),
                ),
              ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => edit(),
              icon: const Icon(Icons.add),
              label: const Text('添加规则'),
            ),
            TextButton(
              onPressed: () => setState(
                () => rules
                  ..clear()
                  ..addAll(SkuRule.defaults),
              ),
              child: const Text('恢复默认规则'),
            ),
          ],
        ),
      ),
    );
  }
}
