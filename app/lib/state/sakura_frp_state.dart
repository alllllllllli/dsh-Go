import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../remote/secret_store.dart';
import '../sakura_frp/sakura_frp_api.dart';

const sakuraFrpTokenSecretKey = 'sakura-frp.api-token';

final sakuraFrpSecretStoreProvider = Provider<SecretStore>((ref) => SecureSecretStore());

final sakuraFrpHttpClientProvider = Provider<http.Client>((ref) {
  final client = http.Client();
  ref.onDispose(client.close);
  return client;
});

final sakuraFrpApiProvider = Provider<SakuraFrpApi>(
  (ref) => SakuraFrpApi(client: ref.watch(sakuraFrpHttpClientProvider)),
);

final sakuraFrpProvider = AsyncNotifierProvider<SakuraFrpController, SakuraFrpDashboard?>(SakuraFrpController.new);

class SakuraFrpController extends AsyncNotifier<SakuraFrpDashboard?> {
  SecretStore get _secrets => ref.read(sakuraFrpSecretStoreProvider);
  SakuraFrpApi get _api => ref.read(sakuraFrpApiProvider);

  @override
  Future<SakuraFrpDashboard?> build() async {
    final token = await _secrets.read(sakuraFrpTokenSecretKey);
    if (token == null || token.isEmpty) return null;
    return _api.dashboard(token);
  }

  Future<void> connect(String token) async {
    final value = token.trim();
    if (value.isEmpty) throw const FormatException('Enter an API access token');
    final account = await _api.getAccount(value);
    await _secrets.write(sakuraFrpTokenSecretKey, value);
    state = AsyncData(SakuraFrpDashboard(account: account, nodes: const [], tunnels: const []));
    await refresh();
  }

  Future<void> disconnect() async {
    await _secrets.delete(sakuraFrpTokenSecretKey);
    state = const AsyncData(null);
  }

  Future<void> refresh() async {
    state = const AsyncLoading<SakuraFrpDashboard?>();
    try {
      final token = await _secrets.read(sakuraFrpTokenSecretKey);
      state = AsyncData(token == null || token.isEmpty ? null : await _api.dashboard(token));
    } catch (error, stackTrace) {
      state = AsyncError<SakuraFrpDashboard?>(error, stackTrace);
    }
  }

  Future<void> createTunnel({
    required String name,
    required String type,
    required int node,
    String? localIp,
    int? localPort,
    String? note,
    String? extra,
    String? remote,
  }) => _mutate(
    (api, token) => api.createTunnel(
      token,
      name: name,
      type: type,
      node: node,
      localIp: localIp,
      localPort: localPort,
      note: note,
      extra: extra,
      remote: remote,
    ),
  );

  Future<void> editTunnel({required int id, String? note, String? localIp, int? localPort, String? extra}) => _mutate(
    (api, token) => api.editTunnel(token, id: id, note: note, localIp: localIp, localPort: localPort, extra: extra),
  );

  Future<void> migrateTunnel({required int id, required int node}) =>
      _mutate((api, token) => api.migrateTunnel(token, id: id, node: node));

  Future<void> deleteTunnel(int id) => _mutate((api, token) => api.deleteTunnel(token, id));

  Future<void> _mutate(Future<void> Function(SakuraFrpApi api, String token) action) async {
    final token = await _secrets.read(sakuraFrpTokenSecretKey);
    if (token == null || token.isEmpty) throw const SakuraFrpApiException('SakuraFrp is not connected');
    await action(_api, token);
    await refresh();
  }
}
