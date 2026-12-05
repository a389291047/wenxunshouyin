import 'package:shared_preferences/shared_preferences.dart';

/// 登录会话（收银员 + 商户上下文）
/// token = wx_wenxun.api_token（商户长期令牌）
class Session {
  static String token = '';
  static int wenxunId = 0;
  static String shopName = '';
  static String shopPhone = '';
  static String logo = ''; // 商户logo图片地址（空=未设置，侧边栏回落显示商户名首字）
  static int staffId = 0;
  static String staffName = '';
  static int roleId = 0;
  static String roleName = '';
  static int hangye = 1; // 1零售 2餐饮 3生鲜 4商超 5服装
  static bool vipadd = false; // 添加会员权限

  /// KDS 厨显权限（v3.3.299c，wx_renyuan.kds_cats）：
  /// null = 无 KDS 权限（登录进收银台）；[] = 有权限·全部分类；含 id = 有权限·仅这些分类
  static List<int>? kdsCats;
  static bool get hasKdsPerm => kdsCats != null;

  /// KDS 站点名称（v3.3.301，wx_renyuan.kds_name）：小程序员工管理里输入，
  /// 厨显顶部动态显示；空 = 默认「后厨」（店长等无 kds_cats 的账号也是空）
  static String kdsName = '';

  static List<int>? _parseKdsCats(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return <int>[]; // 空串 = 全部分类
    final ids = s.split(',').map((e) => int.tryParse(e.trim())).whereType<int>().toList();
    return ids; // 非法串解析出空列表时按「有权限·全部」兜底，避免误锁厨显账号
  }

  static bool get isCashierOnly => roleId != 0;

  /// 订单数据可见范围（v3.3.214）：店长(role_id=1)与商户主账号(role_id=0)可看全部，
  /// 收银员/服务员等其他角色只能查看当天的订单
  static bool get canSeeAllOrders =>
      roleId == 0 || roleId == 1 || roleName.contains('店长');

  static Future<void> load() async {
    // 防御式读取：旧版 APP 缓存里同一 key 可能存的是字符串/布尔，
    // 直接 getInt/getBool 会抛类型转换异常导致启动黑屏，全部经字符串转换兜底
    try {
      final p = await SharedPreferences.getInstance();
      token = '${p.get('token') ?? ''}';
      wenxunId = int.tryParse('${p.get('wenxun_id') ?? ''}') ?? 0;
      shopName = '${p.get('shop_name') ?? ''}';
      shopPhone = '${p.get('shop_phone') ?? ''}';
      logo = '${p.get('logo') ?? ''}';
      staffId = int.tryParse('${p.get('staff_id') ?? ''}') ?? 0;
      staffName = '${p.get('staff_name') ?? ''}';
      roleId = int.tryParse('${p.get('role_id') ?? ''}') ?? 0;
      roleName = '${p.get('role_name') ?? ''}';
      hangye = int.tryParse('${p.get('hangye') ?? ''}') ?? 1;
      final va = '${p.get('vipadd') ?? ''}'.toLowerCase();
      vipadd = va == 'true' || va == '1';
      final rawKds = p.get('kds_cats');
      kdsCats = rawKds == null ? null : _parseKdsCats('$rawKds');
      kdsName = '${p.get('kds_name') ?? ''}';
    } catch (_) {
      // 缓存损坏时按未登录处理，不影响启动
    }
  }

  static Future<void> save(Map<String, dynamic> data) async {
    token = (data['token'] ?? '').toString();
    wenxunId = int.tryParse('${data['id']}') ?? 0;
    shopName = (data['name'] ?? data['wenxun_name'] ?? '').toString();
    shopPhone = (data['phone'] ?? '').toString();
    logo = (data['logo'] ?? '').toString();
    staffId = int.tryParse('${data['staff_id']}') ?? 0;
    staffName = (data['staff_name'] ?? '').toString();
    roleId = int.tryParse('${data['role_id']}') ?? 0;
    roleName = (data['role_name'] ?? '').toString();
    hangye = int.tryParse('${data['hangye']}') ?? 1;
    vipadd = int.tryParse('${data['vipadd']}') == 1;
    // KDS 厨显权限（v3.3.299c）：登录返回原样下发（null=无权限 ''=全部 '1,3'=指定）
    final kdsRaw = data['kds_cats'];
    if (kdsRaw == null) {
      kdsCats = null;
    } else {
      kdsCats = _parseKdsCats('$kdsRaw');
    }
    kdsName = (data['kds_name'] ?? '').toString();

    final p = await SharedPreferences.getInstance();
    await p.setString('token', token);
    await p.setInt('wenxun_id', wenxunId);
    await p.setString('shop_name', shopName);
    await p.setString('shop_phone', shopPhone);
    await p.setString('logo', logo);
    await p.setInt('staff_id', staffId);
    await p.setString('staff_name', staffName);
    await p.setInt('role_id', roleId);
    await p.setString('role_name', roleName);
    await p.setInt('hangye', hangye);
    await p.setBool('vipadd', vipadd);
    if (kdsCats == null) {
      await p.remove('kds_cats');
    } else if (kdsCats!.isEmpty) {
      await p.setString('kds_cats', ''); // 空串 = 有权限·全部分类
    } else {
      await p.setString('kds_cats', kdsCats!.join(','));
    }
    await p.setString('kds_name', kdsName);
  }

  /// 更新商户 logo（登录返回/云端拉取共用），同步内存与持久化
  /// v3.3.282 补：logo 在登录之后才通过小程序上传的商户，无需重新登录即可生效
  static Future<void> setLogo(String v) async {
    logo = v;
    final p = await SharedPreferences.getInstance();
    await p.setString('logo', v);
  }

  static Future<void> clear() async {
    token = '';
    wenxunId = 0;
    shopName = '';
    shopPhone = '';
    logo = '';
    staffId = 0;
    staffName = '';
    roleId = 0;
    roleName = '';
    hangye = 1;
    vipadd = false;
    kdsCats = null;
    kdsName = '';
    // 只删登录相关的键：绝不能 p.clear()——那会把本机配置（称重设备、
    // USB/蓝牙打印机、钱箱、主题、显示设置…）一起抹掉，收银员换班退出后
    // 又要重新设置一遍。见 v3.3.209 修复。
    final p = await SharedPreferences.getInstance();
    for (final k in const [
      'token', 'wenxun_id', 'shop_name', 'shop_phone', 'logo',
      'staff_id', 'staff_name', 'role_id', 'role_name',
      'hangye', 'vipadd', 'kds_cats', 'kds_name',
    ]) {
      await p.remove(k);
    }
  }

  /// 上班时间（当天首次登录，交班单用；取自登录时间兜底）
  static String get shiftStart {
    final now = DateTime.now();
    return '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
  }
}
