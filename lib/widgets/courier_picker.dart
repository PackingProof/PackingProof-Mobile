import 'package:flutter/material.dart';

import '../models/courier_rules.dart';
import '../models/work_mode.dart';
import 'settings_value_row.dart';
import 'sku_blacklist_screen.dart';
import '../services/barcode_candidate_policy.dart';

class CourierPickerTile extends StatelessWidget {
  const CourierPickerTile({
    super.key,
    required this.rules,
    required this.onChanged,
  });
  final CourierRules rules;
  final ValueChanged<CourierRules> onChanged;

  @override
  Widget build(BuildContext context) {
    final names = [
      if (rules.enabled) '自定义',
      for (final c in couriers)
        if (rules.ids.contains(c.id)) c.name,
    ];
    return SettingsValueRow(
      title: '选择快递',
      subtitle: names.isEmpty ? '未选择面单规则' : names.join('、'),
      subtitleLines: 1,
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () async {
        final result = await Navigator.push<CourierRules>(
          context,
          MaterialPageRoute(builder: (_) => _CourierPicker(rules)),
        );
        if (result != null && context.mounted) onChanged(result);
      },
    );
  }
}

class _CourierPicker extends StatefulWidget {
  const _CourierPicker(this.rules);
  final CourierRules rules;
  @override
  State<_CourierPicker> createState() => _CourierPickerState();
}

class _CourierPickerState extends State<_CourierPicker> {
  late final ids = {...widget.rules.ids};
  late String custom = widget.rules.custom;
  late bool enabled = widget.rules.enabled;
  String sample = '';

  Widget group(bool overseas) {
    final items = couriers.where((c) => c.overseas == overseas);
    final selected = items.where((c) => ids.contains(c.id)).length;
    final all = selected == items.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              overseas ? Icons.public_rounded : Icons.local_shipping_outlined,
              size: 20,
            ),
            const SizedBox(width: 8),
            Text(
              overseas ? '海外快递' : '国内快递',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(width: 8),
            Text(
              '$selected / ${items.length}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() {
                final keys = items.map((c) => c.id);
                all ? ids.removeAll(keys) : ids.addAll(keys);
              }),
              child: Text(all ? '清空' : '全选'),
            ),
          ],
        ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            for (final c in items)
              FilterChip(
                label: Text(c.name),
                selected: ids.contains(c.id),
                onSelected: (v) => setState(() {
                  v ? ids.add(c.id) : ids.remove(c.id);
                }),
              ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final rules = CourierRules(
      ids: ids,
      enabled: enabled,
      custom: custom,
      scanProducts: widget.rules.scanProducts,
      blockedSku: widget.rules.blockedSku,
    );
    final invalid = enabled && CourierRules.compile(custom) == null;
    final code = BarcodeCandidatePolicy.normalize(sample);
    final result =
        BarcodeCandidatePolicy.mobileCommandFor(code, rules: rules) != null
        ? '操作指令'
        : rules.customMatches(code)
        ? '自定义条码'
        : BarcodeCandidatePolicy.inferredProduct(code)
        ? '商品条码'
        : couriers
              .where((c) => ids.contains(c.id) && c.matches(code))
              .map((c) => c.name)
              .join('、');
    return Scaffold(
      appBar: AppBar(
        title: const Text('选择快递'),
        actions: [
          TextButton(
            onPressed: invalid ? null : () => Navigator.pop(context, rules),
            child: const Text('保存'),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 32),
          children: [
            group(false),
            const Divider(height: 28),
            group(true),
            const Divider(height: 28),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                '自定义条码',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
              ),
              subtitle: const Text('优先匹配，关闭后保留规则'),
              value: enabled,
              onChanged: (v) => setState(() => enabled = v),
            ),
            if (enabled)
              TextFormField(
                initialValue: custom,
                onChanged: (v) => setState(() => custom = v),
                autocorrect: false,
                decoration: InputDecoration(
                  labelText: '正则表达式',
                  hintText: r'例如 ^AB\d{6}$',
                  border: const OutlineInputBorder(),
                  errorText: invalid ? '请输入有效且不匹配空文本的规则' : null,
                ),
              ),
            const SizedBox(height: 20),
            TextField(
              autocorrect: false,
              onChanged: (v) => setState(() => sample = v),
              decoration: InputDecoration(
                prefixIcon: const Icon(Icons.qr_code_scanner),
                labelText: '输入单号试匹配',
                border: const OutlineInputBorder(),
                helperMaxLines: 4,
                helperText: code.isEmpty
                    ? '部分号段可能匹配多家快递'
                    : result.isEmpty
                    ? '未匹配所选规则'
                    : '匹配到 $result',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class WorkModeFlow extends StatelessWidget {
  const WorkModeFlow(this.mode, {super.key});

  final WorkMode mode;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    Widget step(IconData icon, String title) => Expanded(
      child: Column(
        children: [
          Icon(icon, color: colors.primary),
          const SizedBox(height: 6),
          Text(
            title,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.labelMedium,
          ),
        ],
      ),
    );
    final steps = switch (mode) {
      WorkMode.continuousScan => [
        step(Icons.qr_code_scanner_rounded, '扫面单开录'),
        step(Icons.skip_next_rounded, '扫下一单'),
        step(Icons.video_call_outlined, '保存并换单'),
      ],
      WorkMode.sameCodeStop => [
        step(Icons.qr_code_scanner_rounded, '扫面单开录'),
        step(Icons.replay_rounded, '再扫同一单'),
        step(Icons.task_alt_rounded, '停录保存'),
      ],
      WorkMode.recordThenScan => [
        step(Icons.inventory_2_outlined, '扫商品开录'),
        step(Icons.videocam_outlined, '可追加商品'),
        step(Icons.task_alt_rounded, '扫面单保存'),
      ],
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.primaryContainer.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 6),
        child: Row(
          children: [
            for (final (index, item) in steps.indexed) ...[
              if (index > 0)
                Icon(Icons.arrow_forward_rounded, size: 16, color: colors.outline),
              item,
            ],
          ],
        ),
      ),
    );
  }
}

class ProductScanSettings extends StatelessWidget {
  const ProductScanSettings({
    super.key,
    required this.rules,
    required this.onChanged,
  });
  final CourierRules rules;
  final ValueChanged<CourierRules> onChanged;

  @override
  Widget build(BuildContext context) {
    final divider = Divider(
      height: 1,
      thickness: 1,
      color: Theme.of(context).colorScheme.outlineVariant,
    );
    return Column(
      children: [
        divider,
        SettingsValueRow(
          title: 'SKU 黑名单',
          subtitle: '已设置 ${rules.blockedSku.length} 条规则',
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () async {
            final result = await Navigator.push<List<SkuRule>>(
              context,
              MaterialPageRoute(
                builder: (_) => SkuBlacklistScreen(initial: rules.blockedSku),
              ),
            );
            if (result != null && context.mounted) {
              onChanged(rules.withProducts(filter: result));
            }
          },
        ),
        divider,
        SettingsValueRow(
          title: '识别商品条码',
          subtitle: '相机也能扫 EAN、UPC 和 ITF',
          trailing: Switch(
            value: rules.scanProducts,
            onChanged: (v) => onChanged(rules.withProducts(scan: v)),
          ),
          onTap: () => onChanged(rules.withProducts(scan: !rules.scanProducts)),
        ),
      ],
    );
  }
}
