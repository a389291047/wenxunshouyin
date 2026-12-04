import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/api.dart';
import '../../core/session.dart';
import '../../core/theme.dart';
import '../../ui/widgets.dart';

/// 服装商品管理（v3.3.293h，需后端补丁 tp8-clothing-1204v1）：
/// 左栏商品列表（款号/品牌/名称搜索）→ 右侧矩阵编辑器（颜色×尺码库存价格）
/// + 断码补货清单（库存 ≤ 阈值）
class ClothManagePage extends StatefulWidget {
  const ClothManagePage({super.key});
  @override
  State<ClothManagePage> createState() => _ClothManagePageState();
}

class _ClothManagePageState extends State<ClothManagePage> {
  bool loading = true;
  String? error;
  bool ready = false; // 服装字段是否已迁移
  List goods = [];
  List cats = [];
  String keyword = '';
  int tab = 0; // 0 商品矩阵 1 断码补货
  int threshold = 5;
  List shortage = [];
  bool shortageLoading = false;
  Map? selected; // 当前编辑的商品
  final TextEditingController _searchCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _load({bool force = false}) async {
    setState(() { loading = true; error = null; });
    try {
      ready = await Api.clothReady(Session.wenxunId);
      if (!ready) {
        setState(() { loading = false; });
        return;
      }
      // v3.3.296：先吃本地缓存（onCache），指纹一致服务器回 unchanged（null）时
      // 缓存数据已在 goods/cats 里，不再恒空列表
      final r = await Api.goodsAllCached(Session.wenxunId, force: force, onCache: (c) {
        goods = ((c['goods'] ?? []) as List);
        cats = ((c['cat'] ?? []) as List);
      });
      if (r != null) {
        goods = (r['goods'] ?? []) as List;
        cats = (r['cat'] ?? []) as List;
      }
      setState(() { loading = false; });
      if (tab == 1) _loadShortage();
    } catch (e) {
      setState(() { loading = false; error = '$e'; });
    }
  }

  /// 一键迁移（无 ALTER 权限时报错提示走 README 手动执行）
  Future<void> _migrate() async {
    loadingDialog(context, '正在迁移服装版字段…');
    try {
      final r = await Api.post('/shouyin/clothing/migrate', {'wenxun_id': Session.wenxunId});
      Navigator.pop(context);
      if ('${r['code']}' != '200') {
        toast(context, '${r['msg']}', error: true);
        return;
      }
      final failed = r['failed'];
      if (failed is Map && failed.isNotEmpty) {
        toast(context, '部分字段迁移失败（数据库无 ALTER 权限），请按补丁 README 手动执行 install.sql', error: true);
        return;
      }
      toast(context, '服装版字段已就绪');
      _load(force: true);
    } catch (e) {
      if (Navigator.canPop(context)) Navigator.pop(context);
      toast(context, '迁移失败：$e', error: true);
    }
  }

  List get filtered {
    Iterable g = goods;
    if (keyword.isNotEmpty) {
      final kw = keyword.toLowerCase();
      g = g.where((x) =>
          '${x['title']}'.contains(keyword) ||
          '${x['style_no'] ?? ''}'.toLowerCase().contains(kw) ||
          '${x['brand'] ?? ''}'.toLowerCase().contains(kw));
    }
    return g.toList();
  }

  Future<void> _loadShortage() async {
    setState(() { shortageLoading = true; });
    try {
      final list = await Api.clothShortage(Session.wenxunId, threshold: threshold);
      setState(() { shortage = list; shortageLoading = false; });
    } catch (e) {
      setState(() { shortage = []; shortageLoading = false; });
      if (mounted) toast(context, '断码查询失败：$e', error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: PosTheme.bg,
      body: Column(children: [
        PageHeader('服装商品管理', actions: [
          Padding(
            padding: const EdgeInsets.only(right: 16),
            child: InkWell(
              onTap: () => Navigator.pop(context),
              borderRadius: BorderRadius.circular(20),
              child: const SizedBox(width: 40, height: 40, child: Icon(Icons.close, size: 26, color: PosTheme.textHint)),
            ),
          ),
        ]),
        if (loading)
          const Expanded(child: Center(child: CircularProgressIndicator()))
        else if (error != null)
          Expanded(child: EmptyView('加载失败：$error', icon: Icons.error_outline))
        else if (!ready)
          Expanded(child: _notReady())
        else
          Expanded(child: _body()),
      ]),
    );
  }

  Widget _notReady() {
    return Center(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        const Icon(Icons.checkroom, size: 52, color: PosTheme.textHint),
        const SizedBox(height: 14),
        const Text('服装版字段未迁移', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        const Text('需要在数据库为商品/分类/规格表补充服装字段（款号、品牌、吊牌价等）',
            style: TextStyle(fontSize: 13, color: PosTheme.textHint)),
        const SizedBox(height: 20),
        BigButton('一键迁移（幂等，重复执行安全）', onTap: _migrate, width: 280, height: 50),
        const SizedBox(height: 10),
        const Text('若提示无 ALTER 权限，请在数据库手动执行补丁包内 install.sql',
            style: TextStyle(fontSize: 12, color: PosTheme.textHint)),
      ]),
    );
  }

  Widget _body() {
    return Column(children: [
      // Tab 切换
      Container(
        margin: const EdgeInsets.fromLTRB(20, 8, 20, 0),
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12), border: Border.all(color: PosTheme.line)),
        child: Row(children: [
          _tabBtn('商品矩阵', 0),
          _tabBtn('断码补货', 1),
          const Spacer(),
          if (tab == 0)
            Padding(
              padding: const EdgeInsets.only(right: 10),
              child: Text('共 ${filtered.length} 个商品', style: const TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
            ),
        ]),
      ),
      const SizedBox(height: 10),
      if (tab == 0) _goodsTab() else _shortageTab(),
    ]);
  }

  Widget _tabBtn(String label, int t) {
    final on = tab == t;
    return Expanded(
      child: InkWell(
        onTap: () {
          setState(() => tab = t);
          if (t == 1) _loadShortage();
        },
        borderRadius: BorderRadius.circular(9),
        child: Container(
          height: 36,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: on ? PosTheme.tint : Colors.transparent,
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(label, style: TextStyle(
              fontSize: 14, fontWeight: on ? FontWeight.w700 : FontWeight.w500,
              color: on ? PosTheme.accentLive : PosTheme.textSub)),
        ),
      ),
    );
  }

  // ==================== Tab0 商品矩阵 ====================
  Widget _goodsTab() {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          // 左：商品列表
          Container(
            width: 380,
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: PosTheme.line)),
            child: Column(children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
                child: PosField(
                  controller: _searchCtrl,
                  hint: '搜索 商品名 / 款号 / 品牌',
                  icon: Icons.search_rounded,
                  compact: true,
                  onChanged: (v) => setState(() => keyword = v.trim()),
                ),
              ),
              Expanded(
                child: filtered.isEmpty
                    ? const EmptyView('暂无商品', icon: Icons.checkroom)
                    : ListView.separated(
                        padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                        itemCount: filtered.length,
                        separatorBuilder: (_, __) => const SizedBox(height: 6),
                        itemBuilder: (_, i) => _goodsRow(filtered[i] as Map),
                      ),
              ),
            ]),
          ),
          const SizedBox(width: 14),
          // 右：矩阵编辑器
          Expanded(
            child: selected == null
                ? Container(
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: PosTheme.line)),
                    child: const EmptyView('从左侧选择商品，编辑颜色×尺码矩阵', icon: Icons.grid_on),
                  )
                : ClothMatrixEditor(
                    key: ValueKey('mat_${selected!['id']}'),
                    goods: selected!,
                    onSaved: () => _load(force: true),
                  ),
          ),
        ]),
      ),
    );
  }

  Widget _goodsRow(Map g) {
    final on = selected != null && '${selected!['id']}' == '${g['id']}';
    final specs = (g['specs'] as List?) ?? [];
    final outCount = specs.where((s) => (int.tryParse('${(s as Map)['stock'] ?? 0}') ?? 0) <= 0).length;
    return InkWell(
      onTap: () => setState(() => selected = g),
      borderRadius: BorderRadius.circular(10),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: on ? PosTheme.tint : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: on ? PosTheme.accentLive.withOpacity(0.5) : Colors.transparent),
        ),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text('${g['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700, color: on ? PosTheme.accentLive : PosTheme.textMain))),
            Text('¥${Fmt.money(g['amount'] ?? 0)}', style: TextStyle(fontSize: 13.5, fontWeight: FontWeight.w800, color: PosTheme.accentLive, fontFamily: PosTheme.priceFont)),
          ]),
          const SizedBox(height: 3),
          Row(children: [
            Expanded(child: Text([
              if ('${g['style_no'] ?? ''}'.isNotEmpty) '款号 ${g['style_no']}',
              if ('${g['brand'] ?? ''}'.isNotEmpty) '${g['brand']}',
            ].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 12, color: PosTheme.textHint))),
            Text(specs.isEmpty ? '未建规格' : '$outCount/${specs.length} 断码',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600,
                    color: specs.isEmpty ? PosTheme.textHint : (outCount > 0 ? const Color(0xFFE5484D) : const Color(0xFF16A34A)))),
          ]),
        ]),
      ),
    );
  }

  // ==================== Tab1 断码补货 ====================
  Widget _shortageTab() {
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Container(
          decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: PosTheme.line)),
          child: Column(children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
              child: Row(children: [
                const Text('库存阈值', style: TextStyle(fontSize: 13.5, color: PosTheme.textSub)),
                const SizedBox(width: 10),
                SizedBox(
                  width: 90,
                  child: PosField(
                    controller: TextEditingController(text: '$threshold'),
                    keyboardType: TextInputType.number,
                    compact: true,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    onChanged: (v) => threshold = int.tryParse(v) ?? 5,
                    onSubmitted: (_) => _loadShortage(),
                  ),
                ),
                const SizedBox(width: 10),
                BigButton('查询', onTap: _loadShortage, width: 90, height: 36),
                const SizedBox(width: 10),
                Text('共 ${shortage.length} 个断码/低库存规格', style: const TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
              ]),
            ),
            Container(height: 1, color: PosTheme.line),
            Expanded(
              child: shortageLoading
                  ? const Center(child: CircularProgressIndicator())
                  : shortage.isEmpty
                      ? const EmptyView('没有断码/低库存规格', icon: Icons.inventory_2)
                      : ListView.separated(
                          padding: const EdgeInsets.all(14),
                          itemCount: shortage.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (_, i) => _shortageRow(shortage[i] as Map),
                        ),
            ),
          ]),
        ),
      ),
    );
  }

  Widget _shortageRow(Map r) {
    final stock = int.tryParse('${r['stock'] ?? 0}') ?? 0;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: stock <= 0 ? const Color(0xFFFBEDEF) : const Color(0xFFFFF9F0),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: stock <= 0 ? const Color(0xFFE5484D).withOpacity(0.3) : const Color(0xFFF59E0B).withOpacity(0.3)),
      ),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Flexible(child: Text('${r['title']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700))),
            const SizedBox(width: 8),
            Flexible(child: Text('${r['sku_name']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: PosTheme.textSub))),
          ]),
          const SizedBox(height: 3),
          Text([
            if ('${r['style_no'] ?? ''}'.isNotEmpty) '款号 ${r['style_no']}',
            if ('${r['brand'] ?? ''}'.isNotEmpty) '${r['brand']}',
            if ('${r['cat_title'] ?? ''}'.isNotEmpty) '${r['cat_title']}',
            if ('${r['code'] ?? ''}'.isNotEmpty) '码 ${r['code']}',
          ].join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: PosTheme.textHint)),
        ])),
        const SizedBox(width: 12),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('$stock 件', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800,
              color: stock <= 0 ? const Color(0xFFE5484D) : const Color(0xFFA9660A))),
          Text('¥${Fmt.money(r['amount'] ?? 0)}', style: const TextStyle(fontSize: 12, color: PosTheme.textHint, fontFamily: PosTheme.priceFont)),
        ]),
      ]),
    );
  }
}

/// 服装矩阵编辑器：款号/品牌/吊牌价 + 颜色×尺码矩阵（单元格：价格/库存/吊牌码）
class ClothMatrixEditor extends StatefulWidget {
  final Map goods;
  final VoidCallback onSaved;
  const ClothMatrixEditor({super.key, required this.goods, required this.onSaved});
  @override
  State<ClothMatrixEditor> createState() => _ClothMatrixEditorState();
}

class _ClothMatrixEditorState extends State<ClothMatrixEditor> {
  late TextEditingController _styleCtrl;
  late TextEditingController _brandCtrl;
  late TextEditingController _tagCtrl;
  late List<Map> _colors; // [{name}]
  late List<Map> _sizes;
  // 单元格数据：'colorIdx_sizeIdx' → {amount, stock, code}
  Map<String, Map<String, dynamic>> _cells = {};
  bool saving = false;

  @override
  void initState() {
    super.initState();
    final g = widget.goods;
    _styleCtrl = TextEditingController(text: '${g['style_no'] ?? ''}');
    _brandCtrl = TextEditingController(text: '${g['brand'] ?? ''}');
    _tagCtrl = TextEditingController(text: () {
      final t = double.tryParse('${g['tag_price'] ?? 0}') ?? 0;
      return t > 0 ? Fmt.money(t) : '';
    }());

    // 从 spec_groups 解析颜色（type=1 或第一组）/尺码（type=2 或第二组）
    final groups = (g['spec_groups'] as List?) ?? [];
    List<Map> g1 = [], g2 = [];
    if (groups.length >= 2) {
      g1 = ((groups[0] as Map)['values'] as List?)?.cast<Map>() ?? [];
      g2 = ((groups[1] as Map)['values'] as List?)?.cast<Map>() ?? [];
    } else if (groups.length == 1) {
      g1 = ((groups[0] as Map)['values'] as List?)?.cast<Map>() ?? [];
    }
    _colors = [for (final v in g1) {'id': v['id'], 'name': '${v['name']}'}];
    _sizes = [for (final v in g2) {'id': v['id'], 'name': '${v['name']}'}];

    // 现有 SKU 装进单元格
    for (final s in (g['specs'] as List?) ?? []) {
      final sm = s as Map;
      final ids = _parseIds(sm['value_ids']);
      int ci = -1, si = -1;
      for (var i = 0; i < _colors.length; i++) {
        if (ids.contains(int.tryParse('${_colors[i]['id']}'))) ci = i;
      }
      for (var i = 0; i < _sizes.length; i++) {
        if (ids.contains(int.tryParse('${_sizes[i]['id']}'))) si = i;
      }
      if (ci < 0) continue; // 只装颜色+尺码双维组合；单维商品逐个放「无尺码」格
      _cells['${ci}_${si}'] = {
        'amount': double.tryParse('${sm['amount'] ?? 0}') ?? 0,
        'stock': int.tryParse('${sm['stock'] ?? 0}') ?? 0,
        'code': '${sm['code'] ?? ''}',
        'sku_id': sm['id'],
      };
    }
    // 单维度商品（只有颜色，无尺码）：每个颜色一格，列名「统一」
    if (_sizes.isEmpty && _colors.isNotEmpty) {
      for (final s in (g['specs'] as List?) ?? []) {
        final sm = s as Map;
        final ids = _parseIds(sm['value_ids']);
        for (var i = 0; i < _colors.length; i++) {
          if (ids.contains(int.tryParse('${_colors[i]['id']}'))) {
            _cells['${i}_0'] = {
              'amount': double.tryParse('${sm['amount'] ?? 0}') ?? 0,
              'stock': int.tryParse('${sm['stock'] ?? 0}') ?? 0,
              'code': '${sm['code'] ?? ''}',
              'sku_id': sm['id'],
            };
          }
        }
      }
    }
    if (_colors.isEmpty) _colors.add({'name': '默认'});
    if (_sizes.isEmpty) _sizes.add({'name': '统一'});
  }

  static List<int> _parseIds(dynamic raw) {
    final out = <int>[];
    for (final p in '${raw ?? ''}'.split(RegExp(r'[+,.，]'))) {
      final v = int.tryParse(p.trim());
      if (v != null && v > 0) out.add(v);
    }
    return out;
  }

  Map<String, dynamic> _cell(int ci, int si) =>
      _cells['${ci}_${si}'] ??= {'amount': double.tryParse('${widget.goods['amount'] ?? 0}') ?? 0, 'stock': 0, 'code': ''};

  @override
  void dispose() {
    _styleCtrl.dispose();
    _brandCtrl.dispose();
    _tagCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    // 过滤空行空列：名称全空的维度值剔除
    final colors = [for (final c in _colors) if ('${c['name']}'.trim().isNotEmpty) c];
    final sizes = [for (final s in _sizes) if ('${s['name']}'.trim().isNotEmpty) s];
    if (colors.isEmpty) return toast(context, '至少保留一个颜色', error: true);
    // 单列「统一」且只有一个尺码时按单维提交；否则双维
    final singleDim = sizes.length == 1 && '${sizes[0]['name']}'.trim() == '统一';

    saving = true;
    // 组装 skus：value_ids 用名称（后端按名称找/建值）
    final skus = <Map<String, dynamic>>[];
    for (var ci = 0; ci < colors.length; ci++) {
      final cols = singleDim ? [0] : List.generate(sizes.length, (i) => i);
      for (final si in cols) {
        final cell = _cells['${ci}_${si}'];
        if (cell == null) continue;
        skus.add({
          'value_ids': singleDim ? '${colors[ci]['name']}' : '${colors[ci]['name']}+${sizes[si]['name']}',
          'amount': cell['amount'] ?? 0,
          'stock': cell['stock'] ?? 0,
          'code': cell['code'] ?? '',
          if (cell['image'] != null) 'image': cell['image'],
        });
      }
    }
    if (skus.isEmpty) {
      saving = false;
      return toast(context, '矩阵里没有任何库存数据', error: true);
    }
    loadingDialog(context, '保存服装规格…');
    try {
      await Api.clothSaveGoods({
        'wenxun_id': Session.wenxunId,
        'goods_id': widget.goods['id'],
        'style_no': _styleCtrl.text.trim(),
        'brand': _brandCtrl.text.trim(),
        'tag_price': double.tryParse(_tagCtrl.text.trim()) ?? 0,
      });
      await Api.clothBuildSkus({
        'wenxun_id': Session.wenxunId,
        'goods_id': widget.goods['id'],
        'dims': [
          {'title': '颜色', 'type': 1, 'values': [for (var i = 0; i < colors.length; i++) {'name': '${colors[i]['name']}'.trim(), 'sort': i + 1}]},
          if (!singleDim)
            {'title': '尺码', 'type': 2, 'values': [for (var i = 0; i < sizes.length; i++) {'name': '${sizes[i]['name']}'.trim(), 'sort': i + 1}]},
        ],
        'skus': skus,
      });
      if (Navigator.canPop(context)) Navigator.pop(context);
      toast(context, '已保存：${skus.length} 个规格');
      widget.onSaved();
    } catch (e) {
      if (Navigator.canPop(context)) Navigator.pop(context);
      toast(context, '保存失败：$e', error: true);
    }
    saving = false;
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: PosTheme.line)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        // 头部：商品名 + 保存
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 10),
          child: Row(children: [
            Expanded(child: Text('${widget.goods['title']}',
                maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
            BigButton(saving ? '保存中…' : '保存规格', onTap: saving ? null : _save, width: 120, height: 38),
          ]),
        ),
        Container(height: 1, color: PosTheme.line),
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              // 基础字段行
              Row(children: [
                Expanded(child: PosField(controller: _styleCtrl, label: '款号', hint: '如 A2024-001', compact: true)),
                const SizedBox(width: 10),
                Expanded(child: PosField(controller: _brandCtrl, label: '品牌', hint: '品牌名', compact: true)),
                const SizedBox(width: 10),
                Expanded(child: PosField(controller: _tagCtrl, label: '吊牌价', hint: '0=不显示划线', compact: true,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true))),
              ]),
              const SizedBox(height: 16),
              _dimSection('颜色（每行）', _colors, 0),
              const SizedBox(height: 12),
              _dimSection('尺码（每列）', _sizes, 1),
              const SizedBox(height: 16),
              _matrixTable(),
            ]),
          ),
        ),
      ]),
    );
  }

  /// 维度值编辑（颜色/尺码）：可改名、可增删
  Widget _dimSection(String title, List<Map> list, int which) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Text(title, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        const Spacer(),
        InkWell(
          onTap: () => setState(() => list.add({'name': ''})),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(color: PosTheme.tint, borderRadius: BorderRadius.circular(8)),
            child: Text('+ 添加', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: PosTheme.accentLive)),
          ),
        ),
      ]),
      const SizedBox(height: 8),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (var i = 0; i < list.length; i++)
            Container(
              width: 150,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
              decoration: BoxDecoration(
                color: PosTheme.bg,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: PosTheme.line),
              ),
              child: Row(children: [
                Expanded(
                  child: TextField(
                    controller: TextEditingController(text: '${list[i]['name']}'),
                    style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600),
                    decoration: const InputDecoration(border: InputBorder.none, isDense: true, hintText: '名称'),
                    onChanged: (v) => list[i]['name'] = v,
                  ),
                ),
                InkWell(
                  onTap: () => setState(() {
                    // 删维度值：该行/列单元格一并清除
                    final keys = _cells.keys.where((k) => k.startsWith('${i}_') || k.endsWith('_${i}')).toList();
                    for (final k in keys) {
                      _cells.remove(k);
                    }
                    list.removeAt(i);
                  }),
                  child: const Icon(Icons.close, size: 15, color: PosTheme.textHint),
                ),
              ]),
            ),
        ],
      ),
    ]);
  }

  /// 矩阵表格：行=颜色 列=尺码，单元格（价格/库存/吊牌码）
  Widget _matrixTable() {
    final hasSize = _sizes.length > 1 || '${_sizes.isNotEmpty ? _sizes[0]['name'] : ''}'.trim() != '统一';
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        const Text('矩阵库存（点单元格改 价格 / 库存 / 吊牌码）', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700)),
        const Spacer(),
        InkWell(
          onTap: _fillAllPrice,
          child: Text('统一价格', style: TextStyle(fontSize: 12.5, color: PosTheme.accentLive, fontWeight: FontWeight.w600)),
        ),
        const SizedBox(width: 14),
        InkWell(
          onTap: _fillAllStock,
          child: Text('统一库存', style: TextStyle(fontSize: 12.5, color: PosTheme.accentLive, fontWeight: FontWeight.w600)),
        ),
      ]),
      const SizedBox(height: 8),
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: DataTable(
          headingRowHeight: 40,
          dataRowMinHeight: 46,
          dataRowMaxHeight: 46,
          columnSpacing: 14,
          columns: [
            const DataColumn(label: Text('颜色 \\ 尺码', style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w700, color: PosTheme.textSub))),
            for (final s in _sizes)
              DataColumn(label: Text('${s['name']}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
          ],
          rows: [
            for (var ci = 0; ci < _colors.length; ci++)
              DataRow(cells: [
                DataCell(Text('${_colors[ci]['name']}', style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w700))),
                for (var si = 0; si < _sizes.length; si++) DataCell(_cellWidget(ci, si, hasSize)),
              ]),
          ],
        ),
      ),
    ]);
  }

  Widget _cellWidget(int ci, int si, bool hasSize) {
    final cell = _cell(ci, si);
    final stock = int.tryParse('${cell['stock'] ?? 0}') ?? 0;
    final out = stock <= 0;
    return InkWell(
      onTap: () => _editCell(ci, si, hasSize),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: out ? const Color(0xFFF7F8FA) : const Color(0xFFEAF7F0),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: out ? PosTheme.line : const Color(0xFF16A34A).withOpacity(0.4)),
        ),
        child: Text(
          out ? '断码' : '¥${Fmt.money(cell['amount'] ?? 0)} · 库${cell['stock']}',
          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: out ? PosTheme.textHint : const Color(0xFF16A34A)),
        ),
      ),
    );
  }

  Future<void> _editCell(int ci, int si, bool hasSize) async {
    final cell = _cell(ci, si);
    final amtCtrl = TextEditingController(text: Fmt.money(double.tryParse('${cell['amount'] ?? 0}') ?? 0));
    final stkCtrl = TextEditingController(text: '${cell['stock'] ?? 0}');
    final codeCtrl = TextEditingController(text: '${cell['code'] ?? ''}');
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text('${_colors[ci]['name']} · ${hasSize ? _sizes[si]['name'] : "统一"}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PosField(controller: amtCtrl, label: '售价', keyboardType: const TextInputType.numberWithOptions(decimal: true)),
          const SizedBox(height: 10),
          PosField(controller: stkCtrl, label: '库存', keyboardType: TextInputType.number, inputFormatters: [FilteringTextInputFormatter.digitsOnly]),
          const SizedBox(height: 10),
          PosField(controller: codeCtrl, label: '吊牌码（扫码枪扫这个）', hint: '留空=无条码'),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          BigButton('确定', onTap: () => Navigator.pop(context, true), width: 110, height: 42),
        ],
      ),
    );
    if (ok != true) return;
    setState(() {
      cell['amount'] = double.tryParse(amtCtrl.text.trim()) ?? 0;
      cell['stock'] = int.tryParse(stkCtrl.text.trim()) ?? 0;
      cell['code'] = codeCtrl.text.trim();
    });
  }

  Future<void> _fillAllPrice() async {
    final v = await _askNumber('统一售价', '所有规格按此价格');
    if (v == null) return;
    setState(() {
      for (var ci = 0; ci < _colors.length; ci++) {
        for (var si = 0; si < _sizes.length; si++) {
          _cell(ci, si)['amount'] = v;
        }
      }
    });
  }

  Future<void> _fillAllStock() async {
    final v = await _askNumber('统一库存', '所有规格按此库存', integer: true);
    if (v == null) return;
    setState(() {
      for (var ci = 0; ci < _colors.length; ci++) {
        for (var si = 0; si < _sizes.length; si++) {
          _cell(ci, si)['stock'] = v.round();
        }
      }
    });
  }

  Future<double?> _askNumber(String title, String sub, {bool integer = false}) async {
    final ctrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        backgroundColor: Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: Text(title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800)),
        content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(sub, style: const TextStyle(fontSize: 12.5, color: PosTheme.textHint)),
          const SizedBox(height: 10),
          PosField(controller: ctrl, autofocus: true,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              inputFormatters: integer ? [FilteringTextInputFormatter.digitsOnly] : null),
        ]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
          BigButton('确定', onTap: () => Navigator.pop(context, true), width: 110, height: 42),
        ],
      ),
    );
    if (ok != true) return null;
    return double.tryParse(ctrl.text.trim());
  }
}
