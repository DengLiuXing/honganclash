import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'hongan_rules.g.dart';

/// HongAn (红岸) panel endpoints.
///
/// The panel hands the desktop client its own `subscribe_url`, a plain
/// subscription link carrying the account token. That link no longer returns a
/// usable Clash config; the plaintext nodes come from `/user/server/fetch`.
/// The desktop client sends the raw JWT as the whole `Authorization` value; a
/// `Bearer` prefix is rejected.
const honganApiBaseUrl = 'http://hn.luoyaccc.com/api/v1';

const honganUserAgent = 'Mozilla/5.0 (dart:io) SuperAccelerator';

const honganNodeHost = 'hn.hngggg.top';

const honganNodeSni = 'down.xlkooiss.com';

const honganInfoPort = 27609;

/// Node table captured from the panel's `/user/server/fetch` (2026-10). Since
/// 2026-12-24 that endpoint answers `{"data": []}`, so an empty table falls back
/// to these ports; the node password is still the account uuid.
const honganTemplatePorts = <(String, int)>[
  ('香港1 稳定入口', 27611),
  ('香港2 稳定入口', 27612),
  ('香港3 稳定入口', 27613),
  ('台湾1 稳定入口', 27621),
  ('台湾2 稳定入口', 27622),
  ('日本1 稳定入口', 27631),
  ('日本2 稳定入口', 27632),
  ('日本3 稳定入口', 27633),
  ('新加坡1 稳定入口', 27641),
  ('新加坡2 稳定入口', 27642),
  ('新加坡3 稳定入口', 27643),
  ('美国1 稳定入口', 27651),
  ('美国2 稳定入口', 27652),
  ('韩国1 稳定入口', 27661),
  ('韩国2 稳定入口', 27662),
  ('加拿大 稳定入口', 27671),
  ('泰国 稳定入口', 27678),
  ('马来西亚 稳定入口', 27679),
];

List<HonganServer> honganTemplateServers() => [
  for (final (name, port) in honganTemplatePorts)
    HonganServer(
      name: name,
      host: honganNodeHost,
      port: port,
      serverName: honganNodeSni,
      insecure: false,
    ),
];

/// 默认附加规则：公共广告/统计拦截表，客户端不存储规则本体。
///
/// 第一优先是 MetaCubeX 的 `category-ads-all`（与 FlClash 内置的 GEOSITE 数据同源、
/// 每日更新）；它拉不到时退到 ACL4SSR 的 BanAD（classical 格式）；两者都失败就
/// 不挂 provider —— 配置里 516 条红岸规则照旧生效，只是少了这层补充拦截。
enum HonganAdRuleBehavior { domain, classical }

class HonganAdRuleSource {
  final String label;
  final String url;
  final HonganAdRuleBehavior behavior;

  /// mihomo reads `yaml` for a `payload:` list and `text` for one rule per line.
  final String format;

  const HonganAdRuleSource(
    this.label,
    this.url,
    this.behavior, {
    this.format = 'yaml',
  });
}

const honganAdRuleSources = <HonganAdRuleSource>[
  HonganAdRuleSource(
    'MetaCubeX category-ads-all',
    'https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/meta/geo/geosite/category-ads-all.yaml',
    HonganAdRuleBehavior.domain,
  ),
  HonganAdRuleSource(
    'ACL4SSR BanAD',
    'https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/BanAD.list',
    HonganAdRuleBehavior.classical,
    format: 'text',
  ),
];

/// 规则源解析结果：`source` 为 null 表示全部不可用；`fellBack` 表示默认源失败、
/// 用的是备份。
typedef HonganAdRuleResolution = ({HonganAdRuleSource? source, bool fellBack});

const honganAdRuleProviderName = 'hongan-ban-ad';

const honganAdRuleMinBytes = 1024;

/// 并发探测 [honganAdRuleSources]，返回优先级最高的可用源。
///
/// 串行时两个源都拉不到要等满两轮 [timeout]（导入/刷新白等 16 秒），并发后只等一轮。
Future<HonganAdRuleResolution> resolveHonganAdRuleSource({
  Duration timeout = const Duration(seconds: 8),
}) async {
  final reachable = await Future.wait(
    honganAdRuleSources.map((source) => _reachable(source.url, timeout)),
  );
  final index = reachable.indexOf(true);
  if (index < 0) {
    return (source: null, fellBack: false);
  }
  return (source: honganAdRuleSources[index], fellBack: index > 0);
}

/// 规则源降级时给用户的一句话；主源可用时返回 null。
String? honganRuleNotice(HonganAdRuleResolution resolution) {
  final source = resolution.source;
  if (source == null) {
    return '公共广告规则源暂时都拉不到，本次配置未附加规则集'
        '（红岸 ${honganRules.length} 条规则仍生效）。';
  }
  if (resolution.fellBack) {
    return '默认广告规则源不可用，已自动改用备份：${source.label}。';
  }
  return null;
}

Future<bool> _reachable(String url, Duration timeout) async {
  final client = HttpClient()..connectionTimeout = timeout;
  final deadline = DateTime.now().add(timeout);
  try {
    final request = await client.getUrl(Uri.parse(url)).timeout(timeout);
    request.headers.set(HttpHeaders.userAgentHeader, honganUserAgent);
    final response = await request.close().timeout(timeout);
    if (response.statusCode != HttpStatus.ok) {
      await response.drain<void>().timeout(timeout);
      return false;
    }
    var bytes = 0;
    await for (final chunk in response.timeout(timeout)) {
      bytes += chunk.length;
      if (bytes >= honganAdRuleMinBytes) {
        break;
      }
      // 流上的 timeout 只管相邻两段之间的间隔，一个慢吞吞吐字节的源能拖住导入。
      if (DateTime.now().isAfter(deadline)) {
        break;
      }
    }
    return bytes >= honganAdRuleMinBytes;
  } catch (_) {
    return false;
  } finally {
    client.close(force: true);
  }
}

/// Panel calls go direct. `HttpOverrides.global` sends every other request
/// through the running Core, and a Core whose profile is dead answers 502 —
/// which is precisely the situation in which a user has to sign in again.
final Dio _panelDio = Dio()
  ..httpClientAdapter = IOHttpClientAdapter(
    createHttpClient: () {
      final client = HttpClient();
      client.findProxy = (_) => 'DIRECT';
      return client;
    },
  );

class HonganApiException implements Exception {
  final String message;
  final int? statusCode;

  const HonganApiException(this.message, {this.statusCode});

  @override
  String toString() {
    return statusCode == null ? message : '$message ($statusCode)';
  }
}

/// What the panel returns for one successful login.
class HonganSession {
  final String email;

  /// Subscription token, already embedded in [HonganSubscription.subscribeUrl].
  final String subscriptionToken;

  /// Panel bearer, sent as the raw `Authorization` header.
  final String jwt;

  const HonganSession({
    required this.email,
    required this.subscriptionToken,
    required this.jwt,
  });
}

class HonganSubscription {
  final String subscribeUrl;
  final int upload;
  final int download;
  final int transferEnable;
  final DateTime? expiredAt;
  final String? planName;
  final String? uuid;
  final String jwt;

  const HonganSubscription({
    required this.subscribeUrl,
    this.upload = 0,
    this.download = 0,
    this.transferEnable = 0,
    this.expiredAt,
    this.planName,
    this.uuid,
    this.jwt = '',
  });

  int get used => upload + download;

  bool get hasQuota => transferEnable > 0;

  double get usedRatio {
    if (!hasQuota) {
      return 0;
    }
    return (used / transferEnable).clamp(0.0, 1.0);
  }

  bool get isExpired {
    final expiredAt = this.expiredAt;
    return expiredAt != null && expiredAt.isBefore(DateTime.now());
  }
}

typedef HonganImport = ({
  HonganSession session,
  HonganSubscription subscription,
});

class HonganAccount {
  final String email;
  final String jwt;
  final String subscriptionToken;
  final String uuid;

  const HonganAccount({
    required this.email,
    required this.jwt,
    required this.subscriptionToken,
    required this.uuid,
  });

  Map<String, Object?> toJson() => {
    'email': email,
    'jwt': jwt,
    'token': subscriptionToken,
    'uuid': uuid,
  };

  static HonganAccount? fromJson(Object? value) {
    if (value is! Map) {
      return null;
    }
    final email = _stringOf(value['email']);
    final jwt = _stringOf(value['jwt']);
    if (email == null || jwt == null) {
      return null;
    }
    return HonganAccount(
      email: email,
      jwt: jwt,
      subscriptionToken: _stringOf(value['token']) ?? '',
      uuid: _stringOf(value['uuid']) ?? '',
    );
  }
}

class HonganApi {
  HonganApi._();

  Future<HonganSession> login({
    required String email,
    required String password,
  }) async {
    final body = await _request(
      '/passport/auth/login',
      method: 'POST',
      body: {'email': email, 'password': password},
    );
    final data = _dataOf(body);
    final subscriptionToken = _stringOf(data['token']);
    final jwt = _stringOf(data['auth_data']);
    if (subscriptionToken == null || jwt == null) {
      throw const HonganApiException('面板未返回登录凭证');
    }
    return HonganSession(
      email: email,
      subscriptionToken: subscriptionToken,
      jwt: jwt,
    );
  }

  Future<HonganSubscription> subscription(HonganSession session) async {
    final body = await _request('/user/getSubscribe', jwt: session.jwt);
    final data = _dataOf(body);
    final subscribeUrl = _stringOf(data['subscribe_url']);
    if (subscribeUrl == null) {
      throw const HonganApiException('面板未返回订阅地址，账号可能已到期');
    }
    final info = await _infoOf(session.jwt);
    final upload = _intOf(data['u']);
    final download = _intOf(data['d']);
    final transferEnable = _intOf(data['transfer_enable']);
    final plan = data['plan'] ?? info['plan'];
    return HonganSubscription(
      subscribeUrl: subscribeUrl,
      upload: upload == 0 ? _intOf(info['u']) : upload,
      download: download == 0 ? _intOf(info['d']) : download,
      transferEnable: transferEnable == 0
          ? _intOf(info['transfer_enable'])
          : transferEnable,
      expiredAt: _dateOf(data['expired_at']) ?? _dateOf(info['expired_at']),
      planName: plan is Map ? _stringOf(plan['name']) : null,
      uuid: _stringOf(data['uuid']) ?? _stringOf(info['uuid']),
      jwt: session.jwt,
    );
  }

  /// Panel-maintained plaintext node table; the subscription URL itself now
  /// returns an encrypted body that a standard Clash client cannot parse. Falls
  /// back to [honganTemplateServers] when the panel returns no nodes, which it
  /// started doing on 2026-12-24 (`{"data": []}`).
  Future<List<HonganServer>> servers({required String jwt}) async {
    try {
      final body = await _request('/user/server/fetch', jwt: jwt);
      final data = body['data'];
      final raw = data is List ? data : (data is Map ? data['servers'] : null);
      if (raw is List) {
        final servers = <HonganServer>[];
        for (final item in raw) {
          if (item is! Map) {
            continue;
          }
          final json = item.map<String, Object?>(
            (key, value) => MapEntry('$key', value),
          );
          final server = HonganServer.tryParse(json);
          if (server != null) {
            servers.add(server);
          }
        }
        servers.sort((a, b) => a.port.compareTo(b.port));
        if (servers.isNotEmpty) {
          return servers;
        }
      }
    } on HonganApiException {
      // Panel errors fall through to the template instead of failing the import.
    }
    return honganTemplateServers();
  }

  /// Some panel versions keep the quota and uuid only on `/user/info`, which
  /// only fills gaps: a panel answering it badly must not fail the refresh.
  Future<Map<String, Object?>> _infoOf(String jwt) async {
    try {
      return _dataOf(await _request('/user/info', jwt: jwt));
    } on HonganApiException {
      return const {};
    }
  }

  Future<Map<String, Object?>> _request(
    String path, {
    String method = 'GET',
    Map<String, Object?>? body,
    String? jwt,
  }) async {
    final Response<Object?> response;
    try {
      response = await _panelDio.request<Object?>(
        '$honganApiBaseUrl$path',
        data: body == null ? null : json.encode(body),
        options: Options(
          method: method,
          contentType: body == null ? null : Headers.jsonContentType,
          responseType: ResponseType.json,
          validateStatus: (_) => true,
          headers: {
            Headers.acceptHeader: Headers.jsonContentType,
            HttpHeaders.userAgentHeader: honganUserAgent,
            HttpHeaders.authorizationHeader: ?jwt,
          },
        ),
      );
    } on DioException catch (error) {
      throw HonganApiException(_networkMessageOf(error));
    }
    final data = response.data;
    final result = data is Map
        ? data.map((key, value) => MapEntry('$key', value))
        : <String, Object?>{};
    final statusCode = response.statusCode;
    if (statusCode != null && statusCode >= 200 && statusCode < 300) {
      return result;
    }
    throw HonganApiException(
      _messageOf(result, statusCode, path),
      statusCode: statusCode,
    );
  }
}

final honganApi = HonganApi._();

class HonganServer {
  final String name;
  final String host;
  final int port;
  final String serverName;
  final bool insecure;

  const HonganServer({
    required this.name,
    required this.host,
    required this.port,
    required this.serverName,
    required this.insecure,
  });

  static HonganServer? tryParse(Map<String, Object?> json) {
    if ((_stringOf(json['type']) ?? '').toLowerCase() != 'anytls') {
      return null;
    }
    final online = json['is_online'];
    if (online == false || online == 0 || online == '0') {
      return null;
    }
    final port = _intOf(json['port']);
    if (port <= 0 || port == honganInfoPort) {
      return null;
    }
    return HonganServer(
      name: _stringOf(json['name']) ?? '节点$port',
      host: _stringOf(json['host']) ?? honganNodeHost,
      port: port,
      serverName: _stringOf(json['server_name']) ?? honganNodeSni,
      insecure: json['insecure'] == true || _intOf(json['insecure']) != 0,
    );
  }
}

/// Builds the profile the panel cannot give us directly.
///
/// The subscription body is a private encrypted blob and every other client is
/// rejected by the panel's User-Agent allowlist, so nodes come from
/// `/user/server/fetch` and the rules come from [honganRules] — the 516 entries
/// the desktop client itself ships in its subscription config. Dropping them
/// leaves only `MATCH`, which is what made imported profiles behave badly.
String buildHonganConfig({
  required List<HonganServer> servers,
  required String uuid,
  HonganAdRuleSource? adRuleSource,
}) {
  final names = <String>[];
  final usedNames = <String>{};
  for (final server in servers) {
    var name = server.name;
    if (!usedNames.add(name)) {
      name = '${server.name} (${server.port})';
      var suffix = 2;
      while (!usedNames.add(name)) {
        name = '${server.name} (${server.port}-$suffix)';
        suffix++;
      }
    }
    names.add(name);
  }

  final buffer = StringBuffer()
    ..writeln('mixed-port: 7890')
    ..writeln('allow-lan: false')
    ..writeln('bind-address: "*"')
    ..writeln('mode: rule')
    ..writeln('log-level: info')
    ..writeln('ipv6: false')
    ..writeln('unified-delay: true')
    ..writeln('tcp-concurrent: true')
    ..writeln('find-process-mode: always')
    ..writeln('keep-alive-interval: 30')
    ..writeln('geodata-loader: memconservative')
    ..writeln('external-controller: 127.0.0.1:9090')
    ..writeln()
    ..writeln('dns:')
    ..writeln('  enable: true')
    ..writeln('  ipv6: false')
    ..writeln('  enhanced-mode: fake-ip')
    ..writeln('  fake-ip-range: 198.18.0.1/16')
    ..writeln('  fake-ip-filter:')
    ..writeln('    - "*.lan"')
    ..writeln('    - localhost.ptlogin2.qq.com')
    ..writeln('  default-nameserver: [223.5.5.5, 119.29.29.29]')
    ..writeln(
      '  nameserver: ["https://doh.pub/dns-query", '
      '"https://dns.alidns.com/dns-query"]',
    )
    ..writeln('  fallback: ["tls://8.8.4.4", "tls://1.1.1.1"]')
    ..writeln('  proxy-server-nameserver: ["https://doh.pub/dns-query"]')
    ..writeln(
      '  fallback-filter: { geoip: true, geoip-code: CN, '
      'geosite: [gfw], ipcidr: [240.0.0.0/4] }',
    )
    ..writeln()
    ..writeln('proxies:');

  for (var i = 0; i < servers.length; i++) {
    final server = servers[i];
    final host = server.host.isEmpty ? honganNodeHost : server.host;
    final serverName = server.serverName.isEmpty
        ? honganNodeSni
        : server.serverName;
    buffer
      ..writeln('  - name: ${jsonEncode(names[i])}')
      ..writeln('    type: anytls')
      ..writeln('    server: ${jsonEncode(host)}')
      ..writeln('    port: ${server.port}')
      ..writeln('    password: ${jsonEncode(uuid)}')
      ..writeln('    client-fingerprint: chrome')
      ..writeln('    udp: true')
      ..writeln('    alpn: [h2, http/1.1]')
      ..writeln('    sni: ${jsonEncode(serverName)}')
      ..writeln('    skip-cert-verify: ${server.insecure}');
  }

  buffer
    ..writeln()
    ..writeln('proxy-groups:')
    ..writeln('  - name: 自动选择')
    ..writeln('    type: url-test')
    ..writeln('    url: http://cp.cloudflare.com/generate_204')
    ..writeln('    interval: 300')
    ..writeln('    tolerance: 50')
    ..writeln('    proxies:');
  for (final name in names) {
    buffer.writeln('      - ${jsonEncode(name)}');
  }
  buffer
    ..writeln('  - name: 手动选择')
    ..writeln('    type: select')
    ..writeln('    proxies:')
    ..writeln('      - 自动选择');
  for (final name in names) {
    buffer.writeln('      - ${jsonEncode(name)}');
  }
  buffer
    ..writeln('      - DIRECT')
    ..writeln('  - name: 红岸云')
    ..writeln('    type: select')
    ..writeln('    proxies:')
    ..writeln('      - 手动选择')
    ..writeln('      - 自动选择')
    ..writeln('      - DIRECT')
    ..writeln('  - name: 漏网之鱼')
    ..writeln('    type: select')
    ..writeln('    proxies:')
    ..writeln('      - 手动选择')
    ..writeln('      - DIRECT')
    ..writeln()
    ..write(_ruleProviderBlock(adRuleSource))
    ..writeln('rules:')
    ..writeln('  - DOMAIN-SUFFIX,local,DIRECT')
    ..writeln('  - IP-CIDR,127.0.0.0/8,DIRECT,no-resolve')
    ..writeln('  - IP-CIDR,10.0.0.0/8,DIRECT,no-resolve')
    ..writeln('  - IP-CIDR,172.16.0.0/12,DIRECT,no-resolve')
    ..writeln('  - IP-CIDR,192.168.0.0/16,DIRECT,no-resolve')
    ..writeln('  - IP-CIDR6,fc00::/7,DIRECT,no-resolve')
    ..writeln('  - IP-CIDR6,fe80::/10,DIRECT,no-resolve')
    ..write(
      adRuleSource == null
          ? ''
          : '  - RULE-SET,$honganAdRuleProviderName,REJECT\n',
    )
    ..write(honganRules.map((rule) => '  - $rule\n').join());
  return buffer.toString();
}

/// 规则源不可用时整段省略：没有 provider 也就不能有 `RULE-SET` 引用。
String _ruleProviderBlock(HonganAdRuleSource? source) {
  if (source == null) {
    return '';
  }
  final behavior = switch (source.behavior) {
    HonganAdRuleBehavior.domain => 'domain',
    HonganAdRuleBehavior.classical => 'classical',
  };
  return 'rule-providers:\n'
      '  $honganAdRuleProviderName:\n'
      '    type: http\n'
      '    behavior: $behavior\n'
      '    format: ${source.format}\n'
      '    interval: 86400\n'
      '    url: ${jsonEncode(source.url)}\n'
      '    path: ./ruleset/$honganAdRuleProviderName.yaml\n'
      '\n';
}

Map<String, Object?> _dataOf(Map<String, Object?> body) {
  final data = body['data'];
  if (data is Map) {
    return data.map((key, value) => MapEntry('$key', value));
  }
  throw const HonganApiException('面板响应缺少 data');
}

String _messageOf(Map<String, Object?> body, int? statusCode, String path) {
  final message = _stringOf(body['message']);
  if (message != null) {
    return message;
  }
  final errors = body['errors'];
  if (errors is Map && errors.isNotEmpty) {
    final first = errors.values.first;
    if (first is List && first.isNotEmpty) {
      return '${first.first}';
    }
  }
  return '面板返回 HTTP $statusCode（$path）';
}

String _networkMessageOf(DioException error) {
  return switch (error.type) {
    DioExceptionType.connectionTimeout ||
    DioExceptionType.sendTimeout ||
    DioExceptionType.receiveTimeout => '连接面板超时，请检查网络',
    DioExceptionType.badCertificate => '面板证书校验失败',
    DioExceptionType.connectionError => '无法连接面板服务器',
    _ => '请求失败：${error.message ?? error.type.name}',
  };
}

String? _stringOf(Object? value) {
  if (value is String && value.isNotEmpty) {
    return value;
  }
  return null;
}

int _intOf(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is num) {
    return value.toInt();
  }
  if (value is String) {
    return int.tryParse(value) ?? 0;
  }
  return 0;
}

DateTime? _dateOf(Object? value) {
  if (value is int && value > 0) {
    return DateTime.fromMillisecondsSinceEpoch(value * 1000);
  }
  if (value is String && value.isNotEmpty) {
    return DateTime.tryParse(value);
  }
  return null;
}

/// Label of the profile an import creates, and the one a later import refreshes
/// instead of adding a duplicate.
const honganProfileLabel = '红岸云';

const honganAccountsKey = 'hongan_accounts';

/// The panel credentials of every imported profile, keyed by profile id, so a
/// refresh can ask the panel instead of the profile's subscription URL.
class HonganAccounts {
  Map<int, HonganAccount> _accounts = const {};

  Map<int, HonganAccount> get accounts => _accounts;

  HonganAccount? operator [](int profileId) => _accounts[profileId];

  bool contains(int profileId) => _accounts.containsKey(profileId);

  Future<void> load() async {
    final store = await SharedPreferences.getInstance();
    _accounts = _decode(store.getString(honganAccountsKey));
  }

  Future<void> save(int profileId, HonganAccount account) async {
    _accounts = {..._accounts, profileId: account};
    await _persist();
  }

  Future<void> remove(int profileId) async {
    if (!contains(profileId)) {
      return;
    }
    final accounts = {..._accounts}..remove(profileId);
    _accounts = accounts;
    await _persist();
  }

  /// A profile imported before credentials were stored here cannot sync, so
  /// signing in again finds it by the label this code gave it.
  Profile? existingProfile(Iterable<Profile> profiles) {
    for (final profile in profiles) {
      if (profile.type == ProfileType.file &&
          profile.label == honganProfileLabel) {
        return profile;
      }
    }
    return null;
  }

  @visibleForTesting
  void debugSet(Map<int, HonganAccount> accounts) {
    _accounts = accounts;
  }

  Future<void> _persist() async {
    final accounts = {
      for (final entry in _accounts.entries)
        '${entry.key}': entry.value.toJson(),
    };
    final store = await SharedPreferences.getInstance();
    await store.setString(honganAccountsKey, json.encode(accounts));
  }

  Map<int, HonganAccount> _decode(String? raw) {
    if (raw == null) {
      return const {};
    }
    try {
      final decoded = json.decode(raw);
      if (decoded is! Map) {
        return const {};
      }
      final accounts = <int, HonganAccount>{};
      for (final MapEntry(:key, :value) in decoded.entries) {
        final profileId = int.tryParse('$key');
        final account = HonganAccount.fromJson(value);
        if (profileId != null && account != null) {
          accounts[profileId] = account;
        }
      }
      return accounts;
    } catch (_) {
      return const {};
    }
  }
}

final honganAccounts = HonganAccounts();

/// Writes [servers] into [profile] as its config, with the panel's traffic
/// stamped on it so the card shows usage without a subscription URL.
Future<Profile> saveHonganProfile(
  Profile profile, {
  required String uuid,
  required HonganSubscription subscription,
  required List<HonganServer> servers,
  required ValidateConfig validate,
  HonganAdRuleSource? adRuleSource,
}) {
  if (uuid.isEmpty) {
    throw const HonganApiException('面板未返回账号 uuid');
  }
  final expire = subscription.expiredAt?.millisecondsSinceEpoch ?? 0;
  return profile
      .copyWith(
        subscriptionInfo: SubscriptionInfo(
          upload: subscription.upload,
          download: subscription.download,
          total: subscription.transferEnable,
          expire: expire ~/ 1000,
        ),
      )
      .saveFile(
        Uint8List.fromList(
          utf8.encode(
            buildHonganConfig(
              servers: servers,
              uuid: uuid,
              adRuleSource: adRuleSource,
            ),
          ),
        ),
        validate: validate,
      );
}

/// Writes the profile [import] describes, refreshing [existing] instead of
/// adding a second one, and remembers the credentials a refresh needs.
///
/// Returns the saved profile together with a one-line notice when the ad-rule
/// source degraded, so the view layer only has to show it.
Future<({Profile profile, String? notice})> createHonganProfile(
  HonganImport import, {
  Profile? existing,
  required ValidateConfig validate,
}) async {
  final (:session, :subscription) = import;
  if (session.jwt.isEmpty) {
    throw const HonganApiException('登录状态已失效，请重新登录');
  }
  final servers = await honganApi.servers(jwt: session.jwt);
  if (servers.isEmpty) {
    throw const HonganApiException('面板没有在线节点');
  }
  final ruleSource = await resolveHonganAdRuleSource();
  final saved = await saveHonganProfile(
    (existing ?? Profile.normal(label: honganProfileLabel)).copyWith(
      autoUpdate: false,
    ),
    uuid: subscription.uuid ?? '',
    subscription: subscription,
    servers: servers,
    validate: validate,
    adRuleSource: ruleSource.source,
  );
  await honganAccounts.save(
    saved.id,
    HonganAccount(
      email: session.email,
      jwt: session.jwt,
      subscriptionToken: session.subscriptionToken,
      uuid: subscription.uuid ?? '',
    ),
  );
  return (profile: saved, notice: honganRuleNotice(ruleSource));
}

/// Rebuilds [profile] from the panel with the credentials it kept.
Future<({Profile profile, String? notice})> refreshHonganProfile(
  Profile profile, {
  required ValidateConfig validate,
}) async {
  final account = honganAccounts[profile.id];
  if (account == null) {
    throw const HonganApiException('未找到红岸账号信息，请重新导入');
  }
  final subscription = await honganApi.subscription(
    HonganSession(
      email: account.email,
      subscriptionToken: account.subscriptionToken,
      jwt: account.jwt,
    ),
  );
  final servers = await honganApi.servers(jwt: account.jwt);
  if (servers.isEmpty) {
    throw const HonganApiException('面板没有在线节点');
  }
  final ruleSource = await resolveHonganAdRuleSource();
  final saved = await saveHonganProfile(
    profile,
    uuid: subscription.uuid ?? account.uuid,
    subscription: subscription,
    servers: servers,
    validate: validate,
    adRuleSource: ruleSource.source,
  );
  return (profile: saved, notice: honganRuleNotice(ruleSource));
}
