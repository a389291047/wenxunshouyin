import 'api.dart';

/// 会员等级折扣 → 会员价（v3.3.289）
/// 数据源与会员管理同源：/api/v1.Vip/getLevelAndCount（wx_vip_lv 表，discount 10=不打折）
/// 按商户缓存等级列表，收银页/餐饮页共用。
///
/// v3.3.289b 修复两个缓存缺陷：
/// 1. 请求失败不再缓存空表——下次 ensure 会重试（旧版失败一次全场会话都无折扣）
/// 2. 并发去重——请求进行中的 ensure 会等待同一个 Future（旧版直接返回，选完会员时表还没就绪，折扣算成 10 且不重算）
class VipLv {
  VipLv._();

  static final Map<int, Map<int, double>> _byMerchant = {}; // wenxunId -> lvId -> discount（成功才写入）
  static final Map<int, Future<void>> _loading = {}; // 进行中的请求（并发去重）

  /// 测试注入点：跳过真实 Api
  static Future<List> Function(int wenxunId)? fetchOverride;

  /// 预取指定商户的等级折扣表（失败静默但不缓存，下次调用重试）
  static Future<void> ensure(int wenxunId) async {
    if (wenxunId <= 0) return;
    if (_byMerchant.containsKey(wenxunId)) return;
    final f = _loading.putIfAbsent(wenxunId, () => _fetch(wenxunId));
    try {
      await f;
    } catch (_) {
      // 静默：调用方（收银/餐饮）不因等级表失败而中断
    }
  }

  static Future<void> _fetch(int wenxunId) async {
    try {
      final list = await (fetchOverride ?? Api.vipLevels)(wenxunId);
      final m = <int, double>{};
      for (final e in list) {
        final id = int.tryParse('${e['id']}') ?? 0;
        final d = double.tryParse('${e['discount']}') ?? 10;
        if (id > 0) m[id] = d;
      }
      _byMerchant[wenxunId] = m; // 成功才缓存（商户真的没有等级时缓存空表，避免重复请求）
    } catch (_) {
      // 失败不写缓存：下次 ensure 自动重试
    } finally {
      _loading.remove(wenxunId);
    }
  }

  /// 指定会员（含 lv_id）在该商户下的等级折扣：10=不打折
  static double discountFor(Map? vip, {int? wenxunId}) {
    if (vip == null) return 10;
    final wid = wenxunId ?? _lastLoaded;
    if (wid <= 0) return 10;
    final lvId = int.tryParse('${vip['lv_id']}') ?? 0;
    final m = _byMerchant[wid];
    if (m == null || lvId <= 0) return 10;
    final d = m[lvId];
    if (d == null || d <= 0 || d >= 10) return 10;
    return d;
  }

  /// 最近一次成功加载的商户（兼容旧签名：未显式传 wenxunId 时用）
  static int get _lastLoaded {
    int? last;
    for (final k in _byMerchant.keys) {
      last = k;
    }
    return last ?? 0;
  }

  /// 会员价：折扣 8.8 → 原价 × 0.88，四舍五入到分；无折扣/异常返回原价
  static double priceOf(double listPrice, double discount) {
    if (discount <= 0 || discount >= 10 || listPrice <= 0) return listPrice;
    return double.parse((listPrice * discount / 10).toStringAsFixed(2));
  }

  /// 测试辅助：清空缓存
  static void resetForTest() {
    _byMerchant.clear();
    _loading.clear();
  }
}
