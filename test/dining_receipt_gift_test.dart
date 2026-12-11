import 'package:flutter_test/flutter_test.dart';
import 'package:wenxun/core/cloud_printer.dart';

/// 餐饮结账单赠品行（v3.3.318）：unit_price=0 且 remark=赠送 → 行首 [赠]，不显示做法行
void main() {
  test('结账单：赠品行带 [赠] 标记，收费行不带', () {
    final s = CloudPrinter.diningReceipt(
      orderSn: 'DD20261211001',
      tableTitle: '大厅8',
      peopleNum: 4,
      payMethod: '现金',
      goodsTotal: 40,
      finalTotal: 40,
      cart: [
        {'goods_name': '啤酒', 'unit_price': 5, 'quantity': 8, 'remark': ''},
        {'goods_name': '啤酒', 'unit_price': 0, 'quantity': 2, 'remark': '赠送'},
        {'goods_name': '宫保鸡丁', 'unit_price': 28, 'quantity': 1, 'remark': '微辣'},
      ],
    );
    expect(s, contains('[赠] 啤酒'));
    expect(s, contains('¥0 x2   ¥0'));
    // 收费行不加 [赠]
    expect(s, contains('¥5 x8'));
    // 赠品行不显示「做法: 赠送」，普通做法保留
    expect(s, contains('做法: 微辣'));
    expect(s, isNot(contains('做法: 赠送')));
    expect(s, contains('菜品合计: ¥40'));
  });

  test('结账单：整道菜全赠（原行退完只留赠品行）', () {
    final s = CloudPrinter.diningReceipt(
      orderSn: 'DD20261211002',
      tableTitle: '大厅9',
      peopleNum: 2,
      payMethod: '扫码支付',
      goodsTotal: 28,
      finalTotal: 28,
      cart: [
        {'goods_name': '凉菜', 'unit_price': 0, 'quantity': 1, 'remark': '赠送'},
        {'goods_name': '热菜', 'unit_price': 28, 'quantity': 1, 'remark': ''},
      ],
    );
    expect(s, contains('[赠] 凉菜'));
  });
}
