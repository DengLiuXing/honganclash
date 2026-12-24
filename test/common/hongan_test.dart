import 'package:fl_clash/common/hongan.dart';
import 'package:fl_clash/common/hongan_rules.g.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('HonganServer.tryParse', () {
    test('keeps an online anytls node', () {
      final server = HonganServer.tryParse(<String, Object?>{
        'name': '香港1',
        'type': 'anytls',
        'host': 'hn.hngggg.top',
        'port': 27611,
        'server_name': 'down.xlkooiss.com',
        'insecure': 1,
        'is_online': 1,
      });

      expect(server, isNotNull);
      expect(server!.name, '香港1');
      expect(server.host, 'hn.hngggg.top');
      expect(server.port, 27611);
      expect(server.serverName, 'down.xlkooiss.com');
      expect(server.insecure, isTrue);
    });

    test('falls back to the shared node host and SNI', () {
      final server = HonganServer.tryParse(<String, Object?>{
        'type': 'anytls',
        'port': 27612,
        'is_online': 1,
      });

      expect(server, isNotNull);
      expect(server!.name, '节点27612');
      expect(server.host, honganNodeHost);
      expect(server.serverName, honganNodeSni);
      expect(server.insecure, isFalse);
    });

    test('drops offline, info and non-anytls rows', () {
      expect(
        HonganServer.tryParse(<String, Object?>{
          'type': 'anytls',
          'port': 27611,
          'is_online': 0,
        }),
        isNull,
      );
      expect(
        HonganServer.tryParse(<String, Object?>{
          'type': 'anytls',
          'port': honganInfoPort,
          'is_online': 1,
        }),
        isNull,
      );
      expect(
        HonganServer.tryParse(<String, Object?>{
          'type': 'trojan',
          'port': 27611,
          'is_online': 1,
        }),
        isNull,
      );
    });
  });

  test('the template node table covers the panel ports', () {
    final servers = honganTemplateServers();

    expect(servers, hasLength(honganTemplatePorts.length));
    expect(servers.map((s) => s.port), isNot(contains(honganInfoPort)));
    expect(servers.every((s) => s.host == honganNodeHost), isTrue);
    expect(servers.every((s) => s.serverName == honganNodeSni), isTrue);
    expect(servers.first.port, 27611);
  });

  test('buildHonganConfig writes nodes, groups and rules', () {
    final config = buildHonganConfig(
      servers: const [
        HonganServer(
          name: '香港1',
          host: 'hn.hngggg.top',
          port: 27611,
          serverName: 'down.xlkooiss.com',
          insecure: false,
        ),
        HonganServer(
          name: '香港1',
          host: 'hn.hngggg.top',
          port: 27612,
          serverName: 'down.xlkooiss.com',
          insecure: true,
        ),
      ],
      uuid: 'uuid-1',
      adRuleSource: honganAdRuleSources.first,
    );

    expect(config, contains('  - name: "香港1"'));
    expect(config, contains('  - name: "香港1 (27612)"'));
    expect(config, contains('password: "uuid-1"'));
    expect(config, contains('skip-cert-verify: true'));
    expect(config, contains('  - name: 自动选择'));
    expect(config, contains('MATCH,红岸云'));
    // 默认附加规则：公共广告规则集，由 http provider 提供，客户端不存储规则。
    expect(config, contains('rule-providers:'));
    expect(config, contains('hongan-ban-ad:'));
    expect(config, contains('behavior: domain'));
    expect(config, contains('RULE-SET,hongan-ban-ad,REJECT'));
    expect(config, contains(honganAdRuleSources.first.url));
    // 516 条红岸规则原样带出，而不是只留 GEOSITE/GEOIP/MATCH。
    expect(config, contains('DOMAIN-SUFFIX,smartdns红岸云.com,红岸云'));
    expect(config, contains('DOMAIN-KEYWORD,admarvel,REJECT'));
    expect(config, contains('IP-CIDR,91.108.4.0/22,红岸云,no-resolve'));
    final ruleLines = config
        .split('\n')
        .where((line) => line.startsWith('  - ') && line.contains(','))
        .length;
    expect(ruleLines, greaterThan(500));
  });

  test('buildHonganConfig omits the provider when no rule source resolved', () {
    final config = buildHonganConfig(
      servers: const [
        HonganServer(
          name: '香港1',
          host: 'hn.hngggg.top',
          port: 27611,
          serverName: 'down.xlkooiss.com',
          insecure: false,
        ),
      ],
      uuid: 'uuid-1',
    );

    expect(config, isNot(contains('rule-providers:')));
    expect(config, isNot(contains('RULE-SET,')));
    // 没有 provider 也必须有红岸自己的规则与兜底。
    expect(config, contains('MATCH,红岸云'));
    expect(config, contains('DOMAIN-KEYWORD,admarvel,REJECT'));
  });

  test('a one-rule-per-line list keeps the format mihomo needs', () {
    final config = buildHonganConfig(
      servers: const [
        HonganServer(
          name: '香港1',
          host: 'hn.hngggg.top',
          port: 27611,
          serverName: 'down.xlkooiss.com',
          insecure: false,
        ),
      ],
      uuid: 'uuid-1',
      adRuleSource: honganAdRuleSources.last,
    );

    expect(config, contains('behavior: classical'));
    expect(config, contains('format: text'));
    expect(config, isNot(contains('format: yaml')));
  });

  test('the embedded rule snapshot matches honganRulesVersion', () {
    // 兜底是 516 条里的最后一条；丢了它，未命中流量就没有落点。
    expect(honganRules.last, 'MATCH,红岸云');
    final pattern = RegExp(
      r'^\d{4}-\d{2}-\d{2} · '
      '${honganRules.length}'
      r' rules · sha256:[0-9a-f]{16}$',
    );
    expect(honganRulesVersion, matches(pattern));
  });

  group('honganRuleNotice', () {
    test('stays silent while the default source works', () {
      expect(
        honganRuleNotice((source: honganAdRuleSources.first, fellBack: false)),
        isNull,
      );
    });

    test('names the backup it fell back to', () {
      final notice = honganRuleNotice((
        source: honganAdRuleSources.last,
        fellBack: true,
      ));
      expect(notice, contains(honganAdRuleSources.last.label));
    });

    test('says the profile went out without a provider', () {
      final notice = honganRuleNotice((source: null, fellBack: false));
      expect(notice, contains('未附加规则集'));
      expect(notice, contains('${honganRules.length} 条规则'));
    });
  });

  test('HonganAccount keeps what a refresh needs', () {
    const account = HonganAccount(
      email: 'a@b.c',
      jwt: 'jwt-1',
      subscriptionToken: 'token-1',
      uuid: 'uuid-1',
    );
    final decoded = HonganAccount.fromJson(account.toJson());
    expect(decoded?.email, 'a@b.c');
    expect(decoded?.jwt, 'jwt-1');
    expect(decoded?.subscriptionToken, 'token-1');
    expect(decoded?.uuid, 'uuid-1');
    expect(HonganAccount.fromJson({'email': 'a@b.c'}), isNull);
  });
}
