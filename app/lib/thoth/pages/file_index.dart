import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:omi/backend/preferences.dart';
import 'package:omi/thoth/pages/files_page.dart';

class FileIndexPage extends StatelessWidget {
  const FileIndexPage({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Files')),
    body: ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const PhoneIndex(),
        const Divider(height: 40),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.devices),
          title: const Text('Shared devices'),
          subtitle: const Text('Browse, upload and transfer files'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => const FilesPage()),
          ),
        ),
      ],
    ),
  );
}

class PhoneIndex extends StatefulWidget {
  const PhoneIndex({super.key, this.owner});
  final String? owner;
  @override
  State<PhoneIndex> createState() => _PhoneIndexState();
}

class _PhoneIndexState extends State<PhoneIndex> {
  static const api = MethodChannel('com.thothcraft/file-index');
  late final String owner = widget.owner ?? SharedPreferencesUtil().uid;
  final query = TextEditingController();
  Timer? timer;
  int generation = 0;
  Map data = {};
  bool busy = false;
  String? error;
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  @override
  void dispose() {
    timer?.cancel();
    query.dispose();
    super.dispose();
  }

  Future<void> load([String action = 'search']) async {
    if (!mounted ||
        owner.isEmpty ||
        owner != (widget.owner ?? SharedPreferencesUtil().uid))
      return;
    timer?.cancel();
    final epoch = ++generation;
    final args = {'owner': owner, 'query': query.text};
    setState(() {
      error = null;
      busy = action != 'search';
    });
    try {
      if (action != 'search') await api.invokeMethod<dynamic>(action, args);
      final result = await api.invokeMapMethod<String, dynamic>('search', args);
      if (mounted &&
          generation == epoch &&
          owner == (widget.owner ?? SharedPreferencesUtil().uid))
        setState(() => data = result ?? {});
    } catch (_) {
      if (mounted && generation == epoch)
        setState(() => error = 'Could not read the index. Try another folder.');
    } finally {
      if (mounted && generation == epoch) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final indexed = (data['updated'] ?? 0) > 0;
    final items =
        (data['results'] as List?)?.cast<String>() ?? const <String>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('This phone', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 10),
        const Text(
          'Choose one folder. Only file names and relative paths are saved on this phone, up to three subfolders deep. Choosing again replaces the index.',
        ),
        const SizedBox(height: 18),
        if (indexed)
          Text(
            "${data['count']} files indexed${data['limited'] == true ? ' · Limit reached' : ''}",
          ),
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        Wrap(
          spacing: 12,
          children: [
            OutlinedButton.icon(
              onPressed: busy ? null : () => load('choose'),
              icon: const Icon(Icons.folder_open_outlined),
              label: Text(indexed ? 'Reindex folder' : 'Choose folder'),
            ),
            if (indexed)
              TextButton(
                onPressed: busy
                    ? null
                    : () {
                        query.clear();
                        load('clear');
                      },
                child: const Text('Clear index'),
              ),
          ],
        ),
        if (indexed) ...[
          TextField(
            enabled: !busy,
            controller: query,
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: 'Find a file or folder',
            ),
            onChanged: (_) {
              timer?.cancel();
              timer = Timer(const Duration(milliseconds: 180), load);
            },
          ),
          if (query.text.trim().isNotEmpty && items.isEmpty)
            const Text('No matches'),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: SelectableText(item),
            ),
        ],
      ],
    );
  }
}
