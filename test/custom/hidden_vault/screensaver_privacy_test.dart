import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:mocktail/mocktail.dart';
import 'package:moonfin/auth/repositories/session_repository.dart';
import 'package:moonfin/custom/hidden_vault/data/hidden_content_registry.dart';
import 'package:moonfin/custom/hidden_vault/data/vault_store.dart';
import 'package:moonfin/custom/hidden_vault/data/visibility_media_server_client.dart';
import 'package:moonfin/custom/hidden_vault/model/vault_config.dart';
import 'package:moonfin/custom/hidden_vault/session/vault_session.dart';
import 'package:moonfin/preference/preference_constants.dart';
import 'package:moonfin/preference/user_preferences.dart';
import 'package:moonfin/ui/screensaver/screensaver_content_service.dart';
import 'package:moonfin/ui/screensaver/screensaver_view.dart';
import 'package:server_core/server_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'harness.dart';

class _Session extends Mock implements SessionRepository {}

class _Images extends FakeImageApi {
  final requested = <String>[];

  @override
  String getBackdropImageUrl(
    String itemId, {
    int? maxWidth,
    int? index,
    String? tag,
  }) {
    requested.add(itemId);
    return '/art/$itemId';
  }
}

class _Client extends FakeMediaServerClient {
  _Client(super.itemsApi);

  final _images = _Images();

  @override
  _Images get imageApi => _images;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Harness h;
  late UserPreferences prefs;
  late _Client raw;
  late VisibilityMediaServerClient client;
  late _Session session;
  late StreamController<SessionState> states;
  late ScreensaverContentService screensaver;

  void series(String id, {String? parent, List<String> tags = const []}) {
    h.server.add('lib-shows', <String, dynamic>{
      'Id': id,
      'Type': 'Series',
      'Name': id,
      'Tags': tags,
      if (parent == null)
        'BackdropImageTags': <String>['test-art']
      else ...{
        'ParentBackdropItemId': parent,
        'ParentBackdropImageTags': <String>['inherited-art'],
      },
    });
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final store = PreferenceStore();
    await store.init();
    prefs = UserPreferences(store);
    await prefs.set(UserPreferences.screensaverLibraryIds, 'lib-shows');
    await prefs.set(
      UserPreferences.screensaverComponent,
      ScreensaverComponent.none,
    );
    h = Harness();
    series('public', tags: ['catalog']);
    series('hidden', tags: ['private']);
    await h.configure();
    await const VaultDeviceSettings(syncEnabled: false).save(h.store, scope);
    HiddenContentRegistry.debugReset(store: h.store, now: () => h.now);
    raw = _Client(h.server);
    client = VisibilityMediaServerClient(raw, serverId: scope.serverId);
    session = _Session();
    states = StreamController<SessionState>.broadcast();
    when(() => session.activeServerId).thenReturn(scope.serverId);
    when(() => session.activeUserId).thenReturn(scope.userId);
    when(() => session.state).thenReturn(SessionState.ready);
    when(() => session.accountSelectionGeneration).thenReturn(1);
    when(() => session.stateStream).thenAnswer((_) => states.stream);
    GetIt.I.registerSingleton<SessionRepository>(session);
    GetIt.I.registerSingleton<MediaServerClient>(client);
    GetIt.I.registerSingleton<UserPreferences>(prefs);
    screensaver = ScreensaverContentService(prefs);
  });

  tearDown(() async {
    VaultSessionController.debugReset();
    HiddenContentRegistry.debugReset();
    h.service.dispose();
    await states.close();
    await GetIt.I.reset();
  });

  for (final open in [false, true]) {
    test(
      'only public art, including while a vault is entered: $open',
      () async {
        if (open) {
          VaultSessionController.instance
            ..unlock(scope, 'shows')
            ..enter(scope, 'shows');
        }
        series('other', parent: 'hidden');
        series('unresolved', parent: 'missing');
        final rows = await screensaver.loadBatch();
        expect(rows.map((r) => r.name), ['public']);
        expect(raw.imageApi.requested, ['public']);
      },
    );
  }

  test('ordinary libraries without vault rules retain inherited art', () async {
    await client.visibilityService!.saveConfig(VaultConfig(vaults: []));
    screensaver = ScreensaverContentService(prefs);
    series('other', parent: 'visible-parent');
    final rows = await screensaver.loadBatch();
    expect(rows.map((r) => r.backdropUrl), contains('/art/visible-parent'));
  });

  Future<void> start(WidgetTester tester) async {
    series('second', tags: ['catalog']);
    await tester.pumpWidget(const MaterialApp(home: ScreensaverView()));
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(find.byType(ScreensaverSlide), findsOneWidget);
  }

  testWidgets('an empty refresh cannot recycle the old slideshow', (
    tester,
  ) async {
    await start(tester);
    await prefs.set(UserPreferences.screensaverLibraryIds, 'empty-library');
    await tester.pump(const Duration(seconds: 30));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(ScreensaverSlide), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(find.byType(ScreensaverSlide), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('a different account cannot receive a pending library result', () async {
    final pending = screensaver.loadBatch();
    when(() => session.accountSelectionGeneration).thenReturn(2);
    expect(await pending, isEmpty);
    expect(raw.imageApi.requested, isEmpty);
  });

  testWidgets('a rule change removes current and prefetched art immediately', (
    tester,
  ) async {
    await start(tester);
    await client.visibilityService!.saveConfig(
      VaultConfig(
        vaults: [
          VaultDefinition(
            id: 'shows',
            name: 'Shows',
            libraries: [
              VaultLibrary(
                libraryId: 'lib-shows',
                name: 'Shows',
                tags: ['private', 'catalog'],
              ),
            ],
          ),
        ],
      ),
    );
    await tester.pump();
    expect(find.byType(ScreensaverSlide), findsNothing);
    await tester.pump(const Duration(seconds: 32));
    expect(find.byType(ScreensaverSlide), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'a completed account round trip drops slides even during splash',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: ScreensaverView()));
      await tester.pump();
      expect(raw.imageApi.requested, ['public']);
      when(() => session.accountSelectionGeneration).thenReturn(3);
      states.add(SessionState.ready);
      await tester.pump(const Duration(seconds: 3));
      await tester.pump();
      expect(find.byType(ScreensaverSlide), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('switching accounts discards a visible slideshow', (
    tester,
  ) async {
    await start(tester);
    when(() => session.accountSelectionGeneration).thenReturn(null);
    states.add(SessionState.switching);
    await tester.pump();
    await tester.pump();
    expect(find.byType(ScreensaverSlide), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test(
    'an unresolved account must not fall through to unfiltered art',
    () async {
      raw.userId = null;
      expect(await screensaver.loadBatch(), isEmpty);
      expect(raw.imageApi.requested, isEmpty);
    },
  );
}
