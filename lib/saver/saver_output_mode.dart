import 'dart:async';

import 'package:flutter/foundation.dart';

import '../core/build_flags.dart';
import '../core/services/direct_pcm_service.dart';
import '../core/services/output_mode_coordinator.dart';
import '../core/services/usb_audio_service.dart';

/// 保存器 USB 独占输出的后端抽象。
///
/// 默认实现 [_PlatformOutputModeBackend] 直接委托旧完整应用的
/// `UsbAudioService` / `DirectPcmService` / `OutputModeCoordinator`；
/// 单元测试注入假实现，不触碰任何 MethodChannel。
abstract class SaverOutputModeBackend {
  /// 当前平台是否为 Android（不含 Web）。
  bool get isAndroid;

  /// 初始化三个服务；仅在 Android 上由 controller 调用。
  ///
  /// 默认实现顺序对齐 PlayerProvider：先 `UsbAudioService.init()`，再
  /// `DirectPcmService.init()`，最后 `OutputModeCoordinator.init()`。
  Future<void> initServices();

  /// 协调器外层总开关（USB 独占输出）。
  bool get coordinatorEnabled;

  /// 协调器内层方案选择（true = 系统 Direct PCM，false = usbdevfs 直写）。
  bool get coordinatorViaSystem;

  /// 最近一次 USB 状态里是否检测到 USB 音频设备。
  bool get deviceConnected;

  /// USB 服务状态广播（插拔、原生开关完成点）。
  Stream<Map<String, dynamic>> get usbStatusStream;

  /// 走协调器切换外层总开关（含失败回退、效果链旁路、重建请求）。
  Future<void> setEnabled(bool value);

  /// 走协调器切换内层方案。
  Future<void> setViaSystem(bool value);

  /// 主动向原生查询一次 USB 状态（设备可用性）。
  Future<void> refreshUsb();

  /// 取走协调器最近一次自动回退提示（取后即清）。
  String? consumeFallbackNotice();

  /// 监听协调器状态变化（两层开关/自动回退）。
  void addListener(VoidCallback listener);

  /// 取消监听协调器状态变化。
  void removeListener(VoidCallback listener);

  /// 注册/读取「原生独占由开启变为关闭」回调（真实服务上是
  /// `UsbAudioService.instance.onExclusiveDisabled`）。
  void Function()? get onExclusiveDisabled;

  set onExclusiveDisabled(void Function()? callback);

  /// 注册/读取「原生独占开启失败」回调（真实服务上是
  /// `UsbAudioService.instance.onExclusiveFailed`）。
  void Function(String code, String message)? get onExclusiveFailed;

  set onExclusiveFailed(void Function(String code, String message)? callback);

  /// 把原生独占失败事件交给协调器处理（回退普通输出）；返回是否发生回退。
  Future<bool> handleExclusiveFailed(String code, String message);

  /// 设备丢失/原生独占被动关闭时让协调器回到普通输出；返回是否发生关闭。
  Future<bool> handleDeviceLost();
}

/// 保存器 USB 独占输出控制器。
///
/// 保存器只负责「初始化并驱动协调器」，不直接触碰原生独占开关：
/// - [init]：仅在 Android 且非 TV 构建时初始化三个服务并注册监听/回调；
/// - [setEnabled] / [setViaSystem] / [toggle]：全部走 [SaverOutputModeBackend]，
///   由协调器完成授权、开流、效果链旁路、失败回退；
/// - 原生 `onExclusiveDisabled`（拔线、流异常、原生自动恢复失败）与
///   `onExclusiveFailed` 事件、以及 USB 状态流里的设备消失，都统一收敛为
///   「协调器从开启变为关闭」→ 更新状态、写入 [lastError]、通知监听者，
///   最后调用 [onExclusiveDisabled] 让宿主重建音轨/恢复播放。
///
/// 生命周期约定：
/// - [init] 幂等；非 Android / TV 构建为安全 no-op，不触碰任何平台通道；
/// - [dispose] 只释放本控制器注册的监听与回调，不调用
///   `UsbAudioService.dispose()`（会清掉原生 MethodChannel handler），
///   也不在 dispose 里关闭协调器（dispose 是同步钩子，无法等待原生关闭完成；
///   需要释放独占的宿主应在销毁前 `await setEnabled(false)`）。
class SaverOutputModeController extends ChangeNotifier {
  SaverOutputModeController({SaverOutputModeBackend? backend})
      : _backend = backend ?? const _PlatformOutputModeBackend();

  final SaverOutputModeBackend _backend;

  // ── 提示文案（集中定义，UI 与单测共用） ───────────────────────────

  /// 非 Android / TV 构建时的状态说明。
  static const String unsupportedMessage = '当前平台不支持 USB 独占输出';

  /// 未检测到 USB 音频设备时的错误/状态文案。
  static const String noDeviceMessage = '未检测到 USB 音频设备';

  /// 开启独占失败但协调器没有留下回退提示时的兜底文案。
  static const String enableFailedMessage = 'USB 独占开启失败，已恢复系统输出';

  /// 关闭独占后协调器仍处于开启状态时的兜底文案。
  static const String disableFailedMessage = '关闭 USB 独占失败，请重试';

  /// 切换到系统 Direct PCM 失败（且协调器没有留下提示）时的兜底文案。
  static const String switchToDirectPcmFailedMessage = '切换系统 Direct PCM 失败';

  /// 切回 USB 直写失败、协调器仍停留在系统 Direct PCM 时的兜底文案。
  static const String switchToUsbdevfsFailedMessage =
      '切换 USB 直写失败，仍使用系统 Direct PCM';

  /// 独占被动关闭且协调器没有留下回退提示时的兜底文案。
  static const String autoDisabledMessage = 'USB 独占已自动关闭，已恢复系统输出';

  /// 服务初始化失败时的文案前缀。
  static const String initFailedMessage = 'USB 音频服务初始化失败';

  /// 原生独占被动关闭（拔线/流向异常）后通知宿主：可据此重建音轨、恢复播放。
  ///
  /// 触发时控制器内部状态（[enabled]/[deviceConnected]/[lastError]）已更新并
  /// 已调用过 [notifyListeners]；回调抛出的异常会被吞掉，不影响控制器状态。
  VoidCallback? onExclusiveDisabled;

  // ── 内部状态 ───────────────────────────────────────────────────

  bool _inited = false;
  bool _registered = false;
  bool _disposed = false;
  bool _busy = false;
  bool _enabled = false;
  bool _viaSystem = false;
  bool _deviceConnected = false;
  String? _lastError;
  StreamSubscription<Map<String, dynamic>>? _usbSub;
  bool _deviceLossInFlight = false;

  // ── 公共只读状态 ───────────────────────────────────────────────

  /// Android 且非 TV 构建。用 backend.isAndroid 而不是 defaultTargetPlatform，
  /// 便于单测通过 Fake backend 控制平台，且不会在测试环境读取真实平台通道。
  bool get supported => !kTvBuild && _backend.isAndroid;

  /// 协调器外层「USB 独占输出」总开关是否开启。
  bool get enabled => _enabled;

  /// 协调器内层方案：true = 系统 Direct PCM，false = usbdevfs 直写。
  bool get viaSystem => _viaSystem;

  /// 是否检测到 USB 音频设备（外层开关的可用性前提）。
  bool get deviceConnected => _deviceConnected;

  /// 是否正在执行一次开关/切方案操作（防重入）。
  bool get busy => _busy;

  /// 最近一次失败/自动回退的提示；下一次成功操作或下一次操作开始时清空。
  String? get lastError => _lastError;

  /// 是否可开启独占：平台支持、已连接设备且当前没有进行中的操作。
  bool get canEnable => supported && _deviceConnected && !_busy;

  /// 是否可切换内层方案（总开关关闭时允许先记录选择）。
  bool get canChangeViaSystem => supported && !_busy;

  /// 面向开关副标题/状态卡的完整状态文案（有错误时优先展示错误）。
  String get statusText {
    if (!supported) return unsupportedMessage;
    final String? error = _lastError;
    if (error != null) return error;
    if (_enabled) {
      return _viaSystem ? '已开启：系统 Direct PCM' : '已开启：USB 独占直写';
    }
    return _deviceConnected ? '已检测到 USB 音频设备，可开启独占输出' : noDeviceMessage;
  }

  /// 面向状态徽标的短标签。
  String get statusLabel {
    if (!supported) return '不支持';
    if (_busy) return '切换中…';
    if (_enabled) return _viaSystem ? '系统 Direct PCM' : 'USB 独占直写';
    return _deviceConnected ? '已连接' : '未连接';
  }

  // ── 生命周期 ───────────────────────────────────────────────────

  /// 初始化 USB / Direct PCM / 输出协调器三个服务并注册监听（幂等）。
  ///
  /// 仅在 [supported] 时执行；非 Android / TV 构建直接返回，安全 no-op。
  /// 服务初始化顺序对齐 PlayerProvider：UsbAudioService → DirectPcmService →
  /// OutputModeCoordinator。`DirectPcmService.init` 会无条件挂钩平台通道，
  /// 因此同样只在 Android 上调用。
  Future<void> init() async {
    if (_disposed || _inited || !supported) return;
    _inited = true;
    try {
      await _backend.initServices();
    } catch (e) {
      _inited = false;
      debugPrint('[SaverOutputMode] 初始化 USB 音频服务失败: $e');
      if (_disposed) return;
      _lastError = '$initFailedMessage：$e';
      notifyListeners();
      return;
    }
    if (_disposed) return;
    // 原生独占被动关闭 / 直写失败事件：统一走 backend 注册到真实服务。
    _backend.onExclusiveDisabled = _handleNativeExclusiveDisabled;
    _backend.onExclusiveFailed = _handleExclusiveFailedEvent;
    _usbSub = _backend.usbStatusStream.listen(
      _onUsbStatus,
      onError: (Object error) {
        debugPrint('[SaverOutputMode] USB 状态流异常: $error');
      },
    );
    _backend.addListener(_onCoordinatorChanged);
    _registered = true;
    _syncState();
    notifyListeners();
  }

  /// 主动向原生刷新一次 USB 状态（设备可用性），随后同步并通知。
  ///
  /// 页面可见/恢复前台时调用一次可覆盖原生事件未推送的边界场景；若刷新结果
  /// 显示设备已消失且独占仍开着，会走与拔线相同的自动回退流程。
  Future<void> refresh() async {
    if (_disposed || !supported) return;
    try {
      await _backend.refreshUsb();
    } catch (e) {
      debugPrint('[SaverOutputMode] 刷新 USB 状态失败: $e');
    }
    if (_disposed) return;
    if (_backend.coordinatorEnabled && !_backend.deviceConnected && !_busy) {
      await _closeForDeviceLoss();
      return;
    }
    _syncState();
    notifyListeners();
  }

  // ── 用户操作 ───────────────────────────────────────────────────

  /// 打开/关闭「USB 独占输出」总开关；返回是否达到目标状态。
  ///
  /// 开启前检查设备连接（未连接时记 [noDeviceMessage] 且不调用协调器）；
  /// 成功后消费协调器的回退提示并清空 [lastError]。开启失败/被协调器回退时
  /// 保持 enabled=false，lastError 取协调器回退提示或 [enableFailedMessage]。
  Future<bool> setEnabled(bool value) async {
    if (_disposed || !supported || _busy) return false;
    if (value && !_enabled && !_deviceConnected) {
      _lastError = noDeviceMessage;
      notifyListeners();
      return false;
    }
    _busy = true;
    _lastError = null;
    notifyListeners();
    bool reached = false;
    try {
      await _backend.setEnabled(value);
      _syncState();
      final String? notice = _backend.consumeFallbackNotice();
      reached = _enabled == value;
      if (reached) {
        _lastError = null;
      } else if (value) {
        _lastError = notice ?? enableFailedMessage;
      } else {
        _lastError = notice ?? disableFailedMessage;
      }
    } catch (e) {
      _syncState();
      reached = false;
      _lastError = value ? 'USB 独占开启失败：$e' : '关闭 USB 独占失败：$e';
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
    return reached;
  }

  /// 切换「改用系统 Direct PCM」内层方案；返回是否达到目标方案。
  ///
  /// 总开关关闭时协调器只记录选择、不产生副作用，这里允许先选方案。
  /// 总开关开启时由协调器负责切换；切回直写失败会停留在系统 Direct PCM 并
  /// 留下回退提示，此时返回 false 且 lastError 取提示或
  /// [switchToUsbdevfsFailedMessage]。
  Future<bool> setViaSystem(bool value) async {
    if (_disposed || !supported || _busy) return false;
    _busy = true;
    _lastError = null;
    notifyListeners();
    bool reached = false;
    try {
      await _backend.setViaSystem(value);
      _syncState();
      final String? notice = _backend.consumeFallbackNotice();
      reached = _viaSystem == value;
      if (reached) {
        _lastError = null;
      } else {
        _lastError = notice ??
            (value
                ? switchToDirectPcmFailedMessage
                : switchToUsbdevfsFailedMessage);
      }
    } catch (e) {
      _syncState();
      reached = false;
      _lastError = value ? '切换系统 Direct PCM 失败：$e' : '切换 USB 直写失败：$e';
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
    return reached;
  }

  /// 便捷方法：按当前状态取反外层总开关。
  Future<void> toggle() async {
    if (_disposed || !supported || _busy) return;
    await setEnabled(!_enabled);
  }

  // ── 内部事件处理 ───────────────────────────────────────────────

  void _syncState() {
    _enabled = _backend.coordinatorEnabled;
    _viaSystem = _backend.coordinatorViaSystem;
    _deviceConnected = _backend.deviceConnected;
  }

  /// 协调器变化：更新两层开关；若「开启 → 关闭」不是本控制器发起的
  /// （[busy] 为 false），说明是原生失败事件/拔线/外部关闭导致的自动回退。
  void _onCoordinatorChanged() {
    if (_disposed) return;
    final bool wasEnabled = _enabled;
    _syncState();
    if (wasEnabled && !_enabled && !_busy) {
      _lastError = _backend.consumeFallbackNotice() ?? autoDisabledMessage;
      notifyListeners();
      _fireExclusiveDisabled();
      return;
    }
    notifyListeners();
  }

  /// 原生 `onExclusiveDisabled`：独占由开启变为关闭（拔线、流向异常等）。
  ///
  /// 以下两种是预期内的原生关闭，不算自动回退：
  /// 1. 自己调用 `setEnabled(false)`：协调器总开关已先置 false
  ///    （见 `OutputModeCoordinator.setEnabled(false)`）；
  /// 2. 从 usbdevfs 切到系统 Direct PCM：协调器仍开着且 `viaSystem=true`，
  ///    原生关闭直写是切换方案的正常副作用。
  void _handleNativeExclusiveDisabled() {
    if (_disposed) return;
    if (!_backend.coordinatorEnabled || _backend.coordinatorViaSystem) {
      final bool wasEnabled = _enabled;
      _syncState();
      if (wasEnabled && !_enabled && !_busy) {
        // 外部自动回退进行中：协调器内部已把总开关置 false（如
        // onExclusiveFailed / onDeviceLost 的 setEnabled(false) 先置位再关原生），
        // 此时后续的 coordinator notify 会因缓存状态已同步而看不到转换，故在这里
        // 立即落定错误并回调宿主（notice 由协调器在关闭前写入）。
        _lastError = _backend.consumeFallbackNotice() ?? autoDisabledMessage;
        notifyListeners();
        _fireExclusiveDisabled();
        return;
      }
      notifyListeners();
      return;
    }
    unawaited(_autoDisableFromNativeEvent());
  }

  Future<void> _autoDisableFromNativeEvent() async {
    try {
      if (_backend.deviceConnected) {
        // 设备仍在：原生流向异常/重配失败导致直写被关。只需把协调器关回
        // 普通输出（不调用 onDeviceLost，避免误报「设备已断开」）。
        await _backend.setEnabled(false);
      } else {
        // 设备已消失（拔线）：由协调器记录「设备已断开」并关闭总开关。
        await _backend.handleDeviceLost();
      }
    } catch (e) {
      debugPrint('[SaverOutputMode] 处理原生独占关闭事件失败: $e');
    }
    if (_disposed) return;
    final bool before = _enabled;
    _syncState();
    if (before && !_enabled && !_busy) {
      // 兜底：协调器未 notify（异常实现）时仍保证状态、错误与回调落定。
      _lastError = _backend.consumeFallbackNotice() ?? autoDisabledMessage;
      notifyListeners();
      _fireExclusiveDisabled();
      return;
    }
    notifyListeners();
  }

  /// 原生 `onExclusiveFailed`：交给协调器自动回退普通输出。
  ///
  /// 默认 backend 的 [SaverOutputModeBackend.handleExclusiveFailed] 即
  /// `OutputModeCoordinator.instance.onExclusiveFailed(code, message)`；
  /// 协调器回退时 notify → [_onCoordinatorChanged] 完成状态更新与宿主回调。
  void _handleExclusiveFailedEvent(String code, String message) {
    if (_disposed) return;
    unawaited(_routeExclusiveFailed(code, message));
  }

  Future<void> _routeExclusiveFailed(String code, String message) async {
    final bool wasEnabled = _enabled;
    try {
      await _backend.handleExclusiveFailed(code, message);
    } catch (e) {
      debugPrint('[SaverOutputMode] 处理独占失败事件异常: $e');
    }
    if (_disposed) return;
    final bool before = _enabled;
    _syncState();
    if (before && !_enabled && !_busy) {
      _lastError = _backend.consumeFallbackNotice() ??
          'USB 独占不可用（$message），已恢复普通输出';
      notifyListeners();
      _fireExclusiveDisabled();
      return;
    }
    if (wasEnabled && !_enabled && !_busy && _lastError == null) {
      // 正常路径已由 [_onCoordinatorChanged] 消费并写入错误；这里仅在未写入时兜底。
      _lastError = _backend.consumeFallbackNotice() ??
          'USB 独占不可用（$message），已恢复普通输出';
    }
    notifyListeners();
  }

  /// USB 状态流：同步设备可用性；开启期间设备消失（拔线）→ 关闭协调器。
  void _onUsbStatus(Map<String, dynamic> status) {
    if (_disposed) return;
    final Object? rawConnected = status['deviceConnected'];
    final bool? connected = rawConnected is bool ? rawConnected : null;
    _enabled = _backend.coordinatorEnabled;
    _viaSystem = _backend.coordinatorViaSystem;
    _deviceConnected = connected ?? _backend.deviceConnected;
    if (connected == false && _enabled && !_busy) {
      unawaited(_closeForDeviceLoss());
      return;
    }
    notifyListeners();
  }

  /// 设备消失（拔线）且总开关仍开着：关协调器回普通输出并回调宿主。
  ///
  /// 原生拔线广播会先关 usbdevfs 直写，随后 `onExclusiveDisabled` 走
  /// [_handleNativeExclusiveDisabled]；本路径覆盖系统 Direct PCM 方案下没有
  /// 原生独占事件的情况，以及 [refresh] 轮询发现设备消失的情况。
  Future<void> _closeForDeviceLoss() async {
    if (_disposed || _deviceLossInFlight) return;
    _deviceLossInFlight = true;
    final bool wasEnabled = _enabled;
    try {
      await _backend.handleDeviceLost();
    } catch (e) {
      debugPrint('[SaverOutputMode] 设备断开后关闭独占失败: $e');
    } finally {
      _deviceLossInFlight = false;
    }
    if (_disposed) return;
    final bool before = _enabled;
    _syncState();
    if (before && !_enabled && !_busy) {
      // 兜底：协调器未 notify（异常实现）时仍保证状态、错误与回调落定。
      _lastError = _backend.consumeFallbackNotice() ?? autoDisabledMessage;
      notifyListeners();
      _fireExclusiveDisabled();
      return;
    }
    if (wasEnabled && !_enabled && !_busy && _lastError == null) {
      _lastError = _backend.consumeFallbackNotice() ?? autoDisabledMessage;
    }
    notifyListeners();
  }

  void _fireExclusiveDisabled() {
    final VoidCallback? callback = onExclusiveDisabled;
    if (callback == null) return;
    try {
      callback();
    } catch (e) {
      debugPrint('[SaverOutputMode] onExclusiveDisabled 回调异常: $e');
    }
  }

  // ── 释放 ───────────────────────────────────────────────────────

  /// 取消状态流订阅与协调器监听，并清空本控制器注册的原生回调。
  ///
  /// 不清 `UsbAudioService` 的 MethodChannel handler（不调用其 dispose），
  /// 以便同进程稍后重新 init 仍能收到原生事件；不关闭协调器，避免在保存器
  /// 页面销毁时异步中断仍可能存在的后台播放；宿主如确需释放独占，请先
  /// `await setEnabled(false)` 再 dispose。
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    onExclusiveDisabled = null;
    final StreamSubscription<Map<String, dynamic>>? sub = _usbSub;
    _usbSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    if (_registered) {
      _registered = false;
      try {
        _backend.removeListener(_onCoordinatorChanged);
        _backend.onExclusiveDisabled = null;
        _backend.onExclusiveFailed = null;
      } catch (e) {
        debugPrint('[SaverOutputMode] 释放输出模式监听失败: $e');
      }
    }
    super.dispose();
  }
}

/// 默认后端：直接委托旧完整应用的 USB 音频服务与输出协调器。
///
/// 只在 controller 判定 [SaverOutputModeController.supported] 后才被调用，
/// 非 Android / TV 构建不会触碰任何 MethodChannel。
class _PlatformOutputModeBackend implements SaverOutputModeBackend {
  const _PlatformOutputModeBackend();

  @override
  bool get isAndroid => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<void> initServices() async {
    // 顺序对齐 PlayerProvider：先挂钩 USB 通道并拉一次状态，再初始化
    // Direct PCM 能力/持久化，最后让协调器读持久化的内层方案并下发一次。
    UsbAudioService.instance.init();
    await DirectPcmService.instance.init();
    await OutputModeCoordinator.instance.init();
  }

  @override
  bool get coordinatorEnabled => OutputModeCoordinator.instance.enabled;

  @override
  bool get coordinatorViaSystem => OutputModeCoordinator.instance.viaSystem;

  @override
  bool get deviceConnected =>
      UsbAudioService.instance.lastStatus['deviceConnected'] == true;

  @override
  Stream<Map<String, dynamic>> get usbStatusStream =>
      UsbAudioService.instance.statusStream;

  @override
  Future<void> setEnabled(bool value) =>
      OutputModeCoordinator.instance.setEnabled(value);

  @override
  Future<void> setViaSystem(bool value) =>
      OutputModeCoordinator.instance.setViaSystem(value);

  @override
  Future<void> refreshUsb() => UsbAudioService.instance.refresh();

  @override
  String? consumeFallbackNotice() =>
      OutputModeCoordinator.instance.consumeFallbackNotice();

  @override
  void addListener(VoidCallback listener) =>
      OutputModeCoordinator.instance.addListener(listener);

  @override
  void removeListener(VoidCallback listener) =>
      OutputModeCoordinator.instance.removeListener(listener);

  @override
  void Function()? get onExclusiveDisabled =>
      UsbAudioService.instance.onExclusiveDisabled;

  @override
  set onExclusiveDisabled(void Function()? callback) {
    UsbAudioService.instance.onExclusiveDisabled = callback;
  }

  @override
  void Function(String code, String message)? get onExclusiveFailed =>
      UsbAudioService.instance.onExclusiveFailed;

  @override
  set onExclusiveFailed(void Function(String code, String message)? callback) {
    UsbAudioService.instance.onExclusiveFailed = callback;
  }

  @override
  Future<bool> handleExclusiveFailed(String code, String message) =>
      OutputModeCoordinator.instance.onExclusiveFailed(code, message);

  @override
  Future<bool> handleDeviceLost() =>
      OutputModeCoordinator.instance.onDeviceLost();
}
