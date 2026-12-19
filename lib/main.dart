import 'dart:async';

import 'package:flutter/material.dart';

import 'saver/saver_app.dart';
import 'services/kugou_server.dart';

/// MD3 音频保存器唯一入口：启动本地酷狗 API 服务，只运行搜索/播放/保存界面。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  unawaited(
    KugouApiServer.start().catchError((Object error, StackTrace stack) {
      debugPrint('[SaverStartup] 本地 API 服务启动失败: $error');
    }),
  );
  runApp(const SaverApp());
}
