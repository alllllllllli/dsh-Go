import 'package:dsh_remote/dsh_remote.dart';
import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../ui/common/app_dialog.dart';
import '../../ui/theme/theme.dart';

class JoinComputerRequest {
  const JoinComputerRequest(this.link, {this.relayToken});

  final GatewayPairLink link;
  final String? relayToken;
}

/// Shows the computer pairing link and an optional route through a self-hosted
/// relay such as a SakuraFrp published gateway relay.
///
/// The returned link keeps the public key and one-time pairing secret from the
/// pairing link. The relay field only changes the transport route.
Future<JoinComputerRequest?> showJoinComputerDialog(BuildContext context) => showAppDialog<JoinComputerRequest>(
  context: context,
  builder: (_) => const _JoinComputerDialog(),
);

class _JoinComputerDialog extends StatefulWidget {
  const _JoinComputerDialog();

  @override
  State<_JoinComputerDialog> createState() => _JoinComputerDialogState();
}

class _JoinComputerDialogState extends State<_JoinComputerDialog> {
  final _link = TextEditingController();
  final _relay = TextEditingController();
  final _token = TextEditingController();
  String? _linkError;
  String? _relayError;
  bool _relayEdited = false;
  bool _discovering = false;

  @override
  void dispose() {
    _link.dispose();
    _relay.dispose();
    _token.dispose();
    super.dispose();
  }

  void _syncRelayFromLink(String text) {
    if (_relayEdited) return;
    final parsed = GatewayPairLink.tryParse(text);
    final next = parsed?.relay ?? '';
    if (_relay.text == next) return;
    _relay.value = TextEditingValue(text: next, selection: TextSelection.collapsed(offset: next.length));
  }

  Future<GatewayPairLink?> _discover() async {
    final l10n = context.l10n;
    final rawRelay = _relay.text.trim();
    if (rawRelay.isEmpty) {
      setState(() => _relayError = l10n.desktopRelayInvalidUrl);
      return null;
    }
    String relay;
    try {
      relay = normalizeGatewayRelayUrl(rawRelay);
    } on ArgumentError {
      setState(() => _relayError = l10n.desktopRelayInvalidUrl);
      return null;
    }
    setState(() {
      _discovering = true;
      _relayError = null;
    });
    try {
      final link = await discoverGatewayPairLink(relay, relayToken: _token.text.trim());
      if (!mounted) return link;
      _link.value = TextEditingValue(text: link.toUri().toString());
      _relay.value = TextEditingValue(text: relay);
      _relayEdited = true;
      return link;
    } on GatewayJoinDiscoveryException catch (error) {
      if (!mounted) return null;
      setState(() => _relayError = switch (error.code) {
        'auth-required' => l10n.desktopJoinRelayTokenBody,
        'auth-not-configured' => l10n.desktopJoinFailed,
        'invitation-unavailable' || 'invitation-expired' => l10n.desktopJoinFailed,
        _ => l10n.desktopJoinFailed,
      });
      return null;
    } finally {
      if (mounted) setState(() => _discovering = false);
    }
  }

  Future<void> _submit() async {
    final l10n = context.l10n;
    var parsed = GatewayPairLink.tryParse(_link.text);
    if (parsed == null) {
      if (_relay.text.trim().isEmpty) {
        setState(() => _linkError = l10n.computerPairErrNotLink);
        return;
      }
      parsed = await _discover();
      if (parsed == null || !mounted) return;
    }

    final rawRelay = _relay.text.trim();
    String? relay;
    if (rawRelay.isNotEmpty) {
      try {
        relay = normalizeGatewayRelayUrl(rawRelay);
      } on ArgumentError {
        setState(() => _relayError = l10n.desktopRelayInvalidUrl);
        return;
      }
    } else if (!_relayEdited) {
      relay = parsed.relay;
    }

    final token = _token.text.trim();
    Navigator.pop(context, JoinComputerRequest(parsed.withRelay(relay), relayToken: token.isEmpty ? null : token));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = DshColors.of(context);
    return AlertDialog(
      title: Text(l10n.desktopJoin),
      content: SizedBox(
        width: 520,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              l10n.desktopJoinHint,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.4),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('devices-join-link-input'),
              controller: _link,
              autofocus: true,
              autocorrect: false,
              enableSuggestions: false,
              maxLines: 3,
              style: AppType.mono(size: 13),
              onChanged: (value) {
                _syncRelayFromLink(value);
                if (_linkError != null) setState(() => _linkError = null);
              },
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: l10n.desktopJoin,
                hintText: l10n.desktopJoinHint,
                errorText: _linkError,
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('devices-join-relay-input'),
              controller: _relay,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: TextInputType.url,
              style: AppType.mono(size: 13),
              onChanged: (_) {
                _relayEdited = true;
                if (_relayError != null) setState(() => _relayError = null);
              },
              onSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: l10n.desktopRelayUrlLabel,
                hintText: l10n.desktopRelayUrlHint,
                errorText: _relayError,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              l10n.desktopRelayHint,
              style: theme.textTheme.bodySmall?.copyWith(color: colors.textTertiary, height: 1.35),
            ),
            const SizedBox(height: 10),
            TextField(
              key: const ValueKey('devices-join-relay-token-input'),
              controller: _token,
              autocorrect: false,
              enableSuggestions: false,
              obscureText: true,
              style: AppType.mono(size: 13),
              decoration: InputDecoration(
                labelText: l10n.desktopRelayTokenLabel,
                hintText: l10n.desktopRelayTokenHint,
              ),
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const ValueKey('devices-join-discover-button'),
              onPressed: _discovering ? null : () => _discover(),
              icon: _discovering
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.travel_explore),
              label: Text(_discovering ? l10n.desktopRelayStatusConnecting : l10n.desktopRelayConfigure),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.commonCancel)),
        FilledButton(onPressed: _submit, child: Text(l10n.desktopJoinAction)),
      ],
    );
  }
}
