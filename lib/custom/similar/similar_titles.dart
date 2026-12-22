/// What the fork leaves out of "Similar" on the detail pages: titles already
/// watched, and Seerr's picks that are hidden or watched in the library.
library;

import 'package:server_core/server_core.dart';

import '../../data/models/aggregated_item.dart';
import '../../data/services/seerr/seerr_api_models.dart';
import '../hidden_vault/hidden_vault.dart';

/// How many titles to ask a source for so [wanted] are left once the watched
/// ones are gone.
int similarFetchLimit(int wanted) => wanted * 3;

const _watchableTypes = {'Movie', 'Series', 'Season', 'Episode', 'Video'};

/// [items] without watched films and shows, [limit] at most. Music and books
/// stay, since having played those is no reason not to see them again.
List<AggregatedItem> unwatchedTitles(List<AggregatedItem> items, int limit) => [
  for (final item in items)
    if (!item.isPlayed || !_watchableTypes.contains(item.type)) item,
].take(limit).toList();

/// [titles] without the ones the vault hides and, unless [includeWatched], the
/// watched ones. Seerr knows neither, but names the library item of a title it
/// found there. A title without one is not in the library and stays.
///
/// While the vault has rules, a named item [client] can't show stays out, be
/// it hidden or not to be checked right now. [allowEntered] lets an open
/// vault's own titles through, for a list about one particular item only.
Future<List<SeerrDiscoverItem>> visibleSeerrTitles(
  MediaServerClient client,
  List<SeerrDiscoverItem> titles, {
  bool includeWatched = false,
  bool allowEntered = false,
}) async {
  final ids = {for (final title in titles) ..._libraryIds(title)};
  if (ids.isEmpty) return titles;

  var found = <AggregatedItem>[];
  try {
    final data = await client.itemsApi.getItems(
      ids: ids.toList(),
      fields: 'Tags,UserData',
      enableTotalRecordCount: false,
    );
    found = await HiddenVault.visiblePluginItems(client, [
      for (final raw in (data['Items'] as List?) ?? const [])
        if (raw is Map)
          AggregatedItem(
            id: raw['Id'].toString(),
            serverId: client.baseUrl,
            rawData: raw.cast<String, dynamic>(),
          ),
    ], allowEntered: allowEntered);
  } catch (_) {
    // Nothing found, which the rules below answer for.
  }
  final byId = {for (final item in found) item.id: item};
  final guarded = HiddenVault.guards(client);
  return [
    for (final title in titles)
      if (_libraryIds(title).every((id) {
        final item = byId[id];
        return item == null ? !guarded : includeWatched || !item.isPlayed;
      }))
        title,
  ];
}

Iterable<String> _libraryIds(SeerrDiscoverItem title) => [
  title.mediaInfo?.jellyfinMediaId,
  title.mediaInfo?.jellyfinMediaId4k,
].whereType<String>().where((id) => id.isNotEmpty);
