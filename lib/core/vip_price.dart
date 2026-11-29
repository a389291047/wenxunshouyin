import 'api.dart';

/// 会员等级折扣 → 会员价（v3.3.289）
/// 数据源与会员管理同源：/api/v1.Vip/getLevelAndCount（wx_vip_lv 表，discount 10=不打折）
/// 按商户缓存等级列表，收银页/餐饮页共用。
class VipLv {
  VipLv._();

  static final Map<int, Map<int, double>> _byMerchant = {}; // wenxunId -> lvId -> discount
  static int _loadingFor = 0;
  static int _loadedFor = -1; // 最近一次 ensure 的商户，避免重复请求

  /// 预取指定商户的等级折扣表（失败静默，视为无折扣）
  static Future<void> ensure(int wenxunId) async {
    if (wenxunId <= 0) return;
    if (_byMerchant.containsKey(wenxunId) || _loadingFor == wenxunId) return;
    _loadingFor = wenxunId;
    try {
      final list = await Api.vipLevels(wenxunId);
      final m = <int, double>{};
      for (final e in list) {
        final id = int.tryParse('${e['id']}') ?? 0;
        final d = double.tryParse('${e['discount']}') ?? 10;
        if (id > 0) m[id] = d;
      }
      _byMerchant[wenxunId] = m;
      _loadedFor = wenxunId;
    } catch (_) {
      _byMerchant[wenxunId] = {};
    } finally {
      _loadingFor = 0;
    }
  }

  /// 指定会员（含 lv_id）在该商户下的等级折扣：10=不打折
  static double discountFor(Map? vip, {int? wenxunId}) {
    if (vip == null) return 10;
    final wid = wenxunId ?? _loadedFor;
    if (wid <= 0) return 10;
    final lvId = int.tryParse('${vip['lv_id']}') ?? 0;
    final m = _byMerchant[wid];
    if (m == null || lvId <= 0) return 10;
    final d = m[lvId];
    if (d == null || d <= 0 || d >= 10) return 10;
    return d;
  }

  /// 会员价：折扣 8.8 → 原价 × 0.88，四舍五入到分；无折扣/异常返回原价
  static double priceOf(double listPrice, double discount) {
    if (discount <= 0 || discount >= 10 || listPrice <= 0) return listPrice;
    return double.parse((listPrice * discount / 10).toStringAsFixed(2));
  }
}
