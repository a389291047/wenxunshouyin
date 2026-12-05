import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenxun/core/kds_model.dart';
import 'package:wenxun/core/kds_prefs.dart';
import 'package:wenxun/core/session.dart';
import 'package:wenxun/pages/shared/kds_page.dart';

/// KDS 厨房显示屏（v3.3.299）：纯逻辑 + 厨显页在常见厨显分辨率下不溢出、点菜推进状态。
///
/// 造一份与后端 /api/kds/orders 同构的响应。
Map<String, dynamic> _resp(List<Map<String, dynamic>> orders, {required int serverTime}) => {
      'code': 200,
      'msg': 'ok',
      'data': {'server_time': serverTime, 'orders': orders, 'stats': const {}},
    };

/// 一桌：items = [菜名, 份数, 做法, 状态, 出品时间戳]
Map<String, dynamic> _order(String kid, String table, List<List> items, {int firstTs = 0, int people = 2}) => {
      'kaitai_id': kid,
      'table_id': 1,
      'table_title': table,
      'people_num': people,
      'first_ts': firstTs,
      'all_done': items.every((i) => i[3] == KdsSt.done),
      'done_ts': 0,
      'items': [
        for (var i = 0; i < items.length; i++)
          {
            'id': kid.hashCode.abs() * 100 + i, // 同一桌内 id 唯一即可
            'goods_id': 10 + i,
            'title': '${items[i][0]}',
            'qty': items[i][1],
            'remark': '${items[i][2]}',
            'is_give': 0,
            'is_refund': items[i].length > 5 ? items[i][5] : 0,
            'refund_num': items[i].length > 6 ? items[i][6] : 0,
            'is_out': items[i].length > 7 ? items[i][7] : 0,
            'status': items[i][3],
            'create_time': '2026-12-05 12:30:00',
            'done_ts': items[i][4],
          },
      ],
    };

List<KdsOrder> _sample() {
  final now = DateTime.now();
  final ts = now.millisecondsSinceEpoch ~/ 1000;
  final r = _resp([
    _order('KT1', 'A01', [
      ['宫保鸡丁', 1, '微辣', KdsSt.pending, 0],
      ['米饭', 2, '', KdsSt.pending, 0],
    ], firstTs: ts - 5 * 60),
    _order('KT2', 'B03', [
      ['水煮鱼', 1, '', KdsSt.cooking, 0],
    ], firstTs: ts - 12 * 60, people: 4),
  ], serverTime: ts);
  return KdsLogic.parse(r, localNow: now).orders;
}

Future<void> _pumpKds(WidgetTester tester, Size size, List<KdsOrder> mock) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(home: KdsPage(prefs: KdsPrefs(), mock: mock)));
  await tester.pump(); // 首帧
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  group('KDS 纯逻辑', () {
    test('状态推进 / 回退到边界即停', () {
      expect(KdsLogic.nextStatus(KdsSt.pending), KdsSt.cooking);
      expect(KdsLogic.nextStatus(KdsSt.cooking), KdsSt.done);
      expect(KdsLogic.nextStatus(KdsSt.done), KdsSt.done);
      expect(KdsLogic.prevStatus(KdsSt.done), KdsSt.cooking);
      expect(KdsLogic.prevStatus(KdsSt.cooking), KdsSt.pending);
      expect(KdsLogic.prevStatus(KdsSt.pending), KdsSt.pending);
    });

    test('状态文案', () {
      expect(KdsLogic.statusText(KdsSt.pending), '待制作');
      expect(KdsLogic.statusText(KdsSt.cooking), '制作中');
      expect(KdsLogic.statusText(KdsSt.done), '已出品');
    });

    test('解析：服务端时间轴抵消本机时钟偏差', () {
      final local = DateTime(2026, 12, 5, 12, 0, 0);
      final localTs = local.millisecondsSinceEpoch ~/ 1000;
      // 本机快 3 分钟：服务端时间比本机早 180 秒
      final snap = KdsLogic.parse(_resp(const [], serverTime: localTs - 180), localNow: local);
      expect(snap.serverNow, local.subtract(const Duration(minutes: 3)));
      expect(snap.orders, isEmpty);
    });

    test('解析：空/异常 data 不抛', () {
      final snap = KdsLogic.parse({'code': 500, 'msg': 'x'}, localNow: DateTime.now());
      expect(snap.orders, isEmpty);
    });

    test('整单出品超过停留时长才下线，未出完的一直显示', () {
      final now = DateTime(2026, 12, 5, 13, 0, 0);
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      final doneOld = KdsOrder.fromMap(_order('K1', 'A01', [
        ['鱼', 1, '', KdsSt.done, ts - 31 * 60],
      ], firstTs: ts - 60 * 60));
      final live = KdsOrder.fromMap(_order('K2', 'A02', [
        ['鱼', 1, '', KdsSt.done, ts - 40 * 60],
        ['汤', 1, '', KdsSt.pending, 0],
      ], firstTs: ts - 60 * 60));
      expect(KdsLogic.visible(doneOld, filter: 0, serverNow: now, keepMin: 30), isFalse);
      expect(KdsLogic.visible(doneOld, filter: 0, serverNow: now, keepMin: 60), isTrue);
      expect(KdsLogic.visible(live, filter: 0, serverNow: now, keepMin: 30), isTrue);
      // 已下线的桌台在任何页签都不显示
      expect(KdsLogic.visible(doneOld, filter: 3, serverNow: now, keepMin: 30), isFalse);
    });

    test('页签筛选：含该状态菜品的桌台才出现', () {
      final now = DateTime.now();
      final orders = _sample(); // KT1 全待制作；KT2 制作中
      final kt1 = orders.firstWhere((o) => o.kaitaiId == 'KT1');
      final kt2 = orders.firstWhere((o) => o.kaitaiId == 'KT2');
      bool v(KdsOrder o, int f) => KdsLogic.visible(o, filter: f, serverNow: now, keepMin: 30);
      expect(v(kt1, 1), isTrue);
      expect(v(kt1, 2), isFalse);
      expect(v(kt2, 2), isTrue);
      expect(v(kt2, 1), isFalse);
      expect(v(kt1, 3), isFalse);
    });

    test('排序：未出完的在前且先来先做，整单出品的排后', () {
      final now = DateTime.now();
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      final late = KdsOrder.fromMap(_order('L', 'A09', [
        ['a', 1, '', KdsSt.pending, 0],
      ], firstTs: ts - 5 * 60));
      final early = KdsOrder.fromMap(_order('E', 'A01', [
        ['b', 1, '', KdsSt.pending, 0],
      ], firstTs: ts - 30 * 60));
      final finished = KdsOrder.fromMap(_order('F', 'A05', [
        ['c', 1, '', KdsSt.done, ts - 2 * 60],
      ], firstTs: ts - 3 * 60));
      final s = KdsLogic.sort([late, finished, early]);
      expect(s.map((o) => o.kaitaiId).toList(), ['E', 'L', 'F']);
    });

    test('新到桌台识别（提示音用）', () {
      final orders = _sample();
      expect(KdsLogic.arrived({'KT1'}, orders).map((o) => o.kaitaiId), ['KT2']);
      expect(KdsLogic.arrived({'KT1', 'KT2'}, orders), isEmpty);
    });

    test('等待时长等级：10 分钟偏久、20 分钟超时', () {
      expect(KdsLogic.waitLevel(9), 0);
      expect(KdsLogic.waitLevel(10), 1);
      expect(KdsLogic.waitLevel(19), 1);
      expect(KdsLogic.waitLevel(20), 2);
    });

    test('等待分钟按服务端时间算', () {
      final now = DateTime(2026, 12, 5, 12, 0, 0);
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      final o = KdsOrder.fromMap(_order('K', 'A01', const [], firstTs: ts - 25 * 60));
      expect(KdsLogic.waitMinutes(o, now), 25);
    });

    test('列数：每列约 300 宽，1~8 列', () {
      expect(KdsLogic.columnsFor(800), 2);
      expect(KdsLogic.columnsFor(1366), 4);
      expect(KdsLogic.columnsFor(1920), 6);
      expect(KdsLogic.columnsFor(200), 1);
      expect(KdsLogic.columnsFor(99999), 8);
    });

    test('订单轮询分到各列，总数不丢', () {
      final orders = _sample();
      final lanes = KdsLogic.distribute(orders, 2);
      expect(lanes.length, 2);
      expect(lanes.expand((l) => l).length, orders.length);
      expect(lanes[0].single.kaitaiId, 'KT1');
      expect(lanes[1].single.kaitaiId, 'KT2');
    });

    test('份数展示：整数不带小数、称重去尾零', () {
      KdsItem mk(double q) => KdsItem(
          id: 1,
          goodsId: 1,
          title: 'x',
          qty: q,
          remark: '',
          isGive: false,
          isRefund: false,
          refundNum: 0,
          isOut: false,
          cuiTs: 0,
          cuiNum: 0,
          status: 0,
          doneTs: 0,
          createTime: '');
      expect(mk(2).qtyText, '2');
      expect(mk(0.5).qtyText, '0.5');
      expect(mk(1.25).qtyText, '1.25');
    });

    test('退菜（v3.3.299e）：退菜行不参与进度统计，不阻塞整单出品', () {
      final now = DateTime.now();
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      final r = _resp([
        _order('KT9', 'A08', [
          ['宫保鸡丁', 1, '', KdsSt.pending, 0], // 正常待制作
          ['水煮鱼', 1, '', KdsSt.pending, 0, 1, 1], // 整行已退
          ['米饭', 3, '', KdsSt.pending, 0, 0, 1], // 部分退 1 件
        ], firstTs: ts),
      ], serverTime: ts);
      final o = KdsLogic.parse(r, localNow: now).orders.single;
      expect(o.items.length, 3);
      // 退菜行不计入状态统计/页签筛选
      expect(o.countStatus(KdsSt.pending), 2);
      expect(o.hasStatus(KdsSt.pending), isTrue);
      // undoneIds 只含未退且未出的行
      expect(o.undoneIds.length, 2);
      // 退菜行不算已出品 → 不阻塞整单出品判断；liveItems 只剩 2 行时全未出 → allDone false
      expect(o.allDone, isFalse);
      // 三行全退：allDone 真空成立（桌台靠 keep_min 下线）
      final r2 = _resp([
        _order('KT10', 'B02', [
          ['水煮鱼', 1, '', KdsSt.pending, 0, 1, 1],
        ], firstTs: ts),
      ], serverTime: ts);
      final o2 = KdsLogic.parse(r2, localNow: now).orders.single;
      expect(o2.allDone, isTrue);
      expect(o2.undoneIds, isEmpty);
    });

    test('缺货（v3.3.299f）：缺货行不参与进度统计，不阻塞整单出品', () {
      final now = DateTime.now();
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      final r = _resp([
        _order('KT11', 'C05', [
          ['宫保鸡丁', 1, '', KdsSt.pending, 0], // 正常
          ['水煮鱼', 1, '', KdsSt.pending, 0, 0, 0, 1], // 缺货
        ], firstTs: ts),
      ], serverTime: ts);
      final o = KdsLogic.parse(r, localNow: now).orders.single;
      expect(o.liveItems.length, 1); // 缺货行被排除
      expect(o.countStatus(KdsSt.pending), 1);
      expect(o.allDone, isFalse);
      expect(o.undoneIds.length, 1);
      // 缺货行解析
      expect(o.items[1].isOut, isTrue);
      expect(KdsLogic.statusText(KdsSt.out), '缺货');
    });

    test('催菜（v3.3.299g）：cui_ts 变大才触发滚动事件，首次加载不触发', () {
      final now = DateTime.now();
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      KdsOrder mkOrder(int cuiTs, int cuiNum) {
        final r = _resp([
          _order('KT12', 'D06', [
            ['清蒸鲈鱼', 1, '', KdsSt.pending, 0],
          ], firstTs: ts),
        ], serverTime: ts);
        (r['data']['orders'][0]['items'][0] as Map)['cui_ts'] = cuiTs;
        (r['data']['orders'][0]['items'][0] as Map)['cui_num'] = cuiNum;
        return KdsLogic.parse(r, localNow: now).orders.single;
      }

      // 首次加载（seen 空）不触发
      final o1 = mkOrder(ts, 1);
      expect(KdsLogic.newCuiEvents([o1], {}), isEmpty);
      // 记录后同一时间戳不再触发
      final seen = {o1.items[0].id: ts};
      expect(KdsLogic.newCuiEvents([o1], seen), isEmpty);
      // 催菜时间戳变大 → 触发，带上桌名和新次数
      final o2 = mkOrder(ts + 60, 2);
      final ev = KdsLogic.newCuiEvents([o2], seen);
      expect(ev.length, 1);
      expect(ev[0].$2, 'D06'); // 桌名（通知卡用）
      expect(ev[0].$3, 2); // 次数
      expect(ev[0].$1.title, '清蒸鲈鱼');
      // cui_ts=0（未催过）永不触发
      final o3 = mkOrder(0, 0);
      expect(KdsLogic.newCuiEvents([o3], {}), isEmpty);
    });

    test('24 小时硬上限（v3.3.300）：整单出品满一天必下线，keepMin 再大也一样', () {
      final now = DateTime.now();
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      KdsOrder parse(String kid, String table, int doneAgoSec) => KdsLogic.parse(_resp([
            _order(kid, table, [
              ['麻婆豆腐', 1, '', KdsSt.done, ts - doneAgoSec],
            ], firstTs: ts - doneAgoSec - 300),
          ], serverTime: ts), localNow: now).orders.single;
      // 整单出品于 25 小时前，keepMin 配 720（12 小时）→ 已超 24 小时上限，下线
      final o = parse('KT20', 'H20', 25 * 3600);
      expect(KdsLogic.visible(o, filter: 0, serverNow: now, keepMin: 720), isFalse);
      // 出品于 20 小时前：超过 keepMin=720 也会下线，但未到 24 小时（证明是 keepMin 而非硬上限）
      final o2 = parse('KT21', 'H21', 20 * 3600);
      expect(KdsLogic.visible(o2, filter: 0, serverNow: now, keepMin: 720), isFalse);
      // keepMin 配得比 24 小时还大，硬上限照样拦
      final o3 = parse('KT22', 'H22', 25 * 3600);
      expect(KdsLogic.visible(o3, filter: 0, serverNow: now, keepMin: 1400), isFalse);
      // 刚出品：keepMin 720 内正常显示
      final o4 = parse('KT23', 'H23', 60);
      expect(KdsLogic.visible(o4, filter: 0, serverNow: now, keepMin: 720), isTrue);
    });

    test('KdsPrefs 解析：缺省值 + 钳制 + 空站点名回落', () {
      final p = KdsPrefs.fromJson({'keepMin': 9999, 'pollSec': 0, 'name': '  '});
      expect(p.keepMin, 720);
      expect(p.pollSec, 2);
      expect(p.name, '后厨');
      expect(p.cats, isEmpty);
      final q = KdsPrefs.fromJson({'enabled': true, 'name': '凉菜间', 'cats': [3, '5'], 'keepMin': 60, 'pollSec': 10, 'sound': false});
      expect(q.enabled, isTrue);
      expect(q.cats, [3, 5]);
      expect(q.keepMin, 60);
      expect(q.sound, isFalse);
    });
  });

  group('厨显页', () {
    for (final s in const [
      Size(1366, 768),
      Size(1024, 768),
      Size(1920, 1080),
    ]) {
      testWidgets('${s.width.toInt()}×${s.height.toInt()} 渲染不溢出', (tester) async {
        await _pumpKds(tester, s, _sample());
        expect(tester.takeException(), isNull);
        expect(find.text('A01'), findsOneWidget);
        expect(find.text('B03'), findsOneWidget);
        expect(find.text('宫保鸡丁'), findsOneWidget);
        expect(find.text('微辣'), findsOneWidget); // 做法高亮
        expect(find.text('整单出品'), findsNWidgets(2)); // 两桌都未出完
        expect(find.byIcon(Icons.logout_rounded), findsOneWidget);

        await tester.pumpWidget(const SizedBox()); // 销毁页面：停掉秒级定时器
        await tester.pump(const Duration(milliseconds: 400));
      });
    }

    testWidgets('顶栏：操作按钮贴右边缘 + 标题组居中（v3.3.301b）', (tester) async {
      const s = Size(1366, 768);
      await _pumpKds(tester, s, _sample());
      // 退出图标右缘 = 按钮右缘 - 按钮内边距(11)；按钮右缘 = 屏宽 - 页边距(14)
      expect(tester.getRect(find.byIcon(Icons.logout_rounded)).right, closeTo(s.width - 25, 2));
      // 标题组（KDS 站点名 + 时间）几何中心 = 屏幕中心
      final title = tester.getRect(find.text('KDS 后厨'));
      final clock = tester.getRect(find.textContaining(RegExp(r'^\d{2}:\d{2}:\d{2}$')));
      expect((title.left + clock.right) / 2, closeTo(s.width / 2, 2));

      await tester.pumpWidget(const SizedBox()); // 销毁页面：停掉秒级定时器
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('点菜品：待制作 → 制作中 → 已出品；长按退回', (tester) async {
      await _pumpKds(tester, const Size(1366, 768), _sample());
      // 初始：两行待制作
      expect(find.text('待制作'), findsNWidgets(2));
      await tester.tap(find.text('宫保鸡丁'));
      await tester.pump();
      expect(find.text('制作中'), findsNWidgets(2)); // B03 那行 + 刚点的这行
      expect(find.text('待制作'), findsOneWidget);
      await tester.tap(find.text('宫保鸡丁'));
      await tester.pump();
      expect(find.text('已出品'), findsOneWidget);
      // 长按退回：已出品 → 制作中
      await tester.longPress(find.text('宫保鸡丁'));
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('已出品'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('整单出品 → 卡片变完成态可撤销 → 撤销回到待制作', (tester) async {
      await _pumpKds(tester, const Size(1366, 768), _sample());
      // 精确点 A01 那张卡的按钮（排序是先来先做，B03 下单更早排第一列，不能用 .first）
      final a01Card = find.ancestor(of: find.text('A01'), matching: find.byType(AnimatedContainer)).first;
      await tester.tap(find.descendant(of: a01Card, matching: find.text('整单出品')));
      await tester.pump();
      expect(find.text('撤销出品'), findsOneWidget); // A01 整单出品完成，B03 仍在制作中
      expect(find.textContaining('已出品 0 分钟'), findsOneWidget);
      expect(find.text('待制作'), findsNothing);
      await tester.tap(find.text('撤销出品'));
      await tester.pump();
      expect(find.text('撤销出品'), findsNothing);
      expect(find.text('待制作'), findsNWidgets(2)); // A01 两行回到待制作（B03 仍是制作中）
      expect(find.text('制作中'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('页签筛选：切到「制作中」只剩 B03', (tester) async {
      await _pumpKds(tester, const Size(1366, 768), _sample());
      await tester.tap(find.text('制作中 1'));
      await tester.pump();
      expect(find.text('B03'), findsOneWidget);
      expect(find.text('A01'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('退菜展示（v3.3.299e）：已退红色划线不可点，部分退带徽标', (tester) async {
      final now = DateTime.now();
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      final mock = KdsLogic.parse(_resp([
        _order('KT1', 'A01', [
          ['宫保鸡丁', 1, '', KdsSt.pending, 0, 1, 1], // 全退
          ['米饭', 3, '', KdsSt.pending, 0, 0, 1], // 部分退
        ], firstTs: ts - 5 * 60),
      ], serverTime: ts), localNow: now).orders;
      await _pumpKds(tester, const Size(1366, 768), mock);
      // 已退徽标 + 红色文案；部分退徽标「退1」
      expect(find.text('已退'), findsNWidgets(2)); // 徽标 + 右侧状态文案
      expect(find.text('退1'), findsOneWidget);
      expect(find.text('待制作'), findsOneWidget); // 只剩米饭那行参与统计
      // 点已退的行：状态不变（不可点）
      await tester.tap(find.text('宫保鸡丁'));
      await tester.pump();
      expect(find.text('制作中'), findsNothing);
      // 点部分退的米饭行：正常推进
      await tester.tap(find.text('米饭'));
      await tester.pump();
      expect(find.text('制作中'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('缺货操作（v3.3.299f）：行尾「缺菜」按钮 → 确认 → 状态变缺货', (tester) async {
      final now = DateTime.now();
      final ts = now.millisecondsSinceEpoch ~/ 1000;
      final mock = KdsLogic.parse(_resp([
        _order('KT1', 'A01', [
          ['宫保鸡丁', 1, '', KdsSt.pending, 0],
          ['米饭', 2, '', KdsSt.pending, 0],
        ], firstTs: ts - 5 * 60),
      ], serverTime: ts), localNow: now).orders;
      await _pumpKds(tester, const Size(1366, 768), mock);
      expect(find.text('缺菜'), findsNWidgets(2)); // 两个未出品行都有缺菜按钮
      // 点宫保鸡丁的「缺菜」→ 确认弹窗
      await tester.tap(find.text('缺菜').first);
      await tester.pumpAndSettle();
      expect(find.text('确认缺货'), findsOneWidget);
      await tester.tap(find.text('确认缺货'));
      await tester.pump();
      // 状态文字变缺货（mock 模式本地直接生效）
      expect(find.text('缺货'), findsOneWidget);
      expect(find.text('待制作'), findsOneWidget); // 米饭仍是待制作

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
    });
  });

  group('专用厨显模式（v3.3.299b）', () {
    test('Session kds_cats 解析：登录返回三种形态（v3.3.299c）', () async {
      SharedPreferences.setMockInitialValues({});
      Map<String, dynamic> _base(Map<String, dynamic> extra) => {
            'id': 517, 'token': 'tk', 'staff_id': 9, 'staff_name': '后厨A',
            'role_id': 3, 'role_name': '收银员', 'hangye': 2, 'vipadd': 1,
            ...extra,
          };
      // null = 无 KDS 权限
      await Session.save(_base({}));
      expect(Session.hasKdsPerm, false);
      expect(Session.kdsCats, isNull);
      // 空串 = 有权限·全部分类
      await Session.save(_base({'kds_cats': ''}));
      expect(Session.hasKdsPerm, true);
      expect(Session.kdsCats, <int>[]);
      // '1,3,7' = 指定分类
      await Session.save(_base({'kds_cats': '1,3,7'}));
      expect(Session.hasKdsPerm, true);
      expect(Session.kdsCats, [1, 3, 7]);
      // 持久化往返：重启 load 后权限一致
      Session.kdsCats = null;
      await Session.load();
      expect(Session.hasKdsPerm, true);
      expect(Session.kdsCats, [1, 3, 7]);
      // 退出登录清空
      await Session.clear();
      expect(Session.hasKdsPerm, false);
      expect(Session.kdsCats, isNull);
    });


    test('KdsPrefs 序列化往返保留 kdsOnly', () {
      final c = KdsPrefs(enabled: true, name: '烧腊档', cats: [3, 7], kdsOnly: true);
      final j = c.toJson();
      expect(j['kdsOnly'], true);
      final back = KdsPrefs.fromJson(j);
      expect(back.kdsOnly, true);
      expect(back.enabled, true);
      expect(back.name, '烧腊档');
      expect(back.cats, [3, 7]);
      // 默认值与旧配置（无 kdsOnly 键）回落 false
      expect(KdsPrefs.fromJson({'name': '后厨'}).kdsOnly, false);
      expect(KdsPrefs().kdsOnly, false);
    });

    testWidgets('专机模式退出厨显：弹确认框，取消不退出', (tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
          home: KdsPage(prefs: KdsPrefs(), mock: _sample(), kiosk: true)));
      await tester.pump(); // 首帧
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byIcon(Icons.logout_rounded));
      await tester.pumpAndSettle(); // 等弹窗路由动画走完
      expect(find.text('退出登录'), findsOneWidget);
      // 本机未开专机模式（默认 KdsPrefs）→ 不出现「退出专机模式」
      expect(find.text('退出专机模式'), findsNothing);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      // 取消后弹窗关闭，页面还在（桌台仍可见）
      expect(find.text('A01'), findsOneWidget);
      expect(find.text('退出登录'), findsNothing);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('非专机模式：退出厨显直接 pop，不弹窗', (tester) async {
      tester.view.physicalSize = const Size(1366, 768);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      // 根页面放个标记，pop 回来能找到
      await tester.pumpWidget(MaterialApp(home: const Scaffold(body: Text('根页面'))));
      tester.state<NavigatorState>(find.byType(Navigator))
          .push(MaterialPageRoute(builder: (_) => KdsPage(prefs: KdsPrefs(), mock: _sample())));
      await tester.pumpAndSettle(); // 等页面进场动画完全结束再点，否则 tap 不生效
      expect(find.byType(KdsPage), findsOneWidget);
      await tester.tap(find.byIcon(Icons.logout_rounded));
      await tester.pumpAndSettle(); // 等 pop 动画走完
      // 没弹窗（找不到确认框），页面被 pop 回根
      expect(find.text('退出登录'), findsNothing);
      expect(find.byType(KdsPage), findsNothing);
      expect(find.text('根页面'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 400));
    });
  });
}
