import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/modules/update/github_release_client.dart';
import 'package:md3music/saver/saver_release.dart';

class _RecordingAdapter implements HttpClientAdapter {
  RequestOptions? lastOptions;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastOptions = options;
    return ResponseBody.fromString(
      jsonEncode({
        'tag_name': 'v6.6.10',
        'html_url':
            'https://github.com/JunRutey/md3Music/releases/tag/v6.6.10',
        'body': '保存器更新说明',
        'assets': [
          {
            'name': 'md3music-windows-6.6.10.msi',
            'size': 15800000,
            'browser_download_url':
                'https://github.com/JunRutey/md3Music/releases/download/'
                'v6.6.10/md3music-windows-6.6.10.msi',
          },
        ],
      }),
      200,
      headers: const {
        'content-type': ['application/json; charset=utf-8'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  test('保存器版本检查指向保存器自己的 Release 仓库', () async {
    final adapter = _RecordingAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);

    final client = GithubReleaseClient(
      dio: dio,
      owner: saverReleaseOwner,
      repo: saverReleaseRepo,
    );
    final release = await client.fetchLatestDetails();

    expect(
      adapter.lastOptions?.uri.toString(),
      'https://api.github.com/repos/JunRutey/md3Music/releases/latest',
    );
    expect(release?.version, '6.6.10');
    expect(release?.body, '保存器更新说明');
    expect(
      release?.windowsMsiUrl,
      'https://github.com/JunRutey/md3Music/releases/download/'
      'v6.6.10/md3music-windows-6.6.10.msi',
    );
  });
}
