import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// KDS 厨显本机配置（v3.3.299）
///
/// 按「这台机器」保存（厨显屏通常是厨房里单独一台 Mac / 平板），
/// 不随账号走：换收银员登录不影响厨显；登录态清理不会动这个 key。
class KdsPrefs {
  static const _key = 'kds_cfg';

  bool enabled; // 启用本机厨显（打开厨显页的总开关）
  String name; // 站点名：后厨 / 凉菜间 / 烧腊档 …（显示在厨显左上角）
  List<int> cats; // 只显示这些分类的菜；空 = 全部
  int keepMin; // 整单出品后继续显示多少分钟再下线
  int pollSec; // 轮询间隔（秒）
  bool sound; // 新桌台进来提示音
  bool kdsOnly; // 专用厨显模式（v3.3.299b）：本机登录后不进收银台，直接进厨显
  bool dark; // 深色模式（v3.3.301b）：true 深色 / false 浅色，厨显顶部按钮一键切换
  int cardFrac; // 卡片宽度比例（v3.3.301c）：0=自适应铺满 2=1/2屏宽 3=1/3 4=1/4；桌少时也不全屏

  KdsPrefs({
    this.enabled = false,
    this.name = '后厨',
    List<int>? cats,
    this.keepMin = 30,
    this.pollSec = 5,
    this.sound = true,
    this.kdsOnly = false,
    this.dark = true,
    this.cardFrac = 3,
  }) : cats = cats ?? <int>[];

  Map<String, dynamic> toJson() => {
        'enabled': enabled,
        'name': name,
        'cats': cats,
        'keepMin': keepMin,
        'pollSec': pollSec,
        'sound': sound,
        'kdsOnly': kdsOnly,
        'dark': dark,
        'cardFrac': cardFrac,
      };

  factory KdsPrefs.fromJson(Map<String, dynamic> j) {
    final cats = (j['cats'] is List ? j['cats'] as List : const [])
        .map((e) => int.tryParse('$e'))
        .whereType<int>()
        .toList();
    final cf = int.tryParse('${j['cardFrac'] ?? 3}') ?? 3;
    return KdsPrefs(
      enabled: j['enabled'] == true,
      name: '${j['name'] ?? ''}'.trim().isEmpty ? '后厨' : '${j['name']}'.trim(),
      cats: cats,
      keepMin: ((int.tryParse('${j['keepMin'] ?? 30}') ?? 30)).clamp(1, 720),
      pollSec: ((int.tryParse('${j['pollSec'] ?? 5}') ?? 5)).clamp(2, 60),
      sound: j['sound'] != false,
      kdsOnly: j['kdsOnly'] == true,
      dark: j['dark'] != false, // 缺省 = 深色（老配置兼容）
      cardFrac: (cf < 0 || cf > 4 || cf == 1) ? 3 : cf,
    );
  }

  static Future<KdsPrefs> load() async {
    final sp = await SharedPreferences.getInstance();
    final raw = sp.getString(_key);
    if (raw == null || raw.isEmpty) return KdsPrefs();
    try {
      final j = jsonDecode(raw);
      if (j is Map<String, dynamic>) return KdsPrefs.fromJson(j);
    } catch (_) {}
    return KdsPrefs();
  }

  Future<void> save() async {
    final sp = await SharedPreferences.getInstance();
    await sp.setString(_key, jsonEncode(toJson()));
  }
}
