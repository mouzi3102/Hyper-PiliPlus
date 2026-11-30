import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// WebDAV 连接配置（显式传入，不依赖 Pref 里可能还没保存的旧值）。
///
/// [uri] 为服务器地址；[username]/[password] 为 Basic Auth 凭据；
/// [directory] 为用户填写的云端目录，默认 `/`，可为多级路径（如 `dav/backup`）。
typedef WebDavConfig = ({
  String uri,
  String username,
  String password,
  String directory,
  bool allowBadCert,
});

/// WebDAV 备份异常——全部携带对用户友好的中文文案，UI 层直接 Toast，
/// 不允许把 `e.toString()`（英文 DioException / XML 错误体）冒到界面。
class WebDavException implements Exception {
  WebDavException(this.message);

  /// 用户可见的中文错误描述
  final String message;

  @override
  String toString() => message;
}

/// 手写标准 WebDAV PUT/GET/ MKCOL/PROPFIND 客户端（纯 Dart，不依赖 Flutter UI）。
///
/// 设计要点（对应真机上踩过的坑）：
/// - 独立 Dio 实例，不复用项目 `Request.dio`：避免 B 站 ApiInterceptor 强塞的
///   header / Cookie 污染 WebDAV 请求；
/// - 每次调用新建 Dio，不做跨调用配置缓存，杜绝「改了配置不生效」；
/// - 超时：connect 15s、send/receive 60s（原实现三个都 12s，坚果云等公网
///   上传几百 KB 设置 JSON 会超时）；
/// - `validateStatus: (_) => true` 手动判码：4xx 的 XML 错误体不是 `List<int>`，
///   带泛型反序列化会在赋值处类型转换崩溃，因此 PUT 不写泛型、响应取 plain；
/// - 所有非 2xx 状态码统一映射为中文文案。
///
/// 最终写入路径：`{base}/{directory}/{appName}/piliplus_settings_<platform>.json`。
class WebDavClient {
  WebDavClient({
    required this.config,
    required this.appName,
    required this.platformName,
    // https 自签证书（家用 NAS / OpenList / 内网 WebDAV）：为 true 时忽略证书校验；
    // false 时证书异常按「证书校验失败」文案提示，不放行
    this.allowBadCertificate = false,
    // 坚果云等公网 WebDAV 响应偏慢：连接 15s，收发 60s
    this.connectTimeout = const Duration(seconds: 15),
    this.sendTimeout = const Duration(seconds: 60),
    this.receiveTimeout = const Duration(seconds: 60),
    this.tracer,
  });

  final WebDavConfig config;

  /// 应用名（作为云端目录下的子目录名）
  final String appName;

  /// 平台标识（拼进备份文件名，区分手机/平板/桌面）
  final String platformName;

  /// 是否忽略 https 证书校验（自签证书场景必须打开）
  final bool allowBadCertificate;

  final Duration connectTimeout;
  final Duration sendTimeout;
  final Duration receiveTimeout;

  /// 可选的步骤追踪回调（协议验证用）：step 为步骤名，statusCode 为该步响应码。
  final void Function(String step, int statusCode)? tracer;

  /// 备份文件名保持历史命名，老备份要能读回来
  String get backupFileName => 'piliplus_settings_$platformName.json';

  /// 规范化后的 base 地址：补 scheme、保证路径以 `/` 结尾。
  String get _baseUrl {
    var raw = config.uri.trim();
    if (raw.isEmpty) {
      throw WebDavException('服务器地址为空');
    }
    // 无 scheme 的局域网地址（如 `192.168.1.5:5005`）自动补 `http://`
    if (!RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*://').hasMatch(raw)) {
      raw = 'http://$raw';
    }
    final uri = Uri.parse(raw);
    var path = uri.path;
    if (!path.endsWith('/')) {
      path = '$path/';
    }
    return uri.replace(path: path).toString();
  }

  /// 用户目录拆分后的段（去掉空段、首尾空白），逐段编码时使用。
  List<String> get _dirSegments => config.directory
      .trim()
      .split('/')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  /// 目标目录段：用户目录 + 应用名（MKCOL / PROPFIND 作用于此）。
  List<String> get _targetDirSegments => [..._dirSegments, appName];

  Uri _uriOfSegments(List<String> segments) {
    final base = Uri.parse(_baseUrl);
    final encoded = segments.map(Uri.encodeComponent).join('/');
    final suffix = encoded.isEmpty ? '' : '$encoded/';
    return base.replace(path: '${base.path}$suffix');
  }

  /// 备份文件完整地址。
  Uri get _backupFileUri {
    final base = Uri.parse(_baseUrl);
    final segments = [..._targetDirSegments, backupFileName];
    final encoded = segments.map(Uri.encodeComponent).join('/');
    return base.replace(path: '${base.path}$encoded');
  }

  String get _basicAuthHeader =>
      'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}';

  /// 每次新建独立 Dio：不复用项目请求客户端，也不跨调用缓存实例。
  Dio _newDio() {
    final dio = Dio(BaseOptions(
      connectTimeout: connectTimeout,
      sendTimeout: sendTimeout,
      receiveTimeout: receiveTimeout,
      // http→https 跳转的 NAS 很常见，允许跟随重定向
      followRedirects: true,
      // 手动处理所有状态码，避免 dio 抛异常时丢失状态信息与响应片段
      validateStatus: (_) => true,
      headers: {
        HttpHeaders.authorizationHeader: _basicAuthHeader,
        HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
      },
    ));
    // 自签证书放行：默认 Dio 会以 badCertificate 抛异常，家用 NAS / OpenList
    // 这类 10 年自签证书站点会直接连不上，需要显式替换 HttpClient 的校验回调。
    if (allowBadCertificate) {
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () => HttpClient()
          ..badCertificateCallback = (cert, host, port) => true,
      );
    }
    return dio;
  }

  /// 备份：PUT 上传设置 JSON 字节。
  ///
  /// 先直写目标文件；遇 404/409（父目录不存在或根目录不允许直接建文件，
  /// 典型如坚果云根目录）→ 逐级 MKCOL 建目录后重试一次同一路径。
  Future<void> putBackup(List<int> bytes) async {
    final dio = _newDio();
    final fileUri = _backupFileUri;
    try {
      // 不声明泛型：4xx 的 XML 错误体不是 `List<int>`，带泛型会在赋值处
      // 类型转换崩溃——这是同系项目实机定位到的根因，必须照此写法。
      var resp = await dio.putUri(
        fileUri,
        data: bytes,
        options: Options(
          responseType: ResponseType.plain,
          headers: {Headers.contentLengthHeader: bytes.length},
        ),
      );
      var code = resp.statusCode ?? 0;
      tracer?.call('PUT-first', code);

      // 404/409 视为「父目录不存在/不允许建文件」→ 逐级建目录后重试一次
      if (code == 404 || code == 409) {
        await _ensureDirs(dio);
        resp = await dio.putUri(
          fileUri,
          data: bytes,
          options: Options(
            responseType: ResponseType.plain,
            headers: {Headers.contentLengthHeader: bytes.length},
          ),
        );
        code = resp.statusCode ?? 0;
        tracer?.call('PUT-retry', code);
      }
      _checkStatus(resp, action: '备份', write: true);
    } on DioException catch (e) {
      throw _toChinese(e);
    }
  }

  /// 恢复：GET 下载备份内容，解码后校验必须是 JSON Map，否则判定备份损坏。
  /// 返回校验通过的 Map，供上层导入。
  Future<Map<String, dynamic>> readBackupMap() async {
    final dio = _newDio();
    try {
      final resp = await dio.getUri<List<int>>(
        _backupFileUri,
        options: Options(responseType: ResponseType.bytes),
      );
      tracer?.call('GET', resp.statusCode ?? 0);
      _checkStatus(resp, action: '恢复', write: false);

      final bytes = List<int>.from(resp.data ?? const []);
      // 允许畸形字节先解出文本，再交给 JSON 解析判真伪，避免脏字节直接崩
      final raw = utf8.decode(bytes, allowMalformed: true);
      Object? decoded;
      try {
        decoded = jsonDecode(raw);
      } on FormatException {
        throw WebDavException('备份文件已损坏或不是本应用的备份');
      }
      if (decoded is! Map<String, dynamic>) {
        throw WebDavException('备份文件已损坏或不是本应用的备份');
      }
      return decoded;
    } on DioException catch (e) {
      throw _toChinese(e);
    }
  }

  /// 保存配置前的真实验证：用刚输入的凭据访问目标目录。
  ///
  /// 优先 MKCOL 逐级建目录（幂等，405/409/412 也算通）；服务器禁止建目录时
  /// 退而用 PROPFIND（`Depth: 0`，200/207）探测目录是否已存在。
  Future<void> verifyConfig() async {
    final dio = _newDio();
    try {
      try {
        await _ensureDirs(dio);
      } on WebDavException {
        // MKCOL 被拒（如 403）：可能目录已存在，用 PROPFIND 再探一次
        await _propfindTargetDir(dio);
      }
    } on DioException catch (e) {
      throw _toChinese(e);
    }
  }

  /// 逐级 MKCOL 建目录：从 base 之后的目标目录段逐段创建。
  /// 2xx/405/409/412 一律视为「目录已存在/成功」；403 等拒绝由 _checkStatus
  /// 抛出对应中文异常。
  Future<void> _ensureDirs(Dio dio) async {
    final base = Uri.parse(_baseUrl);
    var cum = <String>[];
    for (final seg in _targetDirSegments) {
      cum.add(seg);
      final encoded = cum.map(Uri.encodeComponent).join('/');
      final dirUri = base.replace(path: '${base.path}$encoded/');
      final resp = await dio.requestUri<Object>(
        dirUri,
        data: '',
        options: Options(method: 'MKCOL', responseType: ResponseType.plain),
      );
      final code = resp.statusCode ?? 0;
      tracer?.call('MKCOL:$seg', code);
      final ok = (code >= 200 && code < 300) ||
          code == 405 ||
          code == 409 ||
          code == 412;
      if (ok) {
        continue;
      }
      // 401/403/404 等走统一中文映射，不把英文异常抛到 UI
      _checkStatus(resp, action: '连接', write: true);
    }
  }

  /// PROPFIND 探测目标目录是否存在（Depth: 0，200/207 视为通）。
  Future<void> _propfindTargetDir(Dio dio) async {
    final dirUri = _uriOfSegments(_targetDirSegments);
    final resp = await dio.requestUri<Object>(
      dirUri,
      data: '',
      options: Options(
        method: 'PROPFIND',
        responseType: ResponseType.plain,
        headers: {'Depth': '0'},
      ),
    );
    final code = resp.statusCode ?? 0;
    tracer?.call('PROPFIND', code);
    if (code == 200 || code == 207) {
      return;
    }
    _checkStatus(resp, action: '连接', write: false);
  }

  /// 状态码 → 中文文案映射；[write] 区分 404 是「写入时目录缺失」还是「读取时文件缺失」。
  void _checkStatus(Response resp,
      {required String action, required bool write}) {
    final code = resp.statusCode ?? 0;
    if (code >= 200 && code < 300) {
      return;
    }
    final snippet = _snippet(resp.data);
    final tail = snippet.isEmpty ? '' : '，响应：$snippet';
    switch (code) {
      case 401:
      case 403:
        throw WebDavException('认证失败：用户名或密码错误，坚果云请使用『应用密码』$tail');
      case 404:
        if (write) {
          throw WebDavException('目录不存在且不允许自动创建，请改到一个已存在的目录$tail');
        }
        throw WebDavException('云端没有备份文件，请先备份$tail');
      case 413:
      case 507:
        throw WebDavException('服务器空间不足或文件超限$tail');
      default:
        throw WebDavException('$action失败：服务器返回状态码 $code$tail');
    }
  }

  /// 截取响应正文片段（最多 120 字符，压缩空白），便于用户回传定位。
  String _snippet(Object? data) {
    String body;
    if (data is List<int>) {
      body = utf8.decode(data, allowMalformed: true);
    } else if (data != null) {
      body = data.toString();
    } else {
      body = '';
    }
    var snippet = body.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (snippet.length > 120) {
      snippet = '${snippet.substring(0, 120)}…';
    }
    return snippet;
  }

  /// Dio 异常 → 中文文案映射。
  WebDavException _toChinese(DioException e) {
    // IO 适配器在 TLS 握手失败时抛的是 DioExceptionType.unknown + HandshakeException
    // （并不总是 badCertificate），若不单独识别，用户只会看到「未知错误」。
    final error = e.error;
    if (error is HandshakeException ||
        error is TlsException ||
        error is CertificateException) {
      return WebDavException(
          '证书校验失败：服务器使用了自签或不受信任的证书。若这是你自己的 NAS / OpenList，请打开「忽略证书校验」后重试');
    }
    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return WebDavException('连接超时，请检查网络与服务器地址');
      case DioExceptionType.badCertificate:
        return WebDavException(
            '证书校验失败：服务器使用了自签或不受信任的证书。若这是你自己的 NAS / OpenList，请打开「忽略证书校验」后重试');
      case DioExceptionType.connectionError:
        return WebDavException('连接服务器失败，请检查网络与地址');
      case DioExceptionType.badResponse:
        return WebDavException('服务器返回异常响应');
      default:
        return WebDavException('网络请求失败：${e.message ?? '未知错误'}');
    }
  }
}
