import 'package:flutter/foundation.dart';
import 'package:get_it/get_it.dart';
import 'package:server_core/server_core.dart';

import '../../../auth/repositories/session_repository.dart';
import 'hidden_content_registry.dart';
import 'hidden_content_service.dart';
import 'visibility_media_server_client.dart';

/// One public slideshow, bound to the filtered client that supplied it.
/// Opening a vault never grants an exception to this surface.
class ScreensaverScope {
  ScreensaverScope._(this.client, this._session, this._selection, this._rules)
    : _profile = client.profileId,
      _generation = _rules.generation;

  final VisibilityMediaServerClient client;
  final SessionRepository _session;
  final int _selection;
  final String? _profile;
  final HiddenContentService _rules;
  final int _generation;

  static ScreensaverScope? capture() {
    final getIt = GetIt.instance;
    if (!getIt.isRegistered<SessionRepository>() ||
        !getIt.isRegistered<MediaServerClient>()) {
      return null;
    }
    final session = getIt<SessionRepository>();
    final client = getIt<MediaServerClient>();
    final selection = session.accountSelectionGeneration;
    if (client is! VisibilityMediaServerClient || selection == null) {
      return null;
    }
    final rules = client.visibilityService;
    if (rules == null) return null;
    final scope = ScreensaverScope._(client, session, selection, rules);
    return scope.isCurrent ? scope : null;
  }

  bool get isCurrent => sameAccount && _generation == _rules.generation;

  bool get sameAccount {
    final getIt = GetIt.instance;
    return getIt.isRegistered<MediaServerClient>() &&
        identical(getIt<MediaServerClient>(), client) &&
        getIt.isRegistered<SessionRepository>() &&
        identical(getIt<SessionRepository>(), _session) &&
        _session.state == SessionState.ready &&
        _session.accountSelectionGeneration == _selection &&
        _session.activeServerId == _rules.scope.serverId &&
        _session.activeUserId == _rules.scope.userId &&
        client.scope == _rules.scope &&
        client.profileId == _profile &&
        identical(
          HiddenContentRegistry.instance.existing(client.scope),
          _rules,
        );
  }

  VoidCallback watch(VoidCallback invalidate) {
    void check() {
      if (!isCurrent) invalidate();
    }

    _rules.addListener(check);
    final subscription = _session.stateStream.listen((_) => check());
    return () {
      _rules.removeListener(check);
      subscription.cancel();
    };
  }

  // ParentBackdropItemId is not the item the visibility filter approved.
  bool get allowInheritedArt => !_rules.isActive;
  bool allows(Map<String, dynamic> raw) => !_rules.isHiddenNow(raw);
}
