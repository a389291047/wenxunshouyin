import 'package:flutter/material.dart';

import '../core/theme.dart';

/// 清空购物车确认弹窗（v3.3.292c，全版本共用）
///
/// 设置「清空购物车前弹窗确认」（默认开）时，点「清空」先弹此框；
/// 关闭后点「清空」立即清空。权限码控制已取消（改价/退款仍保留权限码）。
Future<bool> showClearCartConfirm(
  BuildContext context, {
  required int count,
  required double total,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (ctx) => Dialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Container(
                width: 38, height: 38,
                decoration: BoxDecoration(
                  color: const Color(0xFFE5484D).withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(Icons.delete_outline, size: 21, color: Color(0xFFE5484D)),
              ),
              const SizedBox(width: 12),
              const Text('确认清空购物车？',
                  style: TextStyle(fontSize: 16.5, fontWeight: FontWeight.w800, color: PosTheme.textMain)),
            ]),
            const SizedBox(height: 12),
            Padding(
              padding: const EdgeInsets.only(left: 50),
              child: Text(
                '共 $count 件 · 合计 ¥${Fmt.money(total)}\n清空后优惠券、整单折扣/改价一并清除',
                style: const TextStyle(fontSize: 13, height: 1.55, color: PosTheme.textSub),
              ),
            ),
            const SizedBox(height: 18),
            Row(children: [
              Expanded(
                child: SizedBox(
                  height: 42,
                  child: OutlinedButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    style: OutlinedButton.styleFrom(
                      side: const BorderSide(color: PosTheme.line),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(21)),
                    ),
                    child: const Text('取消', style: TextStyle(fontSize: 14.5, color: PosTheme.textSub)),
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: SizedBox(
                  height: 42,
                  child: MaterialButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    color: const Color(0xFFE5484D),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(21)),
                    child: const Text('清空', style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: Colors.white)),
                  ),
                ),
              ),
            ]),
          ]),
        ),
      ),
    ),
  );
  return ok == true;
}
