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
/// - 收银端点「传后厨」→ 菜品自动出现在这里；退菜自动消失；结账后整桌下线
/// - 点菜品：待制作 → 制作中 → 已出品；长按：退回上一步
/// - 整单出品后继续显示 keepMin 分钟再下线（默认 30 分钟）
/// - 与收银端「划菜」同一份数据，两边互相同步
///
/// 安卓商米 KDS 是独立 App，苹果电脑装不了；本页让 Mac / Windows 桌面端直接当厨显屏。
///
/// [prefs] 外部传入配置（跳过读本地偏好）；[mock] 传入假数据时不走网络、不动窗口（测试用）。
/// [kiosk] 厨显专用进入（v3.3.299b/d）：登录直进本页（专机模式或账号有 KDS 权限）；
/// 「退出厨显」= 退出登录回登录页；本机开了专机模式时额外可关掉专机模式。
class KdsPage extends StatefulWidget {
  final KdsPrefs? prefs;
  final List<KdsOrder>? mock;
  final bool kiosk;

  const KdsPage({super.key, this.prefs, this.mock, this.kiosk = false});

  @override
  State<KdsPage> createState() => _KdsPageState();
}

class _KdsPageState extends State<KdsPage> {
  // ---- 厨显深色配色（厨房灯光杂，深底大字最清楚）----
  static const _bg = Color(0xFF0F1115);
  static const _card = Color(0xFF1A1D24);
  static const _line = Color(0xFF2A2F3A);
  static const _text = Color(0xFFF2F4F8);
  static const _sub = Color(0xFF8B93A7);
  static const _pending = Color(0xFFFF6B35);
  static const _cooking = Color(0xFF4098D7);
  static const _done = Color(0xFF27AE60);
  static const _remark = Color(0xFFF2C94C);
  static const _warn = Color(0xFFF2994A);
  static const _danger = Color(0xFFEB5757);

  late KdsPrefs cfg;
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

  bool _enteredFs = false; // 进页面时临时开的全屏，退出要还原

  bool get _isMock => widget.mock != null;

  /// 本屏分类来源（v3.3.299c）：员工账号的 KDS 权限分类优先于本机配置
  List<int> get _activeCats =>
      Session.hasKdsPerm ? (Session.kdsCats ?? const <int>[]) : cfg.cats;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    cfg = widget.prefs ?? await KdsPrefs.load();
    if (!mounted) return;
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
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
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
      if (arrived.isNotEmpty && cfg.sound) {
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

  void _onItemTap(KdsItem it) => _apply([it], KdsLogic.nextStatus(it.status));

  /// 厨显退出（v3.3.299d）：清登录态回登录页；本机开了专用厨显模式时
  /// 额外提供「退出专机模式」（关掉 kdsOnly，下次登录进收银台）
  Future<void> _exitKiosk() async {
    final cfg = await KdsPrefs.load();
    if (!mounted) return;
    final act = await showDialog<String>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('退出厨显'),
        content: Text(cfg.kdsOnly ? '这台机器是专用厨显，退出后需要重新登录。' : '退出后需要重新登录。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('取消')),
          TextButton(
              onPressed: () => Navigator.pop(context, 'relogin'),
              child: const Text('退出登录')),
          if (cfg.kdsOnly)
            TextButton(
                onPressed: () => Navigator.pop(context, 'exit'),
                child: const Text('退出专机模式', style: TextStyle(color: Colors.red))),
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
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => const LoginPage()));
  }

  void _onItemLong(KdsItem it) => _apply([it], KdsLogic.prevStatus(it.status));

  void _doneAll(KdsOrder o) =>
      _apply(o.items.where((i) => i.status != KdsSt.done).toList(), KdsSt.done);

  void _undoAll(KdsOrder o) => _apply(o.items, KdsSt.pending);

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

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _bg,
      body: SafeArea(
        child: Column(
          children: [
            _header(),
            _filterBar(),
            Expanded(child: _body()),
          ],
        ),
      ),
    );
  }

  Widget _header() {
    final t = DateTime.now();
    final clock = '${_two(t.hour)}:${_two(t.minute)}:${_two(t.second)}';
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 12, 4),
      child: Row(
        children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(color: _pending, borderRadius: BorderRadius.circular(9)),
            child: const Text('KDS 厨显',
                style: TextStyle(fontSize: 14, fontWeight: FontWeight.w800, color: Colors.white)),
          ),
          const SizedBox(width: 10),
          Text(cfg.name, style: const TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: _text)),
          const SizedBox(width: 12),
          // 连接状态：断网时红点，自动重试，不弹窗打断后厨
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: online ? const Color(0xFF14231B) : const Color(0xFF2B1414),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: online ? _done : _danger, width: 1.2),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(color: online ? _done : _danger, shape: BoxShape.circle),
                ),
                const SizedBox(width: 6),
                Text(online ? '已连接' : '连接中断，重试中…',
                    style: TextStyle(
                        fontSize: 12.5, fontWeight: FontWeight.w600, color: online ? _done : _danger)),
              ],
            ),
          ),
          const Spacer(),
          Text(clock, style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w800, color: _text)),
          const SizedBox(width: 16),
          _toolBtn(Icons.refresh, '刷新', _poll),
          const SizedBox(width: 8),
          _toolBtn(Icons.logout, '退出厨显',
              widget.kiosk ? _exitKiosk : () => Navigator.of(context).maybePop()),
        ],
      ),
    );
  }

  Widget _toolBtn(IconData icon, String label, VoidCallback onTap) {
    return Material(
      color: _card,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: _sub),
              const SizedBox(width: 5),
              Text(label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: _text)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _filterBar() {
    final st = KdsLogic.stats(orders);
    final counts = [orders.length, st['pending'] ?? 0, st['cooking'] ?? 0, st['done'] ?? 0];
    final chips = <Widget>[];
    for (var i = 0; i < KdsLogic.filterNames.length; i++) {
      if (i > 0) chips.add(const SizedBox(width: 8));
      chips.add(_filterChip(i, KdsLogic.filterNames[i], counts[i]));
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
      child: Row(
        children: [
          ...chips,
          const Spacer(),
          const Text('点菜品：待制作 → 制作中 → 已出品　·　长按：退回上一步',
              style: TextStyle(fontSize: 12, color: _sub)),
        ],
      ),
    );
  }

  Widget _filterChip(int idx, String label, int count) {
    final on = filter == idx;
    return InkWell(
      onTap: () => setState(() => filter = idx),
      borderRadius: BorderRadius.circular(9),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 7),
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
      return const Center(child: CircularProgressIndicator(color: _pending));
    }
    final visible = orders
        .where((o) => KdsLogic.visible(o, filter: filter, serverNow: now, keepMin: cfg.keepMin))
        .toList();
    if (visible.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.soup_kitchen_outlined, size: 72, color: _sub),
            const SizedBox(height: 14),
            Text(filter == 0 ? '厨房暂无待办' : '${KdsLogic.filterNames[filter]}：暂无菜品',
                style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700, color: _text)),
            const SizedBox(height: 8),
            Text(
                online ? '收银端点「传后厨」后，菜品会自动出现在这里' : '连接中断，正在自动重试：${lastError ?? ''}',
                style: const TextStyle(fontSize: 15, color: _sub)),
          ],
        ),
      );
    }
    const padH = 16.0; // 与下方滚动区左右 padding 之和一致
    return LayoutBuilder(
      builder: (context, c) {
        final avail = c.maxWidth - padH;
        final cols = KdsLogic.columnsFor(avail);
        final w = avail / cols;
        final lanes = KdsLogic.distribute(visible, cols);
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(8, 2, 8, 12),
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
    final waitText = done
        ? '已出品 ${KdsLogic.doneMinutes(o, now)} 分钟'
        : (wait < 1 ? '刚下单' : '已等 $wait 分钟');
    final waitColor = done ? _done : _waitColor(lvl);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      margin: const EdgeInsets.all(6),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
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
                  const SizedBox(width: 6),
                  Text('${o.peopleNum}人', style: const TextStyle(fontSize: 13, color: _sub)),
                ],
              ],
            ),
            const SizedBox(height: 2),
            // 下单时间 + 等待时长
            Row(
              children: [
                if (o.items.isNotEmpty && o.items.first.createTime.length >= 16)
                  Text('下单 ${o.items.first.createTime.substring(11, 16)}',
                      style: const TextStyle(fontSize: 12.5, color: _sub)),
                const Spacer(),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  decoration: BoxDecoration(
                    color: waitColor.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(7),
                  ),
                  child: Text(waitText,
                      style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: waitColor)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            for (final it in o.items) _itemRow(it),
            const SizedBox(height: 8),
            // 底部操作：未出完→整单出品；已出完→可撤销（防误点）
            if (!done)
              SizedBox(
                width: double.infinity,
                height: 44,
                child: FilledButton.icon(
                  onPressed: () => _doneAll(o),
                  style: FilledButton.styleFrom(backgroundColor: _done, foregroundColor: Colors.white),
                  icon: const Icon(Icons.check_circle_outline, size: 18),
                  label: const Text('整单出品', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                ),
              )
            else
              SizedBox(
                width: double.infinity,
                height: 40,
                child: OutlinedButton.icon(
                  onPressed: () => _undoAll(o),
                  style: OutlinedButton.styleFrom(foregroundColor: _sub, side: const BorderSide(color: _line)),
                  icon: const Icon(Icons.undo, size: 17),
                  label: const Text('撤销出品', style: TextStyle(fontSize: 13.5)),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// 菜品行：左侧色条=状态，做法黄色高亮，点=推进一步，长按=退回
  Widget _itemRow(KdsItem it) {
    final c = _stColor(it.status);
    final isDone = it.status == KdsSt.done;
    final syncing = _busy.contains(it.id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: isDone
            ? const Color(0xFF161A1F)
            : (it.status == KdsSt.cooking ? const Color(0xFF15202B) : _bg),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: syncing ? null : () => _onItemTap(it),
          onLongPress: syncing ? null : () => _onItemLong(it),
          borderRadius: BorderRadius.circular(10),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: isDone ? _line : c.withValues(alpha: 0.45)),
            ),
            child: Row(
              children: [
                Container(
                  width: 5,
                  height: 40,
                  decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3)),
                ),
                const SizedBox(width: 10),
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
                                    color: isDone ? _sub : _text,
                                    decoration: isDone ? TextDecoration.lineThrough : null)),
                          ),
                          const SizedBox(width: 8),
                          Text('×${it.qtyText}',
                              style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: isDone ? _sub : c)),
                        ],
                      ),
                      if (it.remark.isNotEmpty || it.isGive) ...[
                        const SizedBox(height: 4),
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          children: [
                            if (it.isGive) _tag('赠', _done),
                            if (it.remark.isNotEmpty) _tag(it.remark, _remark),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                syncing
                    ? const SizedBox(
                        width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: _sub))
                    : Text(KdsLogic.statusText(it.status),
                        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: isDone ? _sub : c)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tag(String text, Color c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(color: c.withValues(alpha: 0.16), borderRadius: BorderRadius.circular(5)),
      child: Text(text, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: c)),
    );
  }
}
