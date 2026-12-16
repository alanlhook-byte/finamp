import 'dart:convert';

import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:finamp/services/finamp_settings_helper.dart';
import 'package:finamp/services/finamp_user_helper.dart';
import 'package:finamp/services/jellyfin_api_helper.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _logger = Logger("SmartPlaylists");

/// How a smart playlist picks and orders its songs.
enum SmartSort {
  mostPlayed("Most played"),
  leastRecentlyPlayed("Not played for a while"),
  recentlyAdded("Recently added"),
  random("Random");

  const SmartSort(this.label);
  final String label;
}

/// A rule-based playlist. Homeplay keeps a real Jellyfin playlist in step with the rules, so it can be
/// downloaded (and stays downloaded as it changes), and it shows up in Android Auto like any other playlist.
class SmartPlaylist {
  SmartPlaylist({
    required this.key,
    required this.name,
    this.sort = SmartSort.mostPlayed,
    this.favouritesOnly = false,
    this.unplayedOnly = false,
    this.decade,
    this.genre,
    this.limit = 50,
    this.playlistId,
    this.lastRefreshed,
  });

  final String key;
  String name;
  SmartSort sort;
  bool favouritesOnly;
  bool unplayedOnly;

  /// First year of the decade, e.g. 1980 for the 80s. Null means any year.
  int? decade;

  /// Genre name to match (case-insensitive, partial). Null or empty means any genre.
  String? genre;
  int limit;

  /// The Jellyfin playlist this smart playlist writes to.
  String? playlistId;
  DateTime? lastRefreshed;

  String get description {
    final parts = <String>[sort.label];
    if (decade != null) parts.add("${decade! % 100 == 0 ? decade : decade! % 100}s");
    if (genre != null && genre!.isNotEmpty) parts.add(genre!);
    if (favouritesOnly) parts.add("favourites");
    if (unplayedOnly) parts.add("never played");
    parts.add("$limit songs");
    return parts.join(" · ");
  }

  Map<String, dynamic> toJson() => {
    "key": key,
    "name": name,
    "sort": sort.name,
    "favouritesOnly": favouritesOnly,
    "unplayedOnly": unplayedOnly,
    "decade": decade,
    "genre": genre,
    "limit": limit,
    "playlistId": playlistId,
    "lastRefreshed": lastRefreshed?.toIso8601String(),
  };

  factory SmartPlaylist.fromJson(Map<String, dynamic> json) => SmartPlaylist(
    key: json["key"] as String,
    name: json["name"] as String,
    sort: SmartSort.values.firstWhere((s) => s.name == json["sort"], orElse: () => SmartSort.mostPlayed),
    favouritesOnly: json["favouritesOnly"] as bool? ?? false,
    unplayedOnly: json["unplayedOnly"] as bool? ?? false,
    decade: json["decade"] as int?,
    genre: json["genre"] as String?,
    limit: json["limit"] as int? ?? 50,
    playlistId: json["playlistId"] as String?,
    lastRefreshed: json["lastRefreshed"] == null ? null : DateTime.tryParse(json["lastRefreshed"] as String),
  );
}

class SmartPlaylists {
  static const _key = "homeplay_smart_playlists_v1";
  static const refreshEvery = Duration(hours: 12);

  static Future<List<SmartPlaylist>> load() async {
    try {
      final raw = await SharedPreferencesAsync().getString(_key);
      if (raw == null) return [];
      return (jsonDecode(raw) as List).map((e) => SmartPlaylist.fromJson(Map<String, dynamic>.from(e as Map))).toList();
    } catch (e) {
      _logger.warning("Couldn't load smart playlists: $e");
      return [];
    }
  }

  static Future<void> save(List<SmartPlaylist> playlists) =>
      SharedPreferencesAsync().setString(_key, jsonEncode(playlists.map((p) => p.toJson()).toList()));

  static String newKey() => DateTime.now().microsecondsSinceEpoch.toString();

  /// Picks the songs for [sp] from the server.
  static Future<List<BaseItemDto>> pickTracks(SmartPlaylist sp) async {
    final api = GetIt.instance<JellyfinApiHelper>();
    final needsClientFilter = sp.decade != null || (sp.genre?.isNotEmpty ?? false);

    final filters = <String>[
      if (sp.unplayedOnly) "IsUnplayed",
      // "Most played" only makes sense for songs that have been played
      if (sp.sort == SmartSort.mostPlayed && !sp.unplayedOnly) "IsPlayed",
    ];

    final (sortBy, sortOrder) = switch (sp.sort) {
      SmartSort.mostPlayed => ("PlayCount,SortName", "Descending"),
      SmartSort.leastRecentlyPlayed => ("DatePlayed,SortName", "Ascending"),
      SmartSort.recentlyAdded => ("DateCreated,SortName", "Descending"),
      SmartSort.random => ("Random", "Ascending"),
    };

    final items =
        await api.getItems(
          includeItemTypes: "Audio",
          recursive: true,
          sortBy: sortBy,
          sortOrder: sortOrder,
          filters: filters.isEmpty ? null : filters.join(","),
          isFavorite: sp.favouritesOnly ? true : null,
          fields: "Genres,ProductionYear,PremiereDate",
          // Decade/genre are filtered here on the phone, so fetch a wider pool first
          limit: needsClientFilter ? 5000 : sp.limit,
        ) ??
        [];

    final genre = sp.genre?.trim().toLowerCase();
    final picked = items.where((track) {
      if (sp.decade != null) {
        final year = track.productionYear ?? DateTime.tryParse(track.premiereDate ?? "")?.year;
        if (year == null || year < sp.decade! || year > sp.decade! + 9) return false;
      }
      if (genre != null && genre.isNotEmpty) {
        if (!(track.genres ?? []).any((g) => g.toLowerCase().contains(genre))) return false;
      }
      return true;
    }).take(sp.limit).toList();

    return picked;
  }

  /// Rebuilds the Jellyfin playlist for [sp] and saves it. Returns the number of songs.
  static Future<int> refresh(SmartPlaylist sp) async {
    final api = GetIt.instance<JellyfinApiHelper>();
    final tracks = await pickTracks(sp);
    final ids = tracks.map((t) => t.id).toList();

    BaseItemDto? playlist;
    if (sp.playlistId != null) {
      try {
        playlist = await api.getItemById(BaseItemId(sp.playlistId!));
      } catch (_) {
        playlist = null; // deleted on the server; make a new one
      }
    }

    if (playlist == null) {
      final userId = GetIt.instance<FinampUserHelper>().currentUser?.id;
      final response = await api.createNewPlaylist(
        NewPlaylist(name: sp.name, ids: ids, userId: userId, mediaType: "Audio", isPublic: false),
      );
      sp.playlistId = response.id?.raw;
    } else {
      // Clear and refill, keeping the same playlist so downloads and the car keep pointing at it
      final current = await api.getItems(parentItem: playlist, includeItemTypes: "Audio") ?? [];
      final entryIds = current.map((t) => t.playlistItemId).nonNulls.toList();
      for (var i = 0; i < entryIds.length; i += 100) {
        await api.removeItemsFromPlaylist(
          playlistId: playlist.id,
          entryIds: entryIds.sublist(i, i + 100 > entryIds.length ? entryIds.length : i + 100),
        );
      }
      if (ids.isNotEmpty) await api.addItemstoPlaylist(playlistId: playlist.id, ids: ids);

      // If this playlist is downloaded, bring the downloads up to date now
      try {
        final downloads = GetIt.instance<DownloadsService>();
        final stub = DownloadStub.fromItem(type: DownloadItemType.collection, item: playlist);
        if (downloads.getStatus(stub, null).isRequired) {
          await downloads.resync(stub, null);
        }
      } catch (e) {
        _logger.warning("Couldn't resync downloads for ${sp.name}: $e");
      }
    }

    sp.lastRefreshed = DateTime.now();
    _logger.info("Refreshed smart playlist ${sp.name}: ${ids.length} songs");
    return ids.length;
  }

  /// Called once after startup: refreshes any smart playlist older than [refreshEvery].
  static Future<void> refreshDueInBackground() async {
    await Future<void>.delayed(const Duration(seconds: 30));
    if (FinampSettingsHelper.finampSettings.isOffline) return;
    if (GetIt.instance<FinampUserHelper>().currentUser == null) return;

    final playlists = await load();
    var changed = false;
    for (final sp in playlists) {
      final due = sp.lastRefreshed == null || DateTime.now().difference(sp.lastRefreshed!) > refreshEvery;
      if (!due) continue;
      try {
        await refresh(sp);
        changed = true;
      } catch (e) {
        _logger.warning("Auto refresh of ${sp.name} failed: $e");
      }
    }
    if (changed) await save(playlists);
  }
}
