import 'package:flutter_test/flutter_test.dart';
import 'package:wenxun/core/vip_price.dart';

void main() {
  test('VipLv.priceOf：折扣换算与边界', () {
    // 8.8 折 = 88%
    expect(VipLv.priceOf(100, 8.8), 88.00);
    // 6.5 折，四舍五入到分
    expect(VipLv.priceOf(33.33, 6.5), 21.66);
    // 10 折 / 超界 / 0 → 原价
    expect(VipLv.priceOf(18, 10), 18.00);
    expect(VipLv.priceOf(18, 0), 18.00);
    expect(VipLv.priceOf(18, 12), 18.00);
    // 原价 0 → 0
    expect(VipLv.priceOf(0, 8.8), 0.00);
    // 尾数进位：22.30 × 0.88 = 19.624 → 19.62
    expect(VipLv.priceOf(22.3, 8.8), 19.62);
  });
}
