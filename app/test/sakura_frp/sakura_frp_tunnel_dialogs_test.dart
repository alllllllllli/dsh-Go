import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:dsh_app/l10n/l10n.dart';
import 'package:dsh_app/sakura_frp/sakura_frp_api.dart';
import 'package:dsh_app/ui/common/app_dialog.dart';
import 'package:dsh_app/ui/sakura_frp/sakura_frp_tunnel_dialogs.dart';
import 'package:dsh_app/ui/theme/theme.dart';

import '../support/test_fonts.dart';

void main() {
  testWidgets('editing without nodes saves the changed port and original node', (tester) async {
    const tunnel = SakuraFrpTunnel(
      id: 17,
      name: 'local-web',
      nodeId: 42,
      type: 'tcp',
      online: false,
      status: 0,
      note: '',
      extra: '',
      remote: '',
      localIp: '127.0.0.1',
      localPort: 8080,
    );
    final l10n = lookupL10n(AppLocale.zhCN);
    late Future<SakuraFrpTunnelDraft?> result;

    await tester.pumpWidget(
      MaterialApp(
        theme: withTestFonts(buildLightTheme()),
        locale: AppLocale.zhCN,
        localizationsDelegates: const [L10n.delegate, ...GlobalMaterialLocalizations.delegates],
        supportedLocales: AppLocale.supported,
        home: Scaffold(
          body: Builder(
            builder: (context) => FilledButton(
              onPressed: () {
                result = showAppDialog<SakuraFrpTunnelDraft>(
                  context: context,
                  builder: (_) => const SakuraFrpTunnelFormDialog(tunnel: tunnel),
                );
              },
              child: const Text('Edit tunnel'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Edit tunnel'));
    await tester.pumpAndSettle();

    final localPortField = find.byWidgetPredicate(
      (widget) => widget is TextFormField && widget.controller?.text == '8080',
    );
    expect(localPortField, findsOneWidget);
    await tester.enterText(localPortField, '9001');
    await tester.tap(find.text(l10n.sakuraFrpSave));
    await tester.pumpAndSettle();

    final draft = await result;
    expect(draft, isNotNull);
    expect(draft!.localPort, 9001);
    expect(draft.node, tunnel.nodeId);
  });
}
