import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/sakura_frp/sakura_frp_api.dart';
import 'package:dsh_app/state/sakura_frp_state.dart';
import 'package:dsh_app/ui/sakura_frp/sakura_frp_page.dart';
import 'package:dsh_app/ui/theme/theme.dart';

import '../support/test_fonts.dart';

class _ConnectedSakuraFrpController extends SakuraFrpController {
  @override
  Future<SakuraFrpDashboard?> build() async => const SakuraFrpDashboard(
    account: SakuraFrpAccount(id: 17, name: 'test-user'),
    nodes: [],
    tunnels: [],
  );
}

void main() {
  testWidgets('changing the API token shows one token field', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 1000);
    addTearDown(tester.view.reset);

    final l10n = lookupL10n(AppLocale.zhCN);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sakuraFrpProvider.overrideWith(_ConnectedSakuraFrpController.new)],
        child: MaterialApp(
          theme: withTestFonts(buildLightTheme()),
          locale: AppLocale.zhCN,
          localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
          supportedLocales: AppLocale.supported,
          home: const SakuraFrpPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sakura-frp-token')), findsNothing);
    await tester.tap(find.text(l10n.sakuraFrpTokenLabel));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sakura-frp-token')), findsOneWidget);
  });
}
