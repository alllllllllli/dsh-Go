import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../../sakura_frp/sakura_frp_api.dart';
import '../theme/theme.dart';

class SakuraFrpTunnelDraft {
  const SakuraFrpTunnelDraft({
    required this.name,
    required this.type,
    required this.node,
    this.localIp,
    this.localPort,
    this.remote,
    this.note,
    this.extra,
  });

  final String name;
  final String type;
  final int node;
  final String? localIp;
  final int? localPort;
  final String? remote;
  final String? note;
  final String? extra;
}

class SakuraFrpTunnelFormDialog extends StatefulWidget {
  const SakuraFrpTunnelFormDialog({super.key, this.nodes = const [], this.tunnel});

  final List<SakuraFrpNode> nodes;
  final SakuraFrpTunnel? tunnel;

  @override
  State<SakuraFrpTunnelFormDialog> createState() => _SakuraFrpTunnelFormDialogState();
}

class _SakuraFrpTunnelFormDialogState extends State<SakuraFrpTunnelFormDialog> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.tunnel?.name ?? '');
  late final _localIp = TextEditingController(text: widget.tunnel?.localIp ?? '127.0.0.1');
  late final _localPort = TextEditingController(text: widget.tunnel == null ? '' : '${widget.tunnel!.localPort}');
  late final _remote = TextEditingController(text: widget.tunnel?.remote ?? '');
  late final _note = TextEditingController(text: widget.tunnel?.note ?? '');
  late final _extra = TextEditingController(text: widget.tunnel?.extra ?? '');
  String _type = 'tcp';
  int? _nodeId;
  bool _publicGame = false;

  bool get _editing => widget.tunnel != null;
  bool get _needsLocal => _type != 'wol';
  bool get _needsRemote => _type == 'http' || _type == 'https';

  @override
  void initState() {
    super.initState();
    _type = widget.tunnel?.type ?? 'tcp';
    _nodeId = widget.tunnel?.nodeId ?? widget.nodes.where((node) => node.supports(_type)).firstOrNull?.id;
  }

  @override
  void dispose() {
    _name.dispose();
    _localIp.dispose();
    _localPort.dispose();
    _remote.dispose();
    _note.dispose();
    _extra.dispose();
    super.dispose();
  }

  List<SakuraFrpNode> get _eligibleNodes => [
    for (final node in widget.nodes)
      if (node.supports(_type, publicGameServer: _publicGame)) node,
  ];

  void _setType(String? type) {
    if (type == null) return;
    setState(() {
      _type = type;
      final eligible = _eligibleNodes;
      if (!eligible.any((node) => node.id == _nodeId)) _nodeId = eligible.firstOrNull?.id;
    });
  }

  void _setPublicGame(bool value) {
    setState(() {
      _publicGame = value;
      final eligible = _eligibleNodes;
      if (!eligible.any((node) => node.id == _nodeId)) _nodeId = eligible.firstOrNull?.id;
    });
  }

  void _submit() {
    if (!_formKey.currentState!.validate()) return;
    final nodes = _eligibleNodes;
    if (_nodeId == null || (!_editing && nodes.isEmpty)) return;
    Navigator.of(context).pop(
      SakuraFrpTunnelDraft(
        name: _name.text.trim(),
        type: _type,
        node: _nodeId!,
        localIp: _needsLocal ? _localIp.text.trim() : null,
        localPort: _needsLocal ? int.tryParse(_localPort.text.trim()) : null,
        remote: _remote.text.trim(),
        note: _note.text.trim(),
        extra: _extra.text.trim(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final eligible = _eligibleNodes;
    return AlertDialog(
      title: Text(_editing ? l10n.sakuraFrpEdit : l10n.sakuraFrpCreateTunnel),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _name,
                  enabled: !_editing,
                  decoration: InputDecoration(labelText: l10n.sakuraFrpName),
                  validator: (value) => value == null || value.trim().isEmpty ? l10n.sakuraFrpName : null,
                ),
                if (!_editing) ...[
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    key: ValueKey('sakura-frp-type-$_type'),
                    initialValue: _type,
                    decoration: InputDecoration(labelText: l10n.sakuraFrpType),
                    items: const [
                      'tcp',
                      'udp',
                      'http',
                      'https',
                      'wol',
                      'etcp',
                      'eudp',
                    ].map((type) => DropdownMenuItem(value: type, child: Text(type.toUpperCase()))).toList(),
                    onChanged: _setType,
                  ),
                  const SizedBox(height: 10),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _publicGame,
                    onChanged: (value) => _setPublicGame(value ?? false),
                    title: Text(l10n.sakuraFrpPublicGame),
                    subtitle: Text(l10n.sakuraFrpPublicGameHint),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    key: ValueKey('sakura-frp-create-node-$_type-$_publicGame-$_nodeId'),
                    initialValue: eligible.any((node) => node.id == _nodeId) ? _nodeId : null,
                    decoration: InputDecoration(labelText: l10n.sakuraFrpNode),
                    items: [
                      for (final node in eligible)
                        DropdownMenuItem(
                          value: node.id,
                          child: Text('${node.name} · ${node.host}', overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: (value) => setState(() => _nodeId = value),
                  ),
                  if (eligible.isEmpty) ...[
                    const SizedBox(height: 6),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        l10n.sakuraFrpNoEligibleNodes,
                        style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).danger),
                      ),
                    ),
                  ],
                ] else ...[
                  const SizedBox(height: 10),
                  Align(alignment: Alignment.centerLeft, child: Text('${l10n.sakuraFrpType}: ${_type.toUpperCase()}')),
                ],
                if (_needsLocal) ...[
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _localIp,
                    decoration: InputDecoration(labelText: l10n.sakuraFrpLocalIp),
                    validator: (value) => value == null || value.trim().isEmpty ? l10n.sakuraFrpLocalIp : null,
                  ),
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _localPort,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(labelText: l10n.sakuraFrpLocalPort),
                    validator: (value) {
                      final port = int.tryParse(value?.trim() ?? '');
                      return port == null || port < 1 || port > 65535 ? l10n.sakuraFrpLocalPort : null;
                    },
                  ),
                ],
                if (_needsRemote) ...[
                  const SizedBox(height: 10),
                  TextFormField(
                    controller: _remote,
                    decoration: InputDecoration(labelText: l10n.sakuraFrpRemote),
                    validator: (value) => value == null || value.trim().isEmpty ? l10n.sakuraFrpRemote : null,
                  ),
                ],
                const SizedBox(height: 10),
                TextFormField(
                  controller: _note,
                  decoration: InputDecoration(labelText: l10n.sakuraFrpNote),
                ),
                const SizedBox(height: 10),
                TextFormField(
                  controller: _extra,
                  minLines: 2,
                  maxLines: 5,
                  decoration: InputDecoration(labelText: l10n.sakuraFrpExtra, alignLabelWithHint: true),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.sakuraFrpCancel)),
        FilledButton(
          onPressed: !_editing && eligible.isEmpty ? null : _submit,
          child: Text(_editing ? l10n.sakuraFrpSave : l10n.sakuraFrpCreate),
        ),
      ],
    );
  }
}

class SakuraFrpTunnelNodeDialog extends StatefulWidget {
  const SakuraFrpTunnelNodeDialog({super.key, required this.nodes, required this.currentNodeId, required this.type});

  final List<SakuraFrpNode> nodes;
  final int currentNodeId;
  final String type;

  @override
  State<SakuraFrpTunnelNodeDialog> createState() => _SakuraFrpTunnelNodeDialogState();
}

class _SakuraFrpTunnelNodeDialogState extends State<SakuraFrpTunnelNodeDialog> {
  bool _publicGame = false;
  int? _nodeId;

  List<SakuraFrpNode> get _eligible => [
    for (final node in widget.nodes)
      if (node.supports(widget.type, publicGameServer: _publicGame)) node,
  ];

  @override
  void initState() {
    super.initState();
    _nodeId = widget.currentNodeId;
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final nodes = _eligible;
    return AlertDialog(
      title: Text(l10n.sakuraFrpMigrate),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: _publicGame,
              onChanged: (value) => setState(() {
                _publicGame = value ?? false;
                if (!_eligible.any((node) => node.id == _nodeId)) _nodeId = _eligible.firstOrNull?.id;
              }),
              title: Text(l10n.sakuraFrpPublicGame),
              subtitle: Text(l10n.sakuraFrpPublicGameHint),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            DropdownButtonFormField<int>(
              key: ValueKey('sakura-frp-migrate-node-$_publicGame-$_nodeId'),
              initialValue: nodes.any((node) => node.id == _nodeId) ? _nodeId : null,
              decoration: InputDecoration(labelText: l10n.sakuraFrpNode),
              items: [
                for (final node in nodes)
                  DropdownMenuItem(
                    value: node.id,
                    child: Text('${node.name} · ${node.host}', overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (value) => setState(() => _nodeId = value),
            ),
            if (nodes.isEmpty) ...[
              const SizedBox(height: 8),
              Text(
                l10n.sakuraFrpNoEligibleNodes,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(color: DshColors.of(context).danger),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(l10n.sakuraFrpCancel)),
        FilledButton(
          onPressed: _nodeId == null || _nodeId == widget.currentNodeId ? null : () => Navigator.pop(context, _nodeId),
          child: Text(l10n.sakuraFrpMigrate),
        ),
      ],
    );
  }
}
