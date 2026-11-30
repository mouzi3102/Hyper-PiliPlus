import 'dart:convert';

import 'package:PiliPlus/common/constants.dart';
import 'package:PiliPlus/common/widgets/pair.dart';
import 'package:PiliPlus/pages/webdav/webdav_client.dart';
import 'package:PiliPlus/utils/device_utils.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';

/// WebDAV 业务薄封装：只负责「读/收配置 → 调客户端 → Toast 中文结果」，
/// 协议细节全部在 [WebDavClient]。
class WebDav {
  WebDav._internal();
  static final WebDav _instance = WebDav._internal();
  factory WebDav() => _instance;

  /// 重入锁：备份/恢复/保存配置期间重复点击直接忽略，避免并发上传写坏备份。
  bool _busy = false;

  /// 从本地配置读取默认值（UI 显式传配置时优先用传入值，避免读到未保存的旧值）。
  WebDavConfig _configFromPref() => (
        uri: Pref.webdavUri,
        username: Pref.webdavUsername,
        password: Pref.webdavPassword,
        directory: Pref.webdavDirectory,
        allowBadCert: Pref.webdavAllowBadCert,
      );

  WebDavClient _client(WebDavConfig config) => WebDavClient(
        config: config,
        appName: Constants.appName,
        platformName: DeviceUtils.platformName,
        // 自签证书站点（家用 NAS / OpenList / 内网）由用户在设置页开关决定是否放行
        allowBadCertificate: config.allowBadCert,
      );

  /// 保存配置前的凭据/目录验证；返回 (成功, 错误文案)。
  /// [config] 传入界面当前输入值；为空时回退到 Pref。
  Future<Pair<bool, String?>> init({WebDavConfig? config}) async {
    final c = config ?? _configFromPref();
    if (_busy) {
      return Pair(first: false, second: '正在处理，请稍候');
    }
    _busy = true;
    SmartDialog.showLoading();
    try {
      await _client(c).verifyConfig();
      return Pair(first: true, second: null);
    } on WebDavException catch (e) {
      return Pair(first: false, second: e.message);
    } catch (e) {
      return Pair(first: false, second: '连接失败：$e');
    } finally {
      _busy = false;
      SmartDialog.dismiss();
    }
  }

  /// 备份当前设置到云端。
  Future<void> backup({WebDavConfig? config}) async {
    final c = config ?? _configFromPref();
    if (_busy) {
      return;
    }
    _busy = true;
    SmartDialog.showLoading();
    try {
      final data = GStorage.exportAllSettings();
      await _client(c).putBackup(utf8.encode(data));
      SmartDialog.showToast('备份成功');
    } on WebDavException catch (e) {
      SmartDialog.showToast('备份失败：${e.message}');
    } catch (e) {
      SmartDialog.showToast('备份失败：$e');
    } finally {
      _busy = false;
      SmartDialog.dismiss();
    }
  }

  /// 从云端恢复设置；校验通过后才导入，成功后提示部分设置需重启生效。
  Future<void> restore({WebDavConfig? config}) async {
    final c = config ?? _configFromPref();
    if (_busy) {
      return;
    }
    _busy = true;
    SmartDialog.showLoading();
    try {
      final map = await _client(c).readBackupMap();
      await GStorage.importAllSettings(jsonEncode(map));
      SmartDialog.showToast('恢复成功，部分设置需重启生效');
    } on WebDavException catch (e) {
      SmartDialog.showToast('恢复失败：${e.message}');
    } catch (e) {
      SmartDialog.showToast('恢复失败：$e');
    } finally {
      _busy = false;
      SmartDialog.dismiss();
    }
  }
}
