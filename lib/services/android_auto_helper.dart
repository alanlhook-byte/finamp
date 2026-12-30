import 'package:audio_service/audio_service.dart';
import 'package:finamp/components/global_snackbar.dart';
import 'package:finamp/models/finamp_models.dart';
import 'package:finamp/models/jellyfin_models.dart';
import 'package:finamp/services/downloads_service.dart';
import 'package:get_it/get_it.dart';
import 'package:logging/logging.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'audio_service_helper.dart';
import 'finamp_settings_helper.dart';
import 'finamp_user_helper.dart';
import 'jellyfin_api_helper.dart';
import 'music_screen_provider.dart';
import 'queue_service.dart';

class AndroidAutoSearchQuery {
  String rawQuery;
  Map<String, dynamic>? extras;

  AndroidAutoSearchQuery(this.rawQuery, this.extras);
}

class AndroidAutoHelper {
  static final _androidAutoHelperLogger = Logger("AndroidAutoHelper");

  final _finampUserHelper = GetIt.instance<FinampUserHelper>();
  final _jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();
  final _downloadsService = GetIt.instance<DownloadsService>();

  // actively remembered search query because Android Auto doesn't give us the extras during a regular search (e.g. clicking the "Search Results" button on the player screen after a voice search)
  AndroidAutoSearchQuery? _lastSearchQuery;

  void setLastSearchQuery(AndroidAutoSearchQuery? searchQuery) {
    _lastSearchQuery = searchQuery;
  }

  AndroidAutoSearchQuery? get lastSearchQuery => _lastSearchQuery;

  Future<BaseItemDto?> getParentFromId(BaseItemId parentId) async {
    final downloadedParent = await _downloadsService.getCollectionInfo(id: parentId);
    if (downloadedParent != null) {
      return downloadedParent.baseItem;
    } else if (FinampSettingsHelper.finampSettings.isOffline) {
      return null;
    }

    return await _jellyfinApiHelper.getItemById(parentId);
  }

  Future<List<BaseItemDto>> getBaseItems(MediaItemId itemId) async {
    // limit amount so it doesn't crash / take forever on large libraries
    const onlineModeLimit = 250;
    const offlineModeLimit = 1000;

    final sortBy = FinampSettingsHelper.finampSettings.getTabSortBy(itemId.contentType);
    final sortOrder = FinampSettingsHelper.finampSettings.getSortOrder(itemId.contentType);

    // if we are in offline mode and in root parent/collection, display all matching downloaded parents
    if (FinampSettingsHelper.finampSettings.isOffline && itemId.parentType == MediaItemParentType.rootCollection) {
      List<BaseItemDto> baseItems = [];
      for (final downloadedParent in await _downloadsService.getAllCollections()) {
        if (baseItems.length >= offlineModeLimit) break;
        if (downloadedParent.baseItem != null && downloadedParent.baseItemType == itemId.contentType.itemType) {
          baseItems.add(downloadedParent.baseItem!);
        }
      }
      return sortItems(baseItems, sortBy, sortOrder);
    }

    // use downloaded parent only in offline mode
    // otherwise we only play downloaded tracks from albums/collections, not all of them
    // downloaded tracks will be played from device when resolving them to media items
    if (FinampSettingsHelper.finampSettings.isOffline && itemId.parentType == MediaItemParentType.collection) {
      if (itemId.contentType == ContentType.genres) {
        final genreBaseItem = await getParentFromId(itemId.itemId!);

        final List<BaseItemDto> genreAlbums = (await _downloadsService.getAllCollections(
          includeItemTypes: [BaseItemDtoType.album],
          relatedTo: genreBaseItem,
        )).toList().map((e) => e.baseItem).nonNulls.toList();
        genreAlbums.sort((a, b) => (a.premiereDate ?? "").compareTo(b.premiereDate ?? ""));
        return genreAlbums;
      } else if (itemId.contentType.isArtist) {
        final artistBaseItem = await getParentFromId(itemId.itemId!);

        final List<BaseItemDto> artistAlbums = (await _downloadsService.getAllCollections(
          includeItemTypes: [BaseItemDtoType.album],
          relatedTo: artistBaseItem,
        )).toList().map((e) => e.baseItem).nonNulls.toList();
        artistAlbums.sort((a, b) => (a.premiereDate ?? "").compareTo(b.premiereDate ?? ""));

        final List<BaseItemDto> allTracks = [];
        for (var album in artistAlbums) {
          allTracks.addAll(await _downloadsService.getCollectionTracks(album, playable: true));
        }
        return allTracks;
      } else {
        var downloadedParent = await _downloadsService.getCollectionInfo(id: itemId.itemId);
        if (downloadedParent != null && downloadedParent.baseItem != null) {
          final downloadedItems = await _downloadsService.getCollectionTracks(downloadedParent.baseItem!);
          if (downloadedItems.length >= offlineModeLimit) {
            downloadedItems.removeRange(offlineModeLimit, downloadedItems.length - 1);
          }

          // only sort items if we are not playing them
          return _isPlayable(contentType: itemId.contentType)
              ? downloadedItems
              : sortItems(downloadedItems, sortBy, sortOrder);
        }
      }
    }

    // fetch the online version if we can't get offline version

    // select the item type that each parent holds
    BaseItemDtoType includeItemTypes;
    if (itemId.parentType == MediaItemParentType.collection) {
      // if we are browsing a root library. e.g. browsing the list of all albums or artists
      switch (itemId.contentType) {
        case ContentType.albums:
          // get an album's tracks
          includeItemTypes = ContentType.tracks.itemType!;
          break;
        case ContentType.genericArtists:
        case ContentType.albumArtists:
        case ContentType.performingArtists:
          // get an artist's albums
          includeItemTypes = ContentType.albums.itemType!;
          break;
        case ContentType.playlists:
          // get a playlist's tracks
          includeItemTypes = ContentType.tracks.itemType!;
          break;
        case ContentType.genres:
          // get a genre's albums
          includeItemTypes = ContentType.albums.itemType!;
          break;
        default:
          // if we don't have one of these categories, we are probably dealing with stray tracks
          includeItemTypes = ContentType.tracks.itemType!;
          break;
      }
    } else {
      // get the root library
      includeItemTypes = itemId.contentType.itemType!;
    }

    // if parent id is defined, use that to get items.
    // otherwise, use the current view as fallback to ensure we get the correct items.
    final parentItem = itemId.parentType == MediaItemParentType.collection
        ? BaseItemDto(id: itemId.itemId!, type: itemId.contentType.itemType?.jellyfinName)
        : (itemId.contentType == ContentType.playlists ? null : _finampUserHelper.currentUser?.currentView);

    final items = await _jellyfinApiHelper.getItems(
      parentItem: parentItem,
      sortBy: includeItemTypes == BaseItemDtoType.track
          ? "ParentIndexNumber,IndexNumber,${sortBy.jellyfinName(itemId.contentType)}"
          : sortBy.jellyfinName(itemId.contentType),
      sortOrder: includeItemTypes == BaseItemDtoType.track ? null : sortOrder.toString(),
      includeItemTypes: includeItemTypes.jellyfinName,
      limit: onlineModeLimit,
    );
    return items ?? [];
  }

  Future<List<MediaItem>> getRecentItems() async {
    final queueService = GetIt.instance<QueueService>();
    //TODO this should ideally list recent queues (the restorable ones), or items from the home screen
    try {
      final recentItems = queueService.peekQueue(previous: 5);
      final List<MediaItem> recentMediaItems = [];
      for (final item in recentItems) {
        final mediaItem = await queueService.generateMediaItem(
          item.baseItem,
          parentType: MediaItemParentType.collection,
          isPlayable: _isPlayable,
        );
        recentMediaItems.add(mediaItem);
      }
      return recentMediaItems;
    } catch (err) {
      _androidAutoHelperLogger.severe("Error while getting recent items:", err);
      return [];
    }
  }

  Future<List<MediaItem>> searchItems(AndroidAutoSearchQuery searchQuery) async {
    final queueService = GetIt.instance<QueueService>();

    try {
      final searchFuture = Future.wait([
        _searchPlaylists(searchQuery, limit: 3),
        _searchTracks(searchQuery, limit: 5),
        _searchAlbums(searchQuery, limit: 5),
        _searchArtists(searchQuery, limit: 3),
        _searchGenres(searchQuery, limit: 3),
      ]);

      final [playlistResults, trackResults, albumResults, artistResults, genreResults] = await searchFuture;

      final List<BaseItemDto> allSearchResults = playlistResults
          .followedBy(trackResults)
          .followedBy(albumResults)
          .followedBy(artistResults)
          .followedBy(genreResults)
          .toList();

      final List<MediaItem> mediaItems = [];

      for (final item in allSearchResults) {
        final mediaItem = await queueService.generateMediaItem(
          item,
          parentType: MediaItemParentType.collection,
          parentId: item.parentId,
          isPlayable: _isPlayable,
        );

        // assign a group hint based on the item type, so Android Auto can group search results by type
        switch (item.type) {
          case "Audio":
            mediaItem.extras?["android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT"] =
                GlobalSnackbar.requireL10n.tracks;
            break;
          case "MusicAlbum":
            mediaItem.extras?["android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT"] =
                GlobalSnackbar.requireL10n.albums;
            break;
          case "MusicArtist":
            mediaItem.extras?["android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT"] =
                GlobalSnackbar.requireL10n.artists;
            break;
          case "MusicGenre":
            mediaItem.extras?["android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT"] =
                GlobalSnackbar.requireL10n.genres;
            break;
          case "Playlist":
            mediaItem.extras?["android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT"] =
                GlobalSnackbar.requireL10n.playlists;
            break;
          default:
            break;
        }
        mediaItems.add(mediaItem);
      }
      return mediaItems;
    } catch (err, trace) {
      _androidAutoHelperLogger.severe("Error while searching: ${err.toString()}", err, trace);
      return [];
    }
  }

  Future<void> playFromSearch(AndroidAutoSearchQuery searchQuery) async {
    final jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();
    final finampUserHelper = GetIt.instance<FinampUserHelper>();
    final audioServiceHelper = GetIt.instance<AudioServiceHelper>();
    final queueService = GetIt.instance<QueueService>();

    if (searchQuery.rawQuery.isEmpty) {
      return await shuffleAllTracks();
    }

    BaseItemDtoType? itemType = ContentType.tracks.itemType;
    String? enhancedQuery;
    bool searchForPlaylists = false;

    if (searchQuery.extras?["android.intent.extra.album"] != null &&
        searchQuery.extras?["android.intent.extra.artist"] != null &&
        searchQuery.extras?["android.intent.extra.title"] != null) {
      // if all metadata is provided, search for track
      itemType = ContentType.tracks.itemType;
      enhancedQuery = searchQuery.extras?["android.intent.extra.title"] as String?;
    } else if (searchQuery.extras?["android.intent.extra.album"] != null &&
        searchQuery.extras?["android.intent.extra.artist"] != null &&
        searchQuery.extras?["android.intent.extra.title"] == null) {
      // if only album is provided, search for album
      itemType = ContentType.albums.itemType;
      enhancedQuery = searchQuery.extras?["android.intent.extra.album"] as String?;
    } else if (searchQuery.extras?["android.intent.extra.artist"] != null &&
        searchQuery.extras?["android.intent.extra.title"] == null) {
      // if only artist is provided, search for artist
      itemType = ContentType.performingArtists.itemType;
      enhancedQuery = searchQuery.extras?["android.intent.extra.artist"] as String?;
    } else {
      // if no metadata is provided, search for tracks *and* playlists, preferring playlists
      searchForPlaylists = true;
    }

    _androidAutoHelperLogger.info(
      "Searching for: $itemType that matches query '${enhancedQuery ?? searchQuery.rawQuery}'${searchForPlaylists ? ", including (and preferring) playlists" : ""}",
    );

    final searchTerm = searchForPlaylists
        ? searchQuery.rawQuery.trim()
        : // always use the raw query for searching playlists
          enhancedQuery?.trim() ?? searchQuery.rawQuery.trim();

    if (searchForPlaylists) {
      try {
        List<BaseItemDto>? searchResult;

        if (FinampSettingsHelper.finampSettings.isOffline) {
          List<DownloadStub>? offlineItems = await _downloadsService.getAllCollections(
            nameFilter: searchTerm,
            includeItemTypes: [BaseItemDtoType.playlist],
            fullyDownloaded: false,
            viewFilter: finampUserHelper.currentUser?.currentView?.id,
            childViewFilter: null,
            nullableViewFilters: FinampSettingsHelper.finampSettings.showDownloadsWithUnknownLibrary,
            onlyFavorites: false,
          );

          searchResult = offlineItems.map((e) => e.baseItem).nonNulls.toList();
        } else {
          searchResult = await jellyfinApiHelper.getItems(
            parentItem: null, // always use global playlists
            includeItemTypes: ContentType.playlists.itemType?.jellyfinName,
            searchTerm: searchTerm,
            startIndex: 0,
            limit: 1,
          );
        }

        if (searchResult?.isNotEmpty ?? false) {
          final playlist = searchResult![0];

          List<BaseItemDto>? items;

          if (FinampSettingsHelper.finampSettings.isOffline) {
            items = await _downloadsService.getCollectionTracks(playlist, playable: true);
          } else {
            items = await _jellyfinApiHelper.getItems(
              parentItem: playlist,
              includeItemTypes: ContentType.tracks.itemType?.jellyfinName,
              sortBy: "ParentIndexNumber,IndexNumber,SortName",
              sortOrder: "Ascending",
              limit: 200,
            );
          }

          _androidAutoHelperLogger.info("Playing playlist: ${playlist.name} (${items?.length} tracks)");

          await queueService.startPlayback(
            items: items ?? [],
            source: QueueItemSource(
              type: QueueItemSourceType.playlist,
              name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: playlist.name),
              id: playlist.id,
              item: playlist,
            ),
            order: FinampPlaybackOrder
                .linear, //TODO add a setting that sets the default (because Android Auto doesn't give use the prompt as an extra), or use the current order?
          );
        } else {
          _androidAutoHelperLogger.warning("No playlists found for query: ${enhancedQuery ?? searchQuery.rawQuery}");
        }
      } catch (e) {
        _androidAutoHelperLogger.warning("Couldn't search for playlists: $e");
      }
    }

    try {
      // first try with any metadata we could get (could be corrected based on metadata or localizations, or just the raw query)
      List<BaseItemDto>? searchResult = await _getResults(
        searchTerm: searchTerm,
        itemTypes: [itemType].nonNulls.toList(),
      );

      if (searchResult == null || searchResult.isEmpty) {
        _androidAutoHelperLogger.warning("No search results found for search term: $searchTerm)");

        if (enhancedQuery != null) {
          // if we got additional metadata, we already tried searching with it
          // now try searching with the raw query
          searchResult = await _getResults(
            searchTerm: searchQuery.rawQuery.trim(),
            itemTypes: [itemType].nonNulls.toList(),
          );
        }

        if (searchResult == null || searchResult.isEmpty) {
          _androidAutoHelperLogger.warning(
            "No search results found for search term (raw query): ${searchQuery.rawQuery}",
          );
          return;
        }
      }

      final selectedResult = searchResult.firstWhere((element) {
        if (itemType == ContentType.tracks.itemType && searchQuery.extras?["android.intent.extra.artist"] != null) {
          return element.albumArtists?.any(
                (artist) =>
                    (artist.name?.isNotEmpty ?? false) &&
                    (searchQuery.extras?["android.intent.extra.artist"]?.toString().toLowerCase().contains(
                          artist.name?.toLowerCase() ?? "",
                        ) ??
                        false),
              ) ??
              false;
        } else if (itemType == ContentType.tracks.itemType &&
            searchQuery.extras?["android.intent.extra.artist"] != null) {
          return element.albumArtists?.any(
                (artist) =>
                    (artist.name?.isNotEmpty ?? false) &&
                    (searchQuery.extras?["android.intent.extra.artist"]?.toString().toLowerCase().contains(
                          artist.name?.toLowerCase() ?? "",
                        ) ??
                        false),
              ) ??
              false;
        } else {
          return false;
        }
      }, orElse: () => searchResult![0]);

      _androidAutoHelperLogger.info("Playing from search: ${selectedResult.name}");

      if (itemType == ContentType.albums.itemType) {
        final album = selectedResult;
        List<BaseItemDto>? items;

        if (FinampSettingsHelper.finampSettings.isOffline) {
          items = await _downloadsService.getCollectionTracks(album, playable: true);
        } else {
          items = await _jellyfinApiHelper.getItems(
            parentItem: album,
            includeItemTypes: ContentType.tracks.itemType?.jellyfinName,
            sortBy: "ParentIndexNumber,IndexNumber,SortName",
            sortOrder: "Ascending",
            limit: 200,
          );
        }
        _androidAutoHelperLogger.info("Playing album: ${album.name} (${items?.length} tracks)");

        await queueService.startPlayback(
          items: items ?? [],
          source: QueueItemSource(
            type: QueueItemSourceType.album,
            name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: album.name),
            id: album.id,
            item: album,
          ),
          order: FinampPlaybackOrder
              .linear, //TODO add a setting that sets the default (because Android Auto doesn't give use the prompt as an extra), or use the current order?
        );
      } else if (itemType == ContentType.performingArtists.itemType) {
        if (FinampSettingsHelper.finampSettings.isOffline) {
          final parentBaseItems = await getBaseItems(
            MediaItemId(
              contentType: ContentType.performingArtists,
              parentType: MediaItemParentType.collection,
              parentId: selectedResult.id,
              itemId: selectedResult.id,
            ),
          );

          await queueService.startPlayback(
            items: parentBaseItems,
            source: QueueItemSource(
              type: QueueItemSourceType.artist,
              name: QueueItemSourceName(
                type: QueueItemSourceNameType.preTranslated,
                pretranslatedName: selectedResult.name,
              ),
              id: selectedResult.id,
              item: selectedResult,
            ),
            order: FinampPlaybackOrder.linear,
          );
        } else {
          await audioServiceHelper.startInstantMixForArtists([selectedResult]).then((value) => 1);
        }
      } else {
        if (FinampSettingsHelper.finampSettings.isOffline) {
          List<DownloadStub> offlineItems;
          // If we're on the tracks tab, just get all of the downloaded items
          offlineItems = await _downloadsService.getAllTracks(
            // nameFilter: widget.searchTerm,
            viewFilter: finampUserHelper.currentUser?.currentView?.id,
            nullableViewFilters: FinampSettingsHelper.finampSettings.showDownloadsWithUnknownLibrary,
          );

          var items = offlineItems.map((e) => e.baseItem).nonNulls.toList();

          items = sortItems(
            items,
            FinampSettingsHelper.finampSettings.tabSortBy[ContentType.tracks]!,
            FinampSettingsHelper.finampSettings.tabSortOrder[ContentType.tracks]!,
          );

          final indexOfSelected = items.indexWhere((element) => element.id == selectedResult.id);

          return await queueService.startPlayback(
            items: items,
            startingIndex: indexOfSelected,
            source: QueueItemSource(
              name: const QueueItemSourceName(type: QueueItemSourceNameType.mix),
              type: QueueItemSourceType.allTracks,
              id: selectedResult.id,
              item: selectedResult,
            ),
          );
        } else {
          await audioServiceHelper.startInstantMixForItem(selectedResult).then((value) => 1);
        }
      }
    } catch (err) {
      _androidAutoHelperLogger.severe("Error while playing from search query: $err");
    }
  }

  // ---------------------------------------------------------------------------
  // "Downloaded" section for Android Auto.
  // Uses plain string ids (prefix "dl:") rather than MediaItemId JSON, so no model/codegen changes are needed:
  //   dl:root                    browse: shuffle all + "Downloaded songs" + each downloaded playlist/album
  //   dl:tracks                  browse: every downloaded track
  //   dl:c:<collectionId>        browse: shuffle + the downloaded tracks of one playlist/album
  //   dl:t:<all|collectionId>:<trackId>   play: that list, starting at the track
  //   dl:shuffle:<all|collectionId>       play: that list, shuffled
  // Everything here reads from the phone's downloads only, so it works with the server off.
  // ---------------------------------------------------------------------------

  static const downloadedRootId = "dl:root";
  static const _dlPrefix = "dl:";
  static const _allDownloads = "all";

  static bool isDownloadedId(String mediaId) => mediaId.startsWith(_dlPrefix);

  Future<List<DownloadStub>> _downloadedCollections() async {
    final collections = await _downloadsService.getAllCollections(
      includeItemTypes: [BaseItemDtoType.playlist, BaseItemDtoType.album],
    );
    final result = collections.where((c) => c.baseItem != null).toList();
    // Playlists first, then albums, each alphabetical
    result.sort((a, b) {
      final typeOrder = (a.baseItemType == BaseItemDtoType.playlist ? 0 : 1).compareTo(
        b.baseItemType == BaseItemDtoType.playlist ? 0 : 1,
      );
      if (typeOrder != 0) return typeOrder;
      return (a.baseItem!.name ?? "").toLowerCase().compareTo((b.baseItem!.name ?? "").toLowerCase());
    });
    return result;
  }

  /// Downloaded tracks for "all" or one collection id, in playable order.
  Future<(List<BaseItemDto>, BaseItemDto?)> _downloadedTracksFor(String listId) async {
    if (listId == _allDownloads) {
      final stubs = await _downloadsService.getAllTracks();
      final tracks = stubs.map((s) => s.baseItem).nonNulls.toList();
      tracks.sort((a, b) => (a.name ?? "").toLowerCase().compareTo((b.name ?? "").toLowerCase()));
      return (tracks, null);
    }
    final info = await _downloadsService.getCollectionInfo(id: BaseItemId(listId));
    final collection = info?.baseItem;
    if (collection == null) return (<BaseItemDto>[], null);
    return (await _downloadsService.getCollectionTracks(collection, playable: true), collection);
  }

  Future<List<MediaItem>> getDownloadedChildren(String parentMediaId) async {
    final queueService = GetIt.instance<QueueService>();

    if (parentMediaId == downloadedRootId) {
      final (allTracks, _) = await _downloadedTracksFor(_allDownloads);
      final songsArt = allTracks.isEmpty
          ? null
          : (await queueService.generateMediaItem(
              allTracks.first,
              parentType: MediaItemParentType.collection,
              isPlayable: ({item, contentType}) => false,
            )).artUri;
      final items = <MediaItem>[
        MediaItem(
          id: "${_dlPrefix}shuffle:$_allDownloads",
          title: "Shuffle all downloads",
          artUri: await _shuffleIconUri(),
          playable: true,
        ),
        MediaItem(
          id: "${_dlPrefix}tracks",
          title: "Downloaded songs",
          artUri: songsArt,
          playable: false,
          extras: {_playableStyleKey: _styleList},
        ),
      ];
      for (final stub in await _downloadedCollections()) {
        // Only list playlists/albums you downloaded yourself. A playlist that merely shares a song with
        // something you downloaded counts as "incidental" and is left out.
        if (!_downloadsService.getStatus(stub, null).isRequired) continue;
        final downloadedTracks = await _downloadsService.getCollectionTracks(stub.baseItem!, playable: true);
        if (downloadedTracks.isEmpty) continue;
        final generated = await queueService.generateMediaItem(
          stub.baseItem!,
          parentType: MediaItemParentType.collection,
          isPlayable: ({item, contentType}) => false,
        );
        items.add(
          generated.copyWith(
            id: "${_dlPrefix}c:${stub.baseItem!.id}",
            playable: false,
            extras: {...?generated.extras, _playableStyleKey: _styleList},
          ),
        );
      }
      return items;
    }

    final String listId;
    if (parentMediaId == "${_dlPrefix}tracks") {
      listId = _allDownloads;
    } else if (parentMediaId.startsWith("${_dlPrefix}c:")) {
      listId = parentMediaId.substring("${_dlPrefix}c:".length);
    } else {
      return [];
    }

    final (tracks, _) = await _downloadedTracksFor(listId);
    final items = <MediaItem>[
      MediaItem(
        id: "${_dlPrefix}shuffle:$listId",
        title: GlobalSnackbar.requireL10n.shuffleAll,
        artUri: await _shuffleIconUri(),
        playable: true,
      ),
    ];
    for (final track in tracks.take(1000)) {
      final generated = await queueService.generateMediaItem(
        track,
        parentType: MediaItemParentType.collection,
        isPlayable: ({item, contentType}) => true,
      );
      items.add(generated.copyWith(id: "${_dlPrefix}t:$listId:${track.id}", playable: true));
    }
    return items;
  }

  Future<void> playDownloaded(String mediaId) async {
    final queueService = GetIt.instance<QueueService>();

    final String listId;
    String? trackId;
    bool shuffle = false;
    if (mediaId.startsWith("${_dlPrefix}shuffle:")) {
      listId = mediaId.substring("${_dlPrefix}shuffle:".length);
      shuffle = true;
    } else if (mediaId.startsWith("${_dlPrefix}t:")) {
      final rest = mediaId.substring("${_dlPrefix}t:".length);
      final split = rest.indexOf(":");
      if (split < 0) return;
      listId = rest.substring(0, split);
      trackId = rest.substring(split + 1);
    } else {
      return;
    }

    final (tracks, collection) = await _downloadedTracksFor(listId);
    if (tracks.isEmpty) return;

    final startingIndex = trackId == null ? 0 : tracks.indexWhere((t) => t.id.raw == trackId);

    await queueService.startPlayback(
      items: tracks,
      order: shuffle ? FinampPlaybackOrder.shuffled : FinampPlaybackOrder.linear,
      startingIndex: shuffle ? null : (startingIndex < 0 ? 0 : startingIndex),
      source: QueueItemSource(
        type: collection == null
            ? QueueItemSourceType.allTracks
            : (collection.type == "Playlist" ? QueueItemSourceType.playlist : QueueItemSourceType.album),
        name: QueueItemSourceName(
          type: QueueItemSourceNameType.preTranslated,
          pretranslatedName: collection?.name ?? "Downloads",
        ),
        id: collection?.id ?? BaseItemId(_allDownloads),
        item: collection,
      ),
    );
  }

  Future<void> shuffleAllTracks() async {
    final audioServiceHelper = GetIt.instance<AudioServiceHelper>();

    try {
      await audioServiceHelper.shuffleAll(onlyShowFavorites: FinampSettingsHelper.finampSettings.onlyShowFavorites);
    } catch (err) {
      _androidAutoHelperLogger.severe("Error while shuffling all tracks", err);
    }
  }

  Future<List<MediaItem>> getMediaItems(MediaItemId itemId) async {
    final queueService = GetIt.instance<QueueService>();
    final items = await getBaseItems(itemId);
    final List<MediaItem> mediaItems = [];

    if (itemId.contentType == ContentType.tracks && itemId.parentType == MediaItemParentType.rootCollection) {
      mediaItems.add(
        MediaItem(
          id: QueueItemSourceNameType.shuffleAll.name,
          title: GlobalSnackbar.requireL10n.shuffleAll,
          artUri: await _shuffleIconUri(),
          playable: true,
        ),
      );
    }

    // When listing the tracks inside an album or playlist, remember that album/playlist on each track,
    // so tapping a track can queue the rest of the collection instead of only playing that track.
    final listingCollectionTracks =
        itemId.parentType == MediaItemParentType.collection &&
        (itemId.contentType == ContentType.playlists || itemId.contentType == ContentType.albums);

    // Inside an album/playlist: "Play" and "Shuffle" at the top, since the collection itself now opens instead of playing
    if (listingCollectionTracks && itemId.itemId != null) {
      final collection = await getParentFromId(itemId.itemId!);
      if (collection != null) {
        final collectionArt = (await queueService.generateMediaItem(
          collection,
          parentType: MediaItemParentType.collection,
          isPlayable: ({item, contentType}) => true,
        )).artUri;
        mediaItems.add(
          MediaItem(id: "${_colPrefix}play:${collection.id}", title: "Play", artUri: collectionArt, playable: true),
        );
        mediaItems.add(
          MediaItem(
            id: "${_colPrefix}shuffle:${collection.id}",
            title: GlobalSnackbar.requireL10n.shuffleAll,
            artUri: await _shuffleIconUri(),
            playable: true,
          ),
        );
      }
    }

    for (final item in items) {
      // Songs listed in the top-level Songs tab are marked rootCollection, so a tap can queue the rest of that list
      final inSongsTab = itemId.parentType == MediaItemParentType.rootCollection && item.type == "Audio";
      final mediaItem = await queueService.generateMediaItem(
        item,
        parentType: inSongsTab ? MediaItemParentType.rootCollection : MediaItemParentType.collection,
        parentId: listingCollectionTracks && item.type == "Audio" ? itemId.itemId : item.parentId,
        isPlayable: _isPlayableInBrowseList,
      );
      // Albums/playlists open to a song list: show the songs as a list, not tiles (easier to read in the car)
      if (mediaItem.playable == false) {
        mediaItem.extras?[_playableStyleKey] = _styleList;
      }
      mediaItems.add(mediaItem);
    }
    return mediaItems;
  }

  /// In browse lists, albums and playlists open to show their songs rather than playing straight away.
  bool _isPlayableInBrowseList({BaseItemDto? item, ContentType? contentType}) {
    final type = item?.type ?? contentType?.itemType?.jellyfinName;
    if (type == "MusicAlbum" || type == "Playlist") return false;
    return _isPlayable(item: item, contentType: contentType);
  }

  static const _colPrefix = "col:";
  static const _playableStyleKey = "android.media.browse.CONTENT_STYLE_PLAYABLE_HINT";
  static const _styleList = 1;
  static bool isCollectionActionId(String mediaId) => mediaId.startsWith(_colPrefix);

  /// Handles the "Play" / "Shuffle" entries at the top of an album or playlist.
  Future<void> playCollectionAction(String mediaId) async {
    final rest = mediaId.substring(_colPrefix.length);
    final split = rest.indexOf(":");
    if (split < 0) return;
    final action = rest.substring(0, split);
    final collection = await getParentFromId(BaseItemId(rest.substring(split + 1)));
    if (collection == null) return;
    await _playCollection(collection, shuffle: action == "shuffle");
  }

  String? _packageName;
  Future<Uri?> _shuffleIconUri() async {
    try {
      _packageName ??= (await PackageInfo.fromPlatform()).packageName;
      return Uri.parse("android.resource://$_packageName/drawable/baseline_shuffle_white_24");
    } catch (e) {
      return null;
    }
  }

  Future<void> playFromMediaId(MediaItemId itemId) async {
    final audioServiceHelper = GetIt.instance<AudioServiceHelper>();
    final finampUserHelper = GetIt.instance<FinampUserHelper>();
    // queue service should be initialized by time we get here
    final queueService = GetIt.instance<QueueService>();

    // shouldn't happen, but just in case
    if (!_isPlayable(contentType: itemId.contentType)) {
      _androidAutoHelperLogger.warning(
        "Tried to play from media id with non-playable item type ${itemId.parentType.name}",
      );
      return;
    }

    if (itemId.parentType == MediaItemParentType.instantMix) {
      if (FinampSettingsHelper.finampSettings.isOffline) {
        List<DownloadStub> offlineItems;
        // If we're on the tracks tab, just get all of the downloaded items
        offlineItems = await _downloadsService.getAllTracks(
          // nameFilter: widget.searchTerm,
          viewFilter: finampUserHelper.currentUser?.currentView?.id,
          nullableViewFilters: FinampSettingsHelper.finampSettings.showDownloadsWithUnknownLibrary,
        );

        var items = offlineItems.map((e) => e.baseItem).nonNulls.toList();

        items = sortItems(
          items,
          FinampSettingsHelper.finampSettings.tabSortBy[ContentType.tracks]!,
          FinampSettingsHelper.finampSettings.tabSortOrder[ContentType.tracks]!,
        );

        final indexOfSelected = items.indexWhere((element) => element.id == itemId.itemId);

        return await queueService.startPlayback(
          items: items,
          startingIndex: indexOfSelected,
          source: QueueItemSource(
            name: const QueueItemSourceName(type: QueueItemSourceNameType.mix),
            type: QueueItemSourceType.allTracks,
            id: itemId.itemId!,
            item: items[indexOfSelected],
          ),
        );
      } else {
        return await audioServiceHelper.startInstantMixForItem(await _jellyfinApiHelper.getItemById(itemId.itemId!));
      }
    }

    if (itemId.parentType != MediaItemParentType.collection || itemId.itemId == null) {
      _androidAutoHelperLogger.warning(
        "Tried to play from media id with invalid parent type '${itemId.parentType.name}' or null id",
      );
      return;
    }
    // A song tapped in the Songs tab: queue that same list, starting at the song.
    if (itemId.contentType == ContentType.tracks && itemId.parentType == MediaItemParentType.rootCollection) {
      final songs = await getBaseItems(
        MediaItemId(contentType: ContentType.tracks, parentType: MediaItemParentType.rootCollection),
      );
      final startingIndex = songs.indexWhere((t) => t.id == itemId.itemId);
      if (startingIndex >= 0) {
        await GetIt.instance<QueueService>().startPlayback(
          items: songs,
          startingIndex: startingIndex,
          source: QueueItemSource(
            type: QueueItemSourceType.allTracks,
            name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: "Songs"),
            id: BaseItemId("songs"),
          ),
        );
        return;
      }
    }

    // A single track tapped inside an album or playlist: queue the whole collection, starting at that track.
    if (itemId.contentType == ContentType.tracks && itemId.parentId != null) {
      final started = await _playTrackInCollection(itemId);
      if (started) return;
    }

    // get all tracks of current parent
    final parentItem = await getParentFromId(itemId.itemId!);

    // start instant mix for artists
    if (itemId.contentType.isArtist) {
      if (FinampSettingsHelper.finampSettings.isOffline || parentItem == null) {
        final parentBaseItems = await getBaseItems(itemId);

        return await queueService.startPlayback(
          items: parentBaseItems,
          source: QueueItemSource(
            type: QueueItemSourceType.artist,
            name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: parentItem?.name),
            id: parentItem?.id ?? itemId.parentId!,
            item: parentItem,
          ),
          order: FinampPlaybackOrder.linear,
        );
      } else {
        return await audioServiceHelper.startInstantMixForArtists([parentItem]);
      }
    }

    final parentBaseItems = await getBaseItems(itemId);

    await queueService.startPlayback(
      items: parentBaseItems,
      source: QueueItemSource(
        type: itemId.contentType == ContentType.playlists ? QueueItemSourceType.playlist : QueueItemSourceType.album,
        name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: parentItem?.name),
        id: parentItem?.id ?? itemId.parentId!,
        item: parentItem,
      ),
    );
  }

  /// Plays the album or playlist a track was listed in, starting at that track.
  /// Returns false if the parent isn't an album/playlist or the track can't be found in it,
  /// so the caller can fall back to the default behaviour.
  Future<bool> _playTrackInCollection(MediaItemId trackId) async {
    final collection = await getParentFromId(trackId.parentId!);
    if (collection == null) return false;
    return _playCollection(collection, startTrackId: trackId.itemId);
  }

  /// Plays an album or playlist, optionally starting at a given track or shuffled.
  Future<bool> _playCollection(BaseItemDto collection, {BaseItemId? startTrackId, bool shuffle = false}) async {
    final queueService = GetIt.instance<QueueService>();

    final ContentType collectionType;
    try {
      collectionType = ContentType.fromItemType(collection.type);
    } on FormatException {
      return false;
    }
    if (collectionType != ContentType.playlists && collectionType != ContentType.albums) return false;

    // Same list the car is showing, so the queue order matches what was on screen.
    final tracks = await getBaseItems(
      MediaItemId(
        contentType: collectionType,
        parentType: MediaItemParentType.collection,
        itemId: collection.id,
      ),
    );
    if (tracks.isEmpty) return false;
    final startingIndex = startTrackId == null ? 0 : tracks.indexWhere((track) => track.id == startTrackId);
    if (startingIndex < 0) return false;

    await queueService.startPlayback(
      items: tracks,
      order: shuffle ? FinampPlaybackOrder.shuffled : FinampPlaybackOrder.linear,
      startingIndex: shuffle ? null : startingIndex,
      source: QueueItemSource(
        type: collectionType == ContentType.playlists ? QueueItemSourceType.playlist : QueueItemSourceType.album,
        name: QueueItemSourceName(type: QueueItemSourceNameType.preTranslated, pretranslatedName: collection.name),
        id: collection.id,
        item: collection,
      ),
    );
    return true;
  }

  Future<List<BaseItemDto>> _searchTracks(AndroidAutoSearchQuery searchQuery, {int limit = 20}) async {
    List<BaseItemDto>? searchResult;

    // search for exact query first, then search for adjusted query
    // sometimes Google's adjustment might not be what we want, but sometimes it actually helps
    List<BaseItemDto>? searchResultExactQuery;
    List<BaseItemDto>? searchResultAdjustedQuery;
    try {
      searchResultExactQuery = await _getResults(
        searchTerm: searchQuery.rawQuery.trim(),
        itemTypes: [ContentType.tracks.itemType].nonNulls.toList(),
        limit: searchQuery.extras?["android.intent.extra.title"] != null ? (limit / 2).round() : limit,
      );
    } catch (e) {
      _androidAutoHelperLogger.severe("Error while searching for exact query:", e);
    }
    if (searchQuery.extras?["android.intent.extra.title"] != null) {
      try {
        searchResultAdjustedQuery = await _getResults(
          searchTerm: (searchQuery.extras!["android.intent.extra.title"] as String).trim(),
          itemTypes: [ContentType.tracks.itemType].nonNulls.toList(),
          limit: limit - (searchResultExactQuery?.length ?? 0),
        );
      } catch (e) {
        _androidAutoHelperLogger.severe("Error while searching for adjusted query:", e);
      }
    }

    searchResult = searchResultExactQuery?.followedBy(searchResultAdjustedQuery ?? []).toList() ?? [];

    final List<BaseItemDto> filteredSearchResults = [];
    // filter out duplicates
    for (final item in searchResult) {
      if (!filteredSearchResults.any((element) => element.id == item.id)) {
        filteredSearchResults.add(item);
      }
    }

    if (searchResult.isEmpty) {
      _androidAutoHelperLogger.warning(
        "No search results found for query: ${searchQuery.rawQuery} (extras: ${searchQuery.extras})",
      );
    }

    int calculateMatchQuality(BaseItemDto item, AndroidAutoSearchQuery searchQuery) {
      final title = item.name ?? "";

      final wantedTitle = searchQuery.extras?["android.intent.extra.title"]?.toString().trim();
      final wantedArtist = searchQuery.extras?["android.intent.extra.artist"]?.toString().trim();

      if (title.toLowerCase() == searchQuery.rawQuery.toLowerCase() ||
          wantedArtist != null &&
              (item.albumArtists?.any(
                    (artist) =>
                        (artist.name?.isNotEmpty ?? false) &&
                        wantedArtist.toString().toLowerCase().contains(artist.name?.toLowerCase() ?? ""),
                  ) ??
                  false)) {
        // Title matches exactly or artist matches, highest priority
        return 1;
      } else if (title == wantedTitle) {
        // Title matches, normal priority
        return 0;
      } else {
        // No exact match, lower priority
        return -1;
      }
    }

    // sort items based on match quality with extras
    filteredSearchResults.sort((a, b) {
      final aMatchQuality = calculateMatchQuality(a, searchQuery);
      final bMatchQuality = calculateMatchQuality(b, searchQuery);
      return bMatchQuality.compareTo(aMatchQuality);
    });

    return filteredSearchResults;
  }

  Future<List<BaseItemDto>> _searchAlbums(AndroidAutoSearchQuery searchQuery, {int limit = 20}) async {
    List<BaseItemDto>? searchResult;

    bool hasAlbumMetadata = searchQuery.extras?["android.intent.extra.album"] != null;

    // search for exact query first, then search for adjusted query
    // sometimes Google's adjustment might not be what we want, but sometimes it actually helps
    List<BaseItemDto>? searchResultExactQuery;
    List<BaseItemDto>? searchResultAdjustedQuery;
    try {
      searchResultExactQuery = await _getResults(
        searchTerm: searchQuery.rawQuery.trim(),
        itemTypes: [ContentType.albums.itemType].nonNulls.toList(),
        limit: hasAlbumMetadata ? (limit / 2).round() : limit,
      );
    } catch (e) {
      _androidAutoHelperLogger.severe("Error while searching for exact query:", e);
    }
    if (hasAlbumMetadata) {
      try {
        searchResultAdjustedQuery = await _getResults(
          searchTerm: (searchQuery.extras!["android.intent.extra.album"] as String).trim(),
          itemTypes: [ContentType.albums.itemType].nonNulls.toList(),
          limit: limit - (searchResultExactQuery?.length ?? 0),
        );
      } catch (e) {
        _androidAutoHelperLogger.severe("Error while searching for adjusted query:", e);
      }
    }

    searchResult = searchResultExactQuery?.followedBy(searchResultAdjustedQuery ?? []).toList() ?? [];

    final List<BaseItemDto> filteredSearchResults = [];
    // filter out duplicates
    for (final item in searchResult) {
      if (!filteredSearchResults.any((element) => element.id == item.id)) {
        filteredSearchResults.add(item);
      }
    }

    if (searchResult.isEmpty) {
      _androidAutoHelperLogger.warning(
        "No search results found for query: ${searchQuery.rawQuery} (extras: ${searchQuery.extras})",
      );
    }

    int calculateMatchQuality(BaseItemDto item, AndroidAutoSearchQuery searchQuery) {
      final title = item.name ?? "";

      final wantedAlbum = searchQuery.extras?["android.intent.extra.album"]?.toString().trim();
      final wantedArtist = searchQuery.extras?["android.intent.extra.artist"]?.toString().trim();

      if (title.toLowerCase() == searchQuery.rawQuery.toLowerCase() ||
          wantedArtist != null &&
              (item.albumArtists?.any(
                    (artist) =>
                        (artist.name?.isNotEmpty ?? false) &&
                        wantedArtist.toString().toLowerCase().contains(artist.name?.toLowerCase() ?? ""),
                  ) ??
                  false)) {
        // Title matches exactly or artist matches, highest priority
        return 1;
      } else if (title == wantedAlbum) {
        // Title matches, normal priority
        return 0;
      } else {
        // No exact match, lower priority
        return -1;
      }
    }

    // sort items based on match quality with extras
    filteredSearchResults.sort((a, b) {
      final aMatchQuality = calculateMatchQuality(a, searchQuery);
      final bMatchQuality = calculateMatchQuality(b, searchQuery);
      return bMatchQuality.compareTo(aMatchQuality);
    });

    return filteredSearchResults;
  }

  Future<List<BaseItemDto>> _searchPlaylists(AndroidAutoSearchQuery searchQuery, {int limit = 20}) async {
    List<BaseItemDto>? searchResult;

    bool hasPlaylistMetadata = searchQuery.extras?["android.intent.extra.playlist"] != null;

    // search for exact query first, then search for adjusted query
    // sometimes Google's adjustment might not be what we want, but sometimes it actually helps
    List<BaseItemDto>? searchResultExactQuery;
    List<BaseItemDto>? searchResultAdjustedQuery;
    try {
      searchResultExactQuery = await _getResults(
        searchTerm: searchQuery.rawQuery.trim(),
        itemTypes: [ContentType.playlists.itemType].nonNulls.toList(),
        limit: hasPlaylistMetadata ? (limit / 2).round() : limit,
      );
    } catch (e) {
      _androidAutoHelperLogger.severe("Error while searching for exact query:", e);
    }
    if (hasPlaylistMetadata) {
      try {
        searchResultAdjustedQuery = await _getResults(
          searchTerm: (searchQuery.extras!["android.intent.extra.playlist"] as String).trim(),
          itemTypes: [ContentType.playlists.itemType].nonNulls.toList(),
          limit: limit - (searchResultExactQuery?.length ?? 0),
        );
      } catch (e) {
        _androidAutoHelperLogger.severe("Error while searching for adjusted query:", e);
      }
    }

    searchResult = searchResultExactQuery?.followedBy(searchResultAdjustedQuery ?? []).toList() ?? [];

    final List<BaseItemDto> filteredSearchResults = [];
    // filter out duplicates
    for (final item in searchResult) {
      if (!filteredSearchResults.any((element) => element.id == item.id)) {
        filteredSearchResults.add(item);
      }
    }

    if (searchResult.isEmpty) {
      _androidAutoHelperLogger.warning(
        "No search results found for query: ${searchQuery.rawQuery} (extras: ${searchQuery.extras})",
      );
    }

    int calculateMatchQuality(BaseItemDto item, AndroidAutoSearchQuery searchQuery) {
      final title = item.name ?? "";

      final wantedPlaylist = searchQuery.extras?["android.intent.extra.playlist"]?.toString().trim();

      if (title.toLowerCase() == searchQuery.rawQuery.toLowerCase()) {
        // Title matches exactly, highest priority
        return 1;
      } else if (title == wantedPlaylist) {
        // Title matches metadata, normal priority
        return 0;
      } else {
        // No exact match, lower priority
        return -1;
      }
    }

    // sort items based on match quality with extras
    filteredSearchResults.sort((a, b) {
      final aMatchQuality = calculateMatchQuality(a, searchQuery);
      final bMatchQuality = calculateMatchQuality(b, searchQuery);
      return bMatchQuality.compareTo(aMatchQuality);
    });

    return filteredSearchResults;
  }

  Future<List<BaseItemDto>> _searchArtists(AndroidAutoSearchQuery searchQuery, {int limit = 20}) async {
    List<BaseItemDto>? searchResult;

    bool hasArtistMetadata = searchQuery.extras?["android.intent.extra.artist"] != null;

    // search for exact query first, then search for adjusted query
    // sometimes Google's adjustment might not be what we want, but sometimes it actually helps
    List<BaseItemDto>? searchResultExactQuery;
    List<BaseItemDto>? searchResultAdjustedQuery;
    try {
      searchResultExactQuery = await _getResults(
        searchTerm: searchQuery.rawQuery.trim(),
        itemTypes: [ContentType.performingArtists.itemType].nonNulls.toList(),
        limit: hasArtistMetadata ? (limit / 2).round() : limit,
      );
    } catch (e) {
      _androidAutoHelperLogger.severe("Error while searching for exact query:", e);
    }
    if (hasArtistMetadata) {
      try {
        searchResultAdjustedQuery = await _getResults(
          searchTerm: (searchQuery.extras!["android.intent.extra.artist"] as String).trim(),
          itemTypes: [ContentType.performingArtists.itemType].nonNulls.toList(),
          limit: limit - (searchResultExactQuery?.length ?? 0),
        );
      } catch (e) {
        _androidAutoHelperLogger.severe("Error while searching for adjusted query:", e);
      }
    }

    searchResult = searchResultExactQuery?.followedBy(searchResultAdjustedQuery ?? []).toList() ?? [];

    final List<BaseItemDto> filteredSearchResults = [];
    // filter out duplicates
    for (final item in searchResult) {
      if (!filteredSearchResults.any((element) => element.id == item.id)) {
        filteredSearchResults.add(item);
      }
    }

    if (searchResult.isEmpty) {
      _androidAutoHelperLogger.warning(
        "No search results found for query: ${searchQuery.rawQuery} (extras: ${searchQuery.extras})",
      );
    }

    int calculateMatchQuality(BaseItemDto item, AndroidAutoSearchQuery searchQuery) {
      final title = item.name ?? "";

      final wantedArtist = searchQuery.extras?["android.intent.extra.artist"]?.toString().trim();

      if (title.toLowerCase() == searchQuery.rawQuery.toLowerCase()) {
        // Title matches exactly, highest priority
        return 1;
      } else if (title == wantedArtist) {
        // Title matches, normal priority
        return 0;
      } else {
        // No exact match, lower priority
        return -1;
      }
    }

    // sort items based on match quality with extras
    filteredSearchResults.sort((a, b) {
      final aMatchQuality = calculateMatchQuality(a, searchQuery);
      final bMatchQuality = calculateMatchQuality(b, searchQuery);
      return bMatchQuality.compareTo(aMatchQuality);
    });

    return filteredSearchResults;
  }

  Future<List<BaseItemDto>> _searchGenres(AndroidAutoSearchQuery searchQuery, {int limit = 20}) async {
    List<BaseItemDto>? searchResult;

    bool hasGenreMetadata = searchQuery.extras?["android.intent.extra.genre"] != null;

    // search for exact query first, then search for adjusted query
    // sometimes Google's adjustment might not be what we want, but sometimes it actually helps
    List<BaseItemDto>? searchResultExactQuery;
    List<BaseItemDto>? searchResultAdjustedQuery;
    try {
      searchResultExactQuery = await _getResults(
        searchTerm: searchQuery.rawQuery.trim(),
        itemTypes: [ContentType.genres.itemType].nonNulls.toList(),
        limit: hasGenreMetadata ? (limit / 2).round() : limit,
      );
    } catch (e) {
      _androidAutoHelperLogger.severe("Error while searching for exact query:", e);
    }
    if (hasGenreMetadata) {
      try {
        searchResultAdjustedQuery = await _getResults(
          searchTerm: (searchQuery.extras!["android.intent.extra.genre"] as String).trim(),
          itemTypes: [ContentType.genres.itemType].nonNulls.toList(),
          limit: limit - (searchResultExactQuery?.length ?? 0),
        );
      } catch (e) {
        _androidAutoHelperLogger.severe("Error while searching for adjusted query:", e);
      }
    }

    searchResult = searchResultExactQuery?.followedBy(searchResultAdjustedQuery ?? []).toList() ?? [];

    final List<BaseItemDto> filteredSearchResults = [];
    // filter out duplicates
    for (final item in searchResult) {
      if (!filteredSearchResults.any((element) => element.id == item.id)) {
        filteredSearchResults.add(item);
      }
    }

    if (searchResult.isEmpty) {
      _androidAutoHelperLogger.warning(
        "No search results found for query: ${searchQuery.rawQuery} (extras: ${searchQuery.extras})",
      );
    }

    int calculateMatchQuality(BaseItemDto item, AndroidAutoSearchQuery searchQuery) {
      final title = item.name ?? "";

      final wantedGenre = searchQuery.extras?["android.intent.extra.genre"]?.toString().trim();

      if (title.toLowerCase() == searchQuery.rawQuery.toLowerCase()) {
        // Title matches exactly, highest priority
        return 1;
      } else if (title == wantedGenre) {
        // Title matches, normal priority
        return 0;
      } else {
        // No exact match, lower priority
        return -1;
      }
    }

    // sort items based on match quality with extras
    filteredSearchResults.sort((a, b) {
      final aMatchQuality = calculateMatchQuality(a, searchQuery);
      final bMatchQuality = calculateMatchQuality(b, searchQuery);
      return bMatchQuality.compareTo(aMatchQuality);
    });

    return filteredSearchResults;
  }

  Future<List<BaseItemDto>?> _getResults({
    required String searchTerm,
    required List<BaseItemDtoType> itemTypes,
    int limit = 25,
  }) async {
    final jellyfinApiHelper = GetIt.instance<JellyfinApiHelper>();
    final finampUserHelper = GetIt.instance<FinampUserHelper>();
    List<BaseItemDto>? searchResult;

    if (FinampSettingsHelper.finampSettings.isOffline) {
      List<DownloadStub> offlineItems;

      if (itemTypes.first == ContentType.tracks.itemType) {
        // If we're on the tracks tab, just get all of the downloaded items
        // We should probably try to page this, at least if we are sorting by name
        offlineItems = await _downloadsService.getAllTracks(
          nameFilter: searchTerm,
          viewFilter: finampUserHelper.currentUser?.currentView?.id,
          nullableViewFilters: FinampSettingsHelper.finampSettings.showDownloadsWithUnknownLibrary,
          onlyFavorites: false,
        );
      } else {
        offlineItems = await _downloadsService.getAllCollections(
          nameFilter: searchTerm,
          includeItemTypes: itemTypes,
          fullyDownloaded: false,
          viewFilter: itemTypes.first == ContentType.albums.itemType
              ? finampUserHelper.currentUser?.currentView?.id
              : null,
          childViewFilter:
              (itemTypes.contains(ContentType.albums.itemType) && itemTypes.contains(ContentType.playlists.itemType))
              ? finampUserHelper.currentUser?.currentView?.id
              : null,
          nullableViewFilters:
              itemTypes.first == ContentType.albums.itemType &&
              FinampSettingsHelper.finampSettings.showDownloadsWithUnknownLibrary,
          onlyFavorites: false,
        );
      }
      searchResult = offlineItems.map((e) => e.baseItem).nonNulls.toList();
    } else {
      if (itemTypes.first == BaseItemDtoType.artist) {
        searchResult = await jellyfinApiHelper.getArtists(
          parentItem: finampUserHelper.currentUser?.currentView,
          searchTerm: searchTerm,
          startIndex: 0,
          limit: limit,
        );
      } else {
        searchResult = await jellyfinApiHelper.getItems(
          parentItem: itemTypes.contains(BaseItemDtoType.playlist) ? null : finampUserHelper.currentUser?.currentView,
          includeItemTypes: itemTypes.map((type) => type.jellyfinName).join(","),
          searchTerm: searchTerm,
          startIndex: 0,
          limit: limit, // get more than the first result so we can filter using additional metadata
        );
      }
    }

    return searchResult;
  }

  // albums, playlists, and tracks should play when clicked
  // clicking artists starts an instant mix, so they are technically playable
  // genres has subcategories, so it should be browsable but not playable
  bool _isPlayable({BaseItemDto? item, ContentType? contentType}) {
    final tabContentType = ContentType.fromItemType(item?.type ?? contentType?.itemType?.jellyfinName ?? "Audio");
    return tabContentType == ContentType.albums ||
        tabContentType == ContentType.playlists ||
        tabContentType.isArtist ||
        tabContentType == ContentType.tracks;
  }
}
