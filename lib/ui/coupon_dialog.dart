import 'package:flutter/material.dart';

import '../core/api.dart';
import '../core/session.dart';
import '../core/theme.dart';
import 'widgets.dart';

/// 优惠券选择弹窗（v3.3.292）
///
/// 优惠券由各商户在「稳讯收银」小程序里创建（wx_coupon 模板表），
/// 桌面端收银时在这里查看与选用（单选，再点取消）。
class CouponPickerDialog extends StatefulWidget {
  final Map? selected; // 当前已选券（回显选中态）
  final double baseAmount; // 当前优惠后合计（用于判断门槛是否达标）
  const CouponPickerDialog({super.key, this.selected, required this.baseAmount});
  @override
  State<CouponPickerDialog> createState() => _CouponPickerDialogState();
}

class _CouponPickerDialogState extends State<CouponPickerDialog> {
  bool loading = true;
  String error = '';
  List list = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = '';
    });
    try {
      final rows = await Api.couponList(Session.wenxunId);
      if (!mounted) return;
      setState(() {
        list = rows;
        loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        error = '$e';
        loading = false;
      });
    }
  }

  double _num(dynamic v) => double.tryParse('$v') ?? 0;

  Widget _couponCard(Map c) {
    final amt = _num(c['amount']);
    final min = _num(c['min']);
    final id = '${c['id']}';
    final selId = '${widget.selected?['id']}';
    final selected = id == selId;
    final notEnough = min > 0 && widget.baseAmount < min;
    final accent = selected ? PosTheme.accentLive : (notEnough ? PosTheme.textHint : PosTheme.accentLive);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: () => Navigator.pop(context, selected ? null : c),
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          decoration: BoxDecoration(
            color: selected ? PosTheme.accentLive.withValues(alpha: 0.06) : Colors.white,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: selected ? PosTheme.accentLive : PosTheme.line, width: selected ? 1.5 : 1),
          ),
          child: Row(children: [
            // 左侧面额块
            Container(
              width: 84,
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: notEnough ? const Color(0xFFF2F3F7) : const Color(0xFFFFF1EA),
                borderRadius: BorderRadius.circular(9),
              ),
              child: Column(children: [
                Text('¥${Fmt.money(amt)}',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: notEnough ? PosTheme.textHint : const Color(0xFFE5484D))),
                const SizedBox(height: 2),
                Text(min > 0 ? '满¥${Fmt.money(min)}可用' : '无门槛',
                    style: const TextStyle(fontSize: 10.5, color: PosTheme.textHint)),
              ]),
            ),
            const SizedBox(width: 12),
            // 中间信息
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('${c['title'] ?? '优惠券'}',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: notEnough ? PosTheme.textHint : PosTheme.textMain)),
                const SizedBox(height: 3),
                Text('${c['scope'] ?? '全场通用'} · 领取后${c['days'] ?? 30}天内有效',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: PosTheme.textHint)),
                if (notEnough)
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text('本单未达门槛（还差 ¥${Fmt.money(min - widget.baseAmount)}）',
                        style: const TextStyle(fontSize: 11.5, color: Color(0xFFE5484D))),
                  ),
              ]),
            ),
            // 右侧选中态
            Icon(selected ? Icons.check_circle : Icons.radio_button_unchecked,
                size: 22, color: selected ? PosTheme.accentLive : PosTheme.textHint),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 430, maxHeight: 560),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            // 标题行
            Row(children: [
              const Icon(Icons.local_offer, size: 20, color: Color(0xFFE5484D)),
              const SizedBox(width: 8),
              const Expanded(child: Text('选择优惠券', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: PosTheme.textMain))),
              InkWell(
                onTap: _load,
                borderRadius: BorderRadius.circular(16),
                child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.refresh, size: 19, color: PosTheme.textHint)),
              ),
              const SizedBox(width: 4),
              InkWell(
                onTap: () => Navigator.pop(context),
                borderRadius: BorderRadius.circular(16),
                child: const Padding(padding: EdgeInsets.all(4), child: Icon(Icons.close, size: 19, color: PosTheme.textHint)),
              ),
            ]),
            const SizedBox(height: 12),
            // 内容
            if (loading)
              const Padding(padding: EdgeInsets.symmetric(vertical: 40), child: Center(child: CircularProgressIndicator()))
            else if (error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 30),
                child: Column(children: [
                  Text(error, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13.5, color: PosTheme.textHint)),
                  const SizedBox(height: 10),
                  InkWell(onTap: _load, child: Text('重试', style: TextStyle(fontSize: 14, color: PosTheme.accentLive, fontWeight: FontWeight.w700))),
                ]),
              )
            else if (list.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Column(children: [
                  Icon(Icons.local_offer_outlined, size: 44, color: PosTheme.textHint),
                  const SizedBox(height: 12),
                  const Text('本店还没有优惠券', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: PosTheme.textSub)),
                  const SizedBox(height: 6),
                  const Text('请在「稳讯收银」小程序里创建优惠券', style: TextStyle(fontSize: 13, color: PosTheme.textHint)),
                ]),
              )
            else
              Flexible(
                child: SingleChildScrollView(
                  child: Column(children: [for (final c in list) _couponCard((c as Map).cast<String, dynamic>())]),
                ),
              ),
            if (list.isNotEmpty) ...[
              const SizedBox(height: 4),
              const Text('点券选用，再点一次取消；结算时自动抵扣', style: TextStyle(fontSize: 12, color: PosTheme.textHint)),
            ],
          ]),
        ),
      ),
    );
  }
}
