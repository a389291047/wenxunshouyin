/// KDS 厨房显示屏：数据模型 + 纯逻辑（v3.3.299）
///
/// 数据来自后端 /api/kds/orders：就餐中桌台「已传后厨」的未结算菜品。
/// 状态流转：待制作(0) → 制作中(1) → 已出品(2)，与收银端「划菜」共用 is_chu 字段，双端互通。
/// 本文件不含任何界面代码，方便单元测试。
library;

/// 菜品状态（与后端 Kds::ST_* 对齐）
abstract class KdsSt {
  static const int pending = 0;
  static const int cooking = 1;
  static const int done = 2;
  static const int out = 3; // 缺货（后厨反馈做不了，v3.3.299f）
}

int _toInt(dynamic v, [int def = 0]) => int.tryParse('$v') ?? def;

class KdsItem {
  final int id; // wx_table_order_item.id
  final int goodsId;
  final String title;
  final double qty; // 份数（称重菜可能带小数）
  final String remark; // 做法/备注
  final bool isGive; // 赠送
  final bool isRefund; // 整行已退（厨显红色划线展示，不可点）
  final int refundNum; // 已退件数（>0 未全退=部分退，行内加「退N」徽标）
  final bool isOut; // 缺货（后厨标记做不了，黄色展示不可点；收银端轮询弹提示）
  final int cuiTs; // 最近催菜时间戳（0=未催，收银端催菜落库）
  final int cuiNum; // 催菜次数
  int status; // KdsSt.*
  int doneTs; // 出品时间戳（秒），未出品为 0
  final String createTime; // 下单时间 YYYY-MM-DD HH:mm:ss（服务端时区，仅展示）

  KdsItem({
    required this.id,
    required this.goodsId,
    required this.title,
    required this.qty,
    required this.remark,
    required this.isGive,
    required this.isRefund,
    required this.refundNum,
    required this.isOut,
    required this.cuiTs,
    required this.cuiNum,
    required this.status,
    required this.doneTs,
    required this.createTime,
  });

  factory KdsItem.fromMap(Map m) => KdsItem(
        id: _toInt(m['id']),
        goodsId: _toInt(m['goods_id']),
        title: '${m['title'] ?? ''}',
        qty: double.tryParse('${m['qty'] ?? 0}') ?? 0,
        remark: '${m['remark'] ?? ''}'.trim(),
        isGive: _toInt(m['is_give']) == 1,
        isRefund: _toInt(m['is_refund']) == 1,
        refundNum: _toInt(m['refund_num']),
        isOut: _toInt(m['is_out']) == 1,
        cuiTs: _toInt(m['cui_ts']),
        cuiNum: _toInt(m['cui_num']),
        status: _toInt(m['status']),
        doneTs: _toInt(m['done_ts']),
        createTime: '${m['create_time'] ?? ''}',
      );

  /// 份数展示：整数不带小数点
  String get qtyText {
    if (qty == qty.roundToDouble()) return qty.toInt().toString();
    return qty.toStringAsFixed(3).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
}

/// 一桌（一个开台号）的厨显卡
class KdsOrder {
  final String kaitaiId;
  final int tableId;
  final String tableTitle;
  final int peopleNum;
  final int firstTs; // 最早一菜下单时间戳（秒），用于算等待时长
  final List<KdsItem> items;

  KdsOrder({
    required this.kaitaiId,
    required this.tableId,
    required this.tableTitle,
    required this.peopleNum,
    required this.firstTs,
    required this.items,
  });

  factory KdsOrder.fromMap(Map m) => KdsOrder(
        kaitaiId: '${m['kaitai_id'] ?? ''}',
        tableId: _toInt(m['table_id']),
        tableTitle: '${m['table_title'] ?? ''}',
        peopleNum: _toInt(m['people_num']),
        firstTs: _toInt(m['first_ts']),
        items: ((m['items'] ?? []) as List).whereType<Map>().map(KdsItem.fromMap).toList(),
      );

  /// 参与制作进度的行（退菜/缺货行已了结，不算）
  List<KdsItem> get liveItems => items.where((i) => !i.isRefund && !i.isOut).toList();

  bool get allDone => liveItems.isEmpty || liveItems.every((i) => i.status == KdsSt.done);

  /// 整单出品完成时间（取最后一道菜的出品时间；退菜行不带出品时间，不参与）
  int get doneTs => liveItems.fold<int>(0, (m, i) => i.doneTs > m ? i.doneTs : m);

  bool hasStatus(int s) => liveItems.any((i) => i.status == s);

  int countStatus(int s) => liveItems.where((i) => i.status == s).length;

  List<int> get ids => items.map((i) => i.id).toList();

  List<int> get undoneIds =>
      liveItems.where((i) => i.status != KdsSt.done).map((i) => i.id).toList();
}

/// 一次轮询拿到的整屏数据
class KdsSnapshot {
  final DateTime serverNow; // 服务端当前时间（按本机时间轴表达，用于抵消厨显机时钟偏差）
  final List<KdsOrder> orders;
  final Set<int> guqingIds; // 估清商品 id（v3.3.299h，通知栏展示 + 收银端置灰）

  KdsSnapshot({required this.serverNow, required this.orders, this.guqingIds = const {}});
}

abstract class KdsLogic {
  static const List<String> filterNames = ['全部', '待制作', '制作中', '已出品'];

  /// 解析后端 orders 响应。
  /// serverNow = 本机时间 + (服务端时间戳 - 本机时间戳)，之后所有时长都用它算，
  /// 厨显机时钟快几分钟也不会出现「刚下单就超时」。
  static KdsSnapshot parse(Map<String, dynamic> r, {required DateTime localNow}) {
    final d = r['data'];
    if (d is! Map) return KdsSnapshot(serverNow: localNow, orders: const []);
    final serverTs = _toInt(d['server_time']);
    final now = serverTs > 0
        ? localNow.add(Duration(seconds: serverTs - localNow.millisecondsSinceEpoch ~/ 1000))
        : localNow;
    final orders = ((d['orders'] ?? []) as List)
        .whereType<Map>()
        .map(KdsOrder.fromMap)
        .where((o) => o.items.isNotEmpty)
        .toList();
    final guqing = ((d['guqing_ids'] ?? const []) as List).map(_toInt).where((i) => i > 0).toSet();
    return KdsSnapshot(serverNow: now, orders: orders, guqingIds: guqing);
  }

  static int nextStatus(int s) => s >= KdsSt.done ? KdsSt.done : s + 1;

  static int prevStatus(int s) => s <= KdsSt.pending ? KdsSt.pending : s - 1;

  static String statusText(int s) {
    switch (s) {
      case KdsSt.cooking:
        return '制作中';
      case KdsSt.done:
        return '已出品';
      case KdsSt.out:
        return '缺货';
      default:
        return '待制作';
    }
  }

  static DateTime _fromTs(int ts) => DateTime.fromMillisecondsSinceEpoch(ts * 1000);

  /// 等待分钟：最早一菜下单到现在
  static int waitMinutes(KdsOrder o, DateTime serverNow) {
    if (o.firstTs <= 0) return 0;
    return serverNow.difference(_fromTs(o.firstTs)).inMinutes.clamp(0, 9999);
  }

  /// 整单出品完成到现在几分钟
  static int doneMinutes(KdsOrder o, DateTime serverNow) {
    if (!o.allDone || o.doneTs <= 0) return 0;
    return serverNow.difference(_fromTs(o.doneTs)).inMinutes.clamp(0, 9999);
  }

  /// 等待时长等级：0 正常 / 1 偏久（≥10 分）/ 2 超时（≥20 分）
  static int waitLevel(int minutes, {int warnMin = 10, int urgentMin = 20}) {
    if (minutes >= urgentMin) return 2;
    if (minutes >= warnMin) return 1;
    return 0;
  }

  /// 是否显示在某筛选页：整单出品超过停留时长的下线；各页签按"含该状态菜品"筛
  static bool visible(KdsOrder o, {required int filter, required DateTime serverNow, required int keepMin}) {
    if (o.allDone && doneMinutes(o, serverNow) >= keepMin) return false;
    switch (filter) {
      case 1:
        return o.hasStatus(KdsSt.pending);
      case 2:
        return o.hasStatus(KdsSt.cooking);
      case 3:
        return o.hasStatus(KdsSt.done);
      default:
        return true;
    }
  }

  /// 排序：未出完的桌台在前（先来先做），整单出品完成的按最近完成排前
  static List<KdsOrder> sort(List<KdsOrder> list) {
    final live = list.where((o) => !o.allDone).toList()
      ..sort((a, b) => a.firstTs.compareTo(b.firstTs));
    final done = list.where((o) => o.allDone).toList()
      ..sort((a, b) => b.doneTs.compareTo(a.doneTs));
    return [...live, ...done];
  }

  /// 新到的桌台（本次有、上次没有）——用于提示音
  static List<KdsOrder> arrived(Set<String> prevIds, List<KdsOrder> now) =>
      now.where((o) => !prevIds.contains(o.kaitaiId)).toList();

  /// 新到的催菜事件（v3.3.299g）：对比每条明细上次见过的 cui_ts，
  /// 时间戳变大 = 收银员又催了一次 → 厨显滚动大字 + 通知卡。
  /// seen 为空（首次加载/开屏）不触发，避免开屏一串催菜滚动。
  /// 返回 [item, 桌名, 次数]。
  static List<(KdsItem, String, int)> newCuiEvents(List<KdsOrder> orders, Map<int, int> seen) {
    if (seen.isEmpty) return const [];
    final out = <(KdsItem, String, int)>[];
    for (final o in orders) {
      for (final i in o.items) {
        if (i.cuiTs <= 0) continue;
        final old = seen[i.id] ?? 0;
        if (i.cuiTs > old) out.add((i, o.tableTitle, i.cuiNum));
      }
    }
    return out;
  }

  /// 菜品数统计
  static Map<String, int> stats(List<KdsOrder> list) {
    var p = 0, c = 0, d = 0;
    for (final o in list) {
      p += o.countStatus(KdsSt.pending);
      c += o.countStatus(KdsSt.cooking);
      d += o.countStatus(KdsSt.done);
    }
    return {'pending': p, 'cooking': c, 'done': d};
  }

  /// 卡片列数：每列至少约 300 宽，1~8 列
  static int columnsFor(double width) => (width / 300).floor().clamp(1, 8);

  /// 订单轮询分到各列：保持先后顺序大体从左到右
  static List<List<KdsOrder>> distribute(List<KdsOrder> orders, int cols) {
    final out = List.generate(cols, (_) => <KdsOrder>[]);
    for (var i = 0; i < orders.length; i++) {
      out[i % cols].add(orders[i]);
    }
    return out;
  }
}
