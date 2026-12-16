import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/services/smart_playlists.dart';
import 'package:flutter/material.dart';

/// Personal build: create, edit, refresh and delete smart playlists.
class SmartPlaylistsScreen extends StatefulWidget {
  const SmartPlaylistsScreen({super.key});

  @override
  State<SmartPlaylistsScreen> createState() => _SmartPlaylistsScreenState();
}

class _SmartPlaylistsScreenState extends State<SmartPlaylistsScreen> {
  List<SmartPlaylist>? _playlists;
  final Set<String> _busy = {};

  @override
  void initState() {
    super.initState();
    SmartPlaylists.load().then((value) {
      if (mounted) setState(() => _playlists = value);
    });
  }

  Future<void> _save() => SmartPlaylists.save(_playlists!);

  Future<void> _refresh(SmartPlaylist sp) async {
    setState(() => _busy.add(sp.key));
    try {
      final count = await SmartPlaylists.refresh(sp);
      await _save();
      GlobalSnackbar.message((_) => "${sp.name} updated: $count songs");
    } catch (e) {
      GlobalSnackbar.message((_) => "Couldn't update ${sp.name}. Is the server reachable? ($e)");
    } finally {
      if (mounted) setState(() => _busy.remove(sp.key));
    }
  }

  Future<void> _edit([SmartPlaylist? existing]) async {
    final result = await showDialog<SmartPlaylist>(
      context: context,
      builder: (_) => _SmartPlaylistDialog(existing: existing),
    );
    if (result == null) return;
    setState(() {
      if (existing == null) _playlists!.add(result);
    });
    await _save();
    await _refresh(result);
  }

  Future<void> _delete(SmartPlaylist sp) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text("Remove ${sp.name}?"),
        content: const Text(
          "Homeplay will stop updating it. The playlist itself stays on your Jellyfin server, so delete it there too if you don't want it.",
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text("Cancel")),
          TextButton(onPressed: () => Navigator.pop(context, true), child: const Text("Remove")),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _playlists!.remove(sp));
    await _save();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text("Smart playlists")),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _playlists == null ? null : () => _edit(),
        icon: const Icon(Icons.add),
        label: const Text("New"),
      ),
      body: _playlists == null
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.only(bottom: 96),
              children: [
                const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    "Smart playlists are real playlists on your Jellyfin server that Homeplay refills from your rules "
                    "every 12 hours. Download one like any playlist and the downloads stay up to date. "
                    "They also appear in Android Auto.",
                  ),
                ),
                if (_playlists!.isEmpty)
                  const ListTile(title: Text("No smart playlists yet"), subtitle: Text("Tap New to make one")),
                for (final sp in _playlists!)
                  ListTile(
                    leading: const Icon(Icons.auto_awesome),
                    title: Text(sp.name),
                    subtitle: Text(sp.description),
                    onTap: () => _edit(sp),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _busy.contains(sp.key)
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                              )
                            : IconButton(
                                tooltip: "Update now",
                                icon: const Icon(Icons.refresh),
                                onPressed: () => _refresh(sp),
                              ),
                        IconButton(
                          tooltip: "Remove",
                          icon: const Icon(Icons.delete_outline),
                          onPressed: () => _delete(sp),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}

class _SmartPlaylistDialog extends StatefulWidget {
  const _SmartPlaylistDialog({this.existing});
  final SmartPlaylist? existing;

  @override
  State<_SmartPlaylistDialog> createState() => _SmartPlaylistDialogState();
}

class _SmartPlaylistDialogState extends State<_SmartPlaylistDialog> {
  static const _decades = [null, 1950, 1960, 1970, 1980, 1990, 2000, 2010, 2020];
  static const _limits = [25, 50, 100, 200];

  late final TextEditingController _name;
  late final TextEditingController _genre;
  late SmartSort _sort;
  late bool _favouritesOnly;
  late bool _unplayedOnly;
  int? _decade;
  late int _limit;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _name = TextEditingController(text: e?.name ?? "");
    _genre = TextEditingController(text: e?.genre ?? "");
    _sort = e?.sort ?? SmartSort.mostPlayed;
    _favouritesOnly = e?.favouritesOnly ?? false;
    _unplayedOnly = e?.unplayedOnly ?? false;
    _decade = e?.decade;
    _limit = e?.limit ?? 50;
  }

  @override
  void dispose() {
    _name.dispose();
    _genre.dispose();
    super.dispose();
  }

  String _decadeLabel(int? d) => d == null ? "Any year" : "${d}s";

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? "New smart playlist" : "Edit smart playlist"),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _name,
              decoration: const InputDecoration(labelText: "Name", hintText: "e.g. 80s I haven't heard lately"),
              textCapitalization: TextCapitalization.sentences,
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<SmartSort>(
              value: _sort,
              decoration: const InputDecoration(labelText: "Pick songs by"),
              items: SmartSort.values.map((s) => DropdownMenuItem(value: s, child: Text(s.label))).toList(),
              onChanged: (v) => setState(() => _sort = v ?? _sort),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int?>(
              value: _decade,
              decoration: const InputDecoration(labelText: "Decade"),
              items: _decades.map((d) => DropdownMenuItem(value: d, child: Text(_decadeLabel(d)))).toList(),
              onChanged: (v) => setState(() => _decade = v),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _genre,
              decoration: const InputDecoration(labelText: "Genre (optional)", hintText: "e.g. Rock"),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              value: _limits.contains(_limit) ? _limit : 50,
              decoration: const InputDecoration(labelText: "Number of songs"),
              items: _limits.map((n) => DropdownMenuItem(value: n, child: Text("$n"))).toList(),
              onChanged: (v) => setState(() => _limit = v ?? _limit),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text("Favourites only"),
              value: _favouritesOnly,
              onChanged: (v) => setState(() => _favouritesOnly = v),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text("Never played only"),
              value: _unplayedOnly,
              onChanged: (v) => setState(() => _unplayedOnly = v),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text("Cancel")),
        TextButton(
          onPressed: () {
            final name = _name.text.trim();
            if (name.isEmpty) return;
            final sp =
                widget.existing ?? SmartPlaylist(key: SmartPlaylists.newKey(), name: name);
            sp
              ..name = name
              ..sort = _sort
              ..decade = _decade
              ..genre = _genre.text.trim().isEmpty ? null : _genre.text.trim()
              ..limit = _limit
              ..favouritesOnly = _favouritesOnly
              ..unplayedOnly = _unplayedOnly;
            Navigator.pop(context, sp);
          },
          child: const Text("Save"),
        ),
      ],
    );
  }
}
