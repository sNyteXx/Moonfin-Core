import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get_it/get_it.dart';
import 'package:go_router/go_router.dart';
import 'package:moonfin_design/moonfin_design.dart';

import '../../../data/models/aggregated_item.dart';
import '../../../preference/user_preferences.dart';
import '../../../ui/widgets/focus/locked_focus_row.dart';
import '../../../ui/widgets/fullscreen_backdrop_switcher.dart';
import '../../../ui/widgets/grid_button_card.dart';
import '../../../ui/widgets/home_row_spacing.dart';
import '../../../ui/widgets/info_area.dart';
import '../../../ui/widgets/media_card.dart';
import '../../../util/focus/key_event_utils.dart';
import '../model/vault_config.dart';
import '../session/vault_session.dart';
import 'vault_routes.dart';
import 'vault_screen_scope.dart';
import 'vault_strings.dart';
import 'widgets/vault_card_metrics.dart';
import 'widgets/vault_item_card.dart';
import 'widgets/vault_media_bar.dart';

/// A vault's home, laid out like the app's home screen: the focused title's
/// backdrop behind everything, its details in the info area on top, and rows
/// of the same cards below, all limited to this vault's hidden content.
///
/// The backdrop is this screen's own, not the app's background service, so
/// nothing of the vault stays behind once the screen is gone.
class VaultHomeScreen extends StatelessWidget {
  final String vaultId;

  const VaultHomeScreen({super.key, required this.vaultId});

  @override
  Widget build(BuildContext context) => VaultScreenScope(
    vaultId: vaultId,
    builder: (context, vault) => _VaultHome(vault: vault),
  );
}

class _RowSpec {
  final String title;
  final Future<List<AggregatedItem>> Function() load;
  final bool landscape;
  final VaultLibrary? library;
  final bool isLibraryNavigation;

  bool get offersSlides => !isLibraryNavigation && !landscape;

  _RowSpec(
    this.title,
    this.load, {
    this.landscape = false,
    this.library,
    this.isLibraryNavigation = false,
  });
}

/// The "see all" card at the end of a library row.
const _seeAllPrefix = '__vault_see_all__:';

/// A stable, UI-only shortcut to a configured library. Never sent to Jellyfin.
const _libraryPrefix = '__vault_library__:';

class _VaultHome extends StatefulWidget {
  final VaultContext vault;

  const _VaultHome({required this.vault});

  @override
  State<_VaultHome> createState() => _VaultHomeState();
}

class _VaultHomeState extends State<_VaultHome> with WidgetsBindingObserver {
  static const _sidePadding = tvTopNavbarRowInset + 16;

  late List<_RowSpec> _specs;
  final List<List<AggregatedItem>?> _rows = [];
  final List<bool> _rowFailed = [];
  final List<FocusNode> _rowNodes = [];
  final List<GlobalKey> _rowKeys = [];
  final FocusNode _searchNode = FocusNode(debugLabel: 'vault-search');
  final FocusNode _barNode = FocusNode(debugLabel: 'vault-media-bar');
  final FocusNode _retryNode = FocusNode(debugLabel: 'vault-retry');
  final ScrollController _scroll = ScrollController();
  List<AggregatedItem> _slides = const [];
  int _slide = 0;
  Timer? _rotation;
  bool _current = false;
  bool _locked = false;
  final _session = VaultSessionController.instance;

  AggregatedItem? _focused;
  Timer? _focusSettle;
  bool _focusClaimed = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _session.addListener(_checkLock);
  }

  // VaultScreenScope redirects on lock, but the outgoing route can still be
  // visible during the transition. Remove the entire dashboard immediately.
  void _checkLock() {
    if (_locked ||
        _session.isEntered(widget.vault.scope, widget.vault.vault.id)) {
      return;
    }
    _focusSettle?.cancel();
    _rotation?.cancel();
    setState(() => _locked = true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_rows.isEmpty) _load();
    _current = ModalRoute.isCurrentOf(context) ?? true;
    _scheduleRotation();
  }

  /// Reads every row. On a reload the old rows stay up until their new
  /// content arrives, so the screen doesn't blink and focus stays put.
  void _load({bool keepRows = false}) {
    final s = VaultStrings.of(context);
    final repo = widget.vault.repository;
    final libraries = repo.libraries.toList(growable: false);
    _specs = [
      if (libraries.isNotEmpty)
        _RowSpec(
          s.libraries,
          () async => [
            for (final library in libraries)
              AggregatedItem(
                id: '$_libraryPrefix${library.libraryId}',
                serverId: '',
                rawData: {'Name': library.name},
              ),
          ],
          isLibraryNavigation: true,
        ),
      _RowSpec(s.continueWatching, repo.continueWatching, landscape: true),
      _RowSpec(s.nextUp, repo.nextUp, landscape: true),
      _RowSpec(s.recentlyAdded, repo.recentlyAdded),
      for (final library in libraries)
        _RowSpec(
          library.name,
          () => repo.libraryRow(library),
          library: library,
        ),
    ];
    _rowFailed
      ..clear()
      ..addAll(List.filled(_specs.length, false));
    final generation = ++_generation;
    if (!keepRows || _rows.length != _specs.length) {
      _rows
        ..clear()
        ..addAll(List.filled(_specs.length, null));
    }
    while (_rowNodes.length < _specs.length) {
      _rowNodes.add(FocusNode(debugLabel: 'vault-row-${_rowNodes.length}'));
      _rowKeys.add(GlobalKey());
    }
    for (var i = 0; i < _specs.length; i++) {
      unawaited(
        _specs[i].load().then(
          (items) => _rowLoaded(generation, i, items),
          onError: (Object _) =>
              _rowLoaded(generation, i, const [], failed: true),
        ),
      );
    }
  }

  void _rowLoaded(
    int generation,
    int index,
    List<AggregatedItem> items, {
    bool failed = false,
  }) {
    if (!mounted || _locked || generation != _generation) return;
    final hadFocus = _rowNodes[index].hasFocus;
    setState(() {
      _rows[index] = items;
      _rowFailed[index] = failed;
      if (_specs[index].offersSlides) _updateSlides();
    });
    if (hadFocus && items.isEmpty) _moveFocusFrom(index);
    _claimInitialFocus();
  }

  /// The focused row emptied (its last title marked watched while watched
  /// ones are hidden): focus goes to the nearest row below, else above.
  void _moveFocusFrom(int index) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _locked || !_current) return;
      for (final i in [
        for (var i = index + 1; i < _rows.length; i++) i,
        for (var i = index - 1; i >= 0; i--) i,
      ]) {
        if (_hasItems(i)) {
          _rowNodes[i].requestFocus();
          return;
        }
      }
      _searchNode.requestFocus();
    });
  }

  // Only actual poster rows from this repository. Recently added comes first;
  // the library rows fill gaps and still work if the recent query failed.
  void _updateSlides() {
    final previous = _slides.elementAtOrNull(_slide)?.id;
    final seen = <String>{};
    final items = [
      for (var i = 0; i < _rows.length; i++)
        if (_specs[i].offersSlides)
          for (final item in _rows[i] ?? const <AggregatedItem>[])
            if (item.id.isNotEmpty && seen.add(item.id)) item,
    ];
    final withArt = items.where((item) => item.backdropImageTags.isNotEmpty);
    _slides = (withArt.length >= 2 ? withArt : items).take(10).toList();
    _slide = _slides.indexWhere((item) => item.id == previous);
    if (_slide < 0) _slide = 0;
    _scheduleRotation();
  }

  void _claimInitialFocus() {
    if (_focusClaimed || (_slides.isEmpty && _rows.contains(null))) return;
    _focusClaimed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _locked || !_current || _searchNode.hasFocus) return;
      final first = _rows.indexWhere((r) => r?.isNotEmpty ?? false);
      if (_slides.isNotEmpty) {
        _barNode.requestFocus();
      } else if (first >= 0) {
        _rowNodes[first].requestFocus();
      } else {
        _searchNode.requestFocus();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _scheduleRotation();

  void _scheduleRotation() {
    _rotation?.cancel();
    if (_locked ||
        !_current ||
        !_barNode.hasFocus ||
        _slides.length < 2 ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
      return;
    }
    final prefs = GetIt.instance<UserPreferences>();
    if (!prefs.get(UserPreferences.mediaBarAutoAdvance)) return;
    final ms = prefs.get(UserPreferences.mediaBarIntervalMs);
    if (ms > 0) {
      _rotation = Timer(Duration(milliseconds: ms), () => _advance(1));
    }
  }

  void _advance(int step) {
    if (_locked || !_current || _slides.length < 2) return;
    setState(() => _slide = (_slide + step) % _slides.length);
    _scheduleRotation();
  }

  /// After a change from the context menu, the rows are read again.
  void _reload() {
    if (!mounted || _locked) return;
    if (_retryNode.hasFocus) _focusClaimed = false;
    widget.vault.repository.clear();
    setState(() => _load(keepRows: true));
  }

  @override
  void dispose() {
    _session.removeListener(_checkLock);
    WidgetsBinding.instance.removeObserver(this);
    _rotation?.cancel();
    _barNode.dispose();
    _retryNode.dispose();
    _focusSettle?.cancel();
    for (final node in _rowNodes) {
      node.dispose();
    }
    _searchNode.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _onFocusItem(AggregatedItem item) {
    _focusSettle?.cancel();
    if (item.id.startsWith(_seeAllPrefix)) return;
    final target = item.id.startsWith(_libraryPrefix) ? null : item;
    // Settles for a moment so fast scrolling doesn't swap the backdrop and
    // the info area for every card passed.
    _focusSettle = Timer(const Duration(milliseconds: 120), () {
      if (mounted &&
          !_locked &&
          !_barNode.hasFocus &&
          _focused?.id != target?.id) {
        setState(() => _focused = target);
      }
    });
  }

  bool _hasItems(int index) => (_rows[index] ?? const []).isNotEmpty;

  void _focusHeader() {
    _focusSettle?.cancel();
    if (_slides.isEmpty) {
      _searchNode.requestFocus();
    } else {
      setState(() => _focused = null);
      _barNode.requestFocus();
    }
  }

  void _focusContent() {
    if (_rowFailed.contains(true)) {
      _retryNode.requestFocus();
    } else {
      _onVerticalNavigation(-1, false);
    }
  }

  bool _onVerticalNavigation(int from, bool isUp) {
    var next = from;
    do {
      next += isUp ? -1 : 1;
    } while (next >= 0 && next < _rows.length && !_hasItems(next));
    if (next < 0) {
      if (_rowFailed.contains(true)) {
        _retryNode.requestFocus();
      } else {
        _focusHeader();
      }
      unawaited(
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
      return true;
    }
    if (next >= _rows.length) return true;
    _rowNodes[next].requestFocus();
    final rowContext = _rowKeys[next].currentContext;
    if (rowContext != null) {
      unawaited(
        Scrollable.ensureVisible(
          rowContext,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        ),
      );
    }
    return true;
  }

  String? _backdropUrl(AggregatedItem? item) {
    if (item == null) return null;
    final images = widget.vault.client.imageApi;
    final own = item.backdropImageTags;
    if (own.isNotEmpty) {
      return images.getBackdropImageUrl(
        item.id,
        maxWidth: 1280,
        tag: own.first,
      );
    }
    return vaultImageUrl(images, item, landscape: true, maxWidth: 1280);
  }

  @override
  Widget build(BuildContext context) {
    if (_locked) return const ColoredBox(color: Colors.black);
    final s = VaultStrings.of(context);
    final vault = widget.vault;
    final slide = _slides.elementAtOrNull(_slide);
    final backdrop = _backdropUrl(_focused ?? slide);
    final rtl = Directionality.of(context) == TextDirection.rtl;
    void openSlide() {
      if (!_locked && _current && slide != null) openVaultItem(context, slide);
    }

    return Scaffold(
      backgroundColor: AppColorScheme.background,
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Unmount on missing art: a null URL can leave the last frame up.
          if (backdrop != null && backdrop.isNotEmpty)
            RepaintBoundary(
              child: FullscreenBackdropSwitcher(
                imageUrl: backdrop,
                duration: const Duration(milliseconds: 400),
              ),
            ),
          const _Scrim(),
          SafeArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(
                    _sidePadding,
                    12,
                    _sidePadding,
                    0,
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          vault.vault.name,
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(
                                color: AppColorScheme.onSurface.withValues(
                                  alpha: 0.7,
                                ),
                              ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      IconButton(
                        focusNode: _searchNode,
                        tooltip: s.search,
                        icon: const Icon(Icons.search),
                        onPressed: () =>
                            GoRouter.of(context)
                                .push(VaultRoutes.search(vault.vault.id)),
                      ),
                      IconButton(
                        tooltip: s.lock,
                        icon: const Icon(Icons.lock_outline),
                        onPressed: () => VaultSessionController.instance.lock(
                          vault.scope,
                          vault.vault.id,
                          VaultLockReason.manual,
                        ),
                      ),
                    ],
                  ),
                ),
                if (_focused == null && slide != null)
                  Focus(
                    focusNode: _barNode,
                    onFocusChange: (focused) {
                      if (focused) _focusSettle?.cancel();
                      setState(_scheduleRotation);
                    },
                    onKeyEvent: dpadKeyHandler(
                      onLeft: () => _advance(rtl ? 1 : -1),
                      onRight: () => _advance(rtl ? -1 : 1),
                      onSelect: openSlide,
                      onUp: _searchNode.requestFocus,
                      onDown: _focusContent,
                    ),
                    child: VaultMediaBar(
                      item: slide,
                      count: _slides.length,
                      current: _slide,
                      focused: _barNode.hasFocus,
                      onStep: _advance,
                      onOpen: openSlide,
                    ),
                  )
                else if (_focused != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: _sidePadding,
                    ),
                    child: InfoArea(item: _focused),
                  ),
                Expanded(child: _rowsList(s)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _rowsList(VaultStrings s) {
    final loading = _rows.any((r) => r == null);
    final failed = _rowFailed.contains(true);
    final empty = !loading && _rows.every((r) => r!.isEmpty);
    if (empty && !failed) return Center(child: Text(s.empty));
    return Column(
      children: [
        if (failed)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              _sidePadding,
              4,
              _sidePadding,
              4,
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    s.someRowsFailed,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
                Focus(
                  canRequestFocus: false,
                  onKeyEvent: dpadKeyHandler(
                    onUp: _focusHeader,
                    onDown: () => _onVerticalNavigation(-1, false),
                  ),
                  child: TextButton(
                    focusNode: _retryNode,
                    onPressed: _reload,
                    child: Text(s.retry),
                  ),
                ),
              ],
            ),
          ),
        Expanded(
          child: FocusTraversalGroup(
            child: ListView.builder(
              controller: _scroll,
              padding: const EdgeInsets.only(bottom: 48),
              itemCount: _specs.length + (loading ? 1 : 0),
              itemBuilder: (context, index) {
                if (index == _specs.length) {
                  return const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                final items = _rows[index];
                if (items == null || items.isEmpty) {
                  return const SizedBox.shrink();
                }
                return _row(s, index, items);
              },
            ),
          ),
        ),
      ],
    );
  }

  static IconData _iconForLibrary(VaultLibrary library) =>
      switch (library.collectionType?.toLowerCase()) {
        'tvshows' => Icons.tv_outlined,
        'movies' => Icons.movie_outlined,
        _ => Icons.video_library_outlined,
      };

  Widget _row(VaultStrings s, int index, List<AggregatedItem> items) {
    final spec = _specs[index];
    final shortcut = spec.isLibraryNavigation;
    final metrics = VaultCardMetrics.of(landscape: spec.landscape);
    // Like Home's small library tiles, square with a poster's height. Their
    // captions are inside the tile, not underneath it.
    final width = shortcut ? metrics.imageHeight : metrics.width;
    final rowHeight = shortcut
        ? metrics.headroom + metrics.imageHeight + 16
        : metrics.rowHeight +
              classicRowPadding(GetIt.instance<UserPreferences>());
    final library = spec.library;
    final rowItems = [
      ...items,
      if (library != null)
        AggregatedItem(
          id: '$_seeAllPrefix${library.libraryId}',
          serverId: '',
          rawData: {'Name': s.seeAll},
        ),
    ];
    final images = widget.vault.client.imageApi;
    void open(AggregatedItem item) {
      if (spec.isLibraryNavigation) {
        final libraryId = item.id.substring(_libraryPrefix.length);
        final target = widget.vault.vault.library(libraryId);
        if (target != null && target.hasTags) {
          GoRouter.of(context)
              .push(VaultRoutes.library(widget.vault.vault.id, libraryId));
        }
      } else if (item.id.startsWith(_seeAllPrefix)) {
        GoRouter.of(
          context,
        ).push(VaultRoutes.library(widget.vault.vault.id, library!.libraryId));
      } else {
        openVaultItem(context, item);
      }
    }

    return Column(
      key: _rowKeys[index],
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            _sidePadding,
            homeRowHeaderTop(false),
            8,
            8,
          ),
          child: Text(
            spec.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: AppColorScheme.onSurface,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        LockedFocusRow<AggregatedItem>(
          items: rowItems,
          itemKey: (item, _) => item.id,
          hubKey: 'vault:${widget.vault.vault.id}:$index',
          focusNode: _rowNodes[index],
          height: rowHeight + 10,
          itemExtent: width,
          itemSpacing: metrics.expansion ? MediaCard.focusGap(width) : 12,
          clipBehavior: metrics.expansion ? Clip.none : Clip.hardEdge,
          padding: EdgeInsets.fromLTRB(
            _sidePadding,
            metrics.headroom + 5,
            20,
            5,
          ),
          onIndexChanged: (_, item) => _onFocusItem(item),
          onVerticalNavigation: (isUp) => _onVerticalNavigation(index, isUp),
          onTap: (_, item) => open(item),
          onLongPress: (_, item) {
            if (spec.isLibraryNavigation || item.id.startsWith(_seeAllPrefix)) {
              return;
            }
            showVaultItemMenu(context, item, onChanged: _reload);
          },
          itemBuilder: (context, item, _, isFocused) {
            if (spec.isLibraryNavigation) {
              final libraryId = item.id.substring(_libraryPrefix.length);
              final target = widget.vault.vault.library(libraryId);
              if (target == null) return const SizedBox.shrink();
              return Align(
                alignment: Alignment.topCenter,
                child: GridButtonCard(
                  icon: _iconForLibrary(target),
                  label: target.name,
                  width: width,
                  height: metrics.imageHeight,
                  cardFocusExpansion: metrics.expansion,
                  externalIsFocused: isFocused,
                  onTap: () => open(item),
                ),
              );
            }
            if (item.id.startsWith(_seeAllPrefix)) {
              return Align(
                alignment: Alignment.topCenter,
                child: GridButtonCard(
                  icon: Icons.grid_view,
                  label: s.seeAll,
                  width: metrics.width,
                  height: metrics.imageHeight,
                  cardFocusExpansion: metrics.expansion,
                  externalIsFocused: isFocused,
                  onTap: () => open(item),
                ),
              );
            }
            return Align(
              alignment: Alignment.topCenter,
              child: VaultItemCard(
                item: item,
                images: images,
                metrics: metrics,
                externalIsFocused: isFocused,
                onChanged: _reload,
              ),
            );
          },
        ),
      ],
    );
  }
}

/// The same darkening as behind the home screen's rows.
class _Scrim extends StatelessWidget {
  const _Scrim();

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            AppColorScheme.scrim.withValues(alpha: 0.8),
            AppColorScheme.scrim.withValues(alpha: 0.4),
            AppColorScheme.scrim.withValues(alpha: 0.8),
          ],
          stops: const [0.0, 0.3, 1.0],
        ),
      ),
      child: const SizedBox.expand(),
    ),
  );
}
