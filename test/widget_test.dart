import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_tv_remote/app.dart';
import 'package:smart_tv_remote/core/logging/app_logger.dart';
import 'package:smart_tv_remote/core/utils/network_info.dart';
import 'package:smart_tv_remote/services/network/device_discovery_service.dart';
import 'package:smart_tv_remote/services/network/network_communication_service.dart';
import 'package:smart_tv_remote/services/pairing_service.dart';
import 'package:smart_tv_remote/services/protocols/protocol_adapter_factory.dart';
import 'package:smart_tv_remote/services/remote_command_service.dart';
import 'package:smart_tv_remote/services/storage/device_storage_service.dart';
import 'package:smart_tv_remote/services/storage/secure_token_storage.dart';
import 'package:smart_tv_remote/services/tv_connection_manager.dart';
import 'package:smart_tv_remote/state/app_controller.dart';

void main() {
  testWidgets('navigates across Dashboard, Remote, Touchpad, Keyboard, Apps, Settings, and Saved TVs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final logger = AppLogger();
    final netInfo = LocalNetworkInfoProvider();
    final netService = NetworkCommunicationService(logger: logger);
    final secure = SecureTokenStorage(store: InMemorySecureKeyValueStore());
    final storage = DeviceStorageService(
      secureStorage: secure,
      preferences: prefs,
    );
    final discovery = DeviceDiscoveryService(
      networkService: netService,
      storageService: storage,
      networkInfoProvider: netInfo,
      logger: logger,
    );
    final factory = ProtocolAdapterFactory(
      networkService: netService,
      secureStorage: secure,
      logger: logger,
    );
    final connMgr = TvConnectionManager(
      adapterFactory: factory,
      discoveryService: discovery,
      storageService: storage,
      secureStorage: secure,
      networkInfoProvider: netInfo,
      logger: logger,
    );
    final pairing = PairingService(
      adapterFactory: factory,
      connectionManager: connMgr,
      secureStorage: secure,
      logger: logger,
    );
    final command = RemoteCommandService(
      connectionManager: connMgr,
      networkService: netService,
      logger: logger,
    );
    final controller = AppController(
      logger: logger,
      networkInfoProvider: netInfo,
      networkService: netService,
      secureStorage: secure,
      storageService: storage,
      discoveryService: discovery,
      connectionManager: connMgr,
      pairingService: pairing,
      commandService: command,
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      SmartTvRemoteApp(controller: controller, skipSplash: true),
    );
    await tester.pumpAndSettle();

    // Dashboard screen
    expect(find.text('OmniRemote'), findsOneWidget);
    expect(find.text('No Smart TV Connected'), findsOneWidget);

    // Switch to Remote tab
    await tester.tap(find.text('Remote'));
    await tester.pumpAndSettle();
    expect(find.text('Remote Control'), findsOneWidget);
    expect(find.text('OK'), findsOneWidget);
    expect(find.text('VOL'), findsOneWidget);
    expect(find.text('CH'), findsOneWidget);

    // Switch to Touchpad tab
    await tester.tap(find.text('Touchpad'));
    await tester.pumpAndSettle();
    expect(find.text('Swipe D-Pad'), findsOneWidget);

    // Switch to Keyboard tab
    await tester.tap(find.text('Keyboard'));
    await tester.pumpAndSettle();
    expect(find.text('TV Keyboard'), findsOneWidget);
    expect(find.text('Password / Wi-Fi Entry Mode'), findsOneWidget);

    // Switch to Apps tab
    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();
    expect(find.text('TV Applications'), findsOneWidget);
    expect(find.text('YouTube'), findsWidgets);

    // Return to Home & open Settings
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Haptic Feedback'), findsOneWidget);
    expect(find.text('Auto-Reconnect Last TV'), findsOneWidget);

    // Back to Home & open Saved TVs
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Saved TVs'));
    await tester.pumpAndSettle();
    expect(find.text('Saved Smart TVs'), findsOneWidget);
    expect(find.text('No Saved Smart TVs Yet'), findsOneWidget);
  });
}
