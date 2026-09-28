import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../app/theme.dart';
import '../../widgets/app_dialogs.dart';

/// Pretty-printed, searchable, copyable JSON (docker inspect output).
class JsonViewScreen extends StatefulWidget {
  const JsonViewScreen({super.key, required this.title, required this.json});

  final String title;
  final Object? json;

  @override
  State<JsonViewScreen> createState() => _JsonViewScreenState();
}

class _JsonViewScreenState extends State<JsonViewScreen> {
  late final List<String> _lines;
  final TextEditingController _search = TextEditingController();
  bool _searching = false;

  @override
  void initState() {
    super.initState();
    _lines =
        const JsonEncoder.withIndent('  ').convert(widget.json).split('\n');
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final needle = _search.text.trim().toLowerCase();
    final highlight = Theme.of(context).colorScheme.primaryContainer;
    return Scaffold(
      appBar: AppBar(
        title: _searching
            ? TextField(
                controller: _search,
                autofocus: true,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(
                  hintText: 'Highlight text',
                  border: InputBorder.none,
                ),
              )
            : Text(widget.title),
        actions: [
          IconButton(
            icon: Icon(_searching ? Icons.search_off : Icons.search),
            onPressed: () => setState(() {
              _searching = !_searching;
              if (!_searching) _search.clear();
            }),
          ),
          IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _lines.join('\n')));
              if (context.mounted) showMessage(context, 'Copied.');
            },
          ),
        ],
      ),
      body: SelectionArea(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: 1400,
            child: ListView.builder(
              padding: const EdgeInsets.all(8),
              itemCount: _lines.length,
              itemBuilder: (context, index) {
                final line = _lines[index];
                final hit =
                    needle.isNotEmpty && line.toLowerCase().contains(needle);
                return Container(
                  color: hit ? highlight : null,
                  child: Text(line, style: AppTheme.mono, softWrap: false),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
