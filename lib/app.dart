import 'package:material_ui/material_ui.dart';

import 'core/theme/app_theme.dart';
import 'models/tv_device.dart';
import 'state/app_controller.dart';
import 'ui/screens/app_shortcuts_screen.dart';
import 'ui/screens/connected_dashboard_screen.dart';
import 'ui/screens/device_discovery_screen.dart';
import 'ui/screens/device_pairing_screen.dart';
import 'ui/screens/keyboard_screen.dart';
import 'ui/screens/remote_control_screen.dart';
import 'ui/screens/saved_devices_screen.dart';
import 'ui/screens/settings_screen.dart';
import 'ui/screens/splash_screen.dart';
import 'ui/screens/touchpad_screen.dart';

/// Root OmniRemote application routing cleanly across all 10 screens.
class SmartTvRemoteApp extends StatefulWidget {
  const SmartTvRemoteApp({
    super.key,
    this.controller,
    this.skipSplash = false,
  });

  final AppController? controller;
  final bool skipSplash;

  @override
  State<SmartTvRemoteApp> createState() => _SmartTvRemoteAppState();
}

class _SmartTvRemoteAppState extends State<SmartTvRemoteApp> {
  late final AppController _controller;
  late final bool _ownsController;
  late bool _showSplash;

  @override
  void initState() {
    super.initState();
    _ownsController = widget.controller == null;
    _controller = widget.controller ?? AppController.createProduction();
    _showSplash = !widget.skipSplash;
  }

  @override
  void dispose() {
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'OmniRemote',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: _showSplash
          ? SplashScreen(
              controller: _controller,
              onReady: () => setState(() => _showSplash = false),
            )
          : _MainNavigationShell(controller: _controller),
    );
  }
}

class _MainNavigationShell extends StatefulWidget {
  const _MainNavigationShell({required this.controller});

  final AppController controller;

  @override
  State<_MainNavigationShell> createState() => _MainNavigationShellState();
}

class _MainNavigationShellState extends State<_MainNavigationShell> {
  int _currentIndex = 0;

  void _openDiscovery() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => DeviceDiscoveryScreen(
          controller: widget.controller,
          onOpenPairing: (device) => _openPairing(device, replaceRoute: true),
          onOpenSavedDevices: _openSavedDevices,
          onConnected: () {
            if (Navigator.of(ctx).canPop()) Navigator.of(ctx).pop();
            setState(() => _currentIndex = 1); // Jump to Remote Control
          },
        ),
      ),
    );
  }

  void _openPairing(TvDevice device, {bool replaceRoute = false}) {
    final route = MaterialPageRoute<void>(
      builder: (ctx) => DevicePairingScreen(
        controller: widget.controller,
        device: device,
        onPairingComplete: () {
          if (Navigator.of(ctx).canPop()) Navigator.of(ctx).pop();
          setState(() => _currentIndex = 1);
        },
      ),
    );
    if (replaceRoute) {
      Navigator.of(context).pushReplacement(route);
    } else {
      Navigator.of(context).push(route);
    }
  }

  void _openSavedDevices() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => SavedDevicesScreen(
          controller: widget.controller,
          onOpenPairing: (device) => _openPairing(device, replaceRoute: true),
          onOpenDiscovery: () {
            Navigator.of(ctx).pop();
            _openDiscovery();
          },
          onConnected: () {
            if (Navigator.of(ctx).canPop()) Navigator.of(ctx).pop();
            setState(() => _currentIndex = 1);
          },
        ),
      ),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => SettingsScreen(controller: widget.controller),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = <Widget>[
      ConnectedDashboardScreen(
        controller: widget.controller,
        onNavigateTab: (i) => setState(() => _currentIndex = i),
        onOpenDiscovery: _openDiscovery,
        onOpenSavedDevices: _openSavedDevices,
        onOpenSettings: _openSettings,
      ),
      RemoteControlScreen(
        controller: widget.controller,
        onOpenDiscovery: _openDiscovery,
      ),
      TouchpadScreen(
        controller: widget.controller,
        onOpenDiscovery: _openDiscovery,
      ),
      KeyboardScreen(
        controller: widget.controller,
        onOpenDiscovery: _openDiscovery,
      ),
      AppShortcutsScreen(
        controller: widget.controller,
        onOpenDiscovery: _openDiscovery,
      ),
    ];

    return Scaffold(
      body: IndexedStack(index: _currentIndex, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (idx) => setState(() => _currentIndex = idx),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.dashboard_outlined),
            selectedIcon: Icon(Icons.dashboard_rounded),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_remote_outlined),
            selectedIcon: Icon(Icons.settings_remote_rounded),
            label: 'Remote',
          ),
          NavigationDestination(
            icon: Icon(Icons.touch_app_outlined),
            selectedIcon: Icon(Icons.touch_app_rounded),
            label: 'Touchpad',
          ),
          NavigationDestination(
            icon: Icon(Icons.keyboard_outlined),
            selectedIcon: Icon(Icons.keyboard_rounded),
            label: 'Keyboard',
          ),
          NavigationDestination(
            icon: Icon(Icons.apps_outlined),
            selectedIcon: Icon(Icons.apps_rounded),
            label: 'Apps',
          ),
        ],
      ),
    );
  }
}
