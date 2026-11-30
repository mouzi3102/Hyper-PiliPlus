import 'package:PiliPlus/common/style.dart';
import 'package:PiliPlus/common/widgets/scaffold/simple_scaffold.dart';
import 'package:PiliPlus/common/widgets/view_insets_safe_area.dart';
import 'package:PiliPlus/pages/webdav/webdav.dart';
import 'package:PiliPlus/pages/webdav/webdav_client.dart';
import 'package:PiliPlus/utils/storage.dart';
import 'package:PiliPlus/utils/storage_key.dart';
import 'package:PiliPlus/utils/storage_pref.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:material_ui/material_ui.dart';

class WebDavSettingPage extends StatefulWidget {
  const WebDavSettingPage({
    super.key,
    this.showAppBar = true,
  });

  final bool showAppBar;

  @override
  State<WebDavSettingPage> createState() => _WebDavSettingPageState();
}

class _WebDavSettingPageState extends State<WebDavSettingPage> {
  final _uriCtr = TextEditingController(text: Pref.webdavUri);
  final _usernameCtr = TextEditingController(text: Pref.webdavUsername);
  final _passwordCtr = TextEditingController(text: Pref.webdavPassword);
  final _directoryCtr = TextEditingController(text: Pref.webdavDirectory);
  bool _obscureText = true;

  /// 忽略 https 证书校验：自签证书站点（OpenList / 家用 NAS / 内网）必须开启，
  /// 否则 Dio 直接以 badCertificate 拒连，表现为「证书校验失败」。
  bool _allowBadCert = Pref.webdavAllowBadCert;

  /// 取界面当前输入值组装配置：保存/备份/恢复都用它，
  /// 不依赖 Pref 里可能还没保存的旧值。
  WebDavConfig _currentConfig() => (
        uri: _uriCtr.text.trim(),
        username: _usernameCtr.text.trim(),
        password: _passwordCtr.text,
        directory: _directoryCtr.text.trim(),
        allowBadCert: _allowBadCert,
      );

  @override
  void dispose() {
    _uriCtr.dispose();
    _usernameCtr.dispose();
    _passwordCtr.dispose();
    _directoryCtr.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final showAppBar = widget.showAppBar;
    final padding = MediaQuery.viewPaddingOf(context);
    return SimpleScaffold(
      appBar: showAppBar ? AppBar(title: const Text('WebDAV 设置')) : null,
      body: ViewInsetsSafeArea(
        child: ListView(
          padding: padding.copyWith(
            top: 20,
            left: 20 + (showAppBar ? padding.left : 0),
            right: 20 + (showAppBar ? padding.right : 0),
            bottom: padding.bottom + 100,
          ),
          children: [
            TextField(
              controller: _uriCtr,
              decoration: const InputDecoration(
                labelText: '地址',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _usernameCtr,
              decoration: const InputDecoration(
                labelText: '用户',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _passwordCtr,
              autofillHints: const [AutofillHints.password],
              decoration: InputDecoration(
                labelText: '密码',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  onPressed: () => setState(() => _obscureText = !_obscureText),
                  icon: _obscureText
                      ? const Icon(Icons.visibility)
                      : const Icon(Icons.visibility_off),
                ),
              ),
              obscureText: _obscureText,
            ),
            const SizedBox(height: 20),
            TextField(
              controller: _directoryCtr,
              decoration: const InputDecoration(
                labelText: '路径',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 20),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('忽略证书校验'),
              subtitle: const Text(
                '自签证书 / 家用 NAS / 内网 WebDAV 才需要打开；公网服务请保持关闭',
              ),
              value: _allowBadCert,
              onChanged: (value) => setState(() => _allowBadCert = value),
            ),
            const SizedBox(height: 20),
            Row(
              children: [
                Expanded(
                  child: FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: Style.mdRadius,
                      ),
                    ),
                    onPressed: () => WebDav().backup(config: _currentConfig()),
                    child: const Text('备份设置'),
                  ),
                ),
                const SizedBox(width: 20),
                Expanded(
                  child: FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      shape: const RoundedRectangleBorder(
                        borderRadius: Style.mdRadius,
                      ),
                    ),
                    onPressed: () => WebDav().restore(config: _currentConfig()),
                    child: const Text('恢复设置'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      fab: Padding(
        padding: .only(
          right: kFloatingActionButtonMargin + (showAppBar ? padding.right : 0),
          bottom: kFloatingActionButtonMargin + padding.bottom,
        ),
        child: ViewInsetsSafeArea(
          child: FloatingActionButton(
            child: const Icon(Icons.save),
            onPressed: () async {
              final config = _currentConfig();
              if (config.uri.isEmpty) {
                SmartDialog.showToast('请填写服务器地址');
                return;
              }
              // 先用刚输入的凭据/目录真实验证连通性，通过后才落库并提示成功；
              // 失败时直接展示客户端映射出的中文错误（401 识别为认证失败）。
              final res = await WebDav().init(config: config);
              if (res.first) {
                await GStorage.setting.putAll({
                  SettingBoxKey.webdavUri: config.uri,
                  SettingBoxKey.webdavUsername: config.username,
                  SettingBoxKey.webdavPassword: config.password,
                  SettingBoxKey.webdavDirectory: config.directory,
                  SettingBoxKey.webdavAllowBadCert: config.allowBadCert,
                });
                SmartDialog.showToast('配置成功');
              } else {
                SmartDialog.showToast('配置失败：${res.second}');
              }
            },
          ),
        ),
      ),
    );
  }
}
