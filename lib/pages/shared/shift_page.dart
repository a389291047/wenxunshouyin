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

/// 交班页（零售/餐饮共用，v3.3.293f 对账仪表盘版式）：
/// 左栏 = 总营业额头图（随主题配色，扫码/现金/会员三块） + 店内收款五线折线图（收款/充值/会员，
///   点击图例切换显隐） + 优惠与退款（抹零+退款） + 餐饮构成（餐饮版）
/// 右栏 = 现金对账（开班备付金/现金收支/钱箱金额） + 交班信息 + 交班单打印
/// 点击打印交班单时自动把本页统计数据提交云端 wx_shift_record 落库（v3.3.293f）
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
  // 分时收款五口径（v3.3.293f）：店内收款折线图（收款与充值拆为独立线）
  List<double> hourlyScan = List.filled(24, 0);
  List<double> hourlyCash = List.filled(24, 0);
  List<double> hourlyVip = List.filled(24, 0);
  List<double> hourlyCzScan = List.filled(24, 0);
  List<double> hourlyCzCash = List.filled(24, 0);
  // 用户点击图例隐藏的线（存系列名）
  final Set<String> hiddenPayLines = {};
  // 当天充值分时合计（v3.3.293e，wx_vip_chongzhika 流水，未退款）
  double flowScanRecharge = 0;
  double flowCashRecharge = 0;
  // 备付金（v3.3.239）：放在钱箱的起始现金，本机可改，交班小票打印
  double pettyCash = 0;
  // 开台统计（v3.3.313b，餐饮版）：就餐中桌台数 + 未结算金额（后端 jintian 返回）
  int kaitaiIng = 0;
  double kaitaiAmount = 0;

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
    super.dispose();
  }

  static String _day(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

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
      // 当天充值合计（流水口径，未退款；v3.3.293e 折线图胶囊用）
      var czFlowS = 0.0;
      var czFlowC = 0.0;
      final hScan = List<double>.filled(24, 0);
      final hCash = List<double>.filled(24, 0);
      final hVip = List<double>.filled(24, 0);
      // 当天充值分时（wx_vip_chongzhika 流水，未退款；独立充值线）
      final czScanH = List<double>.filled(24, 0);
      final czCashH = List<double>.filled(24, 0);
      // 顶部汇总本地计算（v3.3.303）：与折线图同源同口径；
      // 后端 jintian 按 renyuan_id 过滤——店长登录、或其他终端/小程序自助单
      // （renyuan_id=0）对不上号时顶部恒为 0，改为本地按当天订单算
      var zy = 0.0, bs = 0, vipS = 0.0, xj = 0.0, sm = 0.0;
      var statsFromOrders = false;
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

        // 来源1：
        try {
          if (Session.hangye == 2) {
            // v3.3.313 餐饮版：堂食订单在 wx_table_order（下面 wx_order 统计只覆盖零售/小程序单，
            // 餐饮版营业额/笔数/支付方式恒为 0）——拉已结算单（status=1）按 settle_time 归当天，
            // 支付方式按 pay1/2/3 拆桶（组合支付逐笔归桶），抹零=manual_prefer、整单折扣=discount_*
            int p = 1, tp = 1;
            do {
              final r = await Api.diningOrders(Session.wenxunId, p, 50, 1);
              final d = (r['data'] ?? {}) as Map;
              tp = int.tryParse('${d['pages']}') ?? 1;
              for (final raw in ((d['list'] ?? []) as List)) {
                final o = Map<String, dynamic>.from(raw as Map);
                final st = '${o['settle_time'] ?? ''}';
                if (!st.startsWith(today)) continue;
                zy += double.tryParse('${o['final_total'] ?? 0}') ?? 0;
                bs++;
                final h = (st.length >= 13 ? int.tryParse(st.substring(11, 13)) : -1) ?? -1;
                final inH = h >= 0 && h < 24;
                void bucket(String t, double m) {
                  if (m <= 0) return;
                  if (t.contains('现金')) {
                    xj += m;
                    if (inH) hCash[h] += m;
                  } else if (t.contains('会员')) {
                    vipS += m;
                    if (inH) hVip[h] += m;
                  } else if (t == '挂账' || t == '免单') {
                    // 挂账/免单：计营业额但不进现金/会员/扫码收款桶
                  } else {
                    sm += m;
                    if (inH) hScan[h] += m;
                  }
                }

                bucket('${o['pay1_type'] ?? ''}', double.tryParse('${o['pay1_money'] ?? 0}') ?? 0);
                bucket('${o['pay2_type'] ?? ''}', double.tryParse('${o['pay2_money'] ?? 0}') ?? 0);
                bucket('${o['pay3_type'] ?? ''}', double.tryParse('${o['pay3_money'] ?? 0}') ?? 0);
                // 当天抹零（wx_table_order.manual_prefer）
                final mol = double.tryParse('${o['manual_prefer'] ?? 0}') ?? 0;
                if (mol > 0) {
                  molT += mol;
                  molC++;
                }
                // 当天整单折扣（wx_table_order.discount_rate<1 且 discount_amount>0）
                final dr = double.tryParse('${o['discount_rate'] ?? 1}') ?? 1;
                final da = double.tryParse('${o['discount_amount'] ?? 0}') ?? 0;
                if (dr > 0 && dr < 1 && da > 0.004) {
                  wRateT += da;
                  wRateC++;
                }
              }
              p++;
            } while (p <= tp && p <= 40);
            statsFromOrders = true;
          } else {
            // v3.3.293f：拉近 8 天（覆盖现金/会员 7 天退款窗口，退款按 refund_time 归当天），
            // 不再全量拉单；统计口径不变（分时/抹零/折扣仍按 create_time==今天 过滤）
            final s8 = _day(DateTime(now.year, now.month, now.day).subtract(const Duration(days: 8)));
            final orders = await Api.ordersRange(Session.wenxunId, start: s8, end: today);
          for (final o in orders) {
            final ct = '${o['create_time'] ?? ''}';
            if (ct.startsWith(today)) {
              // 顶部汇总累计（与折线图同一批单、同一支付方式口径）
              final a0 = double.tryParse('${o['total'] ?? 0}') ?? 0;
              final p0 = '${o['payment_method'] ?? ''}';
              zy += a0;
              bs++;
              if (p0.contains('现金')) {
                xj += a0;
              } else if (p0.contains('会员')) {
                vipS += a0;
              } else {
                sm += a0;
              }
              // 分时收款三口径：按小时累计并按支付方式拆分（v3.3.293e 折线图）
              if (ct.length >= 13) {
                final hr = int.tryParse(ct.substring(11, 13));
                if (hr != null && hr >= 0 && hr < 24) {
                  final amt = a0;
                  final pm = p0;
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
              final wr = double.tryParse('${o['whole_discount_rate'] ?? 0}') ?? 0;
              if (wr > 0) {
                // 整单折扣：旧后端只写 rate 未写 amount 时，按 原价−实付 补算差额（v3.3.293f）
                final amt = w > 0.004
                    ? w
                    : (double.tryParse('${o['original_total'] ?? 0}') ?? 0) -
                        (double.tryParse('${o['total'] ?? 0}') ?? 0);
                if (amt > 0.004) {
                  wRateT += amt;
                  wRateC++;
                }
              } else if (w > 0) {
                wRepT += w;
                wRepC++;
              }
            }
            if ('${o['refund_status']}' != '2') continue;
            addIfToday(o, '${o['refund_time'] ?? o['update_time'] ?? ''}', 'refund_amount');
          }
          statsFromOrders = true; // 订单拉取成功：顶部汇总用本地计算值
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

        // 来源3：当天会员充值分时（wx_vip_chongzhika 流水，未退款；独立充值线，v3.3.293f）
        try {
          final czl = await Api.chongzhikaList(Session.wenxunId);
          for (final raw in czl) {
            final r = Map<dynamic, dynamic>.from(raw as Map);
            if (int.tryParse('${r['pay_status']}') == 2) continue; // 已退款不计
            final pt = '${r['pay_time'] ?? ''}';
            if (!pt.startsWith(today)) continue;
            final amt = double.tryParse('${r['total']}') ?? 0;
            if (amt <= 0) continue;
            final hr = pt.length >= 13 ? int.tryParse(pt.substring(11, 13)) : null;
            if ('${r['pay_type'] ?? ''}' == 'cash') {
              czFlowC += amt;
              if (hr != null && hr >= 0 && hr < 24) czCashH[hr] += amt;
            } else {
              czFlowS += amt;
              if (hr != null && hr >= 0 && hr < 24) czScanH[hr] += amt;
            }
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
      // 顶部汇总口径（v3.3.303）：订单拉取成功时用本地计算值覆盖后端 jintian
      // （按 renyuan_id 过滤会漏掉店长登录/其他终端/小程序自助单）
      Map<String, dynamic> effStats = Map<String, dynamic>.from(s);
      if (statsFromOrders) {
        effStats['zongyingye'] = zy;
        effStats['bishu'] = bs;
        effStats['vip'] = vipS;
        effStats['xianjin'] = xj;
        effStats['saoma'] = sm;
      }
      final cOn = await CloudPrinter.enabled();
      final uOn = UsbPrinter.supported && await UsbPrinter.enabled();
      final prefs = await SharedPreferences.getInstance();
      final petty = prefs.getDouble(_pettyKey) ?? 0;
      if (!mounted) return;
      setState(() {
        stats = effStats;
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
        hourlyScan = hScan;
        hourlyCash = hCash;
        hourlyVip = hVip;
        hourlyCzScan = czScanH;
        hourlyCzCash = czCashH;
        flowScanRecharge = czFlowS;
        flowCashRecharge = czFlowC;
        pettyCash = petty;
        kaitaiIng = int.tryParse('${s['kaitai_ing']}') ?? 0;
        kaitaiAmount = double.tryParse('${s['kaitai_amount']}') ?? 0;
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
        kaitaiIng: kaitaiIng,
        kaitaiAmount: kaitaiAmount,
        // 开台/堂食营业额拆分（v3.3.313g，餐饮版与页面餐饮构成卡同步）
        canyinTotal: double.tryParse('${stats['kaitai_total']}') ?? 0,
        lingshouTotal: double.tryParse('${stats['tangshi_total']}') ?? 0,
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

  /// 交班数据落库（v3.3.293f）：打印交班单前把本页统计数据提交云端 wx_shift_record；
  /// 保存失败则中止打印（数据完整性优先）
  Future<bool> _saveShiftRecord() async {
    try {
      await Api.shiftSave({
        'wenxun_id': Session.wenxunId,
        'staff_id': Session.staffId,
        'staff_name': Session.staffName,
        'role_name': Session.roleName,
        'shop_name': Session.shopName,
        'shift_start': Session.shiftStart,
        'zongyingye': (double.tryParse('${stats['zongyingye']}') ?? 0) + czCash + czScan,
        'bishu': stats['bishu'] ?? 0,
        'saoma': saoma,
        'xianjin': xianjin,
        'vip': vip,
        'cz_count': czCount,
        'cz_cash': czCash,
        'cz_scan': czScan,
        'refund_amount': refundAmount,
        'refund_count': refundCount,
        'refund_cash': refundCashAmt,
        'coupon_count': couponCount,
        'coupon_total': couponTotal,
        'mollen_total': mollenTotal,
        'mollen_count': mollenCount,
        'whole_rate_total': wholeRateTotal,
        'whole_rate_count': wholeRateCount,
        'reprice_total': repriceTotal,
        'reprice_count': repriceCount,
        'gz_unsettled': gzUnsettled,
        'gz_unsettled_count': gzUnsettledCount,
        'gz_settled': gzSettled,
        'gz_settled_count': gzSettledCount,
        'kaitai_ing': kaitaiIng,
        'kaitai_amount': kaitaiAmount,
        // 开台/堂食营业额落库（v3.3.313g，wx_shift_record 自动补列；零售商户不传=0 不影响）
        'kaitai_total': double.tryParse('${stats['kaitai_total']}') ?? 0,
        'tangshi_total': double.tryParse('${stats['tangshi_total']}') ?? 0,
        'petty_cash': pettyCash,
        'drawer_cash': drawerCash,
        'counted_cash': 0,
        'cash_diff': 0,
      });
      return true;
    } on ApiError catch (e) {
      if (mounted) toast(context, '交班数据保存失败：${e.message}', error: true);
      return false;
    } catch (e) {
      if (mounted) toast(context, '交班数据保存失败：$e', error: true);
      return false;
    }
  }

  /// 云打印交班单
  Future<void> _cloudPrintShift() async {
    if (!await PrintPrefs.on('shift')) {
      toast(context, '交班单打印已关闭（设置 → 小票打印设置）');
      return;
    }
    if (!await _saveShiftRecord()) return;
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
    if (!await _saveShiftRecord()) return;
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
                    // v3.3.313f IntrinsicHeight：让右栏拉伸到与左栏等高（打印卡填满底部空白；
                    // 左栏均为普通卡片无滚动组件，IntrinsicHeight 安全）
                    child: IntrinsicHeight(
                      child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      // ---------- 左栏 ----------
                      Expanded(
                        flex: 7,
                        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                          _hero(),
                          const SizedBox(height: 16),
                          _payCard(),
                          const SizedBox(height: 16),
                          if (Session.hangye == 2) ...[
                            _diningCard(),
                            const SizedBox(height: 16),
                          ],
                          _discountCard(),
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
      ),
    ]);
  }

  // ---------- 总营业额头图（随主题配色，v3.3.293e） ----------
  Widget _hero() {
    // 总营业额含当天会员充值（现金+扫码，v3.3.293e）
    final total = (double.tryParse('${stats['zongyingye']}') ?? 0) + czCash + czScan;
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

  // ---------- 店内收款（五口径分时折线图：收款/充值/会员，v3.3.293f） ----------
  Widget _payCard() {
    // 五条线定义：无数据（全天为 0）的线不显示；点击图例切换显隐
    final lines = <_PaySeries>[
      _PaySeries('扫码收款', const Color(0xFF16A34A), hourlyScan),
      _PaySeries('扫码充值', const Color(0xFF2563EB), hourlyCzScan),
      _PaySeries('现金收款', const Color(0xFFF59E0B), hourlyCash),
      _PaySeries('现金充值', const Color(0xFFEC4899), hourlyCzCash),
      _PaySeries('会员消费', const Color(0xFF7C5CE0), hourlyVip),
    ];
    final shown = lines.where((s) => !hiddenPayLines.contains(s.label) && s.hasData).toList();
    // 合计只统计当前显示的线（隐藏/无数据的不计，v3.3.293f）
    final sum = shown.fold<double>(0, (a, s) => a + s.values.fold<double>(0, (b, v) => b + v));
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Text('店内收款', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
          const SizedBox(width: 6),
          const Text('点击下方图例可隐藏 / 显示折线', style: TextStyle(fontSize: 11, color: PosTheme.textHint)),
          const Spacer(),
          Text('合计 ¥${Fmt.money(sum)}', style: const TextStyle(fontSize: 13, color: PosTheme.textSub)),
        ]),
        const SizedBox(height: 12),
        Row(children: [
          for (var i = 0; i < lines.length; i++) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: _payLegendChip(lines[i])),
          ],
        ]),
        const SizedBox(height: 14),
        SizedBox(
          height: 190,
          child: shown.isNotEmpty
              ? CustomPaint(
                  painter: _PayLineChart(shown),
                  size: Size.infinite,
                )
              : const Center(child: Text('今天暂无收款数据', style: TextStyle(fontSize: 12.5, color: PosTheme.textHint))),
        ),
      ]),
    );
  }

  /// 折线图例胶囊：显示合计金额，点击切换该线显隐；该线全天无数据时不显示
  Widget _payLegendChip(_PaySeries s) {
    if (!s.hasData) return const SizedBox.shrink();
    final off = hiddenPayLines.contains(s.label);
    final total = s.values.fold<double>(0, (a, b) => a + b);
    return InkWell(
      onTap: () => setState(() {
        off ? hiddenPayLines.remove(s.label) : hiddenPayLines.add(s.label);
      }),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: off ? Colors.transparent : PosTheme.bg,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: off ? PosTheme.line : Colors.transparent),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(
              color: off ? PosTheme.line : s.color, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Expanded(child: Text(s.label, style: TextStyle(
              fontSize: 11, color: off ? PosTheme.textHint : PosTheme.textSub),
              maxLines: 1, overflow: TextOverflow.ellipsis)),
          ]),
          const SizedBox(height: 4),
          Text('¥${Fmt.money(total)}', style: TextStyle(
            fontSize: 13, fontWeight: FontWeight.w800,
            color: off ? PosTheme.textHint : s.color),
            maxLines: 1, overflow: TextOverflow.ellipsis),
        ]),
      ),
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
        // v3.3.313g 商户口径：kaitai_total(wx_table_order table_id>0)=开台营业额、
        // tangshi_total(不开台快收：table_order table_id=0 直结 + wx_order)=堂食营业额
        if ((double.tryParse('${stats['kaitai_total']}') ?? 0) > 0 || (double.tryParse('${stats['tangshi_total']}') ?? 0) > 0) ...[
          _kvRow(Icons.restaurant, const Color(0xFFF97316), '开台营业额', '¥${Fmt.money(stats['kaitai_total'])}'),
          _kvRow(Icons.storefront_outlined, PosTheme.green, '堂食营业额', '¥${Fmt.money(stats['tangshi_total'])}'),
        ],
        // 开台统计（v3.3.313b）：就餐中桌台 + 未结算金额
        if (kaitaiIng > 0 || kaitaiAmount > 0) ...[
          _kvRow(Icons.table_bar_outlined, PosTheme.blue, '就餐中（开台）', '$kaitaiIng 桌'),
          _kvRow(Icons.hourglass_top_outlined, const Color(0xFFA9660A), '未结算金额', '¥${Fmt.money(kaitaiAmount)}'),
        ],
        if (gzUnsettledCount > 0 || gzSettledCount > 0) ...[
          _kvRow(Icons.receipt_long_outlined, PosTheme.red, '挂账未核销（$gzUnsettledCount 笔）', '¥${Fmt.money(gzUnsettled)}'),
          _kvRow(Icons.verified_outlined, PosTheme.green, '今日已核销（$gzSettledCount 笔）', '¥${Fmt.money(gzSettled)}'),
        ],
      ]),
    );
  }

  // ---------- 优惠与退款（v3.3.293f：优惠券/抹零/整单折扣/整单改价展示；退款不计入统计，只显示文字） ----------
  Widget _discountCard() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('优惠与退款', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
        const SizedBox(height: 14),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _adjCol(Icons.confirmation_number_outlined, const Color(0xFFF97316), '优惠券', couponTotal, '$couponCount 张')),
          Expanded(child: _adjCol(Icons.savings_outlined, PosTheme.green, '抹零', mollenTotal, '$mollenCount 笔')),
          Expanded(child: _adjCol(Icons.percent, const Color(0xFFE5484D), '整单折扣', wholeRateTotal, '$wholeRateCount 笔')),
          Expanded(child: _adjCol(Icons.edit_outlined, const Color(0xFFA9660A), '整单改价', repriceTotal, '$repriceCount 笔')),
          Expanded(child: _refundCol()),
        ]),
      ]),
    );
  }

  /// 退款列（v3.3.313f）：显示退款金额 + 笔数（不再显示「不计入统计」灰字）
  Widget _refundCol() {
    final has = refundCount > 0 || refundAmount > 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Container(
          width: 26, height: 26,
          decoration: BoxDecoration(color: PosTheme.red.withOpacity(0.12), borderRadius: BorderRadius.circular(7)),
          child: const Icon(Icons.assignment_return_outlined, color: PosTheme.red, size: 15),
        ),
        const SizedBox(width: 7),
        const Flexible(child: Text('退款', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis)),
      ]),
      const SizedBox(height: 9),
      Text('−¥${Fmt.money(refundAmount)}', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800, color: has ? PosTheme.red : PosTheme.textMain)),
      const SizedBox(height: 4),
      Text('$refundCount 笔', style: const TextStyle(fontSize: 11, color: PosTheme.textHint)),
    ]);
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

  // ---------- 右栏：现金对账（v3.3.293f：移除实点现金/差异，只显示钱箱金额 = 备用金+现金收支） ----------
  Widget _cashCard() {
    return AppCard(
      padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('现金对账', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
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
          const Text('钱箱金额', style: TextStyle(fontSize: 12.5, color: PosTheme.textSub)),
          const Spacer(),
          Text('¥${Fmt.money(drawerCash)}', style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800, color: PosTheme.amber)),
        ]),
        const SizedBox(height: 6),
        const Text('钱箱金额 = 开班备付金 + 现金收款 + 现金充值 − 现金退款',
            style: TextStyle(fontSize: 11, color: PosTheme.textHint, height: 1.5)),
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

  // ---------- 右栏：打印（点击打印自动提交本页数据到云端，v3.3.293f） ----------
  // v3.3.313f：卡片拉伸填满右栏剩余高度（IntrinsicHeight + stretch），按钮间距加大
  Widget _printCard() {
    Widget fillBtn(String label, {VoidCallback? onTap, required Color color, required Color textColor}) {
      return InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(26),
        child: Container(
          height: double.infinity,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(26)),
          child: Text(label, style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: textColor)),
        ),
      );
    }

    Widget body;
    if (cloudOn && usbOn) {
      // 双通道：两个按钮平分剩余高度，间距加大
      body = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(child: fillBtn('云打印', onTap: _cloudPrintShift, color: PosTheme.accent, textColor: Colors.white)),
        const SizedBox(height: 16),
        Expanded(child: fillBtn('打印', onTap: _usbPrintShift,
            color: const Color(0xFFF2F3F7), textColor: PosTheme.textSub)),
      ]);
    } else if (cloudOn) {
      body = Column(children: [
        Expanded(child: Center(
          child: SizedBox(
            width: double.infinity, height: 56,
            child: fillBtn('云打印', onTap: _cloudPrintShift, color: PosTheme.accent, textColor: Colors.white),
          ),
        )),
      ]);
    } else if (usbOn) {
      body = Column(children: [
        Expanded(child: Center(
          child: SizedBox(
            width: double.infinity, height: 56,
            child: fillBtn('打印', onTap: _usbPrintShift, color: const Color(0xFFF2F3F7), textColor: PosTheme.textSub),
          ),
        )),
      ]);
    } else {
      body = Column(children: [
        const SizedBox(height: 12),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 8),
          child: Text('云打印与 USB 打印均已关闭（设置 → 云打印机 / USB小票打印机），开启后才能打印交班单',
              style: TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
        ),
        const SizedBox(height: 12),
      ]);
    }
    return Expanded(
      child: AppCard(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
        child: body,
      ),
    );
  }
}

/// 店内收款分时折线图数据系列
class _PaySeries {
  final String label;
  final Color color;
  final List<double> values; // 24 小时
  const _PaySeries(this.label, this.color, this.values);

  /// 全天是否有数据（<=0.004 视为 0）
  bool get hasData => values.any((v) => v > 0.004);
}

/// 店内收款三口径折线图（v3.3.293e）：CustomPainter 实现，无第三方图表依赖
class _PayLineChart extends CustomPainter {
  final List<_PaySeries> series;
  _PayLineChart(this.series);

  @override
  void paint(Canvas canvas, Size size) {
    // 固定 0–23 全时段坐标轴（v3.3.293e：分时默认 24 小时）
    const start = 0, end = 23;
    var maxV = 0.0;
    for (final s in series) {
      for (var h = 0; h < 24; h++) {
        if (s.values[h] > maxV) maxV = s.values[h];
      }
    }
    if (maxV <= 0) return;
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
    // x 轴时间标签：每 3 小时一个
    for (var h = start; h <= end; h += 3) {
      _label(canvas, '$h时', Offset(xFor(h) - 8, size.height - 16),
          const TextStyle(fontSize: 9, color: Color(0xFFAEB6C2)));
    }

    // 三条折线贯穿 24 小时（无数据的小时归零连线），数据点只在有收款的小时画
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
        if (s.values[h] <= 0.004) continue;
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
