import 'dart:io';
import 'package:flutter/material.dart';
import 'translation_memory.dart';

class MemoryDialog extends StatefulWidget {
  const MemoryDialog({
    super.key,
    required this.memory,
    required this.series,
    required this.allowed,
    this.japanese = '',
    this.english = '',
  });
  final SeriesMemory memory;
  final String series, japanese, english;
  final bool Function() allowed;
  @override
  State<MemoryDialog> createState() => _MemoryState();
}

class _MemoryState extends State<MemoryDialog> {
  SeriesMemory get memory => widget.memory;
  String query = '', error = '';
  bool edited = false;
  Future<void> edit({MemoryEntry? original, bool usePage = false}) async {
    final result = await showDialog<MemoryEntry>(
      context: context,
      builder: (_) => _EntryDialog(
        original: original,
        source: usePage ? widget.japanese : '',
        target: usePage ? widget.english : '',
      ),
    );
    if (!mounted || result == null || !widget.allowed()) return;
    if (original?.id != result.id && memory.entries.containsKey(result.id)) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Replace this series entry?'),
          content: Text(memory.entries[result.id]!.target),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Replace'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted || !widget.allowed()) return;
    }
    setState(() {
      if (original != null) memory.entries.remove(original.id);
      memory.entries[result.id] = result;
      edited = true;
    });
  }

  void save() {
    if (!widget.allowed()) return;
    try {
      memory.save();
      Navigator.pop(context, true);
    } on FormatException catch (e) {
      setState(() => error = e.message);
    } on FileSystemException {
      setState(
        () => error =
            'Could not save series memory. Check folder access and free space.',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final items = memory.entries.values
        .where((e) => '${e.source} ${e.target}'.toLowerCase().contains(query))
        .toList()
        .reversed
        .toList();
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
      title: const Text('Series memory'),
      content: SizedBox(
        width: 550,
        height: 490,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: ListView(
                children: [
                  Text(
                    widget.series,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'These choices apply to new translations across this series on this PC. Saved pages stay as you approved them.',
                  ),
                  const SizedBox(height: 15),
                  DropdownButtonFormField<Honorifics>(
                    isExpanded: true,
                    initialValue: memory.honorifics,
                    decoration: const InputDecoration(
                      labelText: 'Honorifics',
                      border: OutlineInputBorder(),
                    ),
                    items: [
                      for (final option in Honorifics.values)
                        DropdownMenuItem(
                          value: option,
                          child: Text(
                            option.label,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) => setState(() {
                      memory.honorifics = v!;
                      edited = true;
                    }),
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton.tonalIcon(
                        onPressed: () => edit(),
                        icon: const Icon(Icons.add),
                        label: const Text('Add entry'),
                      ),
                      if (widget.japanese.isNotEmpty &&
                          widget.english.isNotEmpty &&
                          widget.japanese.length <= 2000 &&
                          widget.english.length <= 3000)
                        OutlinedButton(
                          onPressed: () => edit(usePage: true),
                          child: const Text('Use current draft'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (memory.entries.isEmpty)
                    const Text(
                      'Start with a character name or a recurring line. You can also add notes on how characters speak to each other.',
                    ),
                  if (memory.entries.isNotEmpty)
                    TextField(
                      onChanged: (v) =>
                          setState(() => query = v.trim().toLowerCase()),
                      decoration: const InputDecoration(
                        prefixIcon: Icon(Icons.search),
                        hintText: 'Find an entry',
                      ),
                    ),
                  for (final item in items)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      onTap: () => edit(original: item),
                      title: Text(
                        item.source,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        '${item.kind.label} · ${item.target}',
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: 'Remove entry',
                        icon: const Icon(Icons.delete_outline),
                        onPressed: () => setState(() {
                          memory.entries.remove(item.id);
                          edited = true;
                        }),
                      ),
                    ),
                  if (items.isEmpty && query.isNotEmpty)
                    const Text('No matches.'),
                ],
              ),
            ),
            if (error.isNotEmpty)
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(edited ? 'Cancel' : 'Close'),
        ),
        FilledButton(
          onPressed: edited ? save : null,
          child: const Text('Save memory'),
        ),
      ],
    );
  }
}

class _EntryDialog extends StatefulWidget {
  const _EntryDialog({
    this.original,
    required this.source,
    required this.target,
  });
  final MemoryEntry? original;
  final String source, target;
  @override
  State<_EntryDialog> createState() => _EntryState();
}

class _EntryState extends State<_EntryDialog> {
  late MemoryKind kind =
      widget.original?.kind ??
      (widget.source.isEmpty ? MemoryKind.name : MemoryKind.phrase);
  late final source = TextEditingController(
    text: widget.original?.source ?? widget.source,
  );
  late final target = TextEditingController(
    text: widget.original?.target ?? widget.target,
  );
  String error = '';
  @override
  void dispose() {
    source.dispose();
    target.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final phrase = kind == MemoryKind.phrase;
    final hint = switch (kind) {
      MemoryKind.name =>
        'Use the base name without an honorific. Add a separate entry for each nickname.',
      MemoryKind.term =>
        'Use the spelling you want for this place, ability or special term.',
      MemoryKind.phrase =>
        'Reuse this English text whenever the entire Japanese line matches.',
      MemoryKind.voice =>
        'Describe how this character speaks, such as formal with strangers.',
      MemoryKind.relationship =>
        'Describe the relationship, such as the older sister of Ren.',
    };
    return AlertDialog(
      title: Text(widget.original == null ? 'Add entry' : 'Edit entry'),
      content: SizedBox(
        width: 430,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<MemoryKind>(
                initialValue: kind,
                isExpanded: true,
                items: [
                  for (final k in MemoryKind.values)
                    DropdownMenuItem(
                      value: k,
                      child: Text(k.label, overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: (v) => setState(() => kind = v!),
              ),
              const SizedBox(height: 12),
              Text(hint),
              const SizedBox(height: 16),
              TextField(
                controller: source,
                maxLines: phrase ? 4 : 1,
                minLines: 1,
                maxLength: phrase ? 2000 : 100,
                decoration: InputDecoration(
                  labelText: phrase
                      ? 'Japanese dialogue'
                      : 'Japanese name or term',
                  border: const OutlineInputBorder(),
                ),
              ),
              TextField(
                controller: target,
                maxLines: phrase ? 5 : 3,
                minLines: 1,
                maxLength: phrase ? 3000 : 180,
                decoration: InputDecoration(
                  labelText:
                      kind == MemoryKind.voice ||
                          kind == MemoryKind.relationship
                      ? 'Context for the translator'
                      : 'Preferred English',
                  border: const OutlineInputBorder(),
                ),
              ),
              if (error.isNotEmpty) Text(error),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            try {
              Navigator.pop(
                context,
                MemoryEntry(kind, source.text, target.text),
              );
            } on FormatException catch (e) {
              setState(() => error = e.message);
            }
          },
          child: const Text('Done'),
        ),
      ],
    );
  }
}
