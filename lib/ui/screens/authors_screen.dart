import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../data/model/author.dart';
import '../../viewmodel/authors_viewmodel.dart';
import '../widgets/author_avatar.dart';
import '../widgets/context_menu_sheet.dart';
import 'artist_screen.dart';

enum _SubscriptionsMenuAction { import, clear }

enum _AuthorMenuAction { subscription, block }

class AuthorsScreen extends StatefulWidget {
  final bool blocked;

  const AuthorsScreen({super.key, this.blocked = false});

  @override
  State<AuthorsScreen> createState() => _AuthorsScreenState();
}

class _AuthorsScreenState extends State<AuthorsScreen> {
  bool _importing = false;

  Future<void> _showImportDialog() async {
    final username = await showDialog<String>(
      context: context,
      builder: (ctx) => const _ImportSubscriptionsDialog(),
    );
    if (username == null || username.isEmpty || !mounted) return;
    await _importSubscriptions(username);
  }

  Future<void> _importSubscriptions(String username) async {
    if (_importing) return;
    final vm = context.read<AuthorsViewModel>();
    setState(() => _importing = true);
    try {
      final result = await vm.importSubscriptions(username);
      if (!mounted) return;
      final message = result.added > 0
          ? 'Imported ${result.added} '
              '${result.added == 1 ? 'subscription' : 'subscriptions'}'
          : result.found == 0
              ? 'No subscriptions found for $username'
              : 'No new subscriptions to import';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    } catch (e) {
      if (!mounted) return;
      final message = e.toString().replaceFirst('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not import subscriptions: $message')),
      );
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _confirmClearSubscriptions() async {
    final vm = context.read<AuthorsViewModel>();
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear Subscriptions'),
        content: const Text(
            'Remove all subscriptions? Blocked artists will stay blocked.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    try {
      await vm.clearSubscriptions();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Subscriptions cleared')),
      );
    } catch (e) {
      if (!mounted) return;
      final message = e.toString().replaceFirst('Exception: ', '');
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not clear subscriptions: $message')),
      );
    }
  }

  Future<void> _showSubscriptionsOptions(bool canClear) async {
    final action = await showContextMenuSheet<_SubscriptionsMenuAction>(
      context,
      (_) => ContextMenuSheet(
        header: const ContextMenuHeader(title: 'Subscriptions'),
        actions: [
          const ContextMenuOption(
            value: _SubscriptionsMenuAction.import,
            icon: Icons.download_outlined,
            label: 'Import Subscriptions',
          ),
          ContextMenuOption(
            value: _SubscriptionsMenuAction.clear,
            icon: Icons.delete_sweep_outlined,
            label: 'Clear Subscriptions',
            enabled: canClear,
            destructive: true,
          ),
        ],
      ),
    );
    if (!mounted) return;
    switch (action) {
      case _SubscriptionsMenuAction.import:
        await _showImportDialog();
      case _SubscriptionsMenuAction.clear:
        await _confirmClearSubscriptions();
      case null:
        break;
    }
  }

  Future<void> _showAuthorActions(Author author) async {
    final action = await showContextMenuSheet<_AuthorMenuAction>(
      context,
      (_) => ContextMenuSheet(
        header: ContextMenuHeader(
          leading: AuthorAvatar(author: author.username, size: 56),
          title: author.name,
          subtitle: '@${author.username}',
        ),
        actions: [
          ContextMenuOption(
            value: _AuthorMenuAction.subscription,
            icon: author.subscribed
                ? Icons.person_remove_outlined
                : Icons.person_add_outlined,
            label: author.subscribed ? 'Unsubscribe' : 'Subscribe',
          ),
          ContextMenuOption(
            value: _AuthorMenuAction.block,
            icon: author.blocked ? Icons.lock_open_outlined : Icons.block,
            label: author.blocked ? 'Unblock' : 'Block',
            destructive: !author.blocked,
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    final vm = context.read<AuthorsViewModel>();
    try {
      switch (action) {
        case _AuthorMenuAction.subscription:
          await vm.setSubscribed(author, !author.subscribed);
        case _AuthorMenuAction.block:
          await vm.setBlocked(author, !author.blocked);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Could not save author preferences')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<AuthorsViewModel>();
    final authors = widget.blocked ? vm.blockedAuthors : vm.subscriptions;
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.blocked ? 'Blocked Artists' : 'Subscriptions'),
        actions: widget.blocked
            ? null
            : [
                IconButton(
                  icon: const Icon(Icons.more_vert),
                  tooltip: 'Subscriptions options',
                  onPressed: _importing
                      ? null
                      : () => _showSubscriptionsOptions(authors.isNotEmpty),
                ),
              ],
        bottom: _importing
            ? const PreferredSize(
                preferredSize: Size.fromHeight(3),
                child: LinearProgressIndicator(minHeight: 3),
              )
            : null,
      ),
      body: !vm.loaded
          ? Center(
              child: vm.error == null
                  ? const CircularProgressIndicator()
                  : TextButton(onPressed: vm.load, child: const Text('Retry')))
          : authors.isEmpty
              ? Center(
                  child: Text(widget.blocked
                      ? 'No blocked artists'
                      : 'Subscribe to authors from their audio pages'))
              : ListView.builder(
                  itemCount: authors.length,
                  itemBuilder: (context, index) {
                    final author = authors[index];
                    return ListTile(
                      leading: AuthorAvatar(author: author.username),
                      title: Text(author.name,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text('@${author.username}'),
                      trailing: IconButton(
                        icon: const Icon(Icons.more_vert),
                        tooltip: 'Actions for ${author.name}',
                        onPressed: () => _showAuthorActions(author),
                      ),
                      onTap: () => Navigator.push(
                          context,
                          MaterialPageRoute(
                            builder: (_) =>
                                ArtistScreen(authorUrl: author.audioUrl),
                          )),
                    );
                  },
                ),
    );
  }
}

class _ImportSubscriptionsDialog extends StatefulWidget {
  const _ImportSubscriptionsDialog();

  @override
  State<_ImportSubscriptionsDialog> createState() =>
      _ImportSubscriptionsDialogState();
}

class _ImportSubscriptionsDialogState
    extends State<_ImportSubscriptionsDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim();
    if (name.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Import Subscriptions'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        autocorrect: false,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(
          hintText: 'Enter your Newgrounds username...',
        ),
        onSubmitted: (_) => _submit(),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (_, value, __) => FilledButton(
            onPressed: value.text.trim().isEmpty ? null : _submit,
            child: const Text('Import'),
          ),
        ),
      ],
    );
  }
}
