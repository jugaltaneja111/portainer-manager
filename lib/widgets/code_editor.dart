import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/theme.dart';

/// A plain monospace editor for compose files: Tab inserts two spaces, and a
/// small toolbar indents or outdents the current line (phones have no Tab).
class CodeEditor extends StatefulWidget {
  const CodeEditor({
    super.key,
    required this.controller,
    this.minLines = 16,
    this.readOnly = false,
    this.hintText,
  });

  final TextEditingController controller;
  final int minLines;
  final bool readOnly;
  final String? hintText;

  @override
  State<CodeEditor> createState() => _CodeEditorState();
}

class _CodeEditorState extends State<CodeEditor> {
  final FocusNode _focus = FocusNode();

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _insert(String text) {
    final value = widget.controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final updated =
        value.text.replaceRange(selection.start, selection.end, text);
    widget.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: selection.start + text.length),
    );
  }

  void _outdent() {
    final value = widget.controller.value;
    final offset = value.selection.isValid ? value.selection.start : 0;
    final lineStart = value.text.lastIndexOf('\n', offset - 1) + 1;
    var remove = 0;
    while (remove < 2 &&
        lineStart + remove < value.text.length &&
        value.text[lineStart + remove] == ' ') {
      remove++;
    }
    if (remove == 0) return;
    widget.controller.value = TextEditingValue(
      text: value.text.replaceRange(lineStart, lineStart + remove, ''),
      selection: TextSelection.collapsed(
        offset: (offset - remove).clamp(lineStart, value.text.length),
      ),
    );
  }

  /// Keeps the previous line's indentation after Enter.
  void _newlineWithIndent() {
    final value = widget.controller.value;
    final offset = value.selection.isValid ? value.selection.start : 0;
    final lineStart = value.text.lastIndexOf('\n', offset - 1) + 1;
    final line = value.text.substring(lineStart, offset);
    var indent = RegExp(r'^ *').firstMatch(line)!.group(0)!;
    if (line.trimRight().endsWith(':')) indent += '  ';
    _insert('\n$indent');
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!widget.readOnly)
          Row(
            children: [
              IconButton(
                tooltip: 'Indent',
                icon: const Icon(Icons.format_indent_increase),
                onPressed: () => _insert('  '),
              ),
              IconButton(
                tooltip: 'Outdent',
                icon: const Icon(Icons.format_indent_decrease),
                onPressed: _outdent,
              ),
              IconButton(
                tooltip: 'List item',
                icon: const Icon(Icons.format_list_bulleted),
                onPressed: () => _insert('- '),
              ),
              IconButton(
                tooltip: 'Paste',
                icon: const Icon(Icons.content_paste),
                onPressed: () async {
                  final data = await Clipboard.getData(Clipboard.kTextPlain);
                  if (data?.text != null) _insert(data!.text!);
                },
              ),
            ],
          ),
        Container(
          decoration: BoxDecoration(
            border: Border.all(color: scheme.outlineVariant),
            borderRadius: BorderRadius.circular(6),
          ),
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.tab): () =>
                  _insert('  '),
              const SingleActivator(LogicalKeyboardKey.tab, shift: true):
                  _outdent,
              const SingleActivator(LogicalKeyboardKey.enter):
                  _newlineWithIndent,
            },
            child: TextField(
              controller: widget.controller,
              focusNode: _focus,
              readOnly: widget.readOnly,
              maxLines: null,
              minLines: widget.minLines,
              keyboardType: TextInputType.multiline,
              autocorrect: false,
              enableSuggestions: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              style: AppTheme.mono,
              decoration: InputDecoration(
                hintText: widget.hintText,
                border: InputBorder.none,
                contentPadding: const EdgeInsets.all(10),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
