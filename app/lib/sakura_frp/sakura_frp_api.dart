import 'dart:convert';

import 'package:http/http.dart' as http;

const sakuraFrpApiBaseUrl = 'https://api.natfrp.com/v4/';

class SakuraFrpApiException implements Exception {
  const SakuraFrpApiException(this.message, {this.statusCode});

  final String message;
  final int? statusCode;

  bool get unauthorized => statusCode == 401 || statusCode == 403;

  @override
  String toString() => message;
}

class SakuraFrpAccount {
  const SakuraFrpAccount({
    required this.id,
    required this.name,
    this.avatar,
    this.groupName,
    this.speed,
    this.tunnelLimit,
    this.todayTraffic,
    this.remainingTraffic,
    this.banTitle,
    this.banReason,
  });

  final int id;
  final String name;
  final String? avatar;
  final String? groupName;
  final String? speed;
  final int? tunnelLimit;
  final int? todayTraffic;
  final int? remainingTraffic;
  final String? banTitle;
  final String? banReason;

  bool get banned => banReason != null;

  factory SakuraFrpAccount.fromJson(Map<String, dynamic> json) {
    final ban = _map(json['ban']);
    final group = _map(json['group']);
    final traffic = json['traffic'] is List ? json['traffic'] as List : const [];
    return SakuraFrpAccount(
      id: _integer(json['id']) ?? 0,
      name: json['name'] as String? ?? '',
      avatar: json['avatar'] as String?,
      groupName: group?['name'] as String?,
      speed: json['speed'] as String?,
      tunnelLimit: _integer(json['tunnels']),
      todayTraffic: traffic.isEmpty ? null : _integer(traffic.first),
      remainingTraffic: traffic.length < 2 ? null : _integer(traffic[1]),
      banTitle: ban?['title'] as String?,
      banReason: ban?['reason'] as String?,
    );
  }
}

class SakuraFrpNode {
  const SakuraFrpNode({
    required this.id,
    required this.name,
    required this.host,
    required this.description,
    required this.flag,
    this.vip = 0,
  });

  final int id;
  final String name;
  final String host;
  final String description;
  final int flag;
  final int vip;

  bool get offline => (flag & (1 << 9)) != 0;
  bool get acceptsNewTunnels => (flag & (1 << 2)) != 0 && !offline;
  bool get acceptsHttpTunnels => (flag & 3) == 3;
  bool get acceptsPublicGameServers => (flag & (1 << 11)) != 0 || name.contains('多线');

  bool supports(String type, {bool publicGameServer = false}) =>
      acceptsNewTunnels &&
      (!const {'http', 'https'}.contains(type) || acceptsHttpTunnels) &&
      (!publicGameServer || acceptsPublicGameServers);

  factory SakuraFrpNode.fromJson(String key, Map<String, dynamic> json) => SakuraFrpNode(
    id: _integer(json['id']) ?? int.parse(key),
    name: json['name'] as String? ?? key,
    host: json['host'] as String? ?? '',
    description: json['description'] as String? ?? '',
    flag: _integer(json['flag']) ?? 0,
    vip: _integer(json['vip']) ?? 0,
  );
}

class SakuraFrpTunnel {
  const SakuraFrpTunnel({
    required this.id,
    required this.name,
    required this.nodeId,
    required this.type,
    required this.online,
    required this.status,
    required this.note,
    required this.extra,
    required this.remote,
    required this.localIp,
    required this.localPort,
    this.statusReason,
    this.editLocked = false,
    this.deleteLocked = false,
    this.migrateLocked = false,
  });

  final int id;
  final String name;
  final int nodeId;
  final String type;
  final bool online;
  final int status;
  final String note;
  final String extra;
  final String remote;
  final String localIp;
  final int localPort;
  final String? statusReason;
  final bool editLocked;
  final bool deleteLocked;
  final bool migrateLocked;

  bool get blocked => status == 2;

  factory SakuraFrpTunnel.fromJson(Map<String, dynamic> json) {
    final locks = _map(json['locks']);
    return SakuraFrpTunnel(
      id: _integer(json['id']) ?? 0,
      name: json['name'] as String? ?? '',
      nodeId: _integer(json['node']) ?? 0,
      type: json['type'] as String? ?? 'tcp',
      online: json['online'] as bool? ?? false,
      status: _integer(json['status']) ?? 0,
      note: json['note'] as String? ?? '',
      extra: json['extra'] as String? ?? '',
      remote: json['remote'] as String? ?? '',
      localIp: json['local_ip'] as String? ?? '',
      localPort: _integer(json['local_port']) ?? 0,
      statusReason: json['status_reason'] as String?,
      editLocked: locks?['edit'] as bool? ?? false,
      deleteLocked: locks?['delete'] as bool? ?? false,
      migrateLocked: locks?['migrate'] as bool? ?? false,
    );
  }
}

class SakuraFrpDashboard {
  const SakuraFrpDashboard({required this.account, required this.nodes, required this.tunnels});

  final SakuraFrpAccount account;
  final List<SakuraFrpNode> nodes;
  final List<SakuraFrpTunnel> tunnels;
}

class SakuraFrpApi {
  SakuraFrpApi({required this._client, this.baseUrl = sakuraFrpApiBaseUrl, this.timeout = const Duration(seconds: 20)});

  final http.Client _client;
  final String baseUrl;
  final Duration timeout;

  Future<SakuraFrpAccount> getAccount(String token) async {
    final json = await _getJson('user/info', token);
    final account = _map(json);
    if (account == null) throw const FormatException('Invalid SakuraFrp account response');
    return SakuraFrpAccount.fromJson(account);
  }

  Future<List<SakuraFrpNode>> listNodes(String token) async {
    final json = await _getJson('nodes', token);
    final map = _map(json);
    if (map == null) throw const FormatException('Invalid SakuraFrp node response');
    final nodes = <SakuraFrpNode>[];
    for (final entry in map.entries) {
      final value = _map(entry.value);
      if (value == null || int.tryParse(entry.key) == null && value['id'] == null) continue;
      nodes.add(SakuraFrpNode.fromJson(entry.key, value));
    }
    nodes.sort((a, b) => a.id.compareTo(b.id));
    return nodes;
  }

  Future<List<SakuraFrpTunnel>> listTunnels(String token) async {
    final json = await _getJson('tunnels', token);
    if (json is! List) throw const FormatException('Invalid SakuraFrp tunnel response');
    return [
      for (final item in json)
        SakuraFrpTunnel.fromJson(_map(item) ?? (throw const FormatException('Invalid SakuraFrp tunnel item'))),
    ];
  }

  Future<SakuraFrpDashboard> dashboard(String token) async {
    final account = await getAccount(token);
    if (account.banned) return SakuraFrpDashboard(account: account, nodes: const [], tunnels: const []);
    final results = await Future.wait([listNodes(token), listTunnels(token)]);
    return SakuraFrpDashboard(
      account: account,
      nodes: results[0] as List<SakuraFrpNode>,
      tunnels: results[1] as List<SakuraFrpTunnel>,
    );
  }

  Future<void> createTunnel(
    String token, {
    required String name,
    required String type,
    required int node,
    String? localIp,
    int? localPort,
    String? note,
    String? extra,
    String? remote,
  }) async {
    await _postJson('tunnels', token, {
      'name': name,
      'type': type,
      'node': node,
      if (localIp != null && localIp.isNotEmpty) 'local_ip': localIp,
      'local_port': ?localPort,
      if (note != null && note.isNotEmpty) 'note': note,
      if (extra != null && extra.isNotEmpty) 'extra': extra,
      if (remote != null && remote.isNotEmpty) 'remote': remote,
    });
  }

  Future<void> editTunnel(
    String token, {
    required int id,
    String? note,
    String? localIp,
    int? localPort,
    String? extra,
  }) async {
    await _postJson('tunnel/edit', token, {
      'id': id,
      'note': ?note,
      'local_ip': ?localIp,
      'local_port': ?localPort,
      'extra': ?extra,
    });
  }

  Future<void> migrateTunnel(String token, {required int id, required int node}) async {
    await _postJson('tunnel/migrate', token, {'id': id, 'node': node});
  }

  Future<void> deleteTunnel(String token, int id) async {
    await _postJson('tunnel/delete', token, {'ids': '$id'});
  }

  Future<Object?> _getJson(String path, String token) async {
    final response = await _client.get(_uri(path), headers: _headers(token)).timeout(timeout);
    return _decode(response);
  }

  Future<Object?> _postJson(String path, String token, Map<String, Object?> body) async {
    final response = await _client
        .post(_uri(path), headers: {..._headers(token), 'content-type': 'application/json'}, body: jsonEncode(body))
        .timeout(timeout);
    return _decode(response);
  }

  Uri _uri(String path) => Uri.parse(baseUrl).resolve(path);

  Map<String, String> _headers(String token) => {'accept': 'application/json', 'authorization': 'Bearer $token'};

  Object? _decode(http.Response response) {
    final body = response.body;
    Object? decoded;
    if (body.trim().isNotEmpty) {
      try {
        decoded = jsonDecode(body);
      } on FormatException {
        decoded = body;
      }
    }
    if (response.statusCode >= 200 && response.statusCode < 300) return decoded;
    final error = _map(decoded);
    final message = error?['msg'] as String? ?? error?['message'] as String? ?? 'HTTP ${response.statusCode}';
    throw SakuraFrpApiException(message, statusCode: response.statusCode);
  }
}

Map<String, dynamic>? _map(Object? value) {
  if (value is Map<String, dynamic>) return value;
  if (value is Map) return {for (final entry in value.entries) '${entry.key}': entry.value};
  return null;
}

int? _integer(Object? value) => switch (value) {
  final int value => value,
  final num value => value.toInt(),
  final String value => int.tryParse(value),
  _ => null,
};
