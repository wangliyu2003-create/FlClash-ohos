import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/views/dashboard/widgets/outbound_mode.dart';
import 'package:fl_clash/views/dashboard/widgets/phone_cards.dart';
import 'package:fl_clash/views/dashboard/widgets/quick_options.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import '../../helpers/test_profiles.dart';

void main() {
  testWidgets('phone cards fit a narrow screen and keep mode and VPN actions', (
    tester,
  ) async {
    final container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 300,
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      PhoneStatusCard(),
                      PhoneNetworkSpeed(),
                      OutboundMode(horizontal: true),
                      VpnButton(compact: true),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = tester.element(find.byType(PhoneStatusCard)).appLocalizations;
    expect(find.byTooltip(l10n.addProfile), findsOneWidget);
    expect(find.text(l10n.upload), findsOneWidget);
    expect(find.text(l10n.download), findsOneWidget);

    final global = find.widgetWithText(FilledButton, l10n.global);
    await tester.ensureVisible(global);
    await tester.tap(global);
    await tester.pumpAndSettle();
    expect(container.read(patchClashConfigProvider).mode, Mode.global);

    final vpn = find.byType(Switch);
    final vpnEnabled = container.read(vpnSettingProvider).enable;
    await tester.ensureVisible(vpn);
    await tester.tap(vpn);
    await tester.pumpAndSettle();
    expect(container.read(vpnSettingProvider).enable, !vpnEnabled);
    expect(tester.takeException(), isNull);
  });
}
