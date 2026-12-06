import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wenxun/core/session.dart';
import 'package:wenxun/pages/retail/cashier_page.dart';

/// 商超版搜索回归（v3.3.303 商户反馈：搜索框输简拼/名称不出搜索结果）
/// 链路：输入 → _onSearchChanged 写 keyword → _marketBody showSearch
///       → _marketSearchList(filtered 名称/简拼/条码匹配)
void main() {
  final goods = [
    {'id': 1, 'title': '可口可乐', 'jianpin': 'kkkl', 'code': '6956476712573', 'amount': 3, 'cat_id': 0, 'danwei': '瓶'},
    {'id': 2, 'title': '农夫山泉', 'jianpin': 'nfsq', 'code': '6921168509256', 'amount': 2, 'cat_id': 0, 'danwei': '瓶'},
    {'id': 3, 'title': '百事可乐 500ml', 'jianpin': 'bskl', 'code': '', 'amount': 3.5, 'cat_id': 0, 'danwei': '瓶'},
  ];

  Future<void> pumpCashier(WidgetTester t) async {
    await t.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => t.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'goods_cache_1': jsonEncode({'fp': '', 'cat': [], 'goods': goods}),
    });
    Session.hangye = 4; // 商超版
    Session.wenxunId = 1;
    Session.token = '';
    Session.shopName = '测试店';
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: RetailCashierPage())));
    await t.pump(); // 缓存秒显（onCache）
    await t.pump();
  }

  testWidgets('输入简拼显示搜索结果列表', (t) async {
    await pumpCashier(t);
    expect(t.takeException(), isNull);

    await t.enterText(find.byType(TextField), 'kkkl');
    await t.pump();
    // 主体验证 1：搜索结果列表出现（含表头）
    expect(find.textContaining('搜索结果'), findsOneWidget);
    // 简拼 kkkl 只命中可口可乐
    expect(find.text('可口可乐'), findsOneWidget);
    expect(find.text('农夫山泉'), findsNothing);
  });

  testWidgets('输入中文名称显示搜索结果列表', (t) async {
    await pumpCashier(t);
    await t.enterText(find.byType(TextField), '可乐');
    await t.pump();
    expect(find.textContaining('搜索结果'), findsOneWidget);
    // 名称 contains：可口可乐 + 百事可乐 500ml 都命中
    expect(find.text('可口可乐'), findsOneWidget);
    expect(find.text('百事可乐 500ml'), findsOneWidget);
    expect(find.text('农夫山泉'), findsNothing);
  });

  testWidgets('点选搜索结果加入购物车', (t) async {
    await pumpCashier(t);
    await t.enterText(find.byType(TextField), 'nfsq');
    await t.pump();
    expect(find.textContaining('搜索结果'), findsOneWidget);
    await t.tap(find.text('农夫山泉'));
    await t.pump();
    // 加购成功（触屏键盘未展开时关键词不清空，搜索列表保持）→ 购物车有一行农夫山泉
    expect(find.textContaining('共 1 件'), findsOneWidget);
  });

  testWidgets('点结果加购后可继续搜下一个', (t) async {
    await pumpCashier(t);
    await t.enterText(find.byType(TextField), '可乐');
    await t.pump();
    await t.tap(find.text('可口可乐'));
    await t.pump();
    expect(find.textContaining('共 1 件'), findsOneWidget);
    // 连续搜第二个商品
    await t.enterText(find.byType(TextField), 'nfsq');
    await t.pump();
    expect(find.textContaining('搜索结果'), findsOneWidget);
    expect(find.text('农夫山泉'), findsOneWidget);
  });

  testWidgets('清空关键词回到购物车明细表', (t) async {
    await pumpCashier(t);
    await t.enterText(find.byType(TextField), 'kkkl');
    await t.pump();
    expect(find.textContaining('搜索结果'), findsOneWidget);
    await t.enterText(find.byType(TextField), '');
    await t.pump();
    expect(find.textContaining('搜索结果'), findsNothing);
  });

  testWidgets('触屏键盘展开（kbOpen）时搜索结果行正常渲染', (t) async {
    await t.binding.setSurfaceSize(const Size(1108, 680));
    addTearDown(() => t.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'goods_cache_1': jsonEncode({'fp': '', 'cat': [], 'goods': goods}),
      'retail_touch_kb': true, // 触屏键盘本机记忆展开（商户截图场景）
    });
    Session.hangye = 4;
    Session.wenxunId = 1;
    Session.token = '';
    Session.shopName = '测试店';
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: RetailCashierPage())));
    await t.pump();
    await t.pump();
    expect(t.takeException(), isNull);

    await t.enterText(find.byType(TextField), 'kl');
    await t.pump();
    expect(t.takeException(), isNull);
    expect(find.textContaining('搜索结果'), findsOneWidget);
    // kl 命中的商品行必须真实渲染出来（名称 + 价格可见）
    expect(find.text('可口可乐'), findsOneWidget);
  });

  testWidgets('商超底栏改版（v3.3.303g）：整单折扣/改价 + 优惠券 + 收款内嵌件数金额', (t) async {
    // 购物车预置两件商品（通过扫码入口逻辑太重，直接用 _add 不行——走 UI：搜后点选）
    await pumpCashier(t);
    await t.enterText(find.byType(TextField), '可乐');
    await t.pump();
    await t.tap(find.text('可口可乐'));
    await t.pump();
    // 底栏三键齐全
    expect(find.text('整单折扣'), findsOneWidget);
    expect(find.text('整单改价'), findsOneWidget);
    expect(find.text('优惠券'), findsOneWidget);
    // 收款按钮内嵌金额（零售版样式），件数角标存在
    expect(find.text('共 1 件'), findsOneWidget);
    expect(find.textContaining('收款'), findsWidgets);
  });
}
