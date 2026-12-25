import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:md3music/saver/saver_output_mode.dart';

/// 假后端：行为对齐真实服务（UsbAudioService + OutputModeCoordinator），
/// 但不触碰任何 MethodChannel / SharedPreferences。
class _FakeOutputModeBackend implements SaverOutputModeBackend {
  _FakeOutputModeBackend({this.isAndroid = true, this.deviceConnected = false});

  @override
  final bool isAndroid;

  final StreamController<Map<String, dynamic>> _usbStatus =
      StreamController<Map<String, dynamic>>.broadcast();

  final List<VoidCallback> coordinatorListeners = <VoidCallback>[];

  int initServicesCalls = 0;
  int addListenerCalls = 0;
  int removeListenerCalls = 0;
  int refreshUsbCalls = 0;
  int setEnabledCalls = 0;
  int setViaSystemCalls = 0;
  int consumeNoticeCalls = 0;
  int handleDeviceLostCalls = 0;
  int handleExclusiveFailedCalls = 0;

  bool? lastSetEnabled;
  bool? lastSetViaSystem;
  String? lastFailedCode;
  String? lastFailedMessage;

  @override
  bool coordinatorEnabled = false;

  @override
  bool coordinatorViaSystem = false;

  @override
  bool deviceConnected;

  /// 模拟原生 usbdevfs 独占当前是否开启（UsbAudioService status['enabled']）。
  bool nativeUsbEnabled = false;

  /// 协调器最近一次自动回退提示（consume 后清空）。
  String? fallbackNotice;

  @override
  void Function()? onExclusiveDisabled;

  @override
  void Function(String code, String message)? onExclusiveFailed;

  // ── 可配置的模拟行为 ─────────────────────────────────────────────
  bool fallbackOnEnable = false;
  String? enableFallbackNotice = 'USB 独占不可用（设备被占用），已恢复普通输出';
  bool fallbackOnDisable = false;
  String? disableFallbackNotice;
  bool fallbackOnSwitchToUsbdevfs = false;
  String? switchFallbackNotice = 'USB 直写不可用（设备被占用），仍使用系统 Direct PCM';
  Object? refreshError;

  Completer<void>? _setEnabledGate;

  /// 让下一次 setEnabled 卡在原生调用中，便于测试 busy 防重入。
  void holdSetEnabled() {
    _setEnabledGate = Completer<void>();
  }

  void releaseSetEnabled() {
    final Completer<void>? gate = _setEnabledGate;
    _setEnabledGate = null;
    gate?.complete();
  }

  bool get usbStreamHasListener => _usbStatus.hasListener;

  @override
  Future<void> initServices() async {
    initServicesCalls++;
  }

  @override
  Stream<Map<String, dynamic>> get usbStatusStream => _usbStatus.stream;

  void _notifyCoordinator() {
    for (final VoidCallback listener
        in List<VoidCallback>.of(coordinatorListeners)) {
      listener();
    }
  }

  /// 供测试在释放后手动触发一次协调器通知（验证监听已移除）。
  void notifyCoordinatorForTest() => _notifyCoordinator();

  @override
  void addListener(VoidCallback listener) {
    addListenerCalls++;
    coordinatorListeners.add(listener);
  }

  @override
  void removeListener(VoidCallback listener) {
    removeListenerCalls++;
    coordinatorListeners.remove(listener);
  }

  @override
  Future<void> setEnabled(bool value) async {
    setEnabledCalls++;
    lastSetEnabled = value;
    final Completer<void>? gate = _setEnabledGate;
    if (gate != null) await gate.future;
    if (value) {
      if (fallbackOnEnable) {
        // 协调器开启失败：外层保持关闭，只留下回退提示。
        coordinatorEnabled = false;
        nativeUsbEnabled = false;
        fallbackNotice = enableFallbackNotice;
        _notifyCoordinator();
        return;
      }
      coordinatorEnabled = true;
      nativeUsbEnabled = !coordinatorViaSystem;
      _notifyCoordinator();
      return;
    }
    if (fallbackOnDisable) {
      fallbackNotice = disableFallbackNotice;
      _notifyCoordinator();
      return;
    }
    final bool prevNative = nativeUsbEnabled;
    coordinatorEnabled = false;
    nativeUsbEnabled = false;
    if (prevNative) {
      // 对齐原生：disableExclusive 推送 enabled true→false 触发
      // onExclusiveDisabled（此时协调器总开关已为 false）。
      onExclusiveDisabled?.call();
    }
    _notifyCoordinator();
  }

  @override
  Future<void> setViaSystem(bool value) async {
    setViaSystemCalls++;
    lastSetViaSystem = value;
    if (!value && coordinatorEnabled && fallbackOnSwitchToUsbdevfs) {
      // 切回直写失败：协调器停留在系统 Direct PCM 且外层保持开启。
      coordinatorViaSystem = true;
      nativeUsbEnabled = false;
      fallbackNotice = switchFallbackNotice;
      _notifyCoordinator();
      return;
    }
    final bool prevNative = nativeUsbEnabled;
    coordinatorViaSystem = value;
    if (coordinatorEnabled) {
      nativeUsbEnabled = !value;
    } else {
      nativeUsbEnabled = false;
    }
    if (coordinatorEnabled && prevNative && !nativeUsbEnabled) {
      // 从 usbdevfs 切到 Direct PCM：原生关闭直写也会触发 onExclusiveDisabled，
      // 但此时协调器仍开启且 viaSystem 已为 true —— 属于预期内关闭。
      onExclusiveDisabled?.call();
    }
    _notifyCoordinator();
  }

  @override
  Future<void> refreshUsb() async {
    refreshUsbCalls++;
    final Object? error = refreshError;
    if (error != null) throw error;
    // 对齐 UsbAudioService.refresh：把当前原生状态作为一次事件广播。
    _usbStatus.add(<String, dynamic>{
      'deviceConnected': deviceConnected,
      'enabled': nativeUsbEnabled,
    });
  }

  @override
  String? consumeFallbackNotice() {
    consumeNoticeCalls++;
    final String? notice = fallbackNotice;
    fallbackNotice = null;
    return notice;
  }

  @override
  Future<bool> handleExclusiveFailed(String code, String message) async {
    handleExclusiveFailedCalls++;
    lastFailedCode = code;
    lastFailedMessage = message;
    if (!(coordinatorEnabled && !coordinatorViaSystem)) return false;
    final bool prevNative = nativeUsbEnabled;
    fallbackNotice = 'USB 独占不可用（$message），已恢复普通输出';
    coordinatorEnabled = false;
    nativeUsbEnabled = false;
    if (prevNative) {
      // 对齐真实时序：协调器内部 setEnabled(false) 先置总开关为 false，
      // 再关原生 → 原生推 enabled=false 触发 onExclusiveDisabled，最后才 notify。
      onExclusiveDisabled?.call();
    }
    _notifyCoordinator();
    return true;
  }

  @override
  Future<bool> handleDeviceLost() async {
    handleDeviceLostCalls++;
    if (!coordinatorEnabled) return false;
    fallbackNotice = 'USB 音频设备已断开，已恢复普通输出';
    coordinatorEnabled = false;
    nativeUsbEnabled = false;
    _notifyCoordinator();
    return true;
  }

  /// 模拟一次 USB 状态事件（插拔/轮询推送）。
  ///
  /// 对齐 `UsbAudioService._emit`：若原生 usbdevfs 的 enabled 从 true 变为
  /// false，会在广播之后同步回调 `onExclusiveDisabled`。
  void emitUsbStatus({bool? connected, bool? nativeEnabled}) {
    final bool nextConnected = connected ?? deviceConnected;
    final bool nextNative = nativeEnabled ?? nativeUsbEnabled;
    deviceConnected = nextConnected;
    final bool prevNative = nativeUsbEnabled;
    nativeUsbEnabled = nextNative;
    _usbStatus.add(<String, dynamic>{
      'deviceConnected': nextConnected,
      'enabled': nextNative,
    });
    if (prevNative && !nextNative) {
      onExclusiveDisabled?.call();
    }
  }

  /// 模拟原生 onExclusiveFailed 事件（含拔插广播自动恢复失败）。
  void fireExclusiveFailed(String code, String message) {
    onExclusiveFailed?.call(code, message);
  }

  Future<void> dispose() => _usbStatus.close();
}

SaverOutputModeController _newController(_FakeOutputModeBackend backend) {
  final SaverOutputModeController controller =
      SaverOutputModeController(backend: backend);
  // 注意 addTearDown 为 LIFO：先注册 backend.dispose，再注册 controller.dispose，
  // 释放时先销毁 controller 再关闭假后端的流。
  addTearDown(controller.dispose);
  return controller;
}

_FakeOutputModeBackend _newBackend({
  bool isAndroid = true,
  bool deviceConnected = false,
}) {
  final _FakeOutputModeBackend backend = _FakeOutputModeBackend(
    isAndroid: isAndroid,
    deviceConnected: deviceConnected,
  );
  addTearDown(backend.dispose);
  return backend;
}

void main() {
  test('非 Android：不支持，不初始化服务、不注册监听、不驱动协调器', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: false, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);

    expect(controller.supported, isFalse);
    expect(controller.canEnable, isFalse);
    expect(controller.canChangeViaSystem, isFalse);
    expect(controller.statusText, SaverOutputModeController.unsupportedMessage);
    expect(controller.statusLabel, '不支持');

    await controller.init();

    expect(backend.initServicesCalls, 0);
    expect(backend.addListenerCalls, 0);
    expect(backend.coordinatorListeners, isEmpty);
    expect(backend.onExclusiveDisabled, isNull);
    expect(backend.onExclusiveFailed, isNull);
    expect(backend.usbStreamHasListener, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.viaSystem, isFalse);
    expect(controller.deviceConnected, isFalse);

    expect(await controller.setEnabled(true), isFalse);
    expect(await controller.setViaSystem(true), isFalse);
    await controller.toggle();
    await controller.refresh();

    expect(backend.setEnabledCalls, 0);
    expect(backend.setViaSystemCalls, 0);
    expect(backend.refreshUsbCalls, 0);
    expect(controller.lastError, isNull);
    expect(controller.busy, isFalse);
  });

  test('Android 初始化幂等；未连接设备时不能开启且不调用协调器', () async {
    final _FakeOutputModeBackend backend = _newBackend(isAndroid: true);
    final SaverOutputModeController controller = _newController(backend);
    int notifications = 0;
    controller.addListener(() => notifications++);

    await controller.init();
    await controller.init();

    expect(backend.initServicesCalls, 1);
    expect(backend.addListenerCalls, 1);
    expect(backend.coordinatorListeners.length, 1);
    expect(backend.onExclusiveDisabled, isNotNull);
    expect(backend.onExclusiveFailed, isNotNull);
    await pumpEventQueue();
    expect(backend.usbStreamHasListener, isTrue);

    expect(controller.supported, isTrue);
    expect(controller.enabled, isFalse);
    expect(controller.viaSystem, isFalse);
    expect(controller.deviceConnected, isFalse);
    expect(controller.canEnable, isFalse);
    expect(controller.statusText, '未检测到 USB 音频设备');
    expect(controller.statusLabel, '未连接');
    expect(notifications, greaterThanOrEqualTo(1));

    final int before = notifications;
    final bool ok = await controller.setEnabled(true);

    expect(ok, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.busy, isFalse);
    expect(controller.lastError, '未检测到 USB 音频设备');
    expect(controller.statusText, '未检测到 USB 音频设备');
    expect(backend.setEnabledCalls, 0);
    expect(backend.coordinatorEnabled, isFalse);
    expect(notifications, greaterThan(before));
  });

  test('连接设备后可开启/关闭，toggle 与状态文案同步更新', () async {
    final _FakeOutputModeBackend backend = _newBackend(isAndroid: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    expect(controller.canEnable, isFalse);

    // 插上 DAC：状态流推送 deviceConnected=true。
    backend.emitUsbStatus(connected: true);
    await pumpEventQueue();
    expect(controller.deviceConnected, isTrue);
    expect(controller.canEnable, isTrue);
    expect(controller.statusText, '已检测到 USB 音频设备，可开启独占输出');
    expect(controller.statusLabel, '已连接');

    int notifications = 0;
    int autoDisabledCallbacks = 0;
    controller.addListener(() => notifications++);
    controller.onExclusiveDisabled = () => autoDisabledCallbacks++;

    expect(await controller.setEnabled(true), isTrue);
    expect(backend.lastSetEnabled, isTrue);
    expect(controller.enabled, isTrue);
    expect(controller.viaSystem, isFalse);
    expect(controller.lastError, isNull);
    expect(controller.busy, isFalse);
    expect(controller.deviceConnected, isTrue);
    expect(controller.statusText, '已开启：USB 独占直写');
    expect(controller.statusLabel, 'USB 独占直写');
    expect(notifications, greaterThan(0));

    // 重复的在线状态事件不应影响开启态。
    backend.emitUsbStatus(connected: true);
    await pumpEventQueue();
    expect(controller.enabled, isTrue);

    // 用户主动关闭：原生也会推 enabled=false，但不应误报自动回退。
    expect(await controller.setEnabled(false), isTrue);
    expect(backend.lastSetEnabled, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.lastError, isNull);
    expect(backend.fallbackNotice, isNull);
    expect(autoDisabledCallbacks, 0);
    expect(backend.handleDeviceLostCalls, 0);

    await controller.toggle();
    expect(controller.enabled, isTrue);
    await controller.toggle();
    expect(controller.enabled, isFalse);
    expect(autoDisabledCallbacks, 0);
    expect(backend.setEnabledCalls, 4);
  });

  test('refresh 向原生查询并同步设备可用性', () async {
    final _FakeOutputModeBackend backend = _newBackend(isAndroid: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    expect(controller.deviceConnected, isFalse);

    // 原生已发现设备但事件尚未推送：refresh 兜底拉取。
    backend.deviceConnected = true;
    await controller.refresh();
    await pumpEventQueue();

    expect(backend.refreshUsbCalls, 1);
    expect(controller.deviceConnected, isTrue);
    expect(controller.canEnable, isTrue);
    expect(backend.setEnabledCalls, 0);
  });

  test('协调器开启回退：使用回退提示文案，enabled 保持 false', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();

    backend.fallbackOnEnable = true;
    backend.enableFallbackNotice = 'USB 独占不可用（设备被占用），已恢复普通输出';

    final bool ok = await controller.setEnabled(true);

    expect(ok, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.busy, isFalse);
    expect(controller.lastError, 'USB 独占不可用（设备被占用），已恢复普通输出');
    expect(controller.statusText, 'USB 独占不可用（设备被占用），已恢复普通输出');
    expect(controller.canEnable, isTrue);
    expect(backend.setEnabledCalls, 1);
    expect(backend.fallbackNotice, isNull); // 已被 consume
    expect(backend.consumeNoticeCalls, greaterThanOrEqualTo(1));
  });

  test('协调器开启失败且无回退提示：使用默认失败文案', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();

    backend.fallbackOnEnable = true;
    backend.enableFallbackNotice = null;

    final bool ok = await controller.setEnabled(true);

    expect(ok, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.lastError, 'USB 独占开启失败，已恢复系统输出');
    expect(backend.fallbackNotice, isNull);
  });

  test('USB 直写下拔线：原生自动关闭 → 先更新状态再回调 onExclusiveDisabled', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    expect(await controller.setEnabled(true), isTrue);
    expect(backend.nativeUsbEnabled, isTrue);
    expect(backend.coordinatorEnabled, isTrue);
    expect(controller.enabled, isTrue);
    // 成功开启时 setEnabled 已消费过一次（空）回退提示；后续断言只统计
    // 本次拔线事件额外消费的次数。
    backend.consumeNoticeCalls = 0;

    int notifications = 0;
    int callbackCount = 0;
    bool? enabledInCallback;
    String? errorInCallback;
    bool? connectedInCallback;
    controller.addListener(() => notifications++);
    controller.onExclusiveDisabled = () {
      callbackCount++;
      enabledInCallback = controller.enabled;
      errorInCallback = controller.lastError;
      connectedInCallback = controller.deviceConnected;
    };

    // 拔线：原生先自动关闭 usbdevfs 独占，再推 enabled=false、deviceConnected=false。
    backend.emitUsbStatus(connected: false, nativeEnabled: false);
    await pumpEventQueue();

    expect(callbackCount, 1);
    expect(enabledInCallback, isFalse);
    expect(connectedInCallback, isFalse);
    expect(errorInCallback, 'USB 音频设备已断开，已恢复普通输出');
    expect(controller.enabled, isFalse);
    expect(controller.viaSystem, isFalse);
    expect(controller.deviceConnected, isFalse);
    expect(controller.lastError, 'USB 音频设备已断开，已恢复普通输出');
    expect(controller.busy, isFalse);
    expect(controller.canEnable, isFalse);
    expect(backend.coordinatorEnabled, isFalse);
    expect(backend.handleDeviceLostCalls, 1);
    expect(backend.consumeNoticeCalls, 1);
    expect(notifications, greaterThan(0));
  });

  test('设备仍在线但原生直写被关（流向异常）→ 回普通输出并使用通用自动关闭文案', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    expect(await controller.setEnabled(true), isTrue);
    expect(backend.nativeUsbEnabled, isTrue);
    // 同上：开启成功时已消费过一次（空）提示，这里清零后统计自动关闭路径。
    backend.consumeNoticeCalls = 0;

    int callbackCount = 0;
    String? errorInCallback;
    controller.onExclusiveDisabled = () {
      callbackCount++;
      errorInCallback = controller.lastError;
    };

    // 原生 enabled=true→false，但 deviceConnected 仍为 true。
    backend.emitUsbStatus(connected: true, nativeEnabled: false);
    await pumpEventQueue();

    expect(callbackCount, 1);
    expect(errorInCallback, 'USB 独占已自动关闭，已恢复系统输出');
    expect(controller.enabled, isFalse);
    expect(controller.deviceConnected, isTrue);
    expect(controller.viaSystem, isFalse);
    expect(controller.lastError, 'USB 独占已自动关闭，已恢复系统输出');
    expect(controller.canEnable, isTrue);
    expect(backend.coordinatorEnabled, isFalse);
    expect(backend.handleDeviceLostCalls, 0);
    expect(backend.setEnabledCalls, 2);
    expect(backend.lastSetEnabled, isFalse);
    expect(backend.fallbackNotice, isNull);
    expect(backend.consumeNoticeCalls, 1);
  });

  test('系统 Direct PCM 下拔线（无原生独占事件）→ 状态流触发自动回退与回调', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    expect(await controller.setEnabled(true), isTrue);
    expect(await controller.setViaSystem(true), isTrue);
    expect(controller.enabled, isTrue);
    expect(controller.viaSystem, isTrue);
    expect(backend.nativeUsbEnabled, isFalse);

    int callbackCount = 0;
    bool? enabledInCallback;
    controller.onExclusiveDisabled = () {
      callbackCount++;
      enabledInCallback = controller.enabled;
    };

    // 拔线：只有 UsbAudioService 状态流里的 deviceConnected=false（原生直写本来就没开）。
    backend.emitUsbStatus(connected: false);
    await pumpEventQueue();

    expect(callbackCount, 1);
    expect(enabledInCallback, isFalse);
    expect(controller.enabled, isFalse);
    expect(controller.deviceConnected, isFalse);
    expect(controller.lastError, 'USB 音频设备已断开，已恢复普通输出');
    expect(backend.coordinatorEnabled, isFalse);
    expect(backend.handleDeviceLostCalls, 1);
  });

  test('原生 onExclusiveFailed → 协调器回退、错误文案、回调 onExclusiveDisabled 并通知', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    expect(await controller.setEnabled(true), isTrue);
    expect(backend.nativeUsbEnabled, isTrue);

    int notifications = 0;
    int callbackCount = 0;
    bool? enabledInCallback;
    String? errorInCallback;
    controller.addListener(() => notifications++);
    controller.onExclusiveDisabled = () {
      callbackCount++;
      enabledInCallback = controller.enabled;
      errorInCallback = controller.lastError;
    };

    backend.fireExclusiveFailed('ENABLE_FAILED', '设备被占用');
    await pumpEventQueue();

    expect(backend.handleExclusiveFailedCalls, 1);
    expect(backend.lastFailedCode, 'ENABLE_FAILED');
    expect(backend.lastFailedMessage, '设备被占用');
    expect(callbackCount, 1);
    expect(enabledInCallback, isFalse);
    expect(errorInCallback, 'USB 独占不可用（设备被占用），已恢复普通输出');
    expect(controller.enabled, isFalse);
    expect(controller.viaSystem, isFalse);
    expect(controller.deviceConnected, isTrue);
    expect(controller.busy, isFalse);
    expect(controller.lastError, 'USB 独占不可用（设备被占用），已恢复普通输出');
    expect(controller.statusText, 'USB 独占不可用（设备被占用），已恢复普通输出');
    expect(backend.fallbackNotice, isNull);
    expect(backend.coordinatorEnabled, isFalse);
    expect(backend.nativeUsbEnabled, isFalse);
    expect(notifications, greaterThan(0));
  });

  test('setViaSystem：关闭时仅记录选择；开启时切换方案；切回直写失败保留 Direct PCM 并给提示', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    int autoDisabledCallbacks = 0;
    controller.onExclusiveDisabled = () => autoDisabledCallbacks++;

    // 总开关关闭时允许先选方案，不产生副作用，也不调用 setEnabled。
    expect(await controller.setViaSystem(true), isTrue);
    expect(backend.lastSetViaSystem, isTrue);
    expect(controller.viaSystem, isTrue);
    expect(controller.enabled, isFalse);
    expect(controller.lastError, isNull);
    expect(backend.setEnabledCalls, 0);
    expect(backend.nativeUsbEnabled, isFalse);

    // 以系统 Direct PCM 方案开启。
    expect(await controller.setEnabled(true), isTrue);
    expect(controller.enabled, isTrue);
    expect(controller.viaSystem, isTrue);
    expect(controller.statusText, '已开启：系统 Direct PCM');
    expect(controller.statusLabel, '系统 Direct PCM');
    expect(backend.nativeUsbEnabled, isFalse);

    // 切回 USB 直写成功。
    expect(await controller.setViaSystem(false), isTrue);
    expect(controller.viaSystem, isFalse);
    expect(controller.enabled, isTrue);
    expect(controller.lastError, isNull);
    expect(backend.nativeUsbEnabled, isTrue);
    expect(controller.statusLabel, 'USB 独占直写');

    // 从 usbdevfs 切回系统 Direct PCM：原生会关闭直写并触发 onExclusiveDisabled，
    // 但这是预期内切换，不应视为自动回退（不关闭总开关、不回调宿主）。
    expect(await controller.setViaSystem(true), isTrue);
    expect(controller.viaSystem, isTrue);
    expect(controller.enabled, isTrue);
    expect(controller.lastError, isNull);
    expect(autoDisabledCallbacks, 0);
    expect(backend.handleDeviceLostCalls, 0);
    expect(backend.fallbackNotice, isNull);

    // 尝试切回 USB 直写失败：协调器仍停留系统 Direct PCM 且总开关保持开启。
    backend.fallbackOnSwitchToUsbdevfs = true;
    backend.switchFallbackNotice = 'USB 直写不可用（设备被占用），仍使用系统 Direct PCM';
    final bool ok = await controller.setViaSystem(false);

    expect(ok, isFalse);
    expect(controller.enabled, isTrue);
    expect(controller.viaSystem, isTrue);
    expect(controller.busy, isFalse);
    expect(controller.lastError, 'USB 直写不可用（设备被占用），仍使用系统 Direct PCM');
    expect(controller.statusText, 'USB 直写不可用（设备被占用），仍使用系统 Direct PCM');
    expect(controller.statusLabel, '系统 Direct PCM');
    expect(backend.fallbackNotice, isNull);
    expect(backend.consumeNoticeCalls, greaterThanOrEqualTo(1));
    expect(autoDisabledCallbacks, 0);
  });

  test('busy 期间拒绝重入，操作结束后恢复', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();

    backend.holdSetEnabled();
    final Future<bool> first = controller.setEnabled(true);
    expect(controller.busy, isTrue);
    expect(controller.canEnable, isFalse);
    expect(controller.canChangeViaSystem, isFalse);
    expect(controller.statusLabel, '切换中…');

    expect(await controller.setEnabled(false), isFalse);
    expect(await controller.setEnabled(true), isFalse);
    expect(await controller.setViaSystem(true), isFalse);
    await controller.toggle();

    expect(backend.setEnabledCalls, 1);
    expect(backend.setViaSystemCalls, 0);
    expect(controller.busy, isTrue);
    expect(controller.enabled, isFalse);

    backend.releaseSetEnabled();
    expect(await first, isTrue);
    expect(controller.busy, isFalse);
    expect(controller.enabled, isTrue);
    expect(backend.lastSetEnabled, isTrue);
    expect(controller.lastError, isNull);
  });

  test('dispose 取消监听与回调，后续事件与调用不再影响控制器', () async {
    final _FakeOutputModeBackend backend =
        _newBackend(isAndroid: true, deviceConnected: true);
    final SaverOutputModeController controller = _newController(backend);
    await controller.init();
    expect(backend.coordinatorListeners.length, 1);
    expect(backend.onExclusiveDisabled, isNotNull);
    expect(backend.onExclusiveFailed, isNotNull);
    await pumpEventQueue();
    expect(backend.usbStreamHasListener, isTrue);

    int notifications = 0;
    controller.addListener(() => notifications++);
    controller.onExclusiveDisabled = () {};
    controller.dispose();

    expect(backend.coordinatorListeners, isEmpty);
    expect(backend.addListenerCalls, 1);
    expect(backend.removeListenerCalls, 1);
    expect(backend.onExclusiveDisabled, isNull);
    expect(backend.onExclusiveFailed, isNull);
    expect(controller.onExclusiveDisabled, isNull);
    await pumpEventQueue();
    expect(backend.usbStreamHasListener, isFalse);

    // 释放后：后端事件、状态流都不再通知；控制器也不再驱动后端。
    backend.deviceConnected = true;
    backend.emitUsbStatus(connected: true);
    backend.fireExclusiveFailed('ENABLE_FAILED', '设备被占用');
    backend.notifyCoordinatorForTest();
    await pumpEventQueue();

    expect(notifications, 0);
    expect(backend.setEnabledCalls, 0);
    expect(backend.handleExclusiveFailedCalls, 0);
    expect(await controller.setEnabled(true), isFalse);
    expect(await controller.setViaSystem(true), isFalse);
    await controller.toggle();
    await controller.refresh();
    expect(backend.setEnabledCalls, 0);
    expect(backend.setViaSystemCalls, 0);
    expect(backend.refreshUsbCalls, 0);

    // 双重 dispose 安全。
    controller.dispose();
  });
}
