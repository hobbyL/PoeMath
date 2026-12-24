import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:poemath/core/services/webdav_service.dart';
import 'package:poemath/data/models/webdav_config.dart';

WebDavConfig _config({
  String url = 'https://dav.example.com',
  String username = 'alice',
  String password = 'secret',
  String remotePath = '/poemath/',
}) {
  return WebDavConfig(
    id: 'test',
    name: '测试 WebDAV',
    url: url,
    username: username,
    password: password,
    remotePath: remotePath,
  );
}

void main() {
  test('ZIP 归档通过 WebDAV 上传 latest 与历史版本并可下载', () async {
    final archive = Uint8List.fromList(List.generate(4096, (i) => i % 256));
    final uploaded = <String, Uint8List>{};
    final client = MockClient.streaming((request, body) async {
      if (request.method == 'PUT') {
        uploaded[request.url.pathSegments.last] = Uint8List.fromList(
          await body.expand((chunk) => chunk).toList(),
        );
        return http.StreamedResponse(const Stream.empty(), 201);
      }
      await body.drain<void>();
      if (request.method == 'PROPFIND') {
        return http.StreamedResponse(const Stream.empty(), 207);
      }
      final name = request.url.pathSegments.last;
      return http.StreamedResponse(Stream.value(uploaded[name]!), 200);
    });
    final service = WebDavService(client: client);
    addTearDown(client.close);
    addTearDown(service.dispose);

    await service.uploadArchive(_config(), archive);
    expect(uploaded.keys, hasLength(2));
    expect(uploaded.keys, contains('poemath_backup.zip'));
    final version = uploaded.keys.singleWhere(
      (name) => name.endsWith('.zip') && name != 'poemath_backup.zip',
    );
    expect(uploaded[version], archive);

    final latest = await service.downloadPayload(_config());
    expect(latest.isArchive, isTrue);
    expect(latest.bytes, archive);
    final historical = await service.downloadPayload(
      _config(),
      versionId: version,
    );
    expect(historical.isArchive, isTrue);
    expect(historical.bytes, archive);
  });

  test('本机归档文件以流方式完整上传到 latest 与历史版本', () async {
    final root = await Directory.systemTemp.createTemp('webdav-stream-test-');
    addTearDown(() => root.delete(recursive: true));
    final archive = Uint8List.fromList(
      List.generate(256 * 1024, (i) => i % 251),
    );
    final file = File('${root.path}/backup.zip');
    await file.writeAsBytes(archive);
    final uploaded = <String, Uint8List>{};
    final client = MockClient.streaming((request, body) async {
      if (request.method == 'PUT') {
        uploaded[request.url.pathSegments.last] = Uint8List.fromList(
          await body.expand((chunk) => chunk).toList(),
        );
        return http.StreamedResponse(const Stream.empty(), 201);
      }
      await body.drain<void>();
      return http.StreamedResponse(const Stream.empty(), 207);
    });
    final service = WebDavService(client: client);
    addTearDown(client.close);
    addTearDown(service.dispose);

    await service.uploadArchiveFile(_config(), file);

    expect(uploaded, hasLength(2));
    expect(uploaded['poemath_backup.zip'], archive);
    final version = uploaded.keys.singleWhere(
      (name) => name.endsWith('.zip') && name != 'poemath_backup.zip',
    );
    expect(uploaded[version], archive);
  });

  test('新接口在云端只有旧 JSON 时保持读取兼容', () async {
    const legacy = '{"version":1,"checkIns":[]}';
    final client = MockClient((request) async {
      if (request.method == 'GET' && request.url.path.endsWith('.zip')) {
        return http.Response('', 404);
      }
      if (request.method == 'GET' && request.url.path.endsWith('.json')) {
        return http.Response(legacy, 200);
      }
      return http.Response('', 207);
    });
    final service = WebDavService(client: client);
    addTearDown(client.close);
    addTearDown(service.dispose);

    final payload = await service.downloadPayload(_config());
    expect(payload.isArchive, isFalse);
    expect(utf8.decode(payload.bytes), legacy);
  });

  test('超过 32 MiB 的备份可上传并通过 latest 与历史版本完整下载', () async {
    final content = jsonEncode({
      '备注': '题图备份',
      'data': 'a' * (33 * 1024 * 1024),
      '结尾': '练习✓',
    });
    final bytes = utf8.encode(content);
    final uploaded = <String>[];
    final downloaded = <String>[];
    final client = MockClient.streaming((request, body) async {
      if (request.method == 'PUT') {
        final received = await body.transform(utf8.decoder).join();
        expect(received == content, isTrue, reason: '上传内容必须完整');
        uploaded.add(request.url.pathSegments.last);
        return http.StreamedResponse(const Stream.empty(), 201);
      }
      await body.drain<void>();
      if (request.method == 'PROPFIND') {
        return http.StreamedResponse(const Stream.empty(), 207);
      }
      expect(request.method, 'GET');
      final name = request.url.pathSegments.last;
      expect(uploaded, contains(name));
      downloaded.add(name);
      return http.StreamedResponse(
        Stream.fromIterable([
          for (var start = 0; start < bytes.length; start += 65535)
            Uint8List.sublistView(
              bytes,
              start,
              (start + 65535).clamp(0, bytes.length),
            ),
        ]),
        200,
        // 覆盖声明大长度与没有 Content-Length 的分块响应。
        contentLength: name == 'poemath_backup.json' ? bytes.length : null,
      );
    });
    final service = WebDavService(client: client);
    addTearDown(client.close);
    addTearDown(service.dispose);
    await service.upload(_config(), content);
    expect(uploaded, hasLength(2));
    expect(uploaded.last, 'poemath_backup.json');
    expect(await service.download(_config()) == content, isTrue);
    expect(
      await service.downloadVersion(_config(), uploaded.first) == content,
      isTrue,
    );
    expect(downloaded, [uploaded.last, uploaded.first]);
  });

  test('历史版本写失败时不会发布latest，历史列表拒绝外部目录与来源', () async {
    final puts = <Uri>[];
    final failed = WebDavService(
      client: MockClient((request) async {
        if (request.method == 'PROPFIND') return http.Response('', 207);
        puts.add(request.url);
        return http.Response('', 500);
      }),
    );
    addTearDown(failed.dispose);
    await expectLater(
      failed.upload(_config(), '{}'),
      throwsA(isA<WebDavException>()),
    );
    expect(puts, hasLength(1));
    expect(puts.single.path, isNot(endsWith('/poemath_backup.json')));
    const name = 'poemath_backup_1792108800000000_aabbccdd.json';
    final service = WebDavService(
      client: MockClient(
        (request) async => http.Response('''
      <d:multistatus xmlns:d="DAV:">
      <d:response><d:href>/poemath/$name</d:href></d:response>
      <d:response><d:href>https://evil.example/poemath/$name</d:href></d:response>
      <d:response><d:href>/other/$name</d:href></d:response>
      <d:response><d:href>/poemath/nested/$name</d:href></d:response>
      <d:response><d:href>/poemath/poemath_backup.json</d:href></d:response>
      </d:multistatus>''', 207),
      ),
    );
    addTearDown(service.dispose);
    expect((await service.listVersions(_config())).map((e) => e.id), [name]);
    expect(
      () => service.downloadVersion(_config(), '../escape.json'),
      throwsA(isA<WebDavException>()),
    );
  });

  test('下载失败立即报告状态并取消未结束的响应正文', () async {
    for (final status in [404, 500]) {
      final canceled = Completer<void>();
      final body = StreamController<List<int>>(onCancel: canceled.complete);
      final client = MockClient.streaming((_, requestBody) async {
        await requestBody.drain<void>();
        return http.StreamedResponse(body.stream, status);
      });
      final service = WebDavService(client: client);
      addTearDown(client.close);
      addTearDown(service.dispose);
      addTearDown(body.close);
      await expectLater(
        service.download(_config()),
        throwsA(
          isA<WebDavException>().having(
            (error) => error.statusCode,
            'statusCode',
            status,
          ),
        ),
      );
      await canceled.future;
    }
  });

  test('URL 校验只允许 HTTPS 且拒绝凭据和 query', () {
    expect(WebDavConfig.validateUrl('https://dav.example.com'), isNull);
    expect(
      WebDavConfig.validateUrl('http://dav.example.com'),
      contains('HTTPS'),
    );
    expect(
      WebDavConfig.validateUrl('https://alice:secret@dav.example.com'),
      contains('账号或密码'),
    );
    expect(
      WebDavConfig.validateUrl('https://dav.example.com?token=secret'),
      contains('query'),
    );
    expect(
      WebDavConfig.validateUrl('https://dav.example.com?'),
      contains('query'),
    );
    expect(
      WebDavConfig.validateUrl('https://dav.example.com#'),
      contains('query'),
    );
    expect(WebDavConfig.validateUrl('https://'), isNotNull);
  });

  test('远程目录穿越：编码变体与非法字符全部拒绝', () {
    const rejected = <String>[
      '/../private/', // 字面 ..
      '/%2e%2e/private/', // 单层编码
      '/%2E%2E/private/', // 大写十六进制
      '/%252e%252e/private/', // 双层编码（服务端解一次后仍是 ..）
      '/..%2fprivate/', // 编码斜杠
      '/poem%2f..%2fsecret/', // 编码斜杠 + ..
      '/a/./b/', // 单点段
      r'/..\private\', // 反斜杠（部分服务端等价 /）
      '/poemath/../', // 尾随 ..
      '/%zz/', // 无法解码的转义
      '/poemath/?x=1', // query 截断
      '/poemath/#frag', // fragment 截断
    ];

    for (final path in rejected) {
      expect(
        WebDavConfig.validateRemotePath(path),
        isNotNull,
        reason: '「$path」应被拒绝',
      );
    }

    const accepted = <String>['/poemath/', 'poemath', '/a/b/', '/a-b_c.d/'];
    for (final path in accepted) {
      expect(
        WebDavConfig.validateRemotePath(path),
        isNull,
        reason: '「$path」应被接受',
      );
    }

    // 空值走同一条校验，不再是服务层的独立分支。
    expect(WebDavConfig.validateRemotePath('   '), isNotNull);
  });

  test('HTTP、URL 凭据和路径越界在发出请求前被拒绝', () async {
    var requestCount = 0;
    final service = WebDavService(
      client: MockClient((request) async {
        requestCount++;
        return http.Response('', 207);
      }),
    );
    addTearDown(service.dispose);

    for (final config in <WebDavConfig>[
      _config(url: 'http://dav.example.com'),
      _config(url: 'https://alice:secret@dav.example.com'),
      _config(remotePath: '/../private/'),
      _config(remotePath: '/%252e%252e/private/'),
      _config(remotePath: '/poem%2f..%2fsecret/'),
      _config(remotePath: r'/..\private\'),
    ]) {
      await expectLater(
        service.testConnection(config),
        throwsA(isA<WebDavException>()),
      );
      await expectLater(
        service.upload(config, '{}'),
        throwsA(isA<WebDavException>()),
      );
      await expectLater(
        service.download(config),
        throwsA(isA<WebDavException>()),
      );
    }

    expect(requestCount, 0);
  });

  test('缺少凭据或远程目录时在发出请求前被拒绝', () async {
    var requestCount = 0;
    final service = WebDavService(
      client: MockClient((request) async {
        requestCount++;
        return http.Response('', 207);
      }),
    );
    addTearDown(service.dispose);

    for (final config in <WebDavConfig>[
      _config(username: ''),
      _config(password: ''),
      _config(remotePath: '  '),
    ]) {
      await expectLater(
        service.testConnection(config),
        throwsA(isA<WebDavException>()),
      );
    }

    expect(requestCount, 0);
  });

  test('认证失败的连接返回 false', () async {
    final service = WebDavService(
      client: MockClient((request) async => http.Response('', 401)),
    );
    addTearDown(service.dispose);

    expect(await service.testConnection(_config()), isFalse);
  });

  test('HTTPS 请求使用 Basic Auth 且路径拼接规范', () async {
    final methods = <String>[];
    final urls = <Uri>[];
    final authorizationHeaders = <String>[];
    final client = MockClient((request) async {
      methods.add(request.method);
      urls.add(request.url);
      authorizationHeaders.add(
        request.headers['authorization'] ??
            request.headers['Authorization'] ??
            '',
      );
      if (request.method == 'PROPFIND') return http.Response('', 207);
      if (request.method == 'PUT') return http.Response('', 201);
      return http.Response('', 500);
    });
    final service = WebDavService(client: client);
    addTearDown(service.dispose);
    final config = _config(remotePath: 'poemath');

    expect(await service.testConnection(config), isTrue);
    await service.upload(config, '{"version":1}');

    final expectedAuth = 'Basic ${base64Encode(utf8.encode('alice:secret'))}';
    expect(methods, <String>['PROPFIND', 'PROPFIND', 'PUT', 'PUT', 'PROPFIND']);
    expect(
      urls[2].path,
      matches(RegExp(r'/poemath/poemath_backup_\d+_[a-f0-9]{8}\.json$')),
    );
    expect(urls[0], Uri.parse('https://dav.example.com/poemath/'));
    expect(
      urls[3],
      Uri.parse('https://dav.example.com/poemath/poemath_backup.json'),
    );
    expect(authorizationHeaders, everyElement(expectedAuth));
  });
}
