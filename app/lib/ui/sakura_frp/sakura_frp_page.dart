import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/l10n.dart';
import '../../sakura_frp/sakura_frp_api.dart';
import '../../state/sakura_frp_state.dart';
import 'sakura_frp_tunnel_dialogs.dart';
import '../../state/hosts_state.dart' show urlOpenerProvider;
import '../common/app_dialog.dart';
import '../common/overview_card.dart';
import '../common/status_chip.dart';
import '../settings/settings_widgets.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import '../theme/theme.dart';

/// Entry point shown alongside the other network tools on the Devices page.
class SakuraFrpEntryCard extends StatelessWidget {
  const SakuraFrpEntryCard({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return OverviewCard(
      leading: OverviewGlyph(AppIcons.pathRelay, tint: 6),
      title: Text(l10n.sakuraFrpTitle),
      subtitle: Text(l10n.sakuraFrpSettingsSubtitle),
      onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const SakuraFrpPage())),
    );
  }
}

class SakuraFrpPage extends ConsumerStatefulWidget {
  const SakuraFrpPage({super.key});

  @override
  ConsumerState<SakuraFrpPage> createState() => _SakuraFrpPageState();
}

class _SakuraFrpPageState extends ConsumerState<SakuraFrpPage> {
  final _tokenController = TextEditingController();
  bool _editingToken = false;
  bool _obscureToken = true;
  bool _connecting = false;
  String? _connectionError;
  final Set<int> _busyTunnels = {};

  @override
  void dispose() {
    _tokenController.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final token = _tokenController.text.trim();
    if (token.isEmpty) {
      setState(() => _connectionError = context.l10n.sakuraFrpTokenHint);
      return;
    }
    setState(() {
      _connecting = true;
      _connectionError = null;
    });
    try {
      await ref.read(sakuraFrpProvider.notifier).connect(token);
      if (mounted) {
        _tokenController.clear();
        setState(() {
          _editingToken = false;
          _obscureToken = true;
        });
      }
    } catch (error) {
      if (mounted) setState(() => _connectionError = _errorText(error));
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  Future<void> _disconnect() async {
    await ref.read(sakuraFrpProvider.notifier).disconnect();
    if (mounted) {
      setState(() {
        _editingToken = false;
        _connectionError = null;
      });
    }
  }

  Future<void> _create(List<SakuraFrpNode> nodes) async {
    final draft = await showAppDialog<SakuraFrpTunnelDraft>(
      context: context,
      builder: (_) => SakuraFrpTunnelFormDialog(nodes: nodes),
    );
    if (draft == null || !mounted) return;
    await _mutate(
      null,
      () => ref
          .read(sakuraFrpProvider.notifier)
          .createTunnel(
            name: draft.name,
            type: draft.type,
            node: draft.node,
            localIp: draft.localIp,
            localPort: draft.localPort,
            remote: draft.remote,
            note: draft.note,
            extra: draft.extra,
          ),
      context.l10n.sakuraFrpCreated,
    );
  }

  Future<void> _edit(SakuraFrpTunnel tunnel) async {
    final draft = await showAppDialog<SakuraFrpTunnelDraft>(
      context: context,
      builder: (_) => SakuraFrpTunnelFormDialog(tunnel: tunnel),
    );
    if (draft == null || !mounted) return;
    await _mutate(
      tunnel.id,
      () => ref
          .read(sakuraFrpProvider.notifier)
          .editTunnel(
            id: tunnel.id,
            note: draft.note,
            localIp: draft.localIp,
            localPort: draft.localPort,
            extra: draft.extra,
          ),
      context.l10n.sakuraFrpUpdated,
    );
  }

  Future<void> _migrate(SakuraFrpTunnel tunnel, List<SakuraFrpNode> nodes) async {
    final target = await showAppDialog<int>(
      context: context,
      builder: (_) => SakuraFrpTunnelNodeDialog(nodes: nodes, currentNodeId: tunnel.nodeId, type: tunnel.type),
    );
    if (target == null || !mounted) return;
    await _mutate(
      tunnel.id,
      () => ref.read(sakuraFrpProvider.notifier).migrateTunnel(id: tunnel.id, node: target),
      context.l10n.sakuraFrpMigrated,
    );
  }

  Future<void> _delete(SakuraFrpTunnel tunnel) async {
    final l10n = context.l10n;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(l10n.sakuraFrpDelete),
        content: Text('${l10n.sakuraFrpDeleteConfirm}\n\n${tunnel.name}'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text(l10n.sakuraFrpCancel)),
          FilledButton.tonal(onPressed: () => Navigator.pop(dialog, true), child: Text(l10n.sakuraFrpDelete)),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _mutate(tunnel.id, () => ref.read(sakuraFrpProvider.notifier).deleteTunnel(tunnel.id), l10n.sakuraFrpDeleted);
  }

  Future<void> _mutate(int? id, Future<void> Function() action, String success) async {
    if (id != null) setState(() => _busyTunnels.add(id));
    try {
      await action();
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(success)));
    } catch (error) {
      if (mounted) ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(_errorText(error))));
    } finally {
      if (mounted && id != null) setState(() => _busyTunnels.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final async = ref.watch(sakuraFrpProvider);
    final dashboard = async.value;
    final account = dashboard?.account;
    final canManage = account != null && !account.banned && !_editingToken;
    return AppPage.list(
      title: l10n.sakuraFrpTitle,
      subtitle: Text(l10n.sakuraFrpSettingsSubtitle),
      actions: [
        if (canManage)
          IconButton(
            tooltip: l10n.commonRetry,
            onPressed: async.isLoading ? null : () => unawaited(ref.read(sakuraFrpProvider.notifier).refresh()),
            icon: async.isLoading
                ? const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 1.8))
                : const Icon(AppIcons.regenerate),
          ),
      ],
      children: [
        if (async.isLoading && !async.hasValue) _loadingSection(),
        if (!async.isLoading && account == null) _tokenSection(l10n, async),
        if (account != null) ...[
          _accountSection(account),
          if (_editingToken) _tokenSection(l10n, async),
          if (account.banned) _bannedSection(account),
          if (!account.banned && !_editingToken) ...[
            if (async.hasError) _errorSection(async.error),
            _tunnelSection(dashboard!, async.isLoading),
          ],
        ],
      ],
    );
  }

  Widget _loadingSection() => SettingsSection(
    children: [
      Padding(
        padding: const EdgeInsets.all(18),
        child: Center(child: CircularProgressIndicator(color: Theme.of(context).colorScheme.primary)),
      ),
    ],
  );

  Widget _tokenSection(L10n l10n, AsyncValue<SakuraFrpDashboard?> async) => SettingsSection(
    title: l10n.sakuraFrpAccountInfo,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.sakuraFrpTokenHelp, style: Theme.of(context).textTheme.bodySmall),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => unawaited(ref.read(urlOpenerProvider)(Uri.parse('https://api.natfrp.com/docs/'))),
                icon: const Icon(AppIcons.openLink, size: 16),
                label: Text(l10n.sakuraFrpOpenDocs),
              ),
            ),
            const SizedBox(height: 14),
            TextField(
              key: const ValueKey('sakura-frp-token'),
              controller: _tokenController,
              obscureText: _obscureToken,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: l10n.sakuraFrpTokenLabel,
                hintText: l10n.sakuraFrpTokenHint,
                errorText: _connectionError,
                suffixIcon: IconButton(
                  tooltip: _obscureToken ? context.l10n.engineFieldShow : context.l10n.commonHide,
                  onPressed: () => setState(() => _obscureToken = !_obscureToken),
                  icon: Icon(_obscureToken ? AppIcons.showSecret : AppIcons.hideSecret),
                ),
              ),
              onChanged: (_) {
                if (_connectionError != null) setState(() => _connectionError = null);
              },
              onSubmitted: (_) => unawaited(_connect()),
            ),
            if (async.hasError && _connectionError == null) ...[
              const SizedBox(height: 8),
              Text(
                _errorText(async.error),
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).danger),
              ),
            ],
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton.icon(
                onPressed: _connecting ? null : _connect,
                icon: _connecting
                    ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 1.8))
                    : const Icon(AppIcons.pathRelay),
                label: Text(l10n.sakuraFrpConnect),
              ),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _accountSection(SakuraFrpAccount account) => SettingsSection(
    title: context.l10n.sakuraFrpAccountInfo,
    children: [
      SettingsTile(
        icon: AppIcons.profile,
        title: account.name.isEmpty ? 'UID ${account.id}' : account.name,
        value: StatusChip(tone: StatusTone.ok, label: context.l10n.sakuraFrpConnected),
        chevron: false,
      ),
      if (account.groupName != null)
        SettingsTile(icon: AppIcons.community, title: context.l10n.sakuraFrpGroup, value: Text(account.groupName!)),
      if (account.speed != null)
        SettingsTile(icon: AppIcons.configure, title: context.l10n.sakuraFrpSpeed, value: Text(account.speed!)),
      if (account.tunnelLimit != null)
        SettingsTile(
          icon: AppIcons.pathRelay,
          title: context.l10n.sakuraFrpTunnelLimit,
          value: Text('${ref.watch(sakuraFrpProvider).value?.tunnels.length ?? 0} / ${account.tunnelLimit}'),
        ),
      SettingsTile(icon: AppIcons.logout, title: context.l10n.sakuraFrpSignOut, onTap: () => unawaited(_disconnect())),
      SettingsTile(
        icon: AppIcons.apiKey,
        title: context.l10n.sakuraFrpTokenLabel,
        onTap: () => setState(() {
          _editingToken = true;
          _connectionError = null;
        }),
      ),
      if (_editingToken)
        SettingsTile(
          icon: AppIcons.close,
          title: context.l10n.sakuraFrpCancel,
          onTap: () => setState(() {
            _editingToken = false;
            _connectionError = null;
            _tokenController.clear();
          }),
        ),
    ],
  );

  Widget _bannedSection(SakuraFrpAccount account) => SettingsSection(
    title: account.banTitle ?? context.l10n.sakuraFrpBlocked,
    children: [
      Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          account.banReason ?? context.l10n.sakuraFrpBlocked,
          style: TextStyle(color: DshColors.of(context).danger),
        ),
      ),
    ],
  );

  Widget _errorSection(Object? error) => SettingsSection(
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        child: Row(
          children: [
            Icon(AppIcons.warning, color: DshColors.of(context).danger, size: 18),
            const SizedBox(width: 10),
            Expanded(child: Text(_errorText(error), style: Theme.of(context).textTheme.bodySmall)),
            TextButton(
              onPressed: () => unawaited(ref.read(sakuraFrpProvider.notifier).refresh()),
              child: Text(context.l10n.sakuraFrpRetry),
            ),
          ],
        ),
      ),
    ],
  );

  Widget _tunnelSection(SakuraFrpDashboard dashboard, bool refreshing) {
    final l10n = context.l10n;
    final nodes = dashboard.nodes;
    final tunnels = [...dashboard.tunnels]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          title: l10n.sakuraFrpTunnelSection,
          children: [
            SettingsTile(
              key: const ValueKey('sakura-frp-create'),
              icon: AppIcons.add,
              title: l10n.sakuraFrpCreateTunnel,
              onTap: refreshing || nodes.isEmpty ? null : () => unawaited(_create(nodes)),
            ),
            if (nodes.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                child: Text(l10n.sakuraFrpNoEligibleNodes, style: Theme.of(context).textTheme.bodySmall),
              ),
            if (tunnels.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 14),
                child: Text(l10n.sakuraFrpNoTunnels, style: Theme.of(context).textTheme.bodySmall),
              ),
          ],
        ),
        for (final tunnel in tunnels) _tunnelCard(tunnel, nodes),
      ],
    );
  }

  Widget _tunnelCard(SakuraFrpTunnel tunnel, List<SakuraFrpNode> nodes) {
    final l10n = context.l10n;
    final node = nodes.where((candidate) => candidate.id == tunnel.nodeId).firstOrNull;
    final busy = _busyTunnels.contains(tunnel.id);
    final tone = tunnel.blocked
        ? StatusTone.error
        : tunnel.online
        ? StatusTone.ok
        : StatusTone.idle;
    final label = tunnel.blocked
        ? l10n.sakuraFrpBlocked
        : tunnel.online
        ? l10n.sakuraFrpOnline
        : l10n.sakuraFrpOffline;
    final local = tunnel.type == 'wol' ? 'WOL' : '${tunnel.localIp}:${tunnel.localPort}';
    final remote = tunnel.remote.isEmpty ? '—' : tunnel.remote;
    return SettingsSection(
      title: tunnel.name.isEmpty ? '${l10n.sakuraFrpTunnelSection} ${tunnel.id}' : tunnel.name,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 8,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  StatusChip(tone: tone, label: label),
                  StatusChip(tone: StatusTone.idle, label: tunnel.type.toUpperCase()),
                  Text('ID ${tunnel.id}', style: Theme.of(context).textTheme.labelSmall),
                ],
              ),
              const SizedBox(height: 10),
              _DetailLine(label: l10n.sakuraFrpNode, value: node?.name ?? '${tunnel.nodeId}'),
              _DetailLine(label: l10n.sakuraFrpLocalIp, value: local),
              _DetailLine(label: l10n.sakuraFrpRemote, value: remote),
              if (tunnel.note.isNotEmpty) _DetailLine(label: l10n.sakuraFrpNote, value: tunnel.note),
              if (tunnel.statusReason case final reason? when reason.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: Text(
                    reason,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).danger),
                  ),
                ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy || tunnel.editLocked ? null : () => unawaited(_edit(tunnel)),
                    icon: const Icon(AppIcons.edit, size: 16),
                    label: Text(l10n.sakuraFrpEdit),
                  ),
                  OutlinedButton.icon(
                    onPressed: busy || tunnel.migrateLocked ? null : () => unawaited(_migrate(tunnel, nodes)),
                    icon: const Icon(AppIcons.swap, size: 16),
                    label: Text(l10n.sakuraFrpMigrate),
                  ),
                  TextButton.icon(
                    onPressed: busy || tunnel.deleteLocked ? null : () => unawaited(_delete(tunnel)),
                    icon: busy
                        ? const SizedBox.square(dimension: 15, child: CircularProgressIndicator(strokeWidth: 1.7))
                        : const Icon(AppIcons.delete, size: 16),
                    label: Text(l10n.sakuraFrpDelete),
                  ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

String _errorText(Object? error) {
  if (error is SakuraFrpApiException) return error.message.isEmpty ? appL10n.sakuraFrpError : error.message;
  return error?.toString() ?? appL10n.sakuraFrpError;
}

class _DetailLine extends StatelessWidget {
  const _DetailLine({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 95,
          child: Text(
            label,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).textTertiary),
          ),
        ),
        Expanded(child: SelectableText(value, style: Theme.of(context).textTheme.bodySmall)),
      ],
    ),
  );
}
