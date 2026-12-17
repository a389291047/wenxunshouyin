import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

import 'core/boot_log.dart';
import 'core/customer_display.dart';
import 'core/display_prefs.dart';
import 'core/kds_prefs.dart';
import 'core/session.dart';
import 'core/theme.dart';
import 'core/theme_prefs.dart';
import 'core/updater.dart';
import 'core/win_osk.dart';
import 'core/window_prefs.dart';
import 'pages/customer_screen_page.dart';
import 'pages/login_page.dart';
import 'pages/shared/kds_page.dart';
import 'pages/shell_page.dart';
import 'ui/window_bar.dart';

/// 启动黑匣子（v3.3.301b）：整个 main 跑在 guardZone 里，未捕获异常
/// 全部落到 %APPDATA%\稳讯收银\boot.log，现场白屏发日志回来即可定位
Future<void> main(List<String> args) async {
  await runZonedGuarded<Future<void>>(() => _main(args), (e, s) async {
    await BootLog.write('未捕获异常: $e\n$s');
  });
}

Future<void> _main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  // v3.3.324 紧急兼容：老收银机（Win7/根证书库长期不更新）不认识 Let's Encrypt
  // 新根体系（YR1/YR2/Root YR），TLS 握手失败导致登录不上（浏览器能补链所以能开站）。
  // 仅对商户 API 域名放开系统证书链校验——badCertificateCallback 校验 host，
  // 其余域名行为不变；证书本身没问题时回调根本不会触发。
  HttpOverrides.global = _ApiTrustOverride();
  FlutterError.onError = (details) async {
    await BootLog.write('FlutterError: ${details.exception}\n${details.stack}');
  };
  BootLog.write('== 启动 ==  args=$args');

  // 副屏（客显）：同一个 exe 的第二个实例，只跑客显界面，不做登录/更新检查
  if (args.contains('--customer-display')) {
    await BootLog.write('客显实例进入 pos=${args.join(" ")}');
    final pos = args
        .firstWhere((a) => a.startsWith('--pos='), orElse: () => '--pos=screen2')
        .substring('--pos='.length);
    await _runCustomerScreen(pos);
    return;
  }

  await BootLog.write('步骤1: Updater.init 前');
  await Updater.init(); // 在线更新：读取当前版本号（设置页显示/比较用）
  // v3.3.209：收银一体机是触摸屏，点输入框系统就弹虚拟键盘挡住半屏，
  // 启动时关掉「触摸键盘自动弹出」（HKCU，免管理员），扫码枪/实体键盘不受影响
  await BootLog.write('步骤2: WinOsk.suppressAutoInvoke 前');
  await WinOsk.suppressAutoInvoke();
  await BootLog.write('步骤3: 系统层初始化完成');

  // Android（商米等收银机）：全屏沉浸 + 跟随设备横竖屏
  if (Platform.isAndroid) {
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
    ));
  }

  // 桌面端：runApp 必须放在 waitUntilReadyToShow 回调内（官方要求），
  // 否则窗口先于 Flutter 首帧显示，Metal 渲染层无内容 → 黑屏
  if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
    await windowManager.ensureInitialized();
    await BootLog.write('步骤4: windowManager 初始化完成');
    final windowOptions = WindowOptions(
      center: true,
      // 小屏收银机（1024×768）也要能正常显示，不再强制 1180 宽
      minimumSize: const Size(960, 600),
      size: await _initialWindowSize(),
      title: '稳讯收银',
      // v3.3.209：Windows 也隐藏原生标题栏，改用自绘标题栏（ui/window_bar.dart），
      // 顶部不再有那条白色系统栏；最小化/最大化/关闭/全屏都在自绘栏里
      titleBarStyle: TitleBarStyle.hidden,
    );
    await windowManager.waitUntilReadyToShow(windowOptions, () async {
      await BootLog.write('步骤5: waitUntilReadyToShow 回调进入');
      await Session.load();
      await BootLog.write('步骤6: Session.load 完成 (token=${Session.token.isNotEmpty} kdsPerm=${Session.hasKdsPerm})');
      await DisplayPrefs.load(); // 显示自定义设置（整体字体缩放等，v3.3.193）
      await ThemePrefs.load();   // 主体风格配色方案（v3.3.194）
      await WindowPrefs.load();  // 全屏偏好（v3.3.209）
      await CustomerDisplay.load(); // 副屏偏好（v3.3.209）
      final kds = await KdsPrefs.load(); // 专用厨显模式（v3.3.299b）
      await BootLog.write('步骤7: 偏好加载完成 kdsOnly=${kds.kdsOnly} enabled=${kds.enabled}');
      runApp(WenxunPosApp(
          loggedIn: Session.token.isNotEmpty && Session.wenxunId > 0,
          kdsCfg: kds));
      await BootLog.write('步骤8: runApp 已调用');
      await windowManager.show();
      await BootLog.write('步骤9: 窗口已显示');
      await windowManager.focus();
      if (WindowPrefs.fullscreen.value) {
        await windowManager.setFullScreen(true);
      }
      // 上次开着副屏就自动再开（收银机每天开机即用）；心跳由 startServer 自带（v3.3.303）
      if (Platform.isWindows && CustomerDisplay.enabled) {
        await BootLog.write('步骤10: 副屏启动前');
        await CustomerDisplay.startServer();
        await CustomerDisplay.openWindow();
        await BootLog.write('步骤11: 副屏已启动');
      }
      await BootLog.write('== 启动链路全部完成 ==');
    });
    return;
  }

  await Session.load();
  await DisplayPrefs.load();
  await ThemePrefs.load();
  await WindowPrefs.load();
  await CustomerDisplay.load();
  final kds = await KdsPrefs.load(); // 专用厨显模式（v3.3.299b）
  runApp(WenxunPosApp(
      loggedIn: Session.token.isNotEmpty && Session.wenxunId > 0,
      kdsCfg: kds));
}

/// 初始窗口尺寸：不超过当前屏幕可用区域（小屏收银机不能被切掉一截）
Future<Size> _initialWindowSize() async {
  const prefer = Size(1366, 860);
  try {
    final d = await screenRetriever.getPrimaryDisplay();
    final avail = d.visibleSize ?? d.size;
    var w = prefer.width;
    var h = prefer.height;
    if (w > avail.width - 20) w = avail.width - 20;
    if (h > avail.height - 20) h = avail.height - 20;
    if (w < 960) w = 960;
    if (h < 600) h = 600;
    return Size(w, h);
  } catch (_) {
    return prefer;
  }
}

/// 副屏窗口：默认铺在第二块屏幕（有的话），没有就居中一个窗口
Future<void> _runCustomerScreen(String pos) async {
  await windowManager.ensureInitialized();
  var size = const Size(1024, 768);
  Offset? at;
  if (pos == 'screen2') {
    try {
      final ds = await screenRetriever.getAllDisplays();
      if (ds.length > 1) {
        final d = ds[1];
        size = d.size;
        at = d.visiblePosition;
      }
    } catch (_) {}
  }
  final opts = WindowOptions(
    size: size,
    center: at == null,
    minimumSize: const Size(640, 480),
    title: '稳讯收银 · 客显屏',
    titleBarStyle: TitleBarStyle.hidden,
    skipTaskbar: true,
    backgroundColor: Colors.black,
  );
  await windowManager.waitUntilReadyToShow(opts, () async {
    // v3.3.303：客显实例也加载会话（SharedPreferences 跨实例共享），
    // 快照没带 vip_id 时兜底用 Session.wenxunId 拉会员激活码
    await Session.load();
    if (at != null) {
      await windowManager.setPosition(at);
      await windowManager.setSize(size);
    }
    runApp(CustomerScreenApp(windowMode: pos != 'screen2'));
    await windowManager.show();
    // v3.3.218：副屏默认真全屏（铺满整块副屏、盖住 Windows 任务栏），
    // 任意分辨率副屏都按显示器尺寸自适应；ESC 退出全屏由客显页处理
    if (pos == 'screen2') {
      try {
        await windowManager.setFullScreen(true);
      } catch (_) {}
    }
  });
}

class WenxunPosApp extends StatefulWidget {
  final bool loggedIn;
  final KdsPrefs? kdsCfg; // 专用厨显模式（v3.3.299b）：非空且 kdsOnly 时登录后直进厨显
  const WenxunPosApp({super.key, required this.loggedIn, this.kdsCfg});
  @override
  State<WenxunPosApp> createState() => _WenxunPosAppState();
}

class _WenxunPosAppState extends State<WenxunPosApp> {
  bool _painted = false; // 首帧渲染探针（v3.3.301b）：区分「没画出来」vs「画了但被别的窗口挡住」

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _painted = true;
      await BootLog.write('首帧已渲染');
    });
    Timer(const Duration(seconds: 8), () async {
      if (!_painted) {
        await BootLog.write('警告: 启动8秒仍无首帧——渲染层未出画面（GPU/合成器问题嫌疑）');
      }
    });
  }

  /// 桌面端按窗口宽度自适应整体缩放（v3.3.187）：
  /// 参考稳讯另一套收银系统的小屏适配——小屏收银机（1024/1280 宽）
  /// 自动缩小整体字号让内容显示更完整，大屏保持原样。
  static double adaptiveScale(BuildContext context) {
    if (!Platform.isWindows && !Platform.isMacOS) return 1.0;
    final w = MediaQuery.of(context).size.width;
    if (w >= 1600) return 1.0;
    if (w >= 1366) return 0.94;
    if (w >= 1200) return 0.88;
    if (w >= 1000) return 0.8;
    return 0.76; // 小屏 / 高 DPI 缩放下的窗口（v3.3.204 再收一档）
  }

  @override
  Widget build(BuildContext context) {
    // 商户自定义显示（设置 → 显示设置）+ 主体风格（设置 → 主题风格）：
    // 整体字体缩放、字体粗细、配色方案，改动后即时重建生效
    return ListenableBuilder(
      listenable: Listenable.merge([
        DisplayPrefs.fontScale,
        DisplayPrefs.fontWeight,
        ThemePrefs.skinId,
      ]),
      builder: (context, _) {
        final userScale = DisplayPrefs.fontScale.value;
        return MaterialApp(
          title: '稳讯收银',
          debugShowCheckedModeBanner: false,
          theme: PosTheme.light(weight: DisplayPrefs.weightOf, skin: ThemePrefs.active),
          themeAnimationDuration: const Duration(milliseconds: 220),
          builder: (context, child) {
            final scale = adaptiveScale(context) * userScale;
            // 加粗：boldText 会让 Text 在合并样式后强制加粗（连显式写死字重的文字也生效）；
            // 主题字重同时置 w700，保证输入框等非 Text 组件同步变粗
            final bold = DisplayPrefs.fontWeight.value == 'bold';
            var data = MediaQuery.of(context);
            if (scale != 1.0) {
              data = data.copyWith(textScaler: TextScaler.linear(scale));
            }
            if (bold) data = data.copyWith(boldText: true);
            final content = MediaQuery(data: data, child: child ?? const SizedBox.shrink());
            if (!needWindowBar) return content;
            // 自绘标题栏：全屏时自动隐藏（F11 或设置里可切回窗口模式）
            // 注意不要在这里放 autofocus 的 Focus：会抢走收银页搜索框的焦点
            return CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.f11): () =>
                    WindowPrefs.toggleFullScreen(),
              },
              child: ListenableBuilder(
                listenable: WindowPrefs.fullscreen,
                builder: (context, __) => Column(children: [
                  if (!WindowPrefs.fullscreen.value) const WindowBar(),
                  Expanded(child: content),
                ]),
              ),
            );
          },
          home: widget.loggedIn
              ? ((widget.kdsCfg?.kdsOnly == true && widget.kdsCfg?.enabled == true) ||
                      Session.hasKdsPerm // 员工账号有 KDS 权限也直进厨显（v3.3.299c）
                  ? KdsPage(kiosk: true, prefs: widget.kdsCfg)
                  : const ShellPage())
              : const LoginPage(),
        );
      },
    );
  }
}

/// v3.3.324 老收银机证书兜底：仅 shop.wx-zf.com 域名信任所有证书链
/// （覆盖根证书库过旧导致的握手失败），其他域名仍走系统严格校验
class _ApiTrustOverride extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) {
    final client = super.createHttpClient(context);
    client.badCertificateCallback = (cert, host, port) => host == 'shop.wx-zf.com';
    return client;
  }
}
