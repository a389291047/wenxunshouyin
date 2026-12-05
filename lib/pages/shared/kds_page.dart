import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:window_manager/window_manager.dart';

import '../../core/api.dart';
import '../../core/kds_model.dart';
import '../../core/kds_prefs.dart';
import '../../core/session.dart';
import '../../core/window_prefs.dart';
import '../../ui/widgets.dart';
import '../login_page.dart';

/// KDS 厨房显示屏（v3.3.299）
///
/// 深色全屏，轮询 /api/kds/orders：
/// - 收银端点「传后厨」→ 菜品自动出现在这里；退菜红色「已退」划线可见不可点（v3.3.299e）；结账后整桌下线
/// - 点菜品：待制作 → 制作中 → 已出品；长按：退回上一步
/// - 整单出品后继续显示 keepMin 再下线（默认 30 分钟，最高 12 小时；满 24 小时必下线，v3.3.300）
/// - 与收银端「划菜」同一份数据，两边互相同步
///
/// 安卓商米 KDS 是独立 App，苹果电脑装不了；本页让 Mac / Windows 桌面端直接当厨显屏。
///
/// [prefs] 外部传入配置（跳过读本地偏好）；[mock] 传入假数据时不走网络、不动窗口（测试用）。
/// [kiosk] 厨显专用进入（v3.3.299b/d）：登录直进本页（专机模式或账号有 KDS 权限）；
/// 「退出」= 退出登录回登录页；本机开了专机模式时额外可关掉专机模式。
/// 顶部「设置」弹窗（v3.3.300）：站点名/分类/出品停留/刷新间隔/提示音 + 操作日志。
// ---- 厨显配色（v3.3.301b）：深色 / 浅色两套，顶部按钮一键切换 ----
class _KdsPal {
  final Color bg, card, line, text, sub;
  final Color pending, cooking, done, remark, warn, danger;
  // 菜品行底色（深浅各配一套）+ 弹窗底色
  final Color rowDefault, rowCooking, rowDone, rowRefund, rowOut, dialogBg;
  const _KdsPal({
    required this.bg, required this.card, required this.line, required this.text, required this.sub,
    required this.pending, required this.cooking, required this.done, required this.remark,
    required this.warn, required this.danger,
    required this.rowDefault, required this.rowCooking, required this.rowDone,
    required this.rowRefund, required this.rowOut, required this.dialogBg,
  });

  static const dark = _KdsPal(
    bg: Color(0xFF0F1115), card: Color(0xFF1A1D24), line: Color(0xFF2A2F3A),
    text: Color(0xFFF2F4F8), sub: Color(0xFF8B93A7),
    pending: Color(0xFFFF6B35), cooking: Color(0xFF4098D7), done: Color(0xFF27AE60),
    remark: Color(0xFFF2C94C), warn: Color(0xFFF2994A), danger: Color(0xFFEB5757),
    rowDefault: Color(0xFF0F1115), rowCooking: Color(0xFF15202B), rowDone: Color(0xFF161A1F),
    rowRefund: Color(0xFF221313), rowOut: Color(0xFF241D12), dialogBg: Color(0xFF151A21),
  );

  static const light = _KdsPal(
    bg: Color(0xFFEEF1F5), card: Color(0xFFFFFFFF), line: Color(0xFFD8DDE5),
    text: Color(0xFF16191F), sub: Color(0xFF6B7280),
    pending: Color(0xFFE85D2A), cooking: Color(0xFF2E77B8), done: Color(0xFF1E9E54),
    remark: Color(0xFFC79A1F), warn: Color(0xFFD97B1F), danger: Color(0xFFD64545),
    rowDefault: Color(0xFFF6F8FA), rowCooking: Color(0xFFE7F0FA), rowDone: Color(0xFFF0F2F5),
    rowRefund: Color(0xFFFBEBEB), rowOut: Color(0xFFFDF3E4), dialogBg: Color(0xFFFFFFFF),
  );
}

/// 当前配色（文件级可变：顶部按钮切换后整页 / 弹窗重绘）
_KdsPal _pal = _KdsPal.dark;
Color get _bg => _pal.bg;
Color get _card => _pal.card;
Color get _line => _pal.line;
Color get _text => _pal.text;
Color get _sub => _pal.sub;
Color get _pending => _pal.pending;
Color get _cooking => _pal.cooking;
Color get _done => _pal.done;
Color get _remark => _pal.remark;
Color get _warn => _pal.warn;
Color get _danger => _pal.danger;

class KdsPage extends StatefulWidget {
  final KdsPrefs? prefs;
  final List<KdsOrder>? mock;
  final bool kiosk;

  const KdsPage({super.key, this.prefs, this.mock, this.kiosk = false});

  @override
  State<KdsPage> createState() => _KdsPageState();
}

class _KdsPageState extends State<KdsPage> {

  // 不能用 late：登录页直进厨显时不传 prefs，cfg 要等异步 load，
  // 第一帧 build 就会读 cfg.name → LateError。先用默认值顶住首帧。
  KdsPrefs cfg = KdsPrefs();
  bool loading = true;
  bool online = true; // 最近一次轮询是否成功
  String? lastError;

  List<KdsOrder> orders = [];
  int filter = 0;

  // 服务端时间轴：每次轮询记基准，之后按本机流逝推算（抵消厨显机时钟偏差）
  DateTime _serverBase = DateTime.now();
  DateTime _baseLocal = DateTime.now();
  DateTime get now => _serverBase.add(DateTime.now().difference(_baseLocal));

  Timer? _pollTimer;
  Timer? _tick;
  bool _inFlight = false;
  bool _firstLoaded = false;
  Set<String> _seen = {}; // 上一轮的桌台 id，用于识别"新到的桌台"
  final Map<String, DateTime> _arrived = {}; // 桌台 → 到达时间（新单边框闪烁 20 秒）
  final Set<int> _busy = {}; // 正在同步的明细 id，防连点

  // 催菜（v3.3.299g）：收银端催菜 → 厨显大字滚动（从下到上）+ 菜行「催N」徽标
  final Map<int, int> _cuiSeen = {}; // 明细 id → 上次见过的 cui_ts（用于识别新催菜）
  final List<String> _cuiQueue = []; // 待滚动的催菜文案（滚完移除）

  bool _enteredFs = false; // 进页面时临时开的全屏，退出要还原

  bool get _isMock => widget.mock != null;

  /// 站点名称（v3.3.301）：小程序员工管理里设置的 kds_name 动态显示（厨显端不可改）；
  /// 店长等无 KDS 配置的账号回落本机配置，最后兜底「后厨」
  String get _stationName {
    final n = Session.kdsName.trim();
    if (n.isNotEmpty) return n;
    final c = cfg.name.trim();
    return c.isEmpty ? '后厨' : c;
  }

  /// 本屏分类来源（v3.3.299c）：员工账号的 KDS 权限分类优先于本机配置
  List<int> get _activeCats =>
      Session.hasKdsPerm ? (Session.kdsCats ?? <int>[]) : cfg.cats;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    cfg = widget.prefs ?? await KdsPrefs.load();
    // 主题（v3.3.301b）：按本机配置应用深色 / 浅色
    _pal = cfg.dark ? _KdsPal.dark : _KdsPal.light;
    if (!mounted) return;
    setState(() {}); // 首帧用的是默认配置，真实配置加载完立刻刷新
    if (_isMock) {
      setState(() {
        orders = KdsLogic.sort(widget.mock!);
        _seen = orders.map((o) => o.kaitaiId).toSet();
        loading = false;
      });
    } else {
      // 厨显全屏（不动 WindowPrefs 的常驻全屏偏好，退出时还原）
      if (!WindowPrefs.fullscreen.value) {
        try {
          await windowManager.setFullScreen(true);
          _enteredFs = true;
        } catch (_) {
          // 窗口未就绪等情况忽略，不影响厨显
        }
      }
      if (!mounted) return;
      await _poll();
      if (!mounted) return;
      _pollTimer = Timer.periodic(Duration(seconds: cfg.pollSec), (_) => _poll());
    }
    // 每秒刷新：时钟、等待时长、整单出品超时下线、新单闪烁
    _tick = Timer.periodic(Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    _tick?.cancel();
    if (_enteredFs) {
      // 退出厨显还原窗口模式（页面销毁后不能再 await）
      windowManager.setFullScreen(false).catchError((_) {});
    }
    super.dispose();
  }

  // ==================== 数据 ====================

  Future<void> _poll() async {
    if (_inFlight || !mounted) return;
    _inFlight = true;
    try {
      final r = await Api.kdsOrders(
        wenxunId: Session.wenxunId,
        cats: _activeCats,
        keepMin: cfg.keepMin,
      );
      if (!mounted) return;
      if ('${r['code'] ?? ''}' != '200') {
        setState(() {
          online = false;
          lastError = '${r['msg'] ?? '服务器异常'}';
        });
        return;
      }
      final snap = KdsLogic.parse(r, localNow: DateTime.now());
      final fresh = snap.orders;
      // 第一次加载不算"新到"，避免开屏一串提示音
      final arrived = _firstLoaded ? KdsLogic.arrived(_seen, fresh) : <KdsOrder>[];
      // 催菜识别（v3.3.299g）：cui_ts 变大 = 新催菜 → 大字滚动
      final cuiEvents = KdsLogic.newCuiEvents(fresh, _cuiSeen);
      for (final o in fresh) {
        for (final i in o.items) {
          if (i.cuiTs > 0) _cuiSeen[i.id] = i.cuiTs;
        }
      }
      for (final e in cuiEvents) {
        _cuiQueue.add('催菜 · ${e.$2} ${e.$1.title} ×${e.$1.qtyText} · 第${e.$3}次催');
      }
      setState(() {
        orders = KdsLogic.sort(fresh);
        _serverBase = snap.serverNow;
        _baseLocal = DateTime.now();
        online = true;
        lastError = null;
        loading = false;
        for (final a in arrived) {
          _arrived[a.kaitaiId] = DateTime.now();
        }
        _seen = fresh.map((o) => o.kaitaiId).toSet();
      });
      _firstLoaded = true;
      if ((arrived.isNotEmpty || cuiEvents.isNotEmpty) && cfg.sound) {
        // 不依赖任何插件：系统提示音，Mac / Windows 都有
        SystemSound.play(SystemSoundType.alert).catchError((_) {});
      }
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        online = false;
        lastError = e.message;
        loading = false;
      });
    } finally {
      _inFlight = false;
    }
  }

  /// 推进/回退一组菜品状态：本地先改，失败还原
  Future<void> _apply(List<KdsItem> items, int st) async {
    if (items.isEmpty) return;
    final usable = items.where((i) => !_busy.contains(i.id)).toList();
    if (usable.isEmpty) return;
    final backup = [for (final i in usable) (i, i.status, i.doneTs)];
    setState(() {
      for (final i in usable) {
        _busy.add(i.id);
        i.status = st;
        i.doneTs = st == KdsSt.done ? now.millisecondsSinceEpoch ~/ 1000 : 0;
      }
    });
    if (_isMock) {
      // 测试模式：只走本地，不发请求
      _busy.clear();
      if (mounted) setState(() {});
      return;
    }
    try {
      await Api.kdsUpdate(
        wenxunId: Session.wenxunId,
        itemIds: usable.map((i) => i.id).toList(),
        status: st,
      );
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() {
        for (final (i, s, ts) in backup) {
          i.status = s;
          i.doneTs = ts;
        }
      });
      toast(context, '同步失败：${e.message}', error: true);
    } finally {
      _busy.clear();
      if (mounted) setState(() {});
    }
  }

  void _onItemTap(KdsItem it) {
    if (it.isRefund || it.isOut) return; // 已退/缺货不可推进
    _apply([it], KdsLogic.nextStatus(it.status));
  }

  /// 后厨标记缺货（v3.3.299f）：已出品的不允许标；确认后 status=3
  Future<void> _markOut(KdsItem it) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('标记缺货 · ${it.title}'),
        content: Text('标记后收银端会实时收到提示，请收银员去退菜或换菜。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text('取消')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              style: FilledButton.styleFrom(backgroundColor: _warn),
              child: Text('确认缺货')),
        ],
      ),
    );
    if (ok == true) _apply([it], KdsSt.out);
  }

  /// 缺货恢复：status=0 回待制作（后端同时清缺货标记）
  Future<void> _restoreOut(KdsItem it) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('恢复制作 · ${it.title}'),
        content: Text('取消缺货标记，该菜回到「待制作」。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text('确认恢复')),
        ],
      ),
    );
    if (ok == true) _apply([it], KdsSt.pending);
  }

  /// 厨显退出（v3.3.299d）：清登录态回登录页；本机开了专用厨显模式时
  /// 额外提供「退出专机模式」（关掉 kdsOnly，下次登录进收银台）
  Future<void> _exitKiosk() async {
    final cfg = await KdsPrefs.load();
    if (!mounted) return;
    final act = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text('退出厨显'),
        content: Text(cfg.kdsOnly ? '这台机器是专用厨显，退出后需要重新登录。' : '退出后需要重新登录。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(context, 'relogin'),
              child: Text('退出登录')),
          if (cfg.kdsOnly)
            TextButton(
                onPressed: () => Navigator.pop(context, 'exit'),
                child: Text('退出专机模式', style: TextStyle(color: Colors.red))),
        ],
      ),
    );
    if (!mounted || act == null) return;
    if (act == 'exit') {
      final c = await KdsPrefs.load();
      c.kdsOnly = false;
      await c.save();
    }
    await Session.clear(); // 只清登录键，本机 kds_cfg（分类/站点名）保留
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => LoginPage()));
  }

  /// 顶部设置弹窗（v3.3.300）：分类/出品停留/刷新间隔/提示音；
  /// 站点名称自 v3.3.301 起只读（小程序员工管理里设置，厨显动态跟随）
  Future<void> _openSettings() async {
    final changed = await showDialog<bool>(
      context: context,
      builder: (_) => _KdsSettingsDialog(cfg: cfg),
    );
    if (changed == true && mounted) {
      final c = await KdsPrefs.load();
      setState(() => cfg = c);
      // 刷新间隔变了要重启轮询定时器
      if (!_isMock) {
        _pollTimer?.cancel();
        _pollTimer = Timer.periodic(Duration(seconds: cfg.pollSec), (_) => _poll());
      }
    }
  }

  /// 操作日志弹窗（v3.3.301 从设置弹窗上移到顶栏）
  Future<void> _openLogs() async {
    showDialog(
      context: context,
      builder: (_) => _KdsLogsDialog(),
    );
  }

  /// 顶部浅色 / 深色一键切换（v3.3.301b）：立即整页重绘并落盘本机
  Future<void> _toggleTheme() async {
    setState(() {
      cfg.dark = !cfg.dark;
      _pal = cfg.dark ? _KdsPal.dark : _KdsPal.light;
    });
    if (!_isMock) await cfg.save();
  }

  void _onItemLong(KdsItem it) {
    if (it.isRefund) return;
    _apply([it], KdsLogic.prevStatus(it.status));
  }

  void _doneAll(KdsOrder o) => _apply(
      o.liveItems.where((i) => i.status != KdsSt.done).toList(), KdsSt.done);

  void _undoAll(KdsOrder o) => _apply(o.liveItems, KdsSt.pending);

  // ==================== 界面 ====================

  Color _stColor(int s) {
    switch (s) {
      case KdsSt.cooking:
        return _cooking;
      case KdsSt.done:
        return _done;
      default:
        return _pending;
    }
  }

  Color _waitColor(int level) {
    switch (level) {
      case 2:
        return _danger;
      case 1:
        return _warn;
      default:
        return _done;
    }
  }

  String _two(int n) => n.toString().padLeft(2, '0');

  /// 菜品等候分钟数（v3.3.301c）：按本菜的下单时间算
  int? _itemWaitMin(String createTime) {
    if (createTime.length < 16) return null;
    final t = DateTime.tryParse(createTime.substring(0, 16));
    if (t == null) return null;
    return now.difference(t).inMinutes.clamp(0, 9999);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Stack(
          children: [
            Column(
              children: [
                _header(),
                // 断网提示条：替代原头部「已连接」徽标，断网才出现
                if (!online && !loading)
                  Container(
                    width: double.infinity,
                    color: _danger.withValues(alpha: 0.16),
                    padding: EdgeInsets.symmetric(vertical: 4),
                    child: Text('连接中断，自动重试中…${lastError == null ? '' : '　$lastError'}',
                        textAlign: TextAlign.center,
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _danger)),
                  ),
                _filterBar(),
                Expanded(child: _body()),
              ],
            ),
            // 催菜大字滚动（v3.3.299g）：从屏幕底部滚到顶部，多条排队，不挡点按操作
            for (var i = 0; i < _cuiQueue.length; i++)
              _CuiMarquee(text: _cuiQueue[i], onDone: () {
                if (!mounted) return;
                setState(() => _cuiQueue.removeAt(0));
              }),
          ],
        ),
      ),
    );
  }

  /// 头部（v3.3.301b）：Stack 布局——标题组绝对居中，按钮组绝对贴右上边缘，
  /// 不再依赖 Row 弹性分配（彻底保证按钮贴右）
  Widget _header() {
    final t = DateTime.now();
    final clock = '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
    return Padding(
      padding: EdgeInsets.fromLTRB(14, 10, 14, 4),
      child: SizedBox(
        height: 42,
        child: Stack(
          children: [
            // 中间：KDS + 站点名称 + 时间（同字号，超长自动缩小）
            Positioned.fill(
              child: Center(
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('KDS $_stationName',
                          style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: _text)),
                      SizedBox(width: 22),
                      Text(clock, style: TextStyle(fontSize: 26, fontWeight: FontWeight.w800, color: _text)),
                    ],
                  ),
                ),
              ),
            ),
            // 右侧：图标按钮组（v3.3.301c 全部改图标），贴右边缘
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              child: Row(children: [
                _toolBtn(cfg.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined, _toggleTheme),
                SizedBox(width: 8),
                _toolBtn(Icons.receipt_long_outlined, _openLogs),
                SizedBox(width: 8),
                _toolBtn(Icons.settings_outlined, _openSettings),
                SizedBox(width: 8),
                _toolBtn(Icons.refresh, _poll),
                SizedBox(width: 8),
                _toolBtn(Icons.logout_rounded, widget.kiosk ? _exitKiosk : () => Navigator.of(context).maybePop()),
              ]),
            ),
          ],
        ),
      ),
    );
  }

  Widget _toolBtn(IconData icon, VoidCallback onTap) {
    return Material(
      color: _card,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: 11, vertical: 9),
          child: Icon(icon, size: 20, color: _text),
        ),
      ),
    );
  }

  Widget _filterBar() {
    final st = KdsLogic.stats(orders);
    final counts = [orders.length, st['pending'] ?? 0, st['cooking'] ?? 0, st['done'] ?? 0];
    final chips = <Widget>[];
    for (var i = 0; i < KdsLogic.filterNames.length; i++) {
      if (i > 0) chips.add(SizedBox(width: 8));
      chips.add(_filterChip(i, KdsLogic.filterNames[i], counts[i]));
    }
    return Padding(
      padding: EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Row(children: [...chips]),
    );
  }

  Widget _filterChip(int idx, String label, int count) {
    final on = filter == idx;
    return InkWell(
      onTap: () => setState(() => filter = idx),
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 13, vertical: 7),
        decoration: BoxDecoration(
          color: on ? _pending : _card,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: on ? _pending : _line),
        ),
        child: Text(
          '$label $count',
          style: TextStyle(
              fontSize: 13.5, fontWeight: on ? FontWeight.w800 : FontWeight.w500, color: on ? Colors.white : _text),
        ),
      ),
    );
  }

  /// 新到的桌台：边框橙色闪烁 20 秒提醒后厨
  bool _glowing(String kid) {
    final t = _arrived[kid];
    if (t == null) return false;
    final d = DateTime.now().difference(t);
    if (d.inSeconds >= 20) {
      _arrived.remove(kid);
      return false;
    }
    return DateTime.now().second % 2 == 0;
  }

  Widget _body() {
    if (loading) {
      return Center(child: CircularProgressIndicator(color: _pending));
    }
    final visible = orders
        .where((o) => KdsLogic.visible(o, filter: filter, serverNow: now, keepMin: cfg.keepMin))
        .toList();
    if (visible.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.soup_kitchen_outlined, size: 72, color: _sub),
            SizedBox(height: 14),
            Text(filter == 0 ? '厨房暂无待办' : '${KdsLogic.filterNames[filter]}：暂无菜品',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: _text)),
          ],
        ),
      );
    }
    final padH = 16.0; // 与下方滚动区左右 padding 之和一致
    return LayoutBuilder(
      builder: (context, c) {
        final avail = c.maxWidth - padH;
        // 列数（v3.3.301c）：设了固定比例 → 卡片宽 = 屏宽/比例，一桌也不铺满全屏；
        // 自适应(0) → 按宽度切列且列数不超过桌数
        var cols = KdsLogic.columnsFor(avail);
        if (cfg.cardFrac >= 2) {
          cols = cfg.cardFrac;
        } else if (cols > visible.length) {
          cols = visible.length;
        }
        final w = avail / cols;
        final lanes = KdsLogic.distribute(visible, cols);
        return SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(8, 2, 8, 12),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final lane in lanes)
                SizedBox(
                  width: w,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [for (final o in lane) _orderCard(o)],
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  /// 一桌一张卡：桌名 / 等待时长 / 菜品行 / 整单出品
  Widget _orderCard(KdsOrder o) {
    final done = o.allDone;
    final wait = KdsLogic.waitMinutes(o, now);
    final lvl = KdsLogic.waitLevel(wait);
    final glow = _glowing(o.kaitaiId);
    final noLive = o.liveItems.isEmpty; // 全退/全缺货：无待制作菜品
    // 本桌最早下单时间（v3.3.301c：加菜判定基准，晚于它 = 加菜）
    final firstTime = o.items.isEmpty
        ? ''
        : o.items.map((e) => e.createTime).reduce((a, b) => a.compareTo(b) < 0 ? a : b);
    final waitText = noLive
        ? '已全部退菜/缺货'
        : done
            ? '已出品 ${KdsLogic.doneMinutes(o, now)} 分钟'
            : (wait < 1 ? '刚下单' : '已等 $wait 分钟');
    final waitColor = noLive ? _warn : (done ? _done : _waitColor(lvl));
    return AnimatedContainer(
      duration: Duration(milliseconds: 300),
      margin: EdgeInsets.all(6),
      padding: EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: glow ? _pending : (done ? _done.withValues(alpha: 0.5) : _line),
          width: glow ? 2.5 : 1.2,
        ),
      ),
      child: Opacity(
        opacity: done ? 0.55 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 头部：桌名 + 人数
            Row(
              children: [
                Expanded(
                  child: Text(o.tableTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: o.tableTitle.length > 6 ? 20 : 26,
                          fontWeight: FontWeight.w800,
                          color: _text)),
                ),
                if (o.peopleNum > 0) ...[
                  SizedBox(width: 6),
                  Text('${o.peopleNum}人', style: TextStyle(fontSize: 13, color: _sub)),
                ],
              ],
            ),
            SizedBox(height: 2),
            // 等待时长（v3.3.301b：去掉「下单 xx:xx」小字，徽标右对齐）
            Row(
              children: [
                Spacer(),
                Container(
                  padding: EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: waitColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(waitText,
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: waitColor)),
                ),
              ],
            ),
            SizedBox(height: 8),
            for (final it in o.items) _itemRow(it, firstTime),
            SizedBox(height: 8),
            // 底部操作：未出完→整单出品；已出完→可撤销（防误点）；无待制作（全退/全缺货）→无操作
            if (o.liveItems.isEmpty)
              Padding(
                padding: EdgeInsets.only(top: 2),
                child: Text('本桌已无需要制作的菜品，稍后自动下线',
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: _warn)),
              )
            else if (!done)
              SizedBox(
                width: double.infinity,
                height: 44,
                child: FilledButton.icon(
                  onPressed: () => _doneAll(o),
                  style: FilledButton.styleFrom(backgroundColor: _done, foregroundColor: Colors.white),
                  icon: Icon(Icons.check_circle_outline, size: 18),
                  label: Text('整单出品', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                ),
              )
            else
              SizedBox(
                width: double.infinity,
                height: 40,
                child: OutlinedButton.icon(
                  onPressed: () => _undoAll(o),
                  style: OutlinedButton.styleFrom(foregroundColor: _sub, side: BorderSide(color: _line)),
                  icon: Icon(Icons.undo, size: 17),
                  label: Text('撤销出品', style: TextStyle(fontSize: 13.5)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 菜品行：左侧色条=状态，做法黄色高亮，点=推进一步，长按=退回
  /// 退菜（v3.3.299e）：全退=红色划线+「已退」不可点；部分退=数量旁红色「退N」徽标
  /// 缺货（v3.3.299f）：橙色「缺货」不可点，行尾「缺菜」按钮标记 / 「恢复」撤销；收银端实时收到提示
  /// 等候时间（v3.3.301c）：行尾显示本菜已等分钟数；加菜（晚于本桌最早一菜）用黄色「加 N分」区分
  Widget _itemRow(KdsItem it, String firstTime) {
    final refunded = it.isRefund;
    final out = !refunded && it.isOut;
    final c = refunded ? _danger : (out ? _warn : _stColor(it.status));
    final isDone = !refunded && !out && it.status == KdsSt.done;
    final syncing = _busy.contains(it.id);
    final lock = syncing || refunded || out; // 整行不可点推进
    // 缺菜操作：未出品未退的行可标缺货；缺货行可恢复；已出品/已退不显示
    final canOut = !refunded && !out && !isDone && !syncing;
    // 每菜等候 + 加菜判定（v3.3.301c）
    final isAdd = firstTime.isNotEmpty && it.createTime.compareTo(firstTime) > 0;
    final w = _itemWaitMin(it.createTime);
    return Padding(
      padding: EdgeInsets.only(bottom: 6),
      child: Material(
        color: refunded
            ? _pal.rowRefund
            : (out
                ? _pal.rowOut
                : (isDone
                    ? _pal.rowDone
                    : (it.status == KdsSt.cooking ? _pal.rowCooking : _bg))),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: lock ? null : () => _onItemTap(it),
          onLongPress: lock ? null : () => _onItemLong(it),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                  color: refunded
                      ? _danger.withValues(alpha: 0.55)
                      : (out
                          ? _warn.withValues(alpha: 0.55)
                          : (isDone ? _line : c.withValues(alpha: 0.45)))),
            ),
            child: Row(
              children: [
                Container(
                  width: 5,
                  height: 40,
                  decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)),
                ),
                SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.baseline,
                        textBaseline: TextBaseline.alphabetic,
                        children: [
                          Expanded(
                            child: Text(it.title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w700,
                                    color: refunded
                                        ? _danger
                                        : (out ? _warn : (isDone ? _sub : _text)),
                                    decoration: (isDone || refunded)
                                        ? TextDecoration.lineThrough
                                        : null)),
                          ),
                          SizedBox(width: 8),
                          Text('×${it.qtyText}',
                              style: TextStyle(
                                  fontSize: 20,
                                  fontWeight: FontWeight.w800,
                                  color: refunded
                                      ? _danger
                                      : (out ? _warn : (isDone ? _sub : c)))),
                        ],
                      ),
                      if (refunded ||
                          out ||
                          it.refundNum > 0 ||
                          it.cuiNum > 0 ||
                          it.remark.isNotEmpty ||
                          it.isGive) ...[
                        SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (it.isGive && !refunded && !out) _tag('赠', _done),
                            if (isAdd && !refunded && !out) _tag('加菜', _remark),
                            if (refunded) _tag('已退', _danger),
                            if (out) _tag('缺货 · 已通知前台', _warn),
                            if (!refunded && !out && it.refundNum > 0) _tag('退${it.refundNum}', _danger),
                            if (!refunded && it.cuiNum > 0) _tag('催${it.cuiNum}', _danger),
                            if (it.remark.isNotEmpty) _tag(it.remark, _remark),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                SizedBox(width: 8),
                // 行尾：状态文字 + 缺菜/恢复操作
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    // 每菜等候分钟数（v3.3.301c）：加菜用黄色区分
                    if (!refunded && w != null)
                      Text(isAdd ? '加 $w分' : '$w分',
                          style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w800,
                              color: isAdd ? _remark : _waitColor(KdsLogic.waitLevel(w)))),
                    Text(refunded
                        ? '已退'
                        : KdsLogic.statusText(out ? KdsSt.out : it.status),
                        style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            color: refunded ? _danger : (isDone ? _sub : c))),
                    if (canOut || out) ...[
                      SizedBox(height: 4),
                      InkWell(
                        onTap: syncing ? null : () => out ? _restoreOut(it) : _markOut(it),
                        borderRadius: BorderRadius.circular(6),
                        child: Container(
                          padding: EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: (out ? _done : _warn).withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(color: (out ? _done : _warn).withValues(alpha: 0.6)),
                          ),
                          child: Text(out ? '恢复' : '缺菜',
                              style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: out ? _done : _warn)),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tag(String text, Color c) {
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(5)),
      child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c)),
    );
  }
}

/// 厨显设置弹窗（v3.3.300）：站点名 / 分类 / 整单出品停留 / 刷新间隔 / 提示音 + 操作日志入口。
/// 深色主题，改完点「保存」落盘（KdsPrefs 按本机保存）；返回 true 表示配置有变，厨显页据此重启轮询。
class _KdsSettingsDialog extends StatefulWidget {
  final KdsPrefs cfg;
  const _KdsSettingsDialog({required this.cfg});
  @override
  State<_KdsSettingsDialog> createState() => _KdsSettingsDialogState();
}

class _KdsSettingsDialogState extends State<_KdsSettingsDialog> {
  late KdsPrefs cfg = KdsPrefs(
    enabled: widget.cfg.enabled,
    name: widget.cfg.name,
    cats: List<int>.from(widget.cfg.cats),
    keepMin: widget.cfg.keepMin,
    pollSec: widget.cfg.pollSec,
    sound: widget.cfg.sound,
    kdsOnly: widget.cfg.kdsOnly,
    dark: widget.cfg.dark,
    cardFrac: widget.cfg.cardFrac,
  );
  bool catsLoading = false;
  List<Map<String, dynamic>> cats = [];

  /// 站点名称（v3.3.301）：只读动态显示，与厨显头部同一来源
  String get _stationName {
    final n = Session.kdsName.trim();
    if (n.isNotEmpty) return n;
    final c = widget.cfg.name.trim();
    return c.isEmpty ? '后厨' : c;
  }

  static const _keepOptions = [10, 30, 60, 120, 720]; // 分钟；720 = 12 小时
  static const _pollOptions = [3, 5, 10];

  @override
  void initState() {
    super.initState();
    _loadCats();
  }

  Future<void> _loadCats() async {
    setState(() => catsLoading = true);
    try {
      final l = await Api.goodsCats(Session.wenxunId);
      if (!mounted) return;
      setState(() {
        catsLoading = false;
        cats = l
            .whereType<Map>()
            .map((m) => <String, dynamic>{
                  'id': int.tryParse('${m['id'] ?? 0}') ?? 0,
                  'title': '${m['title'] ?? m['name'] ?? ''}',
                })
            .where((m) => m['id'] != 0 && '${m['title']}'.isNotEmpty)
            .toList();
      });
    } catch (_) {
      if (mounted) setState(() => catsLoading = false);
    }
  }

  Future<void> _save() async {
    await cfg.save();
    if (mounted) Navigator.pop(context, true);
  }

  void _toggleCat(int id, bool on) {
    final next = List<int>.from(cfg.cats);
    if (on) {
      if (!next.contains(id)) next.add(id);
    } else {
      next.remove(id);
    }
    setState(() => cfg.cats = next);
  }

  Widget _label(String text) => Padding(
        padding: EdgeInsets.only(top: 16, bottom: 8),
        child: Text(text, style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: _text)),
      );

  Widget _chip(String text, bool active, VoidCallback onTap, {Color? danger}) {
    final c = danger ?? _pending;
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 14, vertical: 9),
        margin: EdgeInsets.only(right: 8, bottom: 8),
        decoration: BoxDecoration(
          color: active ? c.withValues(alpha: 0.18) : _card,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(color: active ? c : _line, width: active ? 1.6 : 1),
        ),
        child: Text(text,
            style: TextStyle(
                fontSize: 14,
                fontWeight: active ? FontWeight.w800 : FontWeight.w600,
                color: active ? c : _text)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: _pal.dialogBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 560, maxHeight: 640),
        child: Padding(
          padding: EdgeInsets.all(22),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            // 标题（v3.3.301b）：居中显示「站点名称 · 设置」，站点名动态跟随小程序
            Stack(children: [
              SizedBox(
                height: 26,
                child: Center(
                  child: Text('$_stationName · 设置',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: _text)),
                ),
              ),
              Positioned(
                right: 0,
                top: 0,
                child: InkWell(
                  onTap: () => Navigator.pop(context),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close, size: 20, color: _sub)),
                ),
              ),
            ]),
            Expanded(
              child: SingleChildScrollView(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  _label('本屏显示的分类（不选 = 全部）'),
                  if (catsLoading)
                    Padding(
                      padding: EdgeInsets.all(10),
                      child: SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: _sub)),
                    )
                  else
                    Wrap(children: [
                      _chip('全部', cfg.cats.isEmpty, () => setState(() => cfg.cats = [])),
                      for (final c in cats)
                        _chip('${c['title']}', cfg.cats.contains(c['id'] as int),
                            () => _toggleCat(c['id'] as int, !cfg.cats.contains(c['id'] as int))),
                    ]),
                  _label('整单出品后继续显示（24 小时后必下线）'),
                  Wrap(children: [
                    for (final m in _keepOptions)
                      _chip(m >= 60 && m % 60 == 0 ? '${m ~/ 60} 小时' : '$m 分钟', cfg.keepMin == m,
                          () => setState(() => cfg.keepMin = m)),
                  ]),
                  _label('刷新间隔'),
                  Wrap(children: [
                    for (final sec in _pollOptions)
                      _chip('$sec 秒', cfg.pollSec == sec, () => setState(() => cfg.pollSec = sec)),
                  ]),
                  _label('卡片宽度（一桌时也不铺满全屏）'),
                  Wrap(children: [
                    for (final (f, label) in const [(0, '自适应'), (2, '1/2 屏宽'), (3, '1/3 屏宽'), (4, '1/4 屏宽')])
                      _chip(label, cfg.cardFrac == f, () => setState(() => cfg.cardFrac = f)),
                  ]),
                  SizedBox(height: 16),
                  Row(children: [
                    Expanded(
                      child: Text('新桌台提示音', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: _text)),
                    ),
                    Switch(value: cfg.sound, activeColor: _pending, onChanged: (v) => setState(() => cfg.sound = v)),
                  ]),
                ]),
              ),
            ),
            SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton(
                onPressed: _save,
                style: FilledButton.styleFrom(backgroundColor: _pending, foregroundColor: Colors.white),
                child: Text('保存', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800)),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// 厨显操作日志弹窗（v3.3.300）：后端 wx_kds_log 表，出品/退回/缺货/恢复/催菜留痕
/// v3.3.301b：只显示最近 24 小时（服务端过滤）+ 每页 10 条分页，高度按屏幕自适应
class _KdsLogsDialog extends StatefulWidget {
  const _KdsLogsDialog();
  @override
  State<_KdsLogsDialog> createState() => _KdsLogsDialogState();
}

class _KdsLogsDialogState extends State<_KdsLogsDialog> {
  static const pageSize = 10; // 每页 10 条（v3.3.301b）
  List<Map<String, dynamic>> logs = [];
  bool loading = true;
  String? error;
  int page = 0; // 当前页（0 起）

  Map<String, (String, Color)> get _actionText => {
    'cook': ('开始制作', _cooking),
    'done': ('出品', _done),
    'undo': ('退回', _warn),
    'out': ('标记缺货', _danger),
    'out_restore': ('恢复制作', _done),
    'cui': ('被催菜', _danger),
  };

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() { loading = true; error = null; page = 0; });
    try {
      final r = await Api.kdsLogs(wenxunId: Session.wenxunId, limit: 500);
      if (!mounted) return;
      final d = r['data'];
      setState(() {
        loading = false;
        logs = d is Map && d['list'] is List
            ? (d['list'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
            : [];
      });
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() { loading = false; error = e.message; });
    } catch (_) {
      if (!mounted) return;
      setState(() { loading = false; error = '读取失败'; });
    }
  }

  @override
  Widget build(BuildContext context) {
    final screenH = MediaQuery.of(context).size.height;
    // 高度自适应（v3.3.301b）：标题/翻页/边距约占 170，其余给 10 行，
    // 行高限制在 34~50——大屏刚好显示 10 条，小屏整体收缩
    final rowH = ((screenH - 170) / pageSize).clamp(34.0, 50.0);
    final pages = (logs.length + pageSize - 1) ~/ pageSize;
    // 空日志时 pages=0，clamp(0, -1) 会抛 ArgumentError（v3.3.301c 修复）
    final cur = pages == 0 ? 0 : page.clamp(0, pages - 1);
    final pageItems = logs.skip(cur * pageSize).take(pageSize).toList();

    return Dialog(
      backgroundColor: _pal.dialogBg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 620),
        child: Padding(
          padding: EdgeInsets.all(22),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            // 标题居中（v3.3.301b），刷新/关闭靠右
            Stack(children: [
              SizedBox(
                height: 26,
                child: Center(
                  child: Text('操作日志 · 最近 24 小时',
                      maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: _text)),
                ),
              ),
              Positioned(
                right: 0,
                top: 0,
                child: InkWell(
                  onTap: () => Navigator.pop(context),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close, size: 20, color: _sub)),
                ),
              ),
              Positioned(
                right: 28,
                top: 0,
                child: InkWell(
                  onTap: _load,
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(padding: EdgeInsets.all(4), child: Icon(Icons.refresh, size: 20, color: _sub)),
                ),
              ),
            ]),
            SizedBox(height: 12),
            // 正文：固定 10 行高（行高随屏幕自适应），空位补空白保持每页同高
            SizedBox(
              height: rowH * pageSize,
              child: loading
                  ? Center(child: CircularProgressIndicator(color: _pending))
                  : error != null
                      ? Center(child: Text(error!, style: TextStyle(fontSize: 14, color: _danger)))
                      : logs.isEmpty
                          ? Center(child: Text('暂无操作记录', style: TextStyle(fontSize: 15, color: _sub)))
                          : Column(
                              children: [
                                for (final g in pageItems)
                                  SizedBox(height: rowH, child: _logRow(g)),
                                for (var i = pageItems.length; i < pageSize; i++)
                                  SizedBox(height: rowH),
                              ],
                            ),
            ),
            if (pages > 1) ...[
              SizedBox(height: 10),
              SizedBox(
                height: 36,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    _pageBtn(Icons.chevron_left, cur > 0, () => setState(() => page = cur - 1)),
                    SizedBox(width: 14),
                    Text('${cur + 1} / $pages 页',
                        style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w800, color: _text)),
                    SizedBox(width: 14),
                    _pageBtn(Icons.chevron_right, cur < pages - 1, () => setState(() => page = cur + 1)),
                  ],
                ),
              ),
            ],
          ]),
        ),
      ),
    );
  }

  Widget _pageBtn(IconData icon, bool enabled, VoidCallback onTap) {
    return InkWell(
      onTap: enabled ? onTap : null,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        width: 34,
        height: 34,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: enabled ? _card : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: enabled ? _line : Colors.transparent),
        ),
        child: Icon(icon, size: 20, color: enabled ? _text : _sub),
      ),
    );
  }

  Widget _logRow(Map<String, dynamic> g) {
    final (label, c) = _actionText['${g['action']}'] ?? ('${g['action']}', _sub);
    return Row(children: [
      Text('${g['create_time']}',
          style: TextStyle(fontSize: 12.5, color: _sub)),
      SizedBox(width: 10),
      Container(
        padding: EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
            color: c.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(5)),
        child: Text(label,
            style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: c)),
      ),
      SizedBox(width: 10),
      Expanded(
        child: Text('${g['table_title']} ${g['goods_title']} ×${g['qty']}',
            maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: _text)),
      ),
      Text('${g['operator_name']}'.isEmpty ? '' : '操作：${g['operator_name']}',
          style: TextStyle(fontSize: 12, color: _sub)),
    ]);
  }
}

/// 催菜大字滚动条（v3.3.299g）：从屏幕底部外滚到顶部外，约 7 秒，滚完回调移除。
/// 半透明红底白字大号加粗，居中显示，IgnorePointer 不挡厨显点按。
class _CuiMarquee extends StatefulWidget {
  final String text;
  final VoidCallback onDone;
  const _CuiMarquee({required this.text, required this.onDone});
  @override
  State<_CuiMarquee> createState() => _CuiMarqueeState();
}

class _CuiMarqueeState extends State<_CuiMarquee> with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(vsync: this, duration: Duration(seconds: 7));
    _ctrl.addStatusListener((s) {
      if (s == AnimationStatus.completed) widget.onDone();
    });
    _ctrl.forward();
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: IgnorePointer(
        child: AnimatedBuilder(
          animation: _ctrl,
          builder: (_, __) {
            // y 从 1.15（屏底外）→ -0.35（屏顶外）
            return Align(
              alignment: Alignment(0, 1.15 - _ctrl.value * 1.5),
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 34, vertical: 16),
                decoration: BoxDecoration(
                  color: _danger.withValues(alpha: 0.92),
                  borderRadius: BorderRadius.circular(18),
                  boxShadow: [BoxShadow(blurRadius: 24, color: Color(0x66000000))],
                ),
                child: Text(widget.text,
                    style: TextStyle(
                        fontSize: 34, fontWeight: FontWeight.w900, color: Colors.white, letterSpacing: 2)),
              ),
            );
          },
        ),
      ),
    );
  }
}
