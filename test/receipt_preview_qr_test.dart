import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wenxun/ui/receipt_preview.dart';

// v3.3.292e：小票预览 <QR> 标签渲染为真实二维码，网址不作为文本显示
void main() {
  testWidgets('预览 <QR> 行渲染真实二维码（不显示网址文本）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ReceiptPreviewDialog(
          title: '零售收银小票',
          content: '合计: ¥84\n--------------------------------\n'
              '<QR>https://shop.wx-zf.com/index/vip/auth?vip_id=546</QR>\n'
              '<center>微信扫一扫 · 充值 / 查消费记录</center>\n',
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // 网址不作为明文出现
    expect(find.textContaining('https://shop.wx-zf.com'), findsNothing);
    // 文案行居中保留
    expect(find.text('微信扫一扫 · 充值 / 查消费记录'), findsOneWidget);
    // QrImageView 渲染出了真实二维码
    expect(find.byWidgetPredicate((w) => '${w.runtimeType}'.startsWith('QrImageView')), findsOneWidget);
  });
}
