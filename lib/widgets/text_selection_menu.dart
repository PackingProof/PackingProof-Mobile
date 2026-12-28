import 'package:flutter/material.dart';

/// 输入框统一使用 Flutter 自带的选择菜单。
///
/// Material 的 [SearchBar] 在 iOS 16 及以上默认返回 `SystemContextMenu`，
/// 也就是走引擎的 `showSystemContextMenu` → UIKit `UIEditMenuInteraction`。
/// 这条链在 UIKit 内部抛异常时会把 App 直接中止（崩溃点
/// `UIKitCore: 0x196a14000 + 3561892`，与更早的 `0x18d01f000 + 3563616`
/// 是同一条调用链），应用侧既拦不住也修不了。
///
/// 统一回落到 Flutter 自己的选择菜单：复制、粘贴、全选照常可用，但不再
/// 依赖系统编辑菜单的实现。
Widget buildFlutterTextSelectionMenu(
  BuildContext context,
  EditableTextState editableTextState,
) {
  return AdaptiveTextSelectionToolbar.editableText(
    editableTextState: editableTextState,
  );
}

/// SearchBar 无法关闭自动纠错。iOS 引擎用 autocorrect 同时控制纠错和
/// 拼写检查，单号无需这两项，尽量减少系统分词器对编码文本的分析。
Widget buildTrackingSearchBar(
  BuildContext context, {
  required Key key,
  required TextEditingController controller,
  required String hintText,
  required Widget leading,
  required List<Widget> trailing,
  FocusNode? focusNode,
  bool autoFocus = false,
  ValueChanged<String>? onSubmitted,
  ValueChanged<String>? onChanged,
}) {
  final theme = Theme.of(context);
  if (theme.platform != TargetPlatform.iOS) {
    return SearchBar(
      key: key,
      controller: controller,
      focusNode: focusNode,
      autoFocus: autoFocus,
      contextMenuBuilder: buildFlutterTextSelectionMenu,
      hintText: hintText,
      leading: leading,
      trailing: trailing,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
    );
  }
  return Material(
    color: theme.colorScheme.surfaceContainerLow,
    shape: const StadiumBorder(),
    elevation: 6,
    child: TextField(
      key: key,
      controller: controller,
      focusNode: focusNode,
      autofocus: autoFocus,
      autocorrect: false,
      enableSuggestions: false,
      smartDashesType: SmartDashesType.disabled,
      smartQuotesType: SmartQuotesType.disabled,
      contextMenuBuilder: buildFlutterTextSelectionMenu,
      onSubmitted: onSubmitted,
      onChanged: onChanged,
      decoration: InputDecoration(
        border: InputBorder.none,
        hintText: hintText,
        prefixIcon: leading,
        suffixIcon: Row(mainAxisSize: MainAxisSize.min, children: trailing),
        contentPadding: const EdgeInsets.symmetric(vertical: 16),
      ),
    ),
  );
}
