import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:mocktail/mocktail.dart';
import 'package:moonfin/custom/hidden_vault/data/hidden_content_registry.dart';
import 'package:moonfin/custom/hidden_vault/data/vault_store.dart';
import 'package:moonfin/custom/hidden_vault/data/visibility_media_server_client.dart';
import 'package:moonfin/custom/hidden_vault/hidden_vault.dart';
import 'package:moonfin/custom/hidden_vault/model/vault_config.dart';
import 'package:moonfin/custom/hidden_vault/session/vault_session.dart';
import 'package:moonfin/custom/similar/similar_titles.dart';
import 'package:moonfin/data/models/aggregated_item.dart';
import 'package:moonfin/data/repositories/item_mutation_repository.dart';
import 'package:moonfin/data/repositories/mdblist_repository.dart';
import 'package:moonfin/data/repositories/search_repository.dart';
import 'package:moonfin/data/repositories/tmdb_repository.dart';
import 'package:moonfin/data/services/plugin_sync_service.dart';
import 'package:moonfin/data/services/seerr/seerr_api_models.dart';
import 'package:moonfin/data/viewmodels/item_detail_view_model.dart';
import 'package:moonfin/data/viewmodels/search_view_model.dart';
import 'package:moonfin/preference/preference_constants.dart';
import 'package:moonfin/preference/user_preferences.dart';
import 'package:server_core/server_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'harness.dart';

class _PluginSync extends Mock implements PluginSyncService {}

class _Tmdb extends Mock implements TmdbRepository {}

class _Client extends FakeMediaServerClient {
  _Client(super.itemsApi);

  @override
  GamesApi? get gamesApi => null;
}

/// A card as Moonfin's server plugin sends it: no tags, and an episode names
/// its series by title only.
Map<String, dynamic> _card(String id, String type, {bool played = false}) => {
  'Id': id,
  'Name': id,
  'Type': type,
  if (type == 'Episode') 'SeriesName': 'Some series',
  'UserData': {'Played': played},
};

SeerrDiscoverItem _seerr(int id, {String? library, String? library4k}) =>
    SeerrDiscoverItem(
      id: id,
      title: 'Title $id',
      mediaInfo: library == null && library4k == null
          ? null
          : SeerrMediaInfo(
              jellyfinMediaId: library,
              jellyfinMediaId4k: library4k,
            ),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Harness h;
  late VisibilityMediaServerClient client;

  setUp(() async {
    h = Harness()..seedStandard();
    await h.configure();
    await const VaultDeviceSettings(syncEnabled: false).save(h.store, scope);
    HiddenContentRegistry.debugReset(store: h.store, now: () => h.now);
    client = VisibilityMediaServerClient(
      _Client(h.server),
      serverId: scope.serverId,
    );
  });

  tearDown(() async {
    VaultSessionController.debugReset();
    HiddenContentRegistry.debugReset();
    h.service.dispose();
    await GetIt.I.reset();
  });

  void openVault(String vaultId) => VaultSessionController.instance
    ..unlock(scope, vaultId)
    ..enter(scope, vaultId);

  List<AggregatedItem> cards(Map<String, String> typeById) => [
    for (final MapEntry(key: id, value: type) in typeById.entries)
      AggregatedItem(
        id: id,
        serverId: scope.serverId,
        rawData: _card(id, type),
      ),
  ];

  Future<List<String>> visible(
    Map<String, String> typeById, {
    bool allowEntered = false,
  }) async => [
    for (final item in await HiddenVault.visiblePluginItems(
      client,
      cards(typeById),
      allowEntered: allowEntered,
    ))
      item.id,
  ];

  group('items the server plugin picked', () {
    test('lose the vault titles although the cards carry no tags', () async {
      expect(
        await visible({
          'a1': 'Series',
          'a3': 'Series',
          's2': 'Series',
          'm1': 'Movie',
          'm3': 'Movie',
          'f2': 'Movie',
          'f3': 'Movie',
        }),
        ['a3', 'm3', 'f3'],
      );
    });

    test('a title tagged after the last index build stays out too', () async {
      await client.visibilityService!.ensureReady();
      h.server.movie('lib-movies', 'new', tags: ['Adult']);
      expect(await visible({'new': 'Movie', 'f3': 'Movie'}), ['f3']);
    });

    test('an episode card is judged by the series it leaves out', () async {
      expect(
        await visible({
          's2e1': 'Episode',
          's1e1': 'Episode',
          'unknown': 'Episode',
        }),
        ['s1e1'],
      );
    });

    test('nothing unchecked shows when the lookup fails', () async {
      await client.visibilityService!.ensureReady();
      h.server.tagLookupError = StateError('offline');
      expect(
        await visible({'f3': 'Movie', 's1e1': 'Episode', 'p1': 'Person'}),
        ['p1'],
      );
    });

    test('an open vault counts only for a list about one item', () async {
      openVault('shows');
      const both = {'s2': 'Series', 'a1': 'Series', 's3': 'Series'};
      expect(await visible(both, allowEntered: true), ['s2', 's3']);
      expect(await visible(both), ['s3']);
    });

    test('without rules nothing is asked and nothing is lost', () async {
      await client.visibilityService!.saveConfig(VaultConfig(vaults: []));
      h.server.resetCalls();
      expect(await visible({'s2': 'Series', 's2e1': 'Episode'}), [
        's2',
        's2e1',
      ]);
      expect(h.server.calls, isEmpty);
    });
  });

  group('Seerr titles', () {
    Future<List<int>> shown(
      List<SeerrDiscoverItem> titles, {
      MediaServerClient? on,
      bool includeWatched = false,
      bool allowEntered = false,
    }) async => [
      for (final title in await visibleSeerrTitles(
        on ?? client,
        titles,
        includeWatched: includeWatched,
        allowEntered: allowEntered,
      ))
        title.id,
    ];

    test('that are hidden or watched in the library stay out', () async {
      h.server.markPlayed('f3');
      final titles = [
        _seerr(1),
        _seerr(2, library: 's2'),
        _seerr(3, library: 'f3'),
        _seerr(4, library: 's3'),
        _seerr(5, library: 's3', library4k: 'f2'),
      ];
      expect(await shown(titles), [1, 4]);
      expect(await shown(titles, includeWatched: true), [1, 3, 4]);
    });

    test('an open vault counts only for a list about one item', () async {
      openVault('shows');
      final titles = [_seerr(2, library: 's2')];
      expect(await shown(titles, allowEntered: true), [2]);
      expect(await shown(titles), isEmpty);
    });

    test('a failed lookup hides library titles only under rules', () async {
      await client.visibilityService!.ensureReady();
      h.server.tagLookupError = StateError('offline');
      final titles = [_seerr(1), _seerr(4, library: 's3')];
      expect(await shown(titles), [1]);
      expect(await shown(titles, on: _Client(h.server)), [1, 4]);
    });
  });

  group('screens', () {
    late _PluginSync plugin;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final store = PreferenceStore();
      await store.init();
      final prefs = UserPreferences(store);
      await prefs.set(
        UserPreferences.recommendationSystemSource,
        RecommendationSystemSource.local,
      );
      plugin = _PluginSync();
      when(() => plugin.seerrAvailable).thenReturn(false);
      when(() => plugin.recommendationsSupported).thenReturn(true);
      when(() => plugin.smartSearchEnabled).thenReturn(true);
      GetIt.I.registerSingleton<UserPreferences>(prefs);
      GetIt.I.registerSingleton<PluginSyncService>(plugin);
    });

    test('Similar shows neither vault titles nor watched ones', () async {
      when(
        () => plugin.fetchSimilarItems(
          client,
          's3',
          limit: any(named: 'limit'),
        ),
      ).thenAnswer(
        (_) async => {
          'Items': [
            _card('s2', 'Series'),
            _card('s1', 'Series'),
            _card('a4', 'Series', played: true),
            _card('a5', 'Series'),
          ],
        },
      );
      final tmdb = _Tmdb();
      final vm = ItemDetailViewModel(
        itemId: 's3',
        client: client,
        mutations: ItemMutationRepository(client),
        mdbListRepository: MdbListRepository(client, tmdb),
        tmdbRepository: tmdb,
      );
      addTearDown(vm.dispose);
      await vm.load();
      for (var i = 0; i < 200 && !vm.similarInitialLoadComplete; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect([for (final item in vm.similar) item.id], ['s1', 'a5']);
      expect(vm.similarSource, SimilarSource.moonfin);
    });

    test('the smart search drops vault titles', () async {
      when(() => plugin.fetchSmartSearch(client, any())).thenAnswer(
        (_) async => {
          'Ready': true,
          'Items': [_card('f2', 'Movie'), _card('f3', 'Movie')],
        },
      );
      final vm = SearchViewModel(
        SearchRepository(client),
        client,
        pluginSync: plugin,
      );
      addTearDown(vm.dispose);
      vm.searchImmediate('a quiet film');
      for (var i = 0; i < 400 && vm.smartResults.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }

      expect([for (final item in vm.smartResults.items) item.id], ['f3']);
    });
  });

  test('watched films and shows go, watched music stays', () {
    AggregatedItem item(String id, String type, {bool played = true}) =>
        AggregatedItem(
          id: id,
          serverId: scope.serverId,
          rawData: _card(id, type, played: played),
        );
    final items = [
      item('film', 'Movie'),
      item('album', 'MusicAlbum'),
      item('show', 'Series', played: false),
      item('other', 'Movie', played: false),
    ];
    expect([for (final i in unwatchedTitles(items, 2)) i.id], [
      'album',
      'show',
    ]);
  });
}
