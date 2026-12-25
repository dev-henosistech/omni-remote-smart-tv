import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_tv_remote/app.dart';
import 'package:smart_tv_remote/state/app_controller.dart';

void main() {
  testWidgets('renders and navigates across OmniRemote screens without simulated TVs', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final controller = AppController.createProduction();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      SmartTvRemoteApp(controller: controller, skipSplash: true),
    );
    await tester.pumpAndSettle();

    expect(find.text('OmniRemote'), findsOneWidget);
    expect(find.text('No Smart TV Connected'), findsOneWidget);

    await tester.tap(find.text('Remote'));
    await tester.pumpAndSettle();
    expect(find.text('Remote Control'), findsOneWidget);
    expect(find.text('OK'), findsOneWidget);

    await tester.tap(find.text('Touchpad'));
    await tester.pumpAndSettle();
    expect(find.text('Swipe D-Pad'), findsOneWidget);

    await tester.tap(find.text('Keyboard'));
    await tester.pumpAndSettle();
    expect(find.text('TV Keyboard'), findsOneWidget);

    await tester.tap(find.text('Apps'));
    await tester.pumpAndSettle();
    expect(find.text('TV Applications'), findsOneWidget);

    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Settings'));
    await tester.pumpAndSettle();
    expect(find.text('Haptic Feedback'), findsOneWidget);

    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Saved TVs'));
    await tester.pumpAndSettle();
    expect(find.text('Saved Smart TVs'), findsOneWidget);
  });
}
