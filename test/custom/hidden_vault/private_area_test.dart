import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:moonfin/auth/repositories/session_repository.dart';
import 'package:moonfin/custom/hidden_vault/data/hidden_content_registry.dart';
import 'package:moonfin/custom/hidden_vault/data/vault_store.dart';
import 'package:moonfin/custom/hidden_vault/data/visibility_media_server_client.dart';
import 'package:moonfin/custom/hidden_vault/session/vault_session.dart';
import 'package:moonfin/custom/hidden_vault/ui/vault_access.dart';
import 'package:moonfin/custom/hidden_vault/ui/vault_home_screen.dart';
import 'package:moonfin/custom/hidden_vault/ui/vault_library_screen.dart';
import 'package:moonfin/custom/hidden_vault/model/vault_config.dart';
import 'package:moonfin/custom/hidden_vault/ui/vault_routes.dart';
import 'package:moonfin/custom/hidden_vault/ui/vault_settings_screen.dart';
import 'package:moonfin/custom/hidden_vault/ui/widgets/vault_card_metrics.dart';
import 'package:moonfin/custom/hidden_vault/ui/widgets/vault_item_card.dart';
import 'package:moonfin/custom/hidden_vault/ui/widgets/vault_media_bar.dart';
import 'package:moonfin/data/services/media_server_client_factory.dart';
import 'package:moonfin/data/models/aggregated_item.dart';
import 'package:moonfin/l10n/app_localizations.dart';
import 'package:moonfin/preference/user_preferences.dart';
import 'package:moonfin/ui/navigation/destinations.dart';
import 'package:moonfin/ui/widgets/fullscreen_backdrop_switcher.dart';
import 'package:moonfin/ui/widgets/grid_button_card.dart';
import 'package:moonfin/ui/widgets/info_area.dart';
import 'package:moonfin/ui/widgets/mediabar/media_bar_title.dart';
import 'package:moonfin/ui/widgets/offline_aware_image.dart';
import 'package:moonfin/ui/widgets/pin_entry_dialog.dart';
import 'package:moonfin/util/platform_detection.dart';
import 'package:server_core/server_core.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'harness.dart';

class _BackdropApi extends FakeImageApi {
  final requested = <String>{};

  String _url(String itemId, String? tag) {
    requested.add(itemId);
    return 'test-art/$itemId/$tag';
  }

  @override
  String getBackdropImageUrl(
    String itemId, {
    int? maxWidth,
    int? index,
    String? tag,
  }) => _url(itemId, tag);

  @override
  String getThumbImageUrl(String itemId, {int? maxWidth, String? tag}) =>
      _url(itemId, tag);

  @override
  String getPrimaryImageUrl(
    String itemId, {
    int? maxWidth,
    int? maxHeight,
    String? tag,
  }) => _url(itemId, tag);
}

class _Client extends FakeMediaServerClient {
  _Client(super.itemsApi, this.images);

  final _BackdropApi images;

  @override
  ImageApi get imageApi => images;
}

class _Session extends Fake implements SessionRepository {
  @override
  String? get activeServerId => scope.serverId;

  @override
  String? get activeUserId => scope.userId;
}

/// The way in: tapping "Version" under About asks for the PIN, the private
/// area opens on its vaults, and each one leads to its own home.
void main() {
  late VisibilityMediaServerClient client;
  late Harness harness;
  late _BackdropApi images;

  setUp(() async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues({});
    final store = PreferenceStore();
    await store.init();
    GetIt.instance.registerSingleton<PreferenceStore>(store);
    GetIt.instance.registerSingleton<UserPreferences>(UserPreferences(store));
    GetIt.instance.registerSingleton<SessionRepository>(_Session());
    HiddenContentRegistry.debugReset(store: MemoryVaultStore());
    VaultSessionController.debugReset();
    harness = Harness()..seedStandard();
    images = _BackdropApi();
    client = VisibilityMediaServerClient(
      _Client(harness.server, images),
      serverId: scope.serverId,
      onlineItemsApi: () => harness.server,
    );
    GetIt.instance.registerSingleton<MediaServerClient>(client);
    GetIt.instance.registerSingleton<MediaServerClientFactory>(
      FakeClientFactory(client),
    );
    await client.visibilityService!.saveConfig(standardConfig());
  });

  tearDown(() async {
    VaultSessionController.debugReset();
    await GetIt.instance.reset();
  });

  Future<GoRouter> pumpApp(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    // A TV-sized window, as the dialogs are laid out for one.
    tester.view.physicalSize = const Size(1920, 1080);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final router = GoRouter(
      initialLocation: '/',
      redirect: (context, state) =>
          VaultRoutes.redirect(state.uri.path, fallback: '/'),
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => Scaffold(
            body: Builder(
              builder: (context) => ListTile(
                title: const Text('Version'),
                onTap: () => VaultSettingsEntry.open(context),
              ),
            ),
          ),
        ),
        GoRoute(
          path: Destinations.home,
          builder: (_, _) => const Text('Regular home'),
        ),
        GoRoute(
          path: '/item/:id',
          builder: (_, state) => Text('Detail ${state.pathParameters['id']}'),
        ),
        ...VaultRoutes.routes(),
      ],
    );
    await tester.pumpWidget(
      MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
      ),
    );
    await tester.pumpAndSettle();
    return router;
  }

  Future<void> typePin(WidgetTester tester, String pin) async {
    for (final digit in pin.split('')) {
      await tester.sendKeyEvent(
        LogicalKeyboardKey(LogicalKeyboardKey.digit0.keyId + int.parse(digit)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('Version → PIN → the vault list → the Anime home', (
    tester,
  ) async {
    await VaultAccess.pinFor(scope)!.setPin('1234');
    final router = await pumpApp(tester);

    await tester.tap(find.text('Version'));
    await tester.pumpAndSettle();
    expect(find.byType(PinEntryDialog), findsOneWidget);

    await typePin(tester, '1234');
    expect(find.byType(VaultSettingsScreen), findsOneWidget);
    // The vaults to open come first.
    final anime = find.text('Anime').first;
    expect(find.text('Serien/Filme'), findsWidgets);

    await tester.tap(anime);
    await tester.pumpAndSettle();
    expect(find.byType(VaultHomeScreen), findsOneWidget);
    expect(
      router.routerDelegate.currentConfiguration.last.matchedLocation,
      VaultRoutes.home('anime'),
    );
    expect(VaultSessionController.instance.isUnlocked(scope, 'anime'), isTrue);
    expect(VaultSessionController.instance.isUnlocked(scope, 'shows'), isFalse);
  });

  testWidgets('the vault home works like the home screen', (tester) async {
    await VaultAccess.pinFor(scope)!.setPin('1234');
    await pumpApp(tester);
    await tester.tap(find.text('Version'));
    await tester.pumpAndSettle();
    await typePin(tester, '1234');
    await tester.tap(find.text('Anime').first);
    await tester.pumpAndSettle();

    AggregatedItem? focused() =>
        tester.widget<InfoArea>(find.byType(InfoArea)).item;

    String slide() =>
        tester.widget<MediaBarTitle>(find.byType(MediaBarTitle)).title;
    final firstSlide = slide();
    const titles = ['a1', 'a2', 'm1', 'm2'];
    expect(titles, contains(firstSlide));
    final calls = harness.server.calls.length;
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    expect(titles, contains(slide()));
    expect(slide(), isNot(firstSlide));
    expect(harness.server.calls, hasLength(calls));

    // Navigation shortcuts are the first row and never become media items.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      find.widgetWithText(GridButtonCard, 'Filme (Anime)'),
      findsOneWidget,
    );

    // Down: continue watching.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    expect(['a2e1', 'm1'], contains(focused()?.id));

    // Down: next up.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    expect(focused()?.id, 'a1e1');

    // Down again: recently added, then right along the row.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    final first = focused()?.id;
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    expect(focused()?.id, isNot(first));

    // The rows only ever hold this vault's titles, no ordinary ones.
    for (final id in ['a3', 'a5', 's1', 's2', 'f2']) {
      expect(find.text(id), findsNothing);
    }
  });

  Future<GoRouter> openTvHome(WidgetTester tester) async {
    PlatformDetection.setTvMode(true);
    addTearDown(() => PlatformDetection.setTvMode(false));
    final router = await pumpApp(tester);
    VaultSessionController.instance.unlock(scope, 'anime');
    unawaited(router.push(VaultRoutes.home('anime')));
    await tester.pumpAndSettle();
    return router;
  }

  Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  VaultMediaBar bar(WidgetTester tester) =>
      tester.widget<VaultMediaBar>(find.byType(VaultMediaBar));

  testWidgets('TV slides never request art from a locked vault', (tester) async {
    const references = {
      'thumb': {'ParentThumbItemId': 'f2', 'ParentThumbImageTag': 'thumb'},
      'backdrop': {
        'ParentBackdropItemId': 'f2',
        'ParentBackdropImageTags': ['backdrop'],
      },
      'series': {'SeriesId': 's2', 'SeriesPrimaryImageTag': 'poster'},
    };
    for (final entry in references.entries) {
      harness.server.add('lib-anime-movies', {
        'Id': entry.key,
        'Name': entry.key,
        'Type': 'Movie',
        'Tags': ['private'],
        ...entry.value,
      });
    }
    await openTvHome(tester);
    expect(VaultSessionController.instance.isUnlocked(scope, 'shows'), isFalse);
    final visited = <String>{};
    for (var i = 0; i < bar(tester).count; i++) {
      visited.add(bar(tester).item.id);
      await press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(visited, containsAll(references.keys));
    expect(images.requested, isEmpty);
  });

  testWidgets('TV slides remove the painted backdrop on a title without art', (
    tester,
  ) async {
    harness.server.add('lib-anime-movies', {
      'Id': 'illustrated',
      'Name': 'Illustrated',
      'Type': 'Movie',
      'Tags': ['private'],
      'ImageTags': {'Thumb': 'own'},
    });
    // Prime the TV-sized decode so the old frame really is painted.
    final provider = ArtworkDecode.provider(
      'test-art/illustrated/own',
      width: ArtworkDecode.widthFor(1920, 1),
    );
    final key = await provider.obtainKey(ImageConfiguration.empty);
    final image = (await tester.runAsync(
      () => createTestImage(width: 4, height: 4),
    ))!;
    imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image))),
    );
    await openTvHome(tester);
    for (var i = 0; i < bar(tester).count; i++) {
      if (bar(tester).item.id == 'illustrated') break;
      await press(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(bar(tester).item.id, 'illustrated');
    final backdrop = find.descendant(
      of: find.byType(FullscreenBackdropSwitcher),
      matching: find.byType(RawImage),
    );
    expect(tester.widget<RawImage>(backdrop).image, isNotNull);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(bar(tester).item.id, isNot('illustrated'));
    expect(backdrop, findsNothing);
  });

  testWidgets(
    'TV slides keep their art and position through focus and route changes',
    (tester) async {
      for (final id in ['one', 'two', 'public']) {
        harness.server.add('lib-anime-movies', {
          'Name': id,
          'Id': id,
          'Type': 'Movie',
          'Tags': [if (id != 'public') 'private'],
          'BackdropImageTags': ['art'],
          'Overview': 'About $id',
        });
      }
      final router = await openTvHome(tester);
      String slide() =>
          tester.widget<MediaBarTitle>(find.byType(MediaBarTitle)).title;
      String? art() => tester
          .widget<FullscreenBackdropSwitcher>(
            find.byType(FullscreenBackdropSwitcher),
          )
          .imageUrl;
      final first = slide();
      final bar = find.byType(VaultMediaBar);
      final expandedHeight = tester.getSize(bar).height;
      expect(expandedHeight, greaterThan(tester.view.physicalSize.height / 2));
      final shortcut = find.widgetWithText(GridButtonCard, 'Anime');
      final side = VaultCardMetrics.of(landscape: false).imageHeight;
      expect(tester.getSize(shortcut), Size.square(side));
      expect(['one', 'two'], contains(first));
      expect(art(), 'test-art/$first/art');
      expect(find.text('About $first'), findsOneWidget);
      await press(tester, LogicalKeyboardKey.arrowRight);
      final second = slide();
      expect({first, second}, {'one', 'two'});
      expect(art(), 'test-art/$second/art');
      await press(tester, LogicalKeyboardKey.arrowLeft);
      expect(slide(), first);

      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(tester.getSize(bar).height, lessThan(expandedHeight));
      expect(tester.widget<GridButtonCard>(shortcut).externalIsFocused, isTrue);
      await tester.pump(const Duration(seconds: 11));
      expect(slide(), first);
      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.select);
      expect(find.text('Detail $first'), findsOneWidget);
      await tester.pump(const Duration(seconds: 11));
      router.pop();
      await tester.pumpAndSettle();
      expect(slide(), first);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump(const Duration(seconds: 11));
      expect(slide(), first);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump(const Duration(seconds: 10));
      await tester.pumpAndSettle();
      expect(slide(), second);
      expect(art(), 'test-art/$second/art');
    },
  );

  testWidgets('TV can retry and move from rows back to the bar and search', (
    tester,
  ) async {
    harness.server.failTaggedLibraries.add('lib-anime');
    final router = await openTvHome(tester);
    expect(find.text('Retry'), findsOneWidget);
    harness.server.failTaggedLibraries.clear();
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('Retry'), findsNothing);
    expect(find.byType(VaultLibraryScreen), findsNothing);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(InfoArea), findsOneWidget);
    await tester.pump(const Duration(seconds: 11));
    expect(find.byType(MediaBarTitle), findsNothing);
    // Return before the debounced item change can steal the backdrop.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(find.byType(MediaBarTitle), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    // The TV input keeps blinking while focused.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(
      router.routerDelegate.currentConfiguration.last.matchedLocation,
      VaultRoutes.search('anime'),
    );
    router.pop();
    await tester.pumpAndSettle();
    await press(tester, LogicalKeyboardKey.arrowDown);
    final initial = tester
        .widget<MediaBarTitle>(find.byType(MediaBarTitle))
        .title;
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(
      tester.widget<MediaBarTitle>(find.byType(MediaBarTitle)).title,
      isNot(initial),
    );
  });

  testWidgets(
    'locking removes the vault art before the route finishes closing',
    (tester) async {
      await openTvHome(tester);
      await press(tester, LogicalKeyboardKey.arrowUp);
      expect(
        tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.search))
            .focusNode!
            .hasFocus,
        isTrue,
      );
      await press(tester, LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(
        VaultSessionController.instance.isEntered(scope, 'anime'),
        isFalse,
      );
      expect(find.byType(MediaBarTitle, skipOffstage: false), findsNothing);
      expect(
        find.byType(FullscreenBackdropSwitcher, skipOffstage: false),
        findsNothing,
      );
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 11));
      expect(find.text('Regular home'), findsOneWidget);
      expect(find.byType(VaultHomeScreen, skipOffstage: false), findsNothing);
    },
  );

  testWidgets('library shortcuts stay available when all titles are watched', (
    tester,
  ) async {
    for (final id in ['a1', 'a2', 'm1', 'm2']) {
      harness.server.markPlayed(id);
    }
    await client.visibilityService!.saveConfig(
      standardConfig().copyWith(
        settings: const VaultSettings(hideWatched: true),
      ),
    );
    await VaultAccess.pinFor(scope)!.setPin('1234');
    final router = await pumpApp(tester);
    await tester.tap(find.text('Version'));
    await tester.pumpAndSettle();
    await typePin(tester, '1234');
    await tester.tap(find.text('Anime').first);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(GridButtonCard, 'Anime'), findsOneWidget);
    expect(
      find.widgetWithText(GridButtonCard, 'Filme (Anime)'),
      findsOneWidget,
    );
    expect(find.byType(MediaBarTitle), findsNothing);
    await tester.tap(find.widgetWithText(GridButtonCard, 'Anime'));
    await tester.pumpAndSettle();
    expect(find.byType(VaultLibraryScreen), findsOneWidget);
    expect(
      router.routerDelegate.currentConfiguration.last.matchedLocation,
      VaultRoutes.library('anime', 'lib-anime'),
    );
    expect(
      find.text(
        'No unwatched hidden titles. Turn off Hide watched to see watched titles.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('failed library queries show retry without hiding navigation', (
    tester,
  ) async {
    harness.server.failTaggedLibraries.add('lib-anime');
    await VaultAccess.pinFor(scope)!.setPin('1234');
    await pumpApp(tester);
    await tester.tap(find.text('Version'));
    await tester.pumpAndSettle();
    await typePin(tester, '1234');
    await tester.tap(find.text('Anime').first);
    await tester.pumpAndSettle();

    expect(find.widgetWithText(GridButtonCard, 'Anime'), findsOneWidget);
    expect(
      find.text(
        'Some rows could not be loaded. Libraries are still available.',
      ),
      findsOneWidget,
    );
    harness.server.failTaggedLibraries.clear();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Some rows could not be loaded. Libraries are still available.',
      ),
      findsNothing,
    );
    expect(find.widgetWithText(GridButtonCard, 'Anime'), findsOneWidget);
  });

  testWidgets('the library grid and search lay out their cards', (
    tester,
  ) async {
    await VaultAccess.pinFor(scope)!.setPin('1234');
    final router = await pumpApp(tester);
    await tester.tap(find.text('Version'));
    await tester.pumpAndSettle();
    await typePin(tester, '1234');
    await tester.tap(find.text('Anime').first);
    await tester.pumpAndSettle();

    unawaited(router.push(VaultRoutes.library('anime', 'lib-anime')));
    await tester.pumpAndSettle();
    expect(find.byType(VaultItemCard), findsNWidgets(2));
    // Room above the first row for a focused card to grow into.
    final grid = tester.widget<GridView>(find.byType(GridView));
    final metrics = VaultCardMetrics.of(landscape: false);
    expect(
      (grid.padding! as EdgeInsets).top,
      greaterThanOrEqualTo(metrics.headroom),
    );

    unawaited(router.push(VaultRoutes.search('anime')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'a');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byType(VaultItemCard), findsWidgets);
  });

  testWidgets('a wrong PIN keeps it all closed', (tester) async {
    await VaultAccess.pinFor(scope)!.setPin('1234');
    await pumpApp(tester);

    await tester.tap(find.text('Version'));
    await tester.pumpAndSettle();
    await typePin(tester, '9999');
    expect(find.byType(VaultSettingsScreen), findsNothing);
    expect(find.byType(VaultHomeScreen), findsNothing);
    expect(VaultSessionController.instance.isUnlocked(scope, 'anime'), isFalse);
  });

  testWidgets('a vault link without the PIN goes nowhere', (tester) async {
    await VaultAccess.pinFor(scope)!.setPin('1234');
    final router = await pumpApp(tester);
    router.go(VaultRoutes.home('anime'));
    await tester.pumpAndSettle();
    expect(find.byType(VaultHomeScreen), findsNothing);
    expect(find.text('Version'), findsOneWidget);
  });
}
