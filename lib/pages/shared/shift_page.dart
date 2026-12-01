import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/api.dart';
import '../../core/bt_printer.dart';
import '../../core/cloud_printer.dart';
import '../../core/print_prefs.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../core/usb_printer.dart';
import '../../ui/cart_line_dialog.dart';
import '../../ui/widgets.dart';

/// 交班页（零售/餐饮共用，v3.3.293e 对账仪表盘版式）：
/// 左栏 = 总营业额头图（随主题配色，扫码/现金/会员收款+现金/扫码充值五块） + 店内收款三列
///   + 会员充值 + 优惠与调整（退款只显示笔数+总额） + 分时营业额
/// 右栏 = 现金对账（备付金/应有现金/实点现金差异联动） + 交班信息 + 交班单打印
class ShiftPage extends StatefulWidget {
  const ShiftPage({super.key});
  @override
  State<ShiftPage> createState() => _ShiftPageState();
}

class _ShiftPageState extends State<ShiftPage> {
  Map stats = {};
  double refundAmount = 0;
  int refundCount = 0;
  double refundCashAmt = 0; // 当天现金退款（现金对账口径）
  // 挂账统计（v3.3.157）：餐饮版
  double gzUnsettled = 0;   // 未核销（待收）总额
  int gzUnsettledCount = 0;
  double gzSettled = 0;     // 今日已核销总额
  int gzSettledCount = 0;
  // 今日充值统计（v3.3.173）：收银端充值（现金+付款码）
  int czCount = 0;
  double czCash = 0;
  double czScan = 0;
  // 当天现金抹零统计（v3.3.239）
  double mollenTotal = 0;
  int mollenCount = 0;
  int wholeRateCount = 0; // 当天整单折扣笔数（v3.3.246）
  double wholeRateTotal = 0;
  int repriceCount = 0; // 当天整单改价笔数（v3.3.246）
  double repriceTotal = 0;
  // 今日用券统计（v3.3.292g）
  int couponCount = 0;
  double couponTotal = 0;
  // 分时营业额（v3.3.293d）：当天订单按小时累计（wx_order，客户端计算）
  List<double> hourlyRevenue = List.filled(24, 0);
  // 分时收款三口径（v3.3.293e）：店内收款折线图数据源
  List<double> hourlyScan = List.filled(24, 0);
  List<double> hourlyCash = List.filled(24, 0);
  List<double> hourlyVip = List.filled(24, 0);
  // 备付金（v3.3.239）：放在钱箱的起始现金，本机可改，交班小票打印
  double pettyCash = 0;
  // 实点现金（v3.3.293d）：收银员钱箱实点输入，仅本机会话内，不落库
  final TextEditingController _countedCtrl = TextEditingController();
  double? countedCash;

  /// 备付金存储 key（按商户隔离，本机独立——钱箱实物在哪台机器就记在哪台）
  String get _pettyKey => 'shift_petty_cash_${Session.wenxunId}';

  /// 钱箱金额 = 备付金 + 今日现金收款 + 今日现金充值 - 今日现金退款
  double get drawerCash {
    final v = pettyCash + xianjin + czCash - refundCashAmt;
    return v < 0 ? 0 : v;
  }

  // 当日收款三口径
  double get xianjin => double.tryParse('${stats['xianjin']}') ?? 0;
  double get saoma => double.tryParse('${stats['saoma']}') ?? 0;
  double get vip => double.tryParse('${stats['vip']}') ?? 0;

  bool loading = true;
  String? error;
  bool cloudOn = true;   // 云打印开关（设置 → 云打印机）
  bool usbOn = false;    // USB 打印开关（设置 → USB小票打印机）

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _countedCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() { loading = true; error = null; });
    try {
      final s = await Api.shiftStats(Session.staffId);
      // 当天退款统计与明细（客户端计算，避免后端改动）
      var ra = 0.0;
      var rc = 0;
      var cashR = 0.0; // 当天现金退款
      var molT = 0.0;
      var molC = 0;
      var wRateT = 0.0; var wRateC = 0;
      var wRepT = 0.0; var wRepC = 0;
      final hourly = List<double>.filled(24, 0); // 分时营业额
      final hScan = List<double>.filled(24, 0);
      final hCash = List<double>.filled(24, 0);
      final hVip = List<double>.filled(24, 0);
      final ro = <Map>[];
      try {
        final now = DateTime.now();
        final today =
            '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
        void addIfToday(Map o, String time, String amountKey) {
          if (!time.startsWith(today)) return;
          final amt = double.tryParse('${o[amountKey]}') ?? 0;
          if (amt <= 0) return;
          rc++;
          ra += amt;
          ro.add(o);
        }

        // 来源1：小程序订单退款 + 抹零/整单折扣/分时营业额
        try {
          final orders = await Api.ordersAll(Session.wenxunId);
          for (final o in orders) {
            final ct = '${o['create_time'] ?? ''}';
            if (ct.startsWith(today)) {
              // 分时营业额：当天订单按小时累计（v3.3.293d），并按支付方式拆分（v3.3.293e 折线图）
              if (ct.length >= 13) {
                final hr = int.tryParse(ct.substring(11, 13));
                if (hr != null && hr >= 0 && hr < 24) {
                  final amt = double.tryParse('${o['total'] ?? 0}') ?? 0;
                  hourly[hr] += amt;
                  final pm = '${o['payment_method'] ?? ''}';
                  if (pm.contains('现金')) {
                    hCash[hr] += amt;
                  } else if (pm.contains('会员')) {
                    hVip[hr] += amt;
                  } else {
                    hScan[hr] += amt;
                  }
                }
              }
              // 当天现金抹零累计（wx_order.quiling）
              final m = double.tryParse('${o['quiling'] ?? 0}') ?? 0;
              if (m > 0) {
                molT += m;
                molC++;
              }
              // 当天整单折扣/改价累计（wx_order.whole_discount_*）
              final w = double.tryParse('${o['whole_discount_amount'] ?? 0}') ?? 0;
              if (w > 0) {
                if ((double.tryParse('${o['whole_discount_rate'] ?? 0}') ?? 0) > 0) {
                  wRateT += w;
                  wRateC++;
                } else {
                  wRepT += w;
                  wRepC++;
                }
              }
            }
            if ('${o['refund_status']}' != '2') continue;
            addIfToday(o, '${o['refund_time'] ?? o['update_time'] ?? ''}', 'refund_amount');
          }
        } catch (_) {}

        // 来源2：堂食/收银统一退款记录（wx_refund，status=2 退款成功）
        try {
          final refunds = await Api.refundList(Session.wenxunId);
          for (final o in refunds) {
            if ('${o['status']}' != '2') continue;
            addIfToday(o, '${o['update_time'] ?? o['create_time'] ?? ''}', 'refund_amount');
          }
        } catch (_) {}

        // 退款按支付方式拆分（现金对账用：现金退款影响钱箱，扫码/会员退回原路）
        for (final o in ro) {
          final amt = double.tryParse('${o['refund_amount']}') ?? 0;
          if ('${o['payment_method'] ?? ''}'.contains('现金')) {
            cashR += amt;
          }
        }
      } catch (_) {}
      // 挂账统计（餐饮版，v3.3.157）
      var gzU = 0.0, gzUC = 0, gzS = 0.0, gzSC = 0;
      if (Session.hangye == 2) {
        try {
          final now = DateTime.now();
          final today =
              '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
          final gz = await Api.guazhangLst();
          for (final raw in (gz['list'] ?? const []) as List) {
            final m = Map<String, dynamic>.from(raw as Map);
            final amt = double.tryParse('${m['amount']}') ?? 0;
            if (amt <= 0) continue;
            if ('${m['status']}' == '1') {
              if ('${m['settle_time'] ?? ''}'.startsWith(today)) {
                gzS += amt;
                gzSC++;
              }
            } else {
              gzU += amt;
              gzUC++;
            }
          }
        } catch (_) {}
      }
      // 今日充值统计（v3.3.173）
      var czC = 0;
      var czCa = 0.0;
      var czSc = 0.0;
      try {
        final cz = await Api.chongzhiStats(Session.wenxunId);
        czC = int.tryParse('${cz['count']}') ?? 0;
        czCa = double.tryParse('${cz['cash']}') ?? 0;
        czSc = double.tryParse('${cz['scan']}') ?? 0;
      } catch (_) {}
      // 今日用券统计（v3.3.292g）
      var cpC = 0;
      var cpT = 0.0;
      try {
        final cp = await Api.couponToday(Session.wenxunId);
        cpC = cp['count'] as int;
        cpT = cp['amount'] as double;
      } catch (_) {}
      if (!mounted) return;
      final cOn = await CloudPrinter.enabled();
      final uOn = UsbPrinter.supported && await UsbPrinter.enabled();
      final prefs = await SharedPreferences.getInstance();
      final petty = prefs.getDouble(_pettyKey) ?? 0;
      if (!mounted) return;
      setState(() {
        stats = s;
        refundAmount = ra;
        refundCount = rc;
        refundCashAmt = cashR;
        gzUnsettled = gzU;
        gzUnsettledCount = gzUC;
        gzSettled = gzS;
        gzSettledCount = gzSC;
        czCount = czC;
        czCash = czCa;
        czScan = czSc;
        mollenTotal = molT;
        mollenCount = molC;
        couponCount = cpC;
        couponTotal = cpT;
        wholeRateTotal = wRateT;
        wholeRateCount = wRateC;
        repriceTotal = wRepT;
        repriceCount = wRepC;
        hourlyRevenue = hourly;
        hourlyScan = hScan;
        hourlyCash = hCash;
        hourlyVip = hVip;
        pettyCash = petty;
        cloudOn = cOn;
        usbOn = uOn;
        loading = false;
      });
    } on ApiError catch (e) {
      if (!mounted) return;
      setState(() { loading = false; error = e.message; });
    }
  }

  String get _shiftTicket => CloudPrinter.shiftReceipt(
        zongyingye: double.tryParse('${stats['zongyingye']}') ?? 0,
        bishu: double.tryParse('${stats['bishu']}') ?? 0,
        vip: vip,
        xianjin: xianjin,
        saoma: saoma,
        refundAmount: refundAmount,
        refundCount: refundCount,
        gzUnsettled: gzUnsettled,
        gzUnsettledCount: gzUnsettledCount,
        gzSettled: gzSettled,
        gzSettledCount: gzSettledCount,
        czCount: czCount,
        czCash: czCash,
        czScan: czScan,
        mollenTotal: mollenTotal,
        mollenCount: mollenCount,
        wholeRateTotal: wholeRateTotal,
        wholeRateCount: wholeRateCount,
        repriceTotal: repriceTotal,
        repriceCount: repriceCount,
        couponTotal: couponTotal,
        couponCount: couponCount,
        pettyCash: pettyCash,
        drawerCash: drawerCash,
      );

  /// 修改备付金（v3.3.239）
  Future<void> _editPetty() async {
    final v = await showNumberPad(
      context,
      title: '修改备付金',
      hint: '放在钱箱里的起始现金（如早上放的 ¥200 找零金），清空后确定即清零',
      initial: pettyCash > 0 ? Fmt.money(pettyCash) : '',
      decimal: true,
      prefix: '¥',
      allowZero: true,
    );
    if (v == null || !mounted) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_pettyKey, v);
    setState(() => pettyCash = v);
    if (mounted) toast(context, '备付金已保存');
  }

  /// 云打印交班单
  Future<void> _cloudPrintShift() async {
    if (!await PrintPrefs.on('shift')) {
      toast(context, '交班单打印已关闭（设置 → 小票打印设置）');
      return;
    }
    loadingDialog(context, '发送交班单到云打印机…');
    try {
      await CloudPrinter.printCloud(_shiftTicket);
      if (!mounted) return;
      Navigator.pop(context);
      toast(context, '交班单已发送云打印');
    } on ApiError catch (e) {
      if (mounted) Navigator.pop(context);
      if (mounted) toast(context, e.message, error: true);
    } catch (e) {
      if (mounted) Navigator.pop(context);
      if (mounted) toast(context, '云打印失败：$e', error: true);
    }
  }

  /// USB 打印交班单
  Future<void> _usbPrintShift() async {
    if (!await PrintPrefs.on('shift')) {
      toast(context, '交班单打印已关闭（设置 → 小票打印设置）');
      return;
    }
    if (UsbPrinter.supported && await UsbPrinter.enabled()) {
      final p = await UsbPrinter.selectedPrinter();
      if (p == null) {
        toast(context, '请先到「设置 → USB小票打印机」选择打印机', error: true);
        return;
      }
      final spec = await UsbPrinter.currentSpec();
      loadingDialog(context, 'USB 打印交班单…');
      try {
        await UsbPrinter.printTicket(p, _shiftTicket,
            paperWidth: spec['width'] as int,
            mode: spec['mode'] as String,
            textW: spec['textW'] as int?,
            offsetCols: spec['offsetCols'] as int? ?? 0);
        if (!mounted) return;
        Navigator.pop(context);
        toast(context, '交班单已发送 USB 打印');
      } on ApiError catch (e) {
        if (mounted) Navigator.pop(context);
        if (mounted) toast(context, e.message, error: true);
      } catch (e) {
        if (mounted) Navigator.pop(context);
        if (mounted) toast(context, 'USB 打印失败：$e', error: true);
      }
      return;
    }
    // 蓝牙兜底（v3.3.185）
    try {
      final ok = await BtPrinter.tryPrint(_shiftTicket);
      if (ok) {
        if (mounted) toast(context, '交班单已发送蓝牙打印');
        return;
      }
    } on ApiError catch (e) {
      if (mounted) toast(context, e.message, error: true);
      return;
    } catch (e) {
      if (mounted) toast(context, '蓝牙打印失败：$e', error: true);
      return;
    }
    toast(context, '请先到「设置 → USB打印」或「设置 → 蓝牙打印」启用打印机', error: true);
  }

  // ═══════════ UI ═══════════

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      PageHeader('交接班', actions: [
        OutlinedButton.icon(
          onPressed: _load,
          style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 13, horizontal: 16), foregroundColor: PosTheme.accent, side: const BorderSide(color: PosTheme.accent)),
          icon: const Icon(Icons.refresh, size: 18),
          label: const Text('刷新'),
        ),
      ]),
      Expanded(
        child: loading
            ? const Center(child: CircularProgressIndicator(color: PosTheme.accent))
            : error != null
                ? Center(child: Text(error!, style: const TextStyle(color: PosTheme.red)))
                : SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(24, 4, 24, 24),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      // ---------- 左栏 ----------
                      Expanded(
                        flex: 7,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          _hero(),
                          const SizedBox(height: 16),
                          _payCard(),
                          const SizedBox(height: 16),
                          if (czCount > 0) ...[
                            _rechargeCard(),
                            const SizedBox(height: 16),
                          ],
                          if (Session.hangye == 2) ...[
                            _diningCard(),
                            const SizedBox(height: 16),
                          ],
                          _discountCard(),
                          const SizedBox(height: 16),
                          _hourlyCard(),
                        ]),
                      ),
                      const SizedBox(width: 16),
                      // ---------- 右栏 ----------
                      SizedBox(
                        width: 360,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          _cashCard(),
                          const SizedBox(height: 16),
                          _infoCard(),
                          const SizedBox(height: 16),
                          _printCard(),
                        ]),
                      ),
                    ]),
                  ),
      ),
    ]);
  }

  // ---------- 总营业额头图（随主题配色，v3.3.293e） ----------
  Widget _hero() {
    final total = double.tryParse('${stats['zongyingye']}') ?? 0;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        gradient: LinearGradient(colors: [
          PosTheme.accent.withOpacity(0.10),
          PosTheme.accent.withOpacity(0.03),
        ]),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: PosTheme.accent.withOpacity(0.16)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('本班次总营业额', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: PosTheme.textSub)),
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text('¥', style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: PosTheme.accent.withOpacity(0.65))),
          ),
          const SizedBox(width: 3),
          Text(Fmt.money(total),
              style: const TextStyle(fontSize: 40, fontWeight: FontWeight.w800, color: PosTheme.accent, letterSpacing: -1)),
        ]),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(child: _heroTile('扫码合计（收款+充值）', '¥${Fmt.money(saoma + czScan)}', color: PosTheme.green)),
          const SizedBox(width: 10),
          Expanded(child: _heroTile('现金合计（收款+充值）', '¥${Fmt.money(xianjin + czCash)}', color: PosTheme.amber)),
          const SizedBox(width: 10),
          Expanded(child: _heroTile('会员消费', '¥${Fmt.money(vip)}', color: PosTheme.blue)),
        ]),
      ]),
    );
  }

  Widget _heroTile(String label, String value, {Color color = PosTheme.textMain}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 11),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: PosTheme.line),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: const TextStyle(fontSize: 11.5, color: PosTheme.textSub), maxLines: 1, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 6),
        Text(value, style: TextStyle(fontSize: 15.5, fontWeight: FontWeight.w800, color: color), maxLines: 1, overflow: TextOverflow.ellipsis),
      ]),
    );
  }

  // ---------- 店内收款（三口径分时折线图，v3.3.293e） ----------
  Widget _payCard() {
    final sum = xianjin + saoma + vip;
    final hasData = hourlyScan.any((v) => v > 0.004) ||
        hourlyCash.any((v) => v > 0.004) ||
        hourlyVip.any((v) => v > 0.004);
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Text('店内收款', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(width: 6),
          const Text('分时', style: TextStyle(fontSize: 11, color: PosTheme.textHint)),
          const Spacer(),
          Text('合计 ¥${Fmt.money(sum)}', style: const TextStyle(fontSize: 13, color: PosTheme.textSub)),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          Expanded(child: _payTotalDot(PosTheme.green, '扫码收款', saoma)),
          const SizedBox(width: 8),
          Expanded(child: _payTotalDot(PosTheme.amber, '现金收款', xianjin)),
          const SizedBox(width: 8),
          Expanded(child: _payTotalDot(PosTheme.blue, '会员消费', vip)),
        ]),
        const SizedBox(height: 14),
        SizedBox(
          height: 190,
          child: hasData
              ? CustomPaint(
                  painter: _PayLineChart([
                    _PaySeries('扫码收款', PosTheme.green, hourlyScan),
                    _PaySeries('现金收款', PosTheme.amber, hourlyCash),
                    _PaySeries('会员消费', PosTheme.blue, hourlyVip),
                  ]),
                  size: Size.infinite,
                )
              : const Center(child: Text('今天暂无收款数据', style: TextStyle(fontSize: 12.5, color: PosTheme.textHint))),
        ),
      ]),
    );
  }

  Widget _payTotalDot(Color c, String label, double amount) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      decoration: BoxDecoration(color: PosTheme.bg, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: c, shape: BoxShape.circle)),
        const SizedBox(width: 7),
        Flexible(child: Text(label, style: const TextStyle(fontSize: 11.5, color: PosTheme.textSub), maxLines: 1, overflow: TextOverflow.ellipsis)),
        const Spacer(),
        Text('¥${Fmt.money(amount)}', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: c), maxLines: 1, overflow: TextOverflow.ellipsis),
      ]),
    );
  }

  // ---------- 会员充值 ----------
  Widget _rechargeCard() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Text('会员充值', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(width: 8),
          Text('$czCount 笔', style: const TextStyle(fontSize: 12, color: PosTheme.textHint)),
          const Spacer(),
          Text('合计 ¥${Fmt.money(czCash + czScan)}', style: const TextStyle(fontSize: 13, color: PosTheme.textSub)),
        ]),
        const SizedBox(height: 4),
        _kvRow(Icons.payments_outlined, PosTheme.amber, '现金充值', '¥${Fmt.money(czCash)}'),
        _kvRow(Icons.qr_code_2_rounded, PosTheme.green, '扫码充值', '¥${Fmt.money(czScan)}'),
      ]),
    );
  }

  Widget _kvRow(IconData icon, Color c, String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: Row(children: [
        Container(
          width: 26, height: 26,
          decoration: BoxDecoration(color: c.withOpacity(0.12), borderRadius: BorderRadius.circular(7)),
          child: Icon(icon, color: c, size: 15),
        ),
        const SizedBox(width: 10),
        Text(label, style: const TextStyle(fontSize: 13, color: PosTheme.textSub)),
        const Spacer(),
        Text(value, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
      ]),
    );
  }

  // ---------- 餐饮版：堂食构成 + 挂账 ----------
  Widget _diningCard() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('餐饮构成', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        if ((double.tryParse('${stats['canyin']}') ?? 0) > 0 || (double.tryParse('${stats['lingshou']}') ?? 0) > 0) ...[
          _kvRow(Icons.restaurant, const Color(0xFFF97316), '开台营业额', '¥${Fmt.money(stats['canyin'])}'),
          _kvRow(Icons.storefront_outlined, PosTheme.green, '堂食营业额', '¥${Fmt.money(stats['lingshou'])}'),
        ],
        if (gzUnsettledCount > 0 || gzSettledCount > 0) ...[
          _kvRow(Icons.receipt_long_outlined, PosTheme.red, '挂账未核销（$gzUnsettledCount 笔）', '¥${Fmt.money(gzUnsettled)}'),
          _kvRow(Icons.verified_outlined, PosTheme.green, '今日已核销（$gzSettledCount 笔）', '¥${Fmt.money(gzSettled)}'),
        ],
      ]),
    );
  }

  // ---------- 优惠与调整 ----------
  Widget _discountCard() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Text('优惠与调整', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const Spacer(),
          Text('优惠合计 −¥${Fmt.money(couponTotal + mollenTotal + wholeRateTotal + repriceTotal)}',
              style: const TextStyle(fontSize: 12, color: PosTheme.textHint)),
        ]),
        const SizedBox(height: 14),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _adjCol(Icons.confirmation_number_outlined, const Color(0xFFF97316), '优惠券', couponTotal, '$couponCount 张')),
          Expanded(child: _adjCol(Icons.savings_outlined, PosTheme.green, '抹零', mollenTotal, '$mollenCount 笔')),
          Expanded(child: _adjCol(Icons.percent, const Color(0xFFE5484D), '整单优惠', wholeRateTotal + repriceTotal, '${wholeRateCount + repriceCount} 笔')),
          Expanded(child: _adjCol(Icons.assignment_return_outlined, PosTheme.red, '退款', refundAmount, '$refundCount 笔')),
        ]),
      ]),
    );
  }

  Widget _adjCol(IconData icon, Color c, String label, double amount, String sub) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
          width: 26, height: 26,
          decoration: BoxDecoration(color: c.withOpacity(0.12), borderRadius: BorderRadius.circular(7)),
          child: Icon(icon, color: c, size: 15),
        ),
        const SizedBox(width: 7),
        Flexible(child: Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis)),
      ]),
      const SizedBox(height: 9),
      Text('−¥${Fmt.money(amount)}', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: amount > 0 ? c : PosTheme.textMain)),
      const SizedBox(height: 4),
      Text(sub, style: const TextStyle(fontSize: 11, color: PosTheme.textHint)),
    ]);
  }

  // ---------- 分时营业额 ----------
  Widget _hourlyCard() {
    final total = double.tryParse('${stats['zongyingye']}') ?? 0;
    final entries = <MapEntry<int, double>>[];
    for (var h = 0; h < 24; h++) {
      if (hourlyRevenue[h] > 0.004) entries.add(MapEntry(h, hourlyRevenue[h]));
    }
    final maxV = entries.isEmpty ? 0.0 : entries.map((e) => e.value).reduce((a, b) => a > b ? a : b);
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Text('分时营业额', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const Spacer(),
          Text('合计 ¥${Fmt.money(total)}', style: const TextStyle(fontSize: 12, color: PosTheme.textHint)),
        ]),
        const SizedBox(height: 18),
        if (entries.isEmpty)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Text('今天暂无营业数据', style: TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
          )
        else
          SizedBox(
            height: 172,
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              for (final e in entries)
                Expanded(child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 3),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Text(Fmt.money(e.value),
                        style: TextStyle(fontSize: 9, color: e.value == maxV ? PosTheme.accent : PosTheme.textHint, fontWeight: e.value == maxV ? FontWeight.w700 : FontWeight.w400),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    const SizedBox(height: 4),
                    Container(
                      height: 18 + (e.value / maxV) * 100,
                      decoration: BoxDecoration(
                        gradient: e.value == maxV
                            ? const LinearGradient(colors: [Color(0xFF2FBF9F), Color(0xFF0E7C6B)], begin: Alignment.topCenter, end: Alignment.bottomCenter)
                            : null,
                        color: e.value == maxV ? null : const Color(0xFFCFE3DD),
                        borderRadius: const BorderRadius.vertical(top: Radius.circular(6)),
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text('${e.key}时', style: const TextStyle(fontSize: 10, color: PosTheme.textHint)),
                  ]),
                )),
            ]),
          ),
      ]),
    );
  }

  // ---------- 右栏：现金对账 ----------
  Widget _cashCard() {
    final diff = countedCash == null ? null : countedCash! - drawerCash;
    final hasDiff = diff != null && diff.abs() > 0.004;
    final over = hasDiff && diff > 0;
    final short = hasDiff && diff < 0;
    final pillColor = diff == null ? PosTheme.textHint : (short ? PosTheme.red : (over ? const Color(0xFFA9660A) : PosTheme.green));
    final pillBg = diff == null ? PosTheme.bg : (short ? const Color(0xFFFBEDEF) : (over ? const Color(0xFFFCF2E2) : const Color(0xFFE6F3F0)));
    final pillLabel = diff == null ? '待实点' : (short ? '短款' : (over ? '长款' : '无差异'));
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Text('现金对账', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const Spacer(),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: pillBg, borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(diff == null ? Icons.info_outline : (hasDiff ? Icons.error_outline : Icons.check_circle), size: 13, color: pillColor),
              const SizedBox(width: 5),
              Text(pillLabel, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600, color: pillColor)),
            ]),
          ),
        ]),
        const SizedBox(height: 12),
        // 备付金（点击修改）
        InkWell(
          onTap: _editPetty,
          borderRadius: BorderRadius.circular(10),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              const Text('开班备付金', style: TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
              const Icon(Icons.edit, size: 12, color: PosTheme.textHint),
              const Spacer(),
              Text('¥${Fmt.money(pettyCash)}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            const Text('现金收款', style: TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
            const Spacer(),
            Text('+¥${Fmt.money(xianjin)}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            const Text('现金充值', style: TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
            const Spacer(),
            Text('+¥${Fmt.money(czCash)}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Row(children: [
            const Text('现金退款', style: TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
            const Spacer(),
            Text('−¥${Fmt.money(refundCashAmt)}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600, color: PosTheme.red)),
          ]),
        ),
        Container(height: 1, color: PosTheme.line),
        const SizedBox(height: 12),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          const Text('应有现金', style: TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
          const Spacer(),
          Text('¥${Fmt.money(drawerCash)}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: PosTheme.amber)),
        ]),
        const SizedBox(height: 14),
        const Text('实点现金', style: TextStyle(fontSize: 12, color: PosTheme.textHint)),
        const SizedBox(height: 6),
        TextField(
          controller: _countedCtrl,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800),
          decoration: InputDecoration(
            hintText: '清点钱箱后输入',
            hintStyle: const TextStyle(fontSize: 13, color: PosTheme.textHint, fontWeight: FontWeight.w400),
            prefixText: '¥ ',
            prefixStyle: const TextStyle(fontSize: 14, color: PosTheme.textHint),
            filled: true,
            fillColor: PosTheme.bg,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: PosTheme.line)),
            focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: const BorderSide(color: PosTheme.accent, width: 1.4)),
          ),
          onChanged: (v) => setState(() => countedCash = double.tryParse(v)),
        ),
        const SizedBox(height: 12),
        Row(children: [
          const Text('差异', style: TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
          const Spacer(),
          Text(
            diff == null ? '—' : '${hasDiff ? (over ? '+' : '−') : ''}¥${Fmt.money(diff.abs())}',
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: diff == null ? PosTheme.textHint : (short ? PosTheme.red : (over ? const Color(0xFFA9660A) : PosTheme.green)),
            ),
          ),
        ]),
        const SizedBox(height: 6),
        Text(
          diff == null
              ? '输入钱箱实点金额，系统自动算差异'
              : hasDiff
                  ? (over ? '钱箱现金多于应有金额，请核对收款与找零记录' : '钱箱现金少于应有金额，请核对退款与找零记录')
                  : '实点金额与应有现金一致，可直接交班',
          style: const TextStyle(fontSize: 11, color: PosTheme.textHint, height: 1.5),
        ),
      ]),
    );
  }

  // ---------- 右栏：交班信息 ----------
  Widget _infoCard() {
    final now = DateTime.now();
    final dateLabel = '${now.year}年${now.month}月${now.day}日';
    Widget row(String k, String v, {bool mono = false}) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Text(k, style: const TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
          const Spacer(),
          Text(v, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, fontFamily: mono ? 'monospace' : null)),
        ]),
      );
    }
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('交班信息', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        row('收银员', Session.staffName),
        row('角色', Session.roleName),
        row('门店', Session.shopName),
        row('日期', dateLabel),
        row('当班开始', Session.shiftStart, mono: true),
      ]),
    );
  }

  // ---------- 右栏：打印 ----------
  Widget _printCard() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (cloudOn)
          BigButton('云打印交班单', onTap: _cloudPrintShift, height: 50),
        if (cloudOn && usbOn) const SizedBox(height: 9),
        if (usbOn)
          BigButton('USB打印交班单', onTap: _usbPrintShift,
              color: const Color(0xFFF2F3F7), textColor: PosTheme.textSub,
              height: cloudOn ? 46 : 50),
        if (!cloudOn && !usbOn)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('云打印与 USB 打印均已关闭（设置 → 云打印机 / USB小票打印机），开启后才能打印交班单',
                style: TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
          ),
      ]),
    );
  }
}

/// 店内收款分时折线图数据系列
class _PaySeries {
  final String label;
  final Color color;
  final List<double> values; // 24 小时
  const _PaySeries(this.label, this.color, this.values);
}

/// 店内收款三口径折线图（v3.3.293e）：CustomPainter 实现，无第三方图表依赖
class _PayLineChart extends CustomPainter {
  final List<_PaySeries> series;
  _PayLineChart(this.series);

  @override
  void paint(Canvas canvas, Size size) {
    // 统计有数据的小时范围与最大值
    var start = 24, end = -1;
    var maxV = 0.0;
    for (final s in series) {
      for (var h = 0; h < 24; h++) {
        if (s.values[h] > 0.004) {
          if (h < start) start = h;
          if (h > end) end = h;
        }
        if (s.values[h] > maxV) maxV = s.values[h];
      }
    }
    if (end < start) return;
    // 范围太小时左右各扩 1 小时，避免只剩一个点看不出趋势
    if (end - start < 2) {
      start = (start - 1).clamp(0, 23);
      end = (end + 1).clamp(0, 23);
    }
    const left = 8.0, right = 8.0, top = 16.0, bottom = 22.0;
    final w = size.width - left - right;
    final chartH = size.height - top - bottom;
    double xFor(int hh) => left + (hh - start) / (end - start) * w;
    final yMax = _niceMax(maxV);
    double yFor(double v) => top + (1 - (v / yMax)) * chartH;

    // 横向网格 3 条（顶/中/底）+ 左侧数值标签
    final gridPaint = Paint()
      ..color = const Color(0xFFE3E7ED)
      ..strokeWidth = 1;
    for (final f in const [0.0, 0.5, 1.0]) {
      final y = top + f * chartH;
      canvas.drawLine(Offset(left, y), Offset(size.width - right, y), gridPaint);
      _label(canvas, '¥${_fmtY(yMax * (1 - f))}', Offset(0, y - 6),
          const TextStyle(fontSize: 9, color: Color(0xFFAEB6C2)));
    }
    // x 轴时间标签
    final step = (((end - start) / 6).ceil()).clamp(1, 24);
    for (var h = start; h <= end; h += step) {
      _label(canvas, '$h时', Offset(xFor(h) - 8, size.height - 16),
          const TextStyle(fontSize: 9, color: Color(0xFFAEB6C2)));
    }

    // 三条折线 + 数据点
    for (final s in series) {
      final line = Path();
      var first = true;
      for (var h = start; h <= end; h++) {
        final p = Offset(xFor(h), yFor(s.values[h]));
        first ? line.moveTo(p.dx, p.dy) : line.lineTo(p.dx, p.dy);
        first = false;
      }
      canvas.drawPath(
          line,
          Paint()
            ..color = s.color
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.2
            ..strokeCap = StrokeCap.round
            ..strokeJoin = StrokeJoin.round);
      for (var h = start; h <= end; h++) {
        if (s.values[h] <= 0.004 && maxV > 0) continue;
        final p = Offset(xFor(h), yFor(s.values[h]));
        canvas.drawCircle(p, 3.2, Paint()..color = Colors.white);
        canvas.drawCircle(
            p, 3.2, Paint()..color = s.color..style = PaintingStyle.stroke..strokeWidth = 2);
      }
    }
  }

  double _niceMax(double v) {
    if (v <= 0) return 1;
    final mag = math.pow(10, (math.log(v) / math.ln10).floor()).toDouble();
    final d = v / mag;
    final n = d <= 1 ? 1.0 : d <= 2 ? 2.0 : d <= 5 ? 5.0 : 10.0;
    return n * mag;
  }

  String _fmtY(double v) =>
      v >= 1000 ? '${(v / 1000).toStringAsFixed(v % 1000 == 0 ? 0 : 1)}k' : v.toStringAsFixed(0);

  void _label(Canvas canvas, String text, Offset at, TextStyle style) {
    final tp = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr)
      ..layout();
    tp.paint(canvas, at);
  }

  @override
  bool shouldRepaint(covariant _PayLineChart oldDelegate) => true;
}
