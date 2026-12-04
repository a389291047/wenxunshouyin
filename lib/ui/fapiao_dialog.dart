import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../core/api.dart';
import '../core/bt_printer.dart';
import '../core/cloud_printer.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../core/usb_printer.dart';
import 'widgets.dart';

/// 开发票弹窗（v3.3.291）：订单页 · 票通数电发票
///
/// 流程：读取商户开票设置 → 未配置先引导填写 → 填抬头提交 → 轮询结果（3s×12）
/// → 成功显数电发票号/查看链接/冲红；失败显原因（3999 提示去票通云服务公众号认证）。
/// 仅销方为普通商户场景：整单一张数电普票（82），单行明细=开票项目名×价税合计。
class FapiaoDialog extends StatefulWidget {
  final Map order; // wx_order 行（order_no/total 必带）
  const FapiaoDialog({super.key, required this.order});
  @override
  State<FapiaoDialog> createState() => _FapiaoDialogState();
}

class _FapiaoDialogState extends State<FapiaoDialog> {
  bool loading = true;
  bool submitting = false;
  String orderNo = '';
  double orderAmount = 0; // 零售 total / 餐饮 final_total

  // 商户开票设置
  Map cfg = {};
  bool serviceReady = false;
  final taxNoCtl = TextEditingController();
  final entNameCtl = TextEditingController();
  final itemNameCtl = TextEditingController();
  final taxRateCtl = TextEditingController();
  final taxCodeCtl = TextEditingController();
  bool savingCfg = false;

  // 开票表单
  int titleType = 1; // 1 个人 2 单位
  final titleCtl = TextEditingController();
  final titleTaxCtl = TextEditingController();
  final emailCtl = TextEditingController();

  // 结果
  Map? log; // wx_fapiao_log 行
  int status = -1; // -1 未开票 0 开票中 1 已开票 2 失败 3 已冲红
  String statusMsg = '';
  Timer? _pollTimer;
  int _pollCount = 0;

  /// 多字段取第一个非空（零售 order_no / 餐饮 order_sn / 开台 id）
  String _pick(dynamic a, [dynamic b, dynamic c]) {
    for (final v in [a, b, c]) {
      final s = '${v ?? ''}';
      if (s.isNotEmpty && s != 'null') return s;
    }
    return '';
  }

  @override
  void initState() {
    super.initState();
    final o = widget.order;
    orderNo = _pick(o['order_no'], o['order_sn'], o['kaitai_id']);
    orderAmount = double.tryParse(_pick(o['total'], o['final_total'], o['pay_total'])) ?? 0;
    _load();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    taxNoCtl.dispose();
    entNameCtl.dispose();
    itemNameCtl.dispose();
    taxRateCtl.dispose();
    taxCodeCtl.dispose();
    titleCtl.dispose();
    titleTaxCtl.dispose();
    emailCtl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() => loading = true);
    try {
      final r = await Api.fapiaoConfig(Session.wenxunId);
      // v3.3.293f：service_ready 先赋值；后端空配置返回 JSON 数组 []，as Map 会炸，需兼容
      serviceReady = r['service_ready'] == true;
      final c = r['config'];
      cfg = c is Map ? Map<String, dynamic>.from(c) : <String, dynamic>{};
      taxNoCtl.text = '${cfg['taxpayer_num'] ?? ''}';
      entNameCtl.text = '${cfg['enterprise_name'] ?? ''}';
      itemNameCtl.text = '${cfg['item_name'] ?? ''}';
      taxRateCtl.text = '${cfg['tax_rate'] ?? ''}';
      taxCodeCtl.text = '${cfg['tax_code'] ?? ''}';
      final st = await Api.fapiaoStatus(Session.wenxunId, orderNo);
      status = (st['status'] is int) ? st['status'] as int : int.tryParse('${st['status']}') ?? -1;
      statusMsg = '${st['msg'] ?? ''}';
      log = st['log'] as Map?;
    } on ApiError catch (e) {
      status = -1;
      statusMsg = e.message;
      log = null;
    } catch (e) {
      // v3.3.292f：超时/解析异常兜底——不捕获的话 loading 永远 true，弹窗一直转圈
      status = -1;
      statusMsg = e is TimeoutException ? '网络请求超时，请检查网络后重试' : '加载失败：$e';
      log = null;
    }
    if (mounted) setState(() => loading = false);
  }

  Future<void> _saveCfg() async {
    setState(() => savingCfg = true);
    try {
      await Api.fapiaoSaveConfig(
        wenxunId: Session.wenxunId,
        taxpayerNum: taxNoCtl.text.trim().toUpperCase(),
        enterpriseName: entNameCtl.text.trim(),
        itemName: itemNameCtl.text.trim(),
        taxRate: taxRateCtl.text.trim(),
        taxCode: taxCodeCtl.text.trim(),
      );
      if (!mounted) return;
      toast(context, '开票设置已保存');
      await _load();
    } on ApiError catch (e) {
      if (mounted) toast(context, e.message, error: true);
    } catch (e) {
      if (mounted) toast(context, e is TimeoutException ? '网络请求超时，请重试' : '保存失败：$e', error: true);
    }
    if (mounted) setState(() => savingCfg = false);
  }

  bool get _cfgReady =>
      taxNoCtl.text.trim().isNotEmpty &&
      itemNameCtl.text.trim().isNotEmpty &&
      taxRateCtl.text.trim().isNotEmpty &&
      taxCodeCtl.text.trim().isNotEmpty;

  Future<void> _submit() async {
    if (titleCtl.text.trim().isEmpty) {
      toast(context, '请填写发票抬头', error: true);
      return;
    }
    if (titleType == 2 && titleTaxCtl.text.trim().isEmpty) {
      toast(context, '单位抬头必须填写税号', error: true);
      return;
    }
    setState(() => submitting = true);
    try {
      await Api.fapiaoIssue(
        wenxunId: Session.wenxunId,
        orderNo: orderNo,
        titleType: titleType,
        titleName: titleCtl.text.trim(),
        taxNo: titleTaxCtl.text.trim().toUpperCase(),
        email: emailCtl.text.trim(),
      );
      if (!mounted) return;
      toast(context, '开票申请已提交');
      _startPolling();
    } on ApiError catch (e) {
      if (mounted) toast(context, e.message, error: true);
    } catch (e) {
      if (mounted) toast(context, e is TimeoutException ? '网络请求超时，请重试' : '提交失败：$e', error: true);
    }
    if (mounted) setState(() => submitting = false);
  }

  void _startPolling() {
    _pollTimer?.cancel();
    _pollCount = 0;
    setState(() => status = 0);
    _pollTimer = Timer.periodic(const Duration(seconds: 3), (_) async {
      _pollCount++;
      try {
        final st = await Api.fapiaoStatus(Session.wenxunId, orderNo);
        final s = (st['status'] is int) ? st['status'] as int : int.tryParse('${st['status']}') ?? -1;
        if (s == 1 || s == 2 || s == 3 || _pollCount >= 12) {
          _pollTimer?.cancel();
          if (!mounted) return;
          setState(() {
            status = s;
            statusMsg = '${st['msg'] ?? ''}';
            log = st['log'] as Map?;
          });
          // 仍开票中：提示稍后手动刷新
          if (s == 0 && mounted) toast(context, '票通处理中，可稍后再刷新结果');
        }
      } catch (_) {
        // 网络抖动继续轮询
      }
    });
  }

  Future<void> _refresh() async => _startPolling();

  Future<void> _red() async {
    final ok = await confirm(context, '全额冲红', '确定对该订单发票做全额冲红吗？冲红后将开具红字发票作废原票。');
    if (ok != true || !mounted) return;
    loadingDialog(context, '正在冲红…');
    try {
      final r = await Api.fapiaoRed(Session.wenxunId, orderNo);
      if (!mounted) return;
      Navigator.pop(context); // 关 loading
      toast(context, '${r['msg'] ?? '冲红申请已受理'}');
      await _load();
    } on ApiError catch (e) {
      if (mounted) {
        Navigator.pop(context);
        toast(context, e.message, error: true);
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        toast(context, e is TimeoutException ? '网络请求超时，请重试' : '冲红失败：$e', error: true);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      title: Row(children: [
        const Icon(Icons.receipt_long, size: 20, color: PosTheme.blue),
        const SizedBox(width: 8),
        const Text('电子发票', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        const Spacer(),
        Text('¥${Fmt.money(orderAmount)}',
            style: const TextStyle(fontSize: 15, color: PosTheme.textSub, fontWeight: FontWeight.w600)),
      ]),
      content: SizedBox(
        width: 430,
        child: loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator(strokeWidth: 2.4)),
              )
            : _body(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('关闭')),
      ],
    );
  }

  Widget _body() {
    if (!serviceReady) {
      return _hint('发票服务正在开通中，请联系服务商完成票通平台配置。');
    }
    if (!_cfgReady) {
      return _settingsForm();
    }
    switch (status) {
      case 0:
        return _inProgressView();
      case 1:
        return _successView();
      case 2:
        return _failView();
      case 3:
        return _redView();
      default:
        return _issueForm();
    }
  }

  // ---------- 视图 ----------

  Widget _hint(String msg) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.info_outline, size: 40, color: PosTheme.textHint),
        const SizedBox(height: 12),
        Text(msg, textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, color: PosTheme.textSub)),
      ]),
    );
  }

  /// 开票设置（商户自助填写，票通入驻后生效）
  Widget _settingsForm() {
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _hint('首次使用请先完善商户开票信息（需先在票通平台完成企业入驻）'),
      PosField(controller: taxNoCtl, label: '纳税人识别号', hint: '营业执照统一社会信用代码', icon: Icons.corporate_fare, fontSize: 13.5),
      const SizedBox(height: 8),
      PosField(controller: entNameCtl, label: '企业名称（选填）', icon: Icons.business, fontSize: 13.5),
      const SizedBox(height: 8),
      PosField(controller: itemNameCtl, label: '开票项目名', hint: '如：餐费 / *餐饮服务*餐费 / 商品', icon: Icons.inventory_2, fontSize: 13.5),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: PosField(controller: taxRateCtl, label: '税率', hint: '0.01', icon: Icons.percent, fontSize: 13.5)),
        const SizedBox(width: 10),
        Expanded(child: PosField(controller: taxCodeCtl, label: '税收分类编码', hint: '19 位', icon: Icons.tag, fontSize: 13.5)),
      ]),
      const SizedBox(height: 14),
      BigButton('保存设置', onTap: savingCfg ? null : _saveCfg, height: 46),
    ]);
  }

  /// 开票表单
  Widget _issueForm() {
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _segTitleType(),
      const SizedBox(height: 10),
      PosField(controller: titleCtl, label: '抬头名称', hint: titleType == 1 ? '个人姓名' : '企业全称', icon: Icons.person_outline, fontSize: 13.5),
      if (titleType == 2) ...[
        const SizedBox(height: 8),
        PosField(controller: titleTaxCtl, label: '单位税号', hint: '15-20 位大写字母或数字', icon: Icons.corporate_fare, fontSize: 13.5),
      ],
      const SizedBox(height: 8),
      PosField(controller: emailCtl, label: '接收邮箱（选填）', hint: '票通自动发送电子发票到邮箱', icon: Icons.mail_outline, fontSize: 13.5),
      const SizedBox(height: 6),
      const Text('整单开一张数电普通发票；发票抬头可保存后在小程序/票通平台复用。',
          style: TextStyle(fontSize: 12, color: PosTheme.textHint)),
      const SizedBox(height: 14),
      BigButton(submitting ? '提交中…' : '提交开票', onTap: submitting ? null : _submit, height: 46),
    ]);
  }

  Widget _segTitleType() {
    return Row(children: [
      _segBtn('个人抬头', titleType == 1, () => setState(() => titleType = 1)),
      const SizedBox(width: 10),
      _segBtn('企业抬头', titleType == 2, () => setState(() => titleType = 2)),
    ]);
  }

  Widget _segBtn(String text, bool on, VoidCallback onTap) {
    return Expanded(
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(10),
        child: Container(
          height: 40,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? PosTheme.tint : PosTheme.bg,
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: on ? PosTheme.accentLive : PosTheme.line),
          ),
          child: Text(text,
              style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: on ? FontWeight.w700 : FontWeight.w500,
                  color: on ? PosTheme.accentLive : PosTheme.textSub)),
        ),
      ),
    );
  }

  /// 开票中
  Widget _inProgressView() {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 18),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const SizedBox(width: 34, height: 34, child: CircularProgressIndicator(strokeWidth: 2.6)),
        const SizedBox(height: 14),
        const Text('开票中，票通平台处理稍需要时间…', style: TextStyle(fontSize: 14, color: PosTheme.textSub)),
        const SizedBox(height: 14),
        OutlinedButton.icon(
          onPressed: _refresh,
          icon: const Icon(Icons.refresh, size: 17),
          label: const Text('刷新结果', style: TextStyle(fontSize: 13.5)),
        ),
      ]),
    );
  }

  /// 已开票
  Widget _successView() {
    final l = log ?? {};
    final eleNo = '${l['electronic_no'] ?? ''}';
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Container(
          width: 38, height: 38,
          decoration: BoxDecoration(color: PosTheme.green.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(19)),
          child: const Icon(Icons.check_circle, color: PosTheme.green, size: 24),
        ),
        const SizedBox(width: 10),
        const Text('开票成功', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: PosTheme.green)),
      ]),
      const SizedBox(height: 14),
      _kv('数电发票号', eleNo),
      if ('${l['invoice_no'] ?? ''}'.isNotEmpty) _kv('发票号码', '${l['invoice_no']}'),
      if ('${l['invoice_date'] ?? ''}'.isNotEmpty) _kv('开票日期', '${l['invoice_date']}'),
      if ('${l['title_name'] ?? ''}'.isNotEmpty) _kv('抬头', '${l['title_name']}'),
      _kv('抬头类型', '${l['title_type'] ?? 1}' == '2' ? '单位' : '个人'),
      const SizedBox(height: 12),
      Row(children: [
        Expanded(
          child: OutlinedButton.icon(
            onPressed: () {
              Clipboard.setData(ClipboardData(text: eleNo));
              toast(context, '数电发票号已复制');
            },
            icon: const Icon(Icons.copy, size: 16),
            label: const Text('复制发票号', style: TextStyle(fontSize: 13)),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: OutlinedButton.icon(
            onPressed: _red,
            style: OutlinedButton.styleFrom(foregroundColor: PosTheme.red, side: BorderSide(color: PosTheme.red.withValues(alpha: 0.5))),
            icon: const Icon(Icons.undo, size: 16),
            label: const Text('全额冲红', style: TextStyle(fontSize: 13)),
          ),
        ),
      ]),
      if ('${l['qr_code'] ?? ''}'.isNotEmpty) ...[
        const SizedBox(height: 12),
        const Center(
          child: Text('开票二维码（扫码查看/下载电子发票）',
              style: TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
        ),
        const SizedBox(height: 8),
        Center(
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: PosTheme.line),
            ),
            child: QrImageView(
              data: '${l['qr_code']}',
              size: 150,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _printBill,
          icon: const Icon(Icons.print, size: 16),
          label: const Text('打印结账单（含开票二维码）', style: TextStyle(fontSize: 13)),
        ),
      ],
    ]);
  }

  /// 打印结账单（v3.3.296j）：补打订单小票并带开票二维码
  /// USB 优先（桌面主力）→ 蓝牙兜底 → 云打印
  Future<void> _printBill() async {
    final qr = '${log?['qr_code'] ?? ''}'.trim();
    if (qr.isEmpty) {
      toast(context, '暂无开票二维码', error: true);
      return;
    }
    final ticket = CloudPrinter.orderTicket(widget.order, fapiaoQr: qr);
    loadingDialog(context, '正在打印…');
    try {
      var sent = false;
      if (UsbPrinter.supported && await UsbPrinter.enabled()) {
        final p = await UsbPrinter.selectedPrinter();
        if (p != null) {
          final spec = await UsbPrinter.currentSpec();
          await UsbPrinter.printTicket(p, ticket,
              paperWidth: spec['width'] as int,
              mode: spec['mode'] as String,
              textW: spec['textW'] as int?,
              offsetCols: spec['offsetCols'] as int? ?? 0);
          sent = true;
          if (mounted) {
            Navigator.pop(context); // 关 loading
            toast(context, 'USB 打印已发送（${spec['label']}）');
          }
        }
      }
      if (!sent && await BtPrinter.tryPrint(ticket)) {
        if (mounted) {
          Navigator.pop(context);
          toast(context, '蓝牙打印已发送');
        }
        sent = true;
      }
      if (!sent) {
        await CloudPrinter.printManual(ticket);
        if (mounted) {
          Navigator.pop(context);
          toast(context, '云打印已发送');
        }
      }
    } catch (e) {
      if (mounted) {
        Navigator.pop(context);
        toast(context, '打印失败：$e', error: true);
      }
    }
  }

  /// 失败
  Widget _failView() {
    final msg = '${log?['err_msg'] ?? statusMsg}';
    final isAuth = '${log?['err_code'] ?? ''}' == '3999';
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Container(
          width: 38, height: 38,
          decoration: BoxDecoration(color: PosTheme.red.withValues(alpha: 0.10), borderRadius: BorderRadius.circular(19)),
          child: const Icon(Icons.error_outline, color: PosTheme.red, size: 24),
        ),
        const SizedBox(width: 10),
        const Text('开票失败', style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w700, color: PosTheme.red)),
      ]),
      const SizedBox(height: 12),
      Text(msg.isEmpty ? '未知原因，请稍后重试' : msg, style: const TextStyle(fontSize: 13.5, color: PosTheme.textSub)),
      if (isAuth) ...[
        const SizedBox(height: 8),
        const Text('用法定代表人微信关注「票通云服务」公众号 → 数电认证 → 完成登录与扫脸认证。',
            style: TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
      ],
      const SizedBox(height: 14),
      BigButton('重新开票', onTap: () => setState(() => status = -1), height: 46),
    ]);
  }

  /// 已冲红
  Widget _redView() {
    final l = log ?? {};
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _kv('状态', statusMsg.isEmpty ? '已冲红' : statusMsg),
      if ('${l['electronic_no'] ?? ''}'.isNotEmpty) _kv('原数电发票号', '${l['electronic_no']}'),
      if ('${l['err_msg'] ?? ''}'.isNotEmpty) _kv('说明', '${l['err_msg']}'),
      const SizedBox(height: 10),
      const Text('冲红后原发票作废，顾客侧收到的蓝票不再有效。', style: TextStyle(fontSize: 12, color: PosTheme.textHint)),
    ]);
  }

  Widget _kv(String k, String v) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 92, child: Text(k, style: const TextStyle(fontSize: 13, color: PosTheme.textHint))),
        Expanded(child: Text(v, style: const TextStyle(fontSize: 13, color: PosTheme.textMain, fontWeight: FontWeight.w600))),
      ]),
    );
  }
}
