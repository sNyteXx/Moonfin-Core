import 'package:drift/drift.dart' hide isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jellyfin_preference/jellyfin_preference.dart';
import 'package:moonfin/auth/services/silo_token_storage.dart';
import 'package:moonfin/custom/hidden_vault/data/visibility_media_server_client.dart';
import 'package:moonfin/data/database/offline_database.dart';
import 'package:moonfin/data/offline/connectivity_aware_media_server_client.dart';
import 'package:moonfin/data/offline/offline_catalog.dart';
import 'package:moonfin/data/repositories/offline_repository.dart';
import 'package:moonfin/data/services/pending_rating_store.dart';
import 'package:moonfin/data/services/storage_path_service.dart';
import 'package:server_core/server_core.dart';
import 'package:server_jellyfin/server_jellyfin.dart';
import 'package:server_silo/server_silo.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _device = DeviceInfo(
  id: 'device',
  name: 'Device',
  appName: 'Moonfin',
  appVersion: '1.0.0',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late OfflineDatabase db;
  late OfflineRepository repo;
  late OfflineCatalog catalog;
  late PendingRatingStore pendingRatings;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    final prefs = PreferenceStore();
    await prefs.init();
    pendingRatings = PendingRatingStore(prefs);
    db = OfflineDatabase(DatabaseConnection(NativeDatabase.memory()));
    repo = OfflineRepository(db);
    catalog = OfflineCatalog(repo);
  });

  tearDown(() async {
    catalog.dispose();
    await db.close();
  });

  ConnectivityAwareMediaServerClient wrap(MediaServerClient online) =>
      ConnectivityAwareMediaServerClient(
        online,
        useOffline: () => false,
        catalog: catalog,
        storagePath: StoragePathService(),
        pendingRatings: pendingRatings,
        offlineRepo: repo,
      );

  test('forwards profile fields and headers to a Silo client', () {
    final silo = SiloMediaServerClient(
      baseUrl: 'https://silo.example',
      deviceInfo: _device,
    )..accessToken = 'tok';
    final wrapped = wrap(silo);

    wrapped.profileId = 'p1';
    wrapped.profileToken = 'pvt_1';
    expect(silo.profileId, 'p1');
    expect(silo.profileToken, 'pvt_1');
    expect(wrapped.profileId, 'p1');
    expect(clientProfileId(wrapped), 'p1');

    final headers = serverAuthHeaders(wrapped);
    expect(headers['Authorization'], 'Bearer tok');
    expect(headers['X-Profile-Id'], 'p1');
    expect(headers['X-Profile-Token'], 'pvt_1');
  });

  test(
    'the outer vault filter preserves the active Silo session and profile',
    () {
      final silo = SiloMediaServerClient(
        baseUrl: 'https://silo.example',
        deviceInfo: _device,
      )..accessToken = 'tok';
      final routed = wrap(silo);
      final filtered = VisibilityMediaServerClient(routed, serverId: 's1');
      routed.profileId = 'p1';
      routed.profileToken = 'pvt_1';
      expect(siloClientOf(filtered), same(silo));
      expect(clientProfileId(filtered), 'p1');
      expect(serverAuthHeaders(filtered), serverAuthHeaders(routed));
      expect(filtered.itemsApi, isNot(same(routed.itemsApi)));
      filtered.profileToken = null;
      filtered.profileId = 'p2';
      expect(silo.profileId, 'p2');
      expect(silo.profileToken, isNull);
      expect(
        serverAuthHeaders(filtered).containsKey('X-Profile-Token'),
        isFalse,
      );
    },
  );

  test('is inert for a Jellyfin client', () {
    final jellyfin = JellyfinMediaServerClient(
      baseUrl: 'https://jf.example',
      deviceInfo: _device,
    )..accessToken = 'tok';
    final wrapped = wrap(jellyfin);

    wrapped.profileId = 'ignored';
    expect(wrapped.profileId, isNull);
    expect(wrapped.profileToken, isNull);
    final filtered = VisibilityMediaServerClient(wrapped, serverId: 's1');
    expect(clientProfileId(filtered), isNull);
    expect(serverAuthHeaders(filtered), serverAuthHeaders(wrapped));
    expect(serverAuthHeaders(wrapped), {
      'Authorization': buildServerAuthorizationHeader(
        scheme: 'MediaBrowser',
        deviceInfo: _device,
        accessToken: 'tok',
      ),
    });
  });
}
