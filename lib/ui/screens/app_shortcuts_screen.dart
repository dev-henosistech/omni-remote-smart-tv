import 'package:material_ui/material_ui.dart';

import '../../core/errors/tv_exceptions.dart';
import '../../core/theme/app_theme.dart';
import '../../models/tv_app.dart';
import '../../models/tv_platform.dart';
import '../../state/app_controller.dart';
import '../widgets/connection_banner.dart';

/// 8. Application Shortcuts Screen: displays fetched installed TV apps,
/// popular quick-launch shortcuts (YouTube, Netflix, Prime Video, etc.),
/// and user-pinned favorites persisted per Smart TV.
class AppShortcutsScreen extends StatefulWidget {
  const AppShortcutsScreen({
    super.key,
    required this.controller,
    required this.onOpenDiscovery,
  });

  final AppController controller;
  final VoidCallback onOpenDiscovery;

  @override
  State<AppShortcutsScreen> createState() => _AppShortcutsScreenState();
}

class _AppShortcutsScreenState extends State<AppShortcutsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  Future<void> _launch(TvApp app) async {
    try {
      await widget.controller.launchApp(app);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Launching ${app.name} on TV...')),
      );
    } on TvException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message)),
      );
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: widget.controller,
      builder: (context, _) {
        final ctrl = widget.controller;
        final snap = ctrl.connection;
        final connected = snap.isConnected;
        final platform = snap.device?.platform ?? TvPlatform.androidTv;

        final quickShortcuts = TvApp.platformQuickShortcuts(platform)
            .map((a) => a.copyWith(isFavorite: ctrl.favoriteAppIds.contains(a.id)))
            .toList();

        final allApps = ctrl.installedApps.isNotEmpty
            ? ctrl.installedApps
            : quickShortcuts;

        final favorites = <TvApp>[
          ...allApps.where((a) => a.isFavorite),
          ...quickShortcuts.where(
            (q) => q.isFavorite && !allApps.any((a) => a.id == q.id),
          ),
        ];

        final filteredApps = _query.isEmpty
            ? allApps
            : allApps
                  .where(
                    (a) => a.name.toLowerCase().contains(_query.toLowerCase()),
                  )
                  .toList();

        return Scaffold(
          appBar: AppBar(
            title: const Text('TV Applications'),
            actions: [
              if (connected)
                IconButton(
                  tooltip: 'Refresh installed apps',
                  onPressed: ctrl.loadInstalledApps,
                  icon: const Icon(Icons.refresh_rounded),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
            children: [
              ConnectionBanner(
                snapshot: snap,
                onTapSwitchDevice: widget.onOpenDiscovery,
                onDisconnect: ctrl.disconnectDevice,
              ),
              const SizedBox(height: 14),

              // Quick streaming shortcuts
              const Text(
                'POPULAR SHORTCUTS',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 1.0,
                  color: AppTheme.textSecondary,
                ),
              ),
              const SizedBox(height: 10),
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: quickShortcuts.length,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  mainAxisSpacing: 10,
                  crossAxisSpacing: 10,
                  childAspectRatio: 1.15,
                ),
                itemBuilder: (context, index) {
                  final app = quickShortcuts[index];
                  final brandColor = Color(app.brandColorHex ?? 0xFF38BDF8);
                  return InkWell(
                    onTap: connected ? () => _launch(app) : null,
                    onLongPress: connected
                        ? () => ctrl.toggleFavoriteApp(app)
                        : null,
                    borderRadius: BorderRadius.circular(16),
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.surface,
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(
                          color: brandColor.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          CircleAvatar(
                            radius: 19,
                            backgroundColor: brandColor.withValues(alpha: 0.2),
                            child: Text(
                              app.name.substring(0, 1),
                              style: TextStyle(
                                color: brandColor,
                                fontWeight: FontWeight.w800,
                                fontSize: 16,
                              ),
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            app.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              color: connected
                                  ? AppTheme.textPrimary
                                  : AppTheme.textMuted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),

              if (favorites.isNotEmpty) ...[
                const SizedBox(height: 20),
                const Text(
                  'FAVORITE APPS',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 1.0,
                    color: AppTheme.textSecondary,
                  ),
                ),
                const SizedBox(height: 8),
                ...favorites.map(
                  (app) => _AppListTile(
                    app: app,
                    enabled: connected,
                    onLaunch: () => _launch(app),
                    onToggleFavorite: () => ctrl.toggleFavoriteApp(app),
                  ),
                ),
              ],

              const SizedBox(height: 20),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    'AVAILABLE ON TV (${filteredApps.length})',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 1.0,
                      color: AppTheme.textSecondary,
                    ),
                  ),
                  if (ctrl.isLoadingApps)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _searchController,
                onChanged: (v) => setState(() => _query = v),
                decoration: const InputDecoration(
                  hintText: 'Filter TV applications...',
                  prefixIcon: Icon(Icons.search_rounded),
                ),
              ),
              const SizedBox(height: 10),
              if (filteredApps.isEmpty)
                Container(
                  padding: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: AppTheme.surface,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppTheme.borderSubtle),
                  ),
                  child: const Text(
                    'No matching applications found.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppTheme.textSecondary),
                  ),
                )
              else
                ...filteredApps.map(
                  (app) => _AppListTile(
                    app: app,
                    enabled: connected,
                    onLaunch: () => _launch(app),
                    onToggleFavorite: () => ctrl.toggleFavoriteApp(app),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _AppListTile extends StatelessWidget {
  const _AppListTile({
    required this.app,
    required this.enabled,
    required this.onLaunch,
    required this.onToggleFavorite,
  });

  final TvApp app;
  final bool enabled;
  final VoidCallback onLaunch;
  final VoidCallback onToggleFavorite;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: AppTheme.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: AppTheme.borderSubtle),
        ),
        child: ListTile(
        leading: Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
            color: AppTheme.accent.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(11),
          ),
          child: Center(
            child: Text(
              app.name.isNotEmpty ? app.name[0].toUpperCase() : 'A',
              style: const TextStyle(
                fontWeight: FontWeight.w800,
                color: AppTheme.accent,
              ),
            ),
          ),
        ),
        title: Text(
          app.name,
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14.5),
        ),
        subtitle: Text(
          app.isRunning ? 'Currently active on TV' : 'ID: ${app.id}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: 11.5,
            color: app.isRunning ? AppTheme.success : AppTheme.textMuted,
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: app.isFavorite ? 'Remove favorite' : 'Add favorite',
              onPressed: enabled ? onToggleFavorite : null,
              icon: Icon(
                app.isFavorite ? Icons.star_rounded : Icons.star_border_rounded,
                color: app.isFavorite
                    ? AppTheme.warning
                    : AppTheme.textSecondary,
              ),
            ),
            IconButton(
              tooltip: 'Launch app',
              onPressed: enabled ? onLaunch : null,
              icon: const Icon(
                Icons.open_in_new_rounded,
                color: AppTheme.accent,
              ),
            ),
          ],
        ),
        onTap: enabled ? onLaunch : null,
        ),
      ),
    );
  }
}
