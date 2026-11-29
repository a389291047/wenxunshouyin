import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:wenxun/core/vip_price.dart';

void main() {
  tearDown(() {
    VipLv.resetForTest();
    VipLv.fetchOverride = null;
  });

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

  test('VipLv.ensure：成功加载后 discountFor 生效', () async {
    VipLv.fetchOverride = (wid) async => [
          {'id': 103, 'discount': '5.00'},
          {'id': 4, 'discount': '8.80'},
        ];
    await VipLv.ensure(1);
    expect(VipLv.discountFor({'lv_id': 103}, wenxunId: 1), 5.0);
    expect(VipLv.discountFor({'lv_id': 4}, wenxunId: 1), 8.8);
    // 未知等级 / 无 lv_id / 未选会员 → 10
    expect(VipLv.discountFor({'lv_id': 999}, wenxunId: 1), 10);
    expect(VipLv.discountFor({'lv_id': 0}, wenxunId: 1), 10);
    expect(VipLv.discountFor(null, wenxunId: 1), 10);
  });

  test('VipLv.ensure：失败不缓存，下次调用重试（v3.3.289 修复）', () async {
    var calls = 0;
    VipLv.fetchOverride = (wid) async {
      calls++;
      if (calls == 1) throw Exception('网络抖动');
      return [
        {'id': 103, 'discount': '5.00'},
      ];
    };
    await VipLv.ensure(1);
    // 第一次失败：查不到折扣
    expect(VipLv.discountFor({'lv_id': 103}, wenxunId: 1), 10);
    // 第二次 ensure 重试成功
    await VipLv.ensure(1);
    expect(calls, 2);
    expect(VipLv.discountFor({'lv_id': 103}, wenxunId: 1), 5.0);
  });

  test('VipLv.ensure：并发去重，进行中的请求被等待（v3.3.289 修复）', () async {
    final completer = Completer<List>();
    VipLv.fetchOverride = (wid) => completer.future;
    final f1 = VipLv.ensure(1);
    final f2 = VipLv.ensure(1); // 请求进行中再调：应等待同一请求而不是立即返回
    completer.complete([
      {'id': 103, 'discount': '5.00'},
    ]);
    await f1;
    await f2;
    // 等待完成后折扣已就绪（旧版 f2 会提前返回，折扣算成 10）
    expect(VipLv.discountFor({'lv_id': 103}, wenxunId: 1), 5.0);
  });

  test('VipLv.ensure：wenxunId<=0 不请求', () async {
    var calls = 0;
    VipLv.fetchOverride = (wid) async {
      calls++;
      return const [];
    };
    await VipLv.ensure(0);
    await VipLv.ensure(-1);
    expect(calls, 0);
  });
}
