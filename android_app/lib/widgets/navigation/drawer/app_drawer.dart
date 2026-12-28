import 'package:aves/model/filters/container/album_group.dart';
import 'package:aves/model/filters/covered/stored_album.dart';
import 'package:aves/model/filters/trash.dart';
import 'package:aves/model/settings/settings.dart';
import 'package:aves/model/source/album.dart';
import 'package:aves/model/source/collection_lens.dart';
import 'package:aves/model/source/collection_source.dart';
import 'package:aves/model/source/location/country.dart';
import 'package:aves/model/source/location/place.dart';
import 'package:aves/model/source/tag.dart';
import 'package:aves/services/common/services.dart';
import 'package:aves/theme/durations.dart';
import 'package:aves/theme/icons.dart';
import 'package:aves/theme/styles.dart';
import 'package:aves/utils/android_file_utils.dart';
import 'package:aves/utils/file_utils.dart';
import 'package:aves/sync/gi_kit.dart';
import 'package:aves/sync/gi_share.dart';
import 'package:aves/sync/gi_style.dart' show GiIconBadge;
import 'package:aves/sync/sync_controller.dart';
import 'package:aves/sync/google_photos_page.dart';
import 'package:aves/sync/pc_photos_page.dart';
import 'package:aves/sync/sync_page.dart';
import 'package:aves/widgets/about/about_page.dart';
import 'package:aves/widgets/collection/collection_page.dart';
import 'package:aves/widgets/common/extensions/build_context.dart';
import 'package:aves/widgets/common/extensions/media_query.dart';
import 'package:aves/widgets/common/identity/aves_logo.dart';
import 'package:aves/widgets/debug/app_debug_page.dart';
import 'package:aves/widgets/explorer/page.dart';
import 'package:aves/widgets/filter_grids/albums_page.dart';
import 'package:aves/widgets/filter_grids/countries_page.dart';
import 'package:aves/widgets/filter_grids/places_page.dart';
import 'package:aves/widgets/filter_grids/tags_page.dart';
import 'package:aves/widgets/home/home_page.dart';
import 'package:aves/widgets/navigation/drawer/collection_nav_tile.dart';
import 'package:aves/widgets/navigation/drawer/page_nav_tile.dart';
import 'package:aves/widgets/navigation/drawer/tile.dart';
import 'package:aves/widgets/navigation/nav_item.dart';
import 'package:aves/widgets/settings/settings_page.dart';
import 'package:aves_model/aves_model.dart';
import 'package:aves_utils/aves_utils.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

class const AppDrawer({
  super.key,
  final CollectionLens? currentCollection,
  final String? currentExplorerPath,
}) extends StatefulWidget {
  // collection loaded in the `CollectionPage`, if any
  // current path loaded in the `ExplorerPage`, if any
  @override
  State<AppDrawer> createState() => _AppDrawerState();

  static List<AlbumBaseFilter> _getDefaultAlbums(BuildContext context) {
    final source = context.read<CollectionSource>();
    final specialAlbums = source.rawAlbums.where((album) {
      final type = androidFileUtils.getAlbumType(album);
      return [AlbumType.camera, AlbumType.download, AlbumType.screenshots].contains(type);
    }).toList()..sort(source.compareAlbumsByName);
    return specialAlbums.map((v) => StoredAlbumFilter(v, source.getStoredAlbumDisplayName(context, v))).toList();
  }

  static List<AlbumBaseFilter>? _getCustomAlbums(BuildContext context) {
    final source = context.read<CollectionSource>();
    return settings.drawerAlbumBookmarks?.map((v) {
      if (v is StoredAlbumFilter) {
        final album = v.album;
        return StoredAlbumFilter(album, source.getStoredAlbumDisplayName(context, album));
      }
      return v;
    }).toList();
  }

  static List<AlbumBaseFilter> effectiveAlbumBookmarks(BuildContext context) {
    return _getCustomAlbums(context) ?? _getDefaultAlbums(context);
  }
}

class _AppDrawerState extends State<AppDrawer> with WidgetsBindingObserver {
  // using the default controller conflicts
  // with bottom nav bar primary scroll monitoring
  final ScrollController _scrollController = ScrollController();
  late Future<List<Object>> _profileSwitchFuture;
  bool _profileSwitchPermissionRequested = false;

  CollectionLens? get currentCollection => widget.currentCollection;

  @override
  void initState() {
    super.initState();
    _initProfileSwitchFuture();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _scrollController.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == .resumed && _profileSwitchPermissionRequested) {
      _profileSwitchPermissionRequested = false;
      _initProfileSwitchFuture();
      setState(() {});
    }
  }

  void _initProfileSwitchFuture() {
    _profileSwitchFuture = Future.wait([
      appProfileService.canRequestInteractAcrossProfiles(),
      appProfileService.canInteractAcrossProfiles(),
      appProfileService.getProfileSwitchingLabel(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final drawerItems = <Widget>[
      _buildHeader(context),
      _buildGiLinks(context),
      _inset(_buildHomeLink()),
      ..._buildTypeLinks().map(_inset),
      _inset(_buildAlbumLinks(context)),
      ..._buildPageLinks(context).map(_inset),
      if (settings.enableBin) ...[
        const SizedBox(height: 10),
        _inset(binTile(context)),
        const SizedBox(height: 10),
      ],
      if (!kReleaseMode) ...[
        const Divider(),
        debugTile,
      ],
    ];

    return Drawer(
      child: ListTileTheme(
        data: ListTileTheme.of(context).copyWith(
          selectedColor: Theme.of(context).colorScheme.onSurface,
          selectedTileColor: Theme.of(context).colorScheme.onSurface.withValues(alpha: .09),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
          titleTextStyle: Theme.of(context).textTheme.bodyLarge!.copyWith(fontSize: 15.5, fontWeight: .w500),
          horizontalTitleGap: 18,
          visualDensity: VisualDensity.compact,
        ),
        child: Selector<MediaQueryData, double>(
          selector: (context, mq) => mq.safeBottomPadding,
          builder: (context, safeBottomPadding, child) {
            final textScaler = MediaQuery.textScalerOf(context);
            final iconTheme = IconTheme.of(context);
            return SingleChildScrollView(
              controller: _scrollController,
              // key is expected by test driver
              key: const Key('drawer-scrollview'),
              padding: EdgeInsets.only(bottom: safeBottomPadding),
              child: IconTheme(
                data: iconTheme.copyWith(
                  size: textScaler.scale(iconTheme.size!),
                ),
                child: Column(
                  children: drawerItems,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _inset(Widget child) => Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: child);

  /// Inf Gallery: lo que tiene que ver con la laptop y Google, en una tarjeta.
  Widget _buildGiLinks(BuildContext context) {
    void go(String routeName, WidgetBuilder builder) {
      final nav = Navigator.maybeOf(context);
      nav?.pop();
      nav?.push(MaterialPageRoute(settings: RouteSettings(name: routeName), builder: builder));
    }

    Widget row(String key, IconData icon, Color color, String title, VoidCallback onTap, {Widget? subtitle}) => GiPress(
      key: Key(key),
      scale: .98,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            GiIconBadge(icon: icon, color: color, size: 36),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: .start,
                children: [
                  Text(title, style: const TextStyle(fontSize: 15.5, fontWeight: .w600)),
                  ?subtitle,
                ],
              ),
            ),
          ],
        ),
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      child: Material(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: .05),
        borderRadius: BorderRadius.circular(18),
        clipBehavior: Clip.antiAlias,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Column(
            children: [
              ListenableBuilder(
                listenable: SyncController.instance,
                builder: (context, _) {
                  final c = SyncController.instance;
                  final connected = c.state == LinkState.connected;
                  return row(
                    'drawer-gi-sync',
                    Icons.sync_alt_rounded,
                    GiColors.violet,
                    'Sincronizar con PC',
                    () => go(GiSyncPage.routeName, (_) => const GiSyncPage()),
                    subtitle: c.pairing == null
                        ? null
                        : Text(
                            connected ? c.pcName : 'Desconectada',
                            maxLines: 1,
                            overflow: .ellipsis,
                            style: giDim(context, 12.5).copyWith(color: connected ? GiColors.green : null),
                          ),
                  );
                },
              ),
              row('drawer-gi-pc-photos', Icons.laptop_windows_rounded, GiColors.cyan, 'Fotos en mi PC', () => go(GiPcPhotosPage.routeName, (_) => const GiPcPhotosPage())),
              row('drawer-gi-google-photos', Icons.cloud_rounded, GiColors.orange, 'Mis fotos de Google', () => go(GiGooglePhotosPage.routeName, (_) => const GiGooglePhotosPage())),
              row('drawer-gi-share', Icons.ios_share_rounded, GiColors.pink, 'Compartir la app', () => showGiShare(context)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final l10n = context.l10n;

    Future<void> goTo(String routeName, WidgetBuilder pageBuilder) async {
      Navigator.maybeOf(context)?.pop();
      await Future.pause(ADurations.drawerTransitionLoose);
      await Navigator.maybeOf(context)?.push(
        MaterialPageRoute(
          settings: RouteSettings(name: routeName),
          builder: pageBuilder,
        ),
      );
    }

    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 14, 8, 10),
        child: Column(
          crossAxisAlignment: .start,
          children: [
            Row(
              children: [
                const AvesLogo(size: 40),
                const SizedBox(width: 12),
                Expanded(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(l10n.appName, style: AStyles.appNameStyle(context, l10n.appName).copyWith(fontSize: 21)),
                  ),
                ),
                IconButton(
                  // key is expected by test driver
                  key: const Key('drawer-about-button'),
                  tooltip: l10n.drawerAboutButton,
                  onPressed: () => goTo(AboutPage.routeName, (_) => const AboutPage()),
                  icon: const Icon(AIcons.info),
                ),
                IconButton(
                  // key is expected by test driver
                  key: const Key('drawer-settings-button'),
                  tooltip: l10n.drawerSettingsButton,
                  onPressed: () => goTo(SettingsPage.routeName, (_) => const SettingsPage()),
                  icon: const Icon(AIcons.settings),
                ),
              ],
            ),
            FutureBuilder<List<Object>>(
              future: _profileSwitchFuture,
              builder: (context, snapshot) {
                final flags = snapshot.data;
                if (flags == null) return const SizedBox();

                final canRequestInteractAcrossProfiles = flags[0] as bool;
                final canSwitchProfile = flags[1] as bool;
                final profileSwitchingLabel = flags[2] as String;
                if ((!canRequestInteractAcrossProfiles && !canSwitchProfile) || profileSwitchingLabel.isEmpty) return const SizedBox();

                return OutlinedButton(
                  onPressed: () async {
                    if (canSwitchProfile) {
                      await appProfileService.switchProfile();
                    } else {
                      _profileSwitchPermissionRequested = await appProfileService.requestInteractAcrossProfiles();
                    }
                  },
                  child: Text(profileSwitchingLabel),
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHomeLink() {
    // route name used for display purposes, no actual routing
    const displayRoute = HomePage.routeName;
    const leading = DrawerPageIcon(route: displayRoute);
    const title = DrawerPageTitle(route: displayRoute);

    switch (settings.homeNavItem.route) {
      case CollectionPage.routeName:
        final filters = settings.homeCustomCollection;
        if (filters.isNotEmpty) {
          return CollectionNavTile(
            leading: leading,
            title: title,
            filters: filters,
            isSelected: () => setEquals(currentCollection?.filters, filters),
          );
        }
      case ExplorerPage.routeName:
        final path = settings.homeCustomExplorerPath;
        if (path != null) {
          return PageNavTile(
            leading: leading,
            title: title,
            navItem: AvesNavItem(route: ExplorerPage.routeName, path: path),
            isSelected: () => widget.currentExplorerPath == path,
          );
        }
    }
    return const SizedBox();
  }

  List<Widget> _buildTypeLinks() {
    final hiddenFilters = settings.hiddenFilters;
    final typeBookmarks = settings.drawerTypeBookmarks;
    final currentFilters = currentCollection?.filters;
    final tiles = typeBookmarks
        .where((filter) => !hiddenFilters.contains(filter))
        .map(
          (filter) => CollectionNavTile(
            // key is expected by test driver
            key: Key('drawer-type-${filter?.key}'),
            leading: DrawerFilterIcon(filter: filter),
            title: DrawerFilterTitle(filter: filter),
            filters: {filter},
            isSelected: () {
              if (currentFilters == null || currentFilters.length > 1) return false;
              return currentFilters.firstOrNull == filter;
            },
          ),
        )
        .toList();
    return [
      if (tiles.isNotEmpty) const SizedBox(height: 8),
      ...tiles,
    ];
  }

  Widget _buildAlbumLinks(BuildContext context) {
    final source = context.read<CollectionSource>();
    final currentFilters = currentCollection?.filters;
    return StreamBuilder<AlbumsChangedEvent>(
      stream: source.eventBus.on<AlbumsChangedEvent>(),
      builder: (context, _) {
        final albums = AppDrawer.effectiveAlbumBookmarks(context);
        if (albums.isEmpty) return const SizedBox();
        return Column(
          children: [
            const SizedBox(height: 10),
            ...albums.map(
              (filter) => AlbumNavTile(
                filter: filter,
                isSelected: () {
                  if (currentFilters == null || currentFilters.length != 1) return false;
                  return currentFilters.firstOrNull == filter;
                },
              ),
            ),
          ],
        );
      },
    );
  }

  List<Widget> _buildPageLinks(BuildContext context) {
    final pageBookmarks = settings.drawerPageBookmarks;
    if (pageBookmarks.isEmpty) return [];

    final source = context.read<CollectionSource>();
    final itemCountFormatter = settings.avesLocale.decimalNumberFormat();
    Widget tile(String route, [int? count]) => PageNavTile(
      // key is expected by test driver
      key: Key('drawer-page-$route'),
      trailing: count == null ? null : Text(itemCountFormatter.format(count)),
      navItem: AvesNavItem(route: route),
    );
    // Lo que está vacío no se muestra (países, lugares y etiquetas).
    Widget counted<E>(String route, int Function() count) => StreamBuilder<E>(
      stream: source.eventBus.on<E>(),
      builder: (context, _) => count() == 0 ? const SizedBox() : tile(route, count()),
    );
    return [
      const SizedBox(height: 10),
      ...pageBookmarks.map(
        (route) => switch (route) {
          AlbumListPage.routeName => StreamBuilder<AlbumsChangedEvent>(
            stream: source.eventBus.on<AlbumsChangedEvent>(),
            builder: (context, _) => tile(route, source.rawAlbums.length),
          ),
          CountryListPage.routeName => counted<CountriesChangedEvent>(route, () => source.sortedCountries.length),
          PlaceListPage.routeName => counted<PlacesChangedEvent>(route, () => source.sortedPlaces.length),
          TagListPage.routeName => counted<TagsChangedEvent>(route, () => source.sortedTags.length),
          _ => tile(route),
        },
      ),
    ];
  }

  Widget binTile(BuildContext context) {
    final source = context.read<CollectionSource>();
    final trashSize = source.trashedEntries.map((entry) => entry.sizeBytes).sum;

    const filter = TrashFilter.instance;
    return CollectionNavTile(
      leading: const DrawerFilterIcon(filter: filter),
      title: const DrawerFilterTitle(filter: filter),
      trailing: Text(formatFileSize(settings.avesLocale, trashSize, round: 0)),
      filters: {filter},
      isSelected: () => currentCollection?.filters.contains(filter) ?? false,
    );
  }

  Widget get debugTile => const PageNavTile(
    // key is expected by test driver
    key: Key('drawer-debug'),
    navItem: AvesNavItem(route: AppDebugPage.routeName),
  );
}
