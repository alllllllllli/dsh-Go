import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:dsh_app/sakura_frp/sakura_frp_api.dart';
import 'package:dsh_app/state/sakura_frp_state.dart';
import 'package:dsh_app/remote/secret_store.dart';

void main() {
  group('SakuraFrpApi', () {
    test('authenticates with a bearer token and reads the account', () async {
      final client = MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/v4/user/info');
        expect(request.headers['authorization'], 'Bearer test-secret');
        return http.Response(
          jsonEncode({
            'id': 73,
            'name': 'dsh-user',
            'avatar': '',
            'speed': '10 Mbps',
            'tunnels': 8,
            'group': {'name': 'Basic', 'level': 1, 'expires': 0},
            'traffic': [128, 4096],
          }),
          200,
        );
      });
      final api = SakuraFrpApi(client: client, baseUrl: 'https://api.example/v4/');

      final account = await api.getAccount('test-secret');

      expect(account.id, 73);
      expect(account.name, 'dsh-user');
      expect(account.groupName, 'Basic');
      expect(account.tunnelLimit, 8);
      expect(account.todayTraffic, 128);
      expect(account.remainingTraffic, 4096);
      client.close();
    });

    test('parses node flags and only accepts public-game dedicated nodes', () async {
      final client = MockClient(
        (request) async => http.Response(
          jsonEncode({
            '101': {'name': 'Regular', 'host': 'regular.example', 'description': '', 'vip': 0, 'flag': 4},
            '102': {'name': '多线节点', 'host': 'multi.example', 'description': '', 'vip': 1, 'flag': 4},
            '103': {'name': 'Offline', 'host': 'offline.example', 'description': '', 'vip': 0, 'flag': 4 | 512 | 2048},
            '104': {'name': 'Flagged game node', 'host': 'game.example', 'description': '', 'vip': 0, 'flag': 4 | 2048},
            '105': {'name': 'Web node', 'host': 'web.example', 'description': '', 'vip': 0, 'flag': 4 | 3},
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );
      final api = SakuraFrpApi(client: client, baseUrl: 'https://api.example/v4/');

      final nodes = await api.listNodes('test-secret');

      expect(nodes.map((node) => node.id), [101, 102, 103, 104, 105]);
      expect(nodes[0].supports('tcp'), isTrue);
      expect(nodes[0].supports('https'), isFalse);
      expect(nodes[4].supports('https'), isTrue);
      expect(nodes[0].supports('tcp', publicGameServer: true), isFalse);
      expect(nodes[1].supports('tcp', publicGameServer: true), isTrue);
      expect(nodes[2].supports('tcp'), isFalse);
      expect(nodes[3].supports('tcp', publicGameServer: true), isTrue);
      client.close();
    });

    test('sends tunnel creation as JSON and parses the tunnel list', () async {
      var created = false;
      final client = MockClient((request) async {
        if (request.url.path == '/v4/tunnels' && request.method == 'POST') {
          expect(request.headers['authorization'], 'Bearer test-secret');
          expect(request.headers['content-type'], contains('application/json'));
          expect(jsonDecode(request.body), {
            'name': 'local-web',
            'type': 'https',
            'node': 102,
            'local_ip': '127.0.0.1',
            'local_port': 8080,
            'remote': 'example.natfrp.cloud',
            'note': 'test',
          });
          created = true;
          return http.Response(jsonEncode({'id': 9001, 'name': 'local-web'}), 201);
        }
        expect(request.url.path, '/v4/tunnels');
        return http.Response(
          jsonEncode([
            {
              'id': 9001,
              'name': 'local-web',
              'node': 102,
              'type': 'https',
              'online': true,
              'status': 0,
              'status_reason': '',
              'note': 'test',
              'extra': '',
              'remote': 'example.natfrp.cloud',
              'local_ip': '127.0.0.1',
              'local_port': 8080,
              'export': '0|2130706433|8080',
              'locks': {'edit': false, 'delete': true, 'migrate': false},
            },
          ]),
          200,
        );
      });
      final api = SakuraFrpApi(client: client, baseUrl: 'https://api.example/v4/');

      await api.createTunnel(
        'test-secret',
        name: 'local-web',
        type: 'https',
        node: 102,
        localIp: '127.0.0.1',
        localPort: 8080,
        remote: 'example.natfrp.cloud',
        note: 'test',
      );
      final tunnels = await api.listTunnels('test-secret');

      expect(created, isTrue);
      expect(tunnels.single.id, 9001);
      expect(tunnels.single.online, isTrue);
      expect(tunnels.single.deleteLocked, isTrue);
      client.close();
    });

    test('surfaces the API error message and status', () async {
      final client = MockClient((request) async => http.Response(jsonEncode({'msg': 'invalid token'}), 401));
      final api = SakuraFrpApi(client: client, baseUrl: 'https://api.example/v4/');

      await expectLater(
        api.getAccount('bad-secret'),
        throwsA(
          isA<SakuraFrpApiException>()
              .having((error) => error.message, 'message', 'invalid token')
              .having((error) => error.unauthorized, 'unauthorized', isTrue),
        ),
      );
      client.close();
    });

    test('uses the documented edit, migrate, and delete endpoints', () async {
      final calls = <String, Map<String, dynamic>>{};
      final client = MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        calls[request.url.path] = body;
        return http.Response('', 204);
      });
      final api = SakuraFrpApi(client: client, baseUrl: 'https://api.example/v4/');

      await api.editTunnel(
        'test-secret',
        id: 6,
        note: 'updated',
        localIp: '127.0.0.1',
        localPort: 9000,
        extra: 'key = value',
      );
      await api.migrateTunnel('test-secret', id: 6, node: 102);
      await api.deleteTunnel('test-secret', 6);

      expect(calls['/v4/tunnel/edit'], {
        'id': 6,
        'note': 'updated',
        'local_ip': '127.0.0.1',
        'local_port': 9000,
        'extra': 'key = value',
      });
      expect(calls['/v4/tunnel/migrate'], {'id': 6, 'node': 102});
      expect(calls['/v4/tunnel/delete'], {'ids': '6'});
      client.close();
    });

    test('keeps the API token in the injected secret store and removes it on disconnect', () async {
      final secretStore = MemorySecretStore();
      final client = MockClient((request) async {
        return switch (request.url.path) {
          '/v4/user/info' => http.Response(jsonEncode({'id': 17, 'name': 'local-user'}), 200),
          '/v4/nodes' => http.Response('{}', 200),
          '/v4/tunnels' => http.Response('[]', 200),
          _ => http.Response('not found', 404),
        };
      });
      final container = ProviderContainer(
        overrides: [
          sakuraFrpSecretStoreProvider.overrideWithValue(secretStore),
          sakuraFrpApiProvider.overrideWithValue(SakuraFrpApi(client: client, baseUrl: 'https://api.example/v4/')),
        ],
      );
      addTearDown(() {
        container.dispose();
        client.close();
      });

      await container.read(sakuraFrpProvider.notifier).connect('test-secret');
      expect(secretStore.values[sakuraFrpTokenSecretKey], 'test-secret');
      expect(container.read(sakuraFrpProvider).value?.account.name, 'local-user');

      await container.read(sakuraFrpProvider.notifier).disconnect();
      expect(secretStore.values.containsKey(sakuraFrpTokenSecretKey), isFalse);
      expect(container.read(sakuraFrpProvider).value, isNull);
    });
  });
}
