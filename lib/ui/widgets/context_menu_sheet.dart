import 'package:flutter/material.dart';

Future<T?> showContextMenuSheet<T>(
  BuildContext context,
  WidgetBuilder builder,
) =>
    showModalBottomSheet<T>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      constraints:
          BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.9),
      builder: builder,
    );

class ContextMenuSheet extends StatelessWidget {
  const ContextMenuSheet({
    super.key,
    required this.header,
    required this.actions,
  });

  final ContextMenuHeader header;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.only(bottom: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: header,
              ),
              const Divider(height: 1),
              ...actions,
            ],
          ),
        ),
      );
}

class ContextMenuHeader extends StatelessWidget {
  const ContextMenuHeader({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        if (leading != null) ...[
          leading!,
          const SizedBox(width: 16),
        ],
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(title,
                  style: theme.textTheme.titleMedium,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis),
              if (subtitle != null) ...[
                const SizedBox(height: 4),
                Text(
                  subtitle!,
                  style: theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class ContextMenuOption<T> extends StatelessWidget {
  const ContextMenuOption({
    super.key,
    required this.value,
    required this.icon,
    required this.label,
    this.enabled = true,
    this.destructive = false,
    this.selected = false,
  });

  final T value;
  final IconData icon;
  final String label;
  final bool enabled;
  final bool destructive;
  final bool selected;

  @override
  Widget build(BuildContext context) => ListTile(
        leading: Icon(icon),
        title: Text(label),
        trailing: selected ? const Icon(Icons.check) : null,
        iconColor: destructive ? Theme.of(context).colorScheme.error : null,
        enabled: enabled,
        selected: selected,
        onTap: enabled ? () => Navigator.pop(context, value) : null,
      );
}
