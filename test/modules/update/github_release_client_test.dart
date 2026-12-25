import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/modules/update/github_release_client.dart';
import 'package:md3music/modules/update/release_info.dart';

class _ReleaseJsonAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      jsonEncode({
        'tag_name': 'v6.6.8',
        'html_url': 'https://github.com/zzyoxml/md3Music/releases/tag/v6.6.8',
        'body': 'notes',
        'assets': [
          {
            'name': 'md3music-windows-6.6.8.zip',
            'browser_download_url':
                'https://github.com/zzyoxml/md3Music/releases/download/v6.6.8/md3music-windows-6.6.8.zip',
          },
          {
            'name': 'md3music-windows-6.6.8.msi',
            'size': 123456,
            'digest': 'sha256:abcd',
            'browser_download_url':
                'https://github.com/zzyoxml/md3Music/releases/download/v6.6.8/md3music-windows-6.6.8.msi',
          },
        ],
      }),
      200,
      headers: const <String, List<String>>{
        'content-type': <String>['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('仓库地址为唯一来源常量', () {
    expect(
      GithubReleaseClient.apiLatestUri.toString(),
      'https://api.github.com/repos/zzyoxml/md3Music/releases/latest',
    );
    expect(
      GithubReleaseClient.htmlLatestUri.toString(),
      'https://github.com/zzyoxml/md3Music/releases/latest',
    );
    expect(GithubReleaseClient.userAgent, isNotEmpty);
  });

  group('parseTagFromRedirectLocation', () {
    test('标准 Location 解析出 tag', () {
      expect(
        parseTagFromRedirectLocation(
          'https://github.com/zzyoxml/md3Music/releases/tag/v5.6.5',
        ),
        'v5.6.5',
      );
    });

    test('容忍查询串与锚点', () {
      expect(
        parseTagFromRedirectLocation(
          'https://github.com/zzyoxml/md3Music/releases/tag/v5.6.5?x=1',
        ),
        'v5.6.5',
      );
    });

    test('无 tag 段或空值返回 null', () {
      expect(parseTagFromRedirectLocation(null), isNull);
      expect(parseTagFromRedirectLocation(''), isNull);
      expect(
        parseTagFromRedirectLocation(
          'https://github.com/zzyoxml/md3Music/releases',
        ),
        isNull,
      );
      expect(
        parseTagFromRedirectLocation(
          'https://github.com/zzyoxml/md3Music/releases/tag/',
        ),
        isNull,
      );
    });
  });

  group('ReleaseInfo.fromTag', () {
    test('剥离 v 前缀得到展示版本号', () {
      final info = ReleaseInfo.fromTag(
        tagName: 'v5.6.5',
        htmlUrl: 'https://github.com/zzyoxml/md3Music/releases/tag/v5.6.5',
      );
      expect(info.tagName, 'v5.6.5');
      expect(info.version, '5.6.5');
    });

    test('无 v 前缀时原样保留', () {
      final info = ReleaseInfo.fromTag(
        tagName: '5.6.5',
        htmlUrl: 'https://example.com',
      );
      expect(info.version, '5.6.5');
    });
  });

  test('Windows 更新只匹配同名 MSI 资产，忽略历史 zip', () async {
    final dio = Dio()..httpClientAdapter = _ReleaseJsonAdapter();
    addTearDown(dio.close);
    final info = await GithubReleaseClient(dio: dio).fetchLatestDetails();
    expect(info, isNotNull);
    expect(info!.version, '6.6.8');
    expect(
      info.windowsMsiUrl,
      'https://github.com/zzyoxml/md3Music/releases/download/v6.6.8/'
          'md3music-windows-6.6.8.msi',
    );
    expect(info.windowsMsiSize, 123456);
    expect(info.windowsMsiDigest, 'sha256:abcd');
  });
}
