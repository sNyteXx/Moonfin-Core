import 'package:server_core/server_core.dart';

import '../session/vault_session.dart';
import 'hidden_content_registry.dart';
import 'hidden_content_service.dart';
import 'visibility_items_api.dart';
import 'vault_store.dart';

/// Wraps a [MediaServerClient] so every item list it hands out is filtered
/// for the normal context. Everything else forwards untouched.
///
/// Sits outside the connectivity wrapper, so offline lists from the
/// downloads catalog are filtered the same way as online ones.
class VisibilityMediaServerClient
    implements MediaServerClient, ProfileAwareClient {
  final MediaServerClient _inner;

  /// The id the client factory knows this server by.
  final String serverId;

  /// The always-online, unfiltered items API, used for the hidden index and
  /// tag lookups. Defaults to the wrapped client's.
  final ItemsApi Function() _onlineItemsApi;

  late final _Context _context = _Context(this);
  final Map<ItemsApi, VisibilityItemsApi> _itemsApis = Map.identity();
  final Map<UserLibraryApi, _VisibilityUserLibraryApi> _userLibraryApis =
      Map.identity();
  final Map<InstantMixApi, _VisibilityInstantMixApi> _instantMixApis =
      Map.identity();

  VisibilityMediaServerClient(
    this._inner, {
    required this.serverId,
    ItemsApi Function()? onlineItemsApi,
  }) : _onlineItemsApi = onlineItemsApi ?? (() => _inner.itemsApi);

  /// The wrapped client, for the vault's own screens and anything that must
  /// never be filtered (downloads, playback info, sockets).
  MediaServerClient get unfilteredClient => _inner;

  VaultScope get scope => VaultScope(serverId, _inner.userId ?? '');

  /// The rules for whoever is signed in on this client right now.
  HiddenContentService? get visibilityService =>
      HiddenContentRegistry.instance.serviceFor(
        scope,
        onlineApi: _onlineItemsApi,
        syncApi: () => _inner.displayPreferencesApi,
      );

  /// The filtered items API for the current routing (online or offline).
  @override
  ItemsApi get itemsApi {
    final inner = _inner.itemsApi;
    return _itemsApis.putIfAbsent(
      inner,
      () => VisibilityItemsApi(
        inner,
        _context,
        defaultItemFields: _inner.serverType == ServerType.jellyfin
            ? kDetailItemFields
            : null,
      ),
    );
  }

  static const _foreignLookupTimeout = Duration(seconds: 10);

  /// The ones of [items] this account may see. For items that reached the app
  /// past [itemsApi], such as the cards Moonfin's server plugin answers with.
  ///
  /// [allowEntered] lets the items of an unlocked and open vault through. Only
  /// for a list about one particular item, never for a global one.
  Future<List<T>> visibleForeign<T>(
    List<T> items,
    Map<String, dynamic> Function(T item) rawOf, {
    bool allowEntered = false,
  }) async {
    final service = visibilityService;
    if (service == null || items.isEmpty) return items;
    await service.ensureReady();
    if (!service.isActive) return items;

    // The plugin's episode cards don't name their series, and only the series
    // carries the tag. What can't be placed stays hidden.
    final orphans = {
      for (final item in items)
        if (_isOrphan(rawOf(item))) rawOf(item)['Id'].toString(),
    };
    final placed = await _lookUp(orphans);
    final candidates = <T>[];
    final raws = <Map<String, dynamic>>[];
    for (final item in items) {
      final raw = rawOf(item);
      final known = _isOrphan(raw) ? placed[raw['Id'].toString()] : raw;
      if (known == null) continue;
      candidates.add(item);
      raws.add(known);
    }

    final verdicts = await service.settle(raws);
    final entered = allowEntered ? _context.enteredVaults : const <String>{};
    final visible = <T>[];
    for (var i = 0; i < candidates.length; i++) {
      final vaultId = verdicts[i].vaultId;
      if (verdicts[i].isVisible) {
        visible.add(candidates[i]);
      } else if (vaultId != null && entered.contains(vaultId)) {
        _context.noteVaultActivity(vaultId);
        visible.add(candidates[i]);
      }
    }
    return visible;
  }

  static bool _isOrphan(Map<String, dynamic> raw) =>
      (raw['Type'] == 'Episode' || raw['Type'] == 'Season') &&
      raw['SeriesId'] == null &&
      raw['SeasonId'] == null;

  Future<Map<String, Map<String, dynamic>>> _lookUp(Set<String> ids) async {
    if (ids.isEmpty) return const {};
    try {
      final data = await _onlineItemsApi()
          .getItems(
            ids: ids.toList(),
            fields: 'Tags',
            imageTypeLimit: 0,
            enableTotalRecordCount: false,
          )
          .timeout(_foreignLookupTimeout);
      return {
        for (final raw in (data['Items'] as List?) ?? const [])
          if (raw is Map) raw['Id'].toString(): raw.cast<String, dynamic>(),
      };
    } catch (_) {
      return const {};
    }
  }

  @override
  UserLibraryApi get userLibraryApi {
    final inner = _inner.userLibraryApi;
    return _userLibraryApis.putIfAbsent(
      inner,
      () => inner is ResumeVisibilityApi
          ? _VisibilityResumeUserLibraryApi(inner, _context)
          : _VisibilityUserLibraryApi(inner, _context),
    );
  }

  @override
  InstantMixApi get instantMixApi {
    final inner = _inner.instantMixApi;
    return _instantMixApis.putIfAbsent(
      inner,
      () => _VisibilityInstantMixApi(inner, _context),
    );
  }

  @override
  ServerType get serverType => _inner.serverType;

  @override
  DeviceInfo get deviceInfo => _inner.deviceInfo;

  @override
  String get baseUrl => _inner.baseUrl;

  @override
  set baseUrl(String url) => _inner.baseUrl = url;

  @override
  String? get accessToken => _inner.accessToken;

  @override
  set accessToken(String? token) => _inner.accessToken = token;

  @override
  String? get userId => _inner.userId;

  @override
  set userId(String? id) => _inner.userId = id;

  // Keep the session on the routed client. A profile change must not leave
  // a cached profile or PIN proof in the visibility wrapper.
  ProfileAwareClient? get _profile =>
      _inner is ProfileAwareClient ? _inner as ProfileAwareClient : null;

  @override
  String? get profileId => _profile?.profileId;

  @override
  set profileId(String? id) => _profile?.profileId = id;

  @override
  String? get profileToken => _profile?.profileToken;

  @override
  set profileToken(String? token) => _profile?.profileToken = token;

  @override
  Map<String, String> authHeaders() => serverAuthHeaders(_inner);

  @override
  AuthApi get authApi => _inner.authApi;

  @override
  PlaybackApi get playbackApi => _inner.playbackApi;

  @override
  ImageApi get imageApi => _inner.imageApi;

  @override
  TrickplayApi? get trickplayApi => _inner.trickplayApi;

  @override
  SessionApi get sessionApi => _inner.sessionApi;

  @override
  SystemApi get systemApi => _inner.systemApi;

  @override
  UserViewsApi get userViewsApi => _inner.userViewsApi;

  @override
  LiveTvApi get liveTvApi => _inner.liveTvApi;

  @override
  DisplayPreferencesApi get displayPreferencesApi =>
      _inner.displayPreferencesApi;

  @override
  UsersApi get usersApi => _inner.usersApi;

  @override
  AdminSystemApi get adminSystemApi => _inner.adminSystemApi;

  @override
  AdminUsersApi get adminUsersApi => _inner.adminUsersApi;

  @override
  AdminLibraryApi get adminLibraryApi => _inner.adminLibraryApi;

  @override
  AdminEnvironmentApi get adminEnvironmentApi => _inner.adminEnvironmentApi;

  @override
  AdminTasksApi get adminTasksApi => _inner.adminTasksApi;

  @override
  AdminPluginsApi get adminPluginsApi => _inner.adminPluginsApi;

  @override
  AdminDevicesApi get adminDevicesApi => _inner.adminDevicesApi;

  @override
  AdminApiKeysApi get adminApiKeysApi => _inner.adminApiKeysApi;

  @override
  AdminBackupApi get adminBackupApi => _inner.adminBackupApi;

  @override
  AdminLiveTvApi get adminLiveTvApi => _inner.adminLiveTvApi;

  @override
  AdminItemsApi get adminItemsApi => _inner.adminItemsApi;

  // hidden-vault: keep optional 3.1 server APIs available through the
  // visibility wrapper instead of silently degrading Emby administration.
  @override
  EmbyAdminApi? get embyAdminApi => _inner.embyAdminApi;

  @override
  SyncPlayApi? get syncPlayApi => _inner.syncPlayApi;

  @override
  ClientLogApi? get clientLogApi => _inner.clientLogApi;

  @override
  GamesApi? get gamesApi => _inner.gamesApi;

  @override
  void dispose() => _inner.dispose();
}

class _Context implements VisibilityContext {
  final VisibilityMediaServerClient _client;

  _Context(this._client);

  @override
  HiddenContentService? get service => _client.visibilityService;

  @override
  Set<String> get enteredVaults {
    final session = VaultSessionController.instance;
    if (!session.hasUnlocked) return const {};
    return session.enteredVaults(_client.scope);
  }

  @override
  void noteVaultActivity(String vaultId) =>
      VaultSessionController.instance.touch(_client.scope, vaultId);
}

class _VisibilityUserLibraryApi implements UserLibraryApi {
  final UserLibraryApi _inner;
  final VisibilityContext _context;

  _VisibilityUserLibraryApi(this._inner, this._context);

  @override
  Future<Map<String, dynamic>> getItem(String itemId) async {
    final data = await _inner.getItem(itemId);
    final service = _context.service;
    if (service == null) return data;
    await service.ensureReady();
    if (!service.isActive) return data;
    final verdict = (await service.settle([data])).single;
    if (verdict.isVisible) return data;
    final vaultId = verdict.vaultId;
    if (vaultId != null && _context.enteredVaults.contains(vaultId)) {
      _context.noteVaultActivity(vaultId);
      return data;
    }
    throw HiddenContentRefusal(itemId);
  }

  @override
  bool get supportsNumericUserRatings => _inner.supportsNumericUserRatings;

  @override
  Future<void> markFavorite(String itemId) => _inner.markFavorite(itemId);

  @override
  Future<void> unmarkFavorite(String itemId) => _inner.unmarkFavorite(itemId);

  @override
  Future<void> markPlayed(String itemId) => _inner.markPlayed(itemId);

  @override
  Future<void> unmarkPlayed(String itemId) => _inner.unmarkPlayed(itemId);

  @override
  Future<void> updatePlayedPosition(
    String itemId, {
    required int positionTicks,
  }) => _inner.updatePlayedPosition(itemId, positionTicks: positionTicks);

  @override
  Future<void> updateUserRating(String itemId, {required bool likes}) =>
      _inner.updateUserRating(itemId, likes: likes);

  @override
  Future<void> updateNumericUserRating(
    String itemId, {
    required double rating,
  }) => _inner.updateNumericUserRating(itemId, rating: rating);

  @override
  Future<void> deleteUserRating(String itemId) =>
      _inner.deleteUserRating(itemId);
}

/// Retain Emby's optional "hide from Continue Watching" API without
/// advertising it on servers that do not implement the capability.
class _VisibilityResumeUserLibraryApi extends _VisibilityUserLibraryApi
    implements ResumeVisibilityApi {
  _VisibilityResumeUserLibraryApi(super.inner, super.context);

  @override
  Future<void> setHiddenFromResume(String itemId, {required bool hidden}) =>
      (_inner as ResumeVisibilityApi).setHiddenFromResume(
        itemId,
        hidden: hidden,
      );
}

class _VisibilityInstantMixApi implements InstantMixApi {
  final InstantMixApi _inner;
  final VisibilityContext _context;

  _VisibilityInstantMixApi(this._inner, this._context);

  @override
  Future<Map<String, dynamic>> getInstantMix(
    String itemId, {
    int? limit,
  }) async {
    final response = await _inner.getInstantMix(itemId, limit: limit);
    final service = _context.service;
    if (service == null) return response;
    await service.ensureReady();
    if (!service.isActive) return response;
    final items = [
      for (final item in (response['Items'] as List?) ?? const [])
        if (item is Map) item.cast<String, dynamic>(),
    ];
    final entered = _context.enteredVaults;
    final visible = await service.visible(
      items,
      allow: entered.isEmpty ? null : (_, vaultId) => entered.contains(vaultId),
    );
    return {...response, 'Items': visible};
  }
}
