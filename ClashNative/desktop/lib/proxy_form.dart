part of 'main.dart';

class _ProxyForm extends StatefulWidget {
  const _ProxyForm({
    required this.group,
    required this.old,
    required this.chinese,
    required this.names,
  });
  final bool group, chinese;
  final Json? old;
  final Set<String> names;
  @override
  State<_ProxyForm> createState() => _ProxyFormState();
}

class _ProxyFormState extends State<_ProxyForm> {
  late final Json data;
  late final Json ws, obfs;
  late String headers;
  String error = '';
  String get type => data['type'];
  String t(String en, String zh) => widget.chinese ? zh : en;
  @override
  void initState() {
    super.initState();
    data = {...?widget.old};
    data['type'] ??= widget.group ? 'select' : 'ss';
    ws = Map<String, dynamic>.from(data['ws-opts'] as Map? ?? {});
    obfs = Map<String, dynamic>.from(data['plugin-opts'] as Map? ?? {});
    headers = (ws['headers'] as Map? ?? {}).entries
        .map((e) => '${e.key}: ${e.value}')
        .join('\n');
  }

  void submit() {
    try {
      final name = (data['name'] ?? '').toString().trim();
      if (name.isEmpty || widget.names.contains(name)) {
        throw FormatException(t('Enter a unique name.', '请输入未使用的名称。'));
      }
      final result = Json.from(data)..['name'] = name;
      if (widget.group) {
        if (widget.old == null) result['proxies'] = [];
        if (type != 'select') {
          final interval = int.tryParse('${data['interval'] ?? 600}'),
              uri = Uri.tryParse(
                (data['url'] ?? 'http://www.gstatic.com/generate_204')
                    .toString(),
              );
          if (interval == null ||
              interval < 1 ||
              uri == null ||
              !['http', 'https'].contains(uri.scheme) ||
              uri.host.isEmpty) {
            throw FormatException(
              t('Check the URL and interval.', '请检查测速网址和间隔。'),
            );
          }
          result['url'] = uri.toString();
          result['interval'] = interval;
        }
      } else {
        final port = int.tryParse('${data['port'] ?? ''}');
        if ((data['server'] ?? '').toString().trim().isEmpty ||
            port == null ||
            port < 1 ||
            port > 65535) {
          throw FormatException(t('Check the server and port.', '请检查服务器和端口。'));
        }
        result['port'] = port;
        if (type == 'ss') {
          result['cipher'] ??= 'aes-128-gcm';
          if ((result['password'] ?? '').toString().isEmpty) {
            throw FormatException(t('Enter a password.', '请输入密码。'));
          }
          if (obfs['mode']?.toString().isNotEmpty == true) {
            result['plugin'] = 'obfs';
            result['plugin-opts'] = obfs;
          } else if (result['plugin'] == 'obfs') {
            result.remove('plugin');
            result.remove('plugin-opts');
          }
        } else if (type == 'vmess') {
          if ((data['uuid'] ?? '').toString().isEmpty) {
            throw FormatException(t('Enter a UUID.', '请输入 UUID。'));
          }
          result['alterId'] = int.tryParse('${data['alterId'] ?? 0}') ?? 0;
          result['cipher'] ??= 'auto';
          if (data['network'] == 'ws') {
            final parsed = <String, String>{};
            for (final line
                in headers.split('\n').where((s) => s.trim().isNotEmpty)) {
              final i = line.indexOf(':');
              if (i <= 0) {
                throw FormatException(
                  t('Enter headers as Name: Value.', '请按 名称: 值 填写请求头。'),
                );
              }
              parsed[line.substring(0, i).trim()] = line
                  .substring(i + 1)
                  .trim();
            }
            if (parsed.isNotEmpty) {
              ws['headers'] = parsed;
            } else {
              ws.remove('headers');
            }
            result['ws-opts'] = ws;
          }
        }
      }
      Navigator.pop(context, result);
    } on FormatException catch (e) {
      setState(() => error = e.message);
    }
  }

  Widget field(
    String label,
    String key, {
    Json? target,
    String initial = '',
    bool secret = false,
  }) {
    final map = target ?? data;
    return TextFormField(
      key: ValueKey('$type/$key'),
      initialValue: (map[key] ?? initial).toString(),
      obscureText: secret,
      decoration: InputDecoration(labelText: label, isDense: true),
      onChanged: (v) => map[key] = v,
    );
  }

  Widget choice(
    String label,
    String key,
    List<String> options, {
    String? fallback,
    Json? target,
  }) {
    final map = target ?? data;
    final value = (map[key] ?? fallback ?? options.first).toString();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Text(label),
          const SizedBox(width: 10),
          Flexible(
            child: CfwSelect<String>(
              value: value,
              items: {...options, value}.toList(),
              label: (v) => v.isEmpty ? t('None', '无') : v,
              onChanged: (v) => setState(() => map[key] = v),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.group ? t('Proxy Group', '代理组') : t('Proxy', '代理节点')),
    content: SizedBox(
      width: 480,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            field(t('Name', '名称'), 'name'),
            choice(
              t('Type', '类型'),
              'type',
              widget.group
                  ? ['url-test', 'fallback', 'select', 'load-balance']
                  : ['ss', 'vmess', 'socks5', 'http'],
            ),
            if (widget.group && type != 'select') ...[
              field(
                'URL',
                'url',
                initial: 'http://www.gstatic.com/generate_204',
              ),
              field(t('Interval', '间隔'), 'interval', initial: '600'),
            ],
            if (!widget.group) ...[
              field(t('Server', '服务器'), 'server'),
              field(t('Port', '端口'), 'port'),
              if (type == 'ss') ...[
                field(t('Password', '密码'), 'password', secret: true),
                choice(t('Cipher', '加密方式'), 'cipher', [
                  'aes-128-gcm',
                  'aes-192-gcm',
                  'aes-256-gcm',
                  'chacha20-ietf-poly1305',
                  'xchacha20-ietf-poly1305',
                  'aes-128-cfb',
                  'aes-192-cfb',
                  'aes-256-cfb',
                  'chacha20-ietf',
                  'rc4-md5',
                ]),
                choice(t('Obfuscation', '混淆'), 'mode', [
                  '',
                  'http',
                  'tls',
                ], target: obfs),
                if ((obfs['mode'] ?? '') != '')
                  field(
                    t('Obfuscation host', '混淆主机'),
                    'host',
                    target: obfs,
                    initial: 'bing.com',
                  ),
              ],
              if (type == 'vmess') ...[
                field('UUID', 'uuid'),
                field('Alter ID', 'alterId', initial: '0'),
                choice(t('Cipher', '加密方式'), 'cipher', [
                  'auto',
                  'none',
                  'aes-128-gcm',
                  'chacha20-poly1305',
                ]),
                choice(t('Network', '传输协议'), 'network', ['tcp', 'ws']),
                if (data['network'] == 'ws') ...[
                  field(
                    t('WebSocket path', 'WebSocket 路径'),
                    'path',
                    target: ws,
                  ),
                  TextFormField(
                    initialValue: headers,
                    decoration: InputDecoration(
                      labelText: t('WebSocket headers', 'WebSocket 请求头'),
                    ),
                    maxLines: 3,
                    onChanged: (v) => headers = v,
                  ),
                ],
              ],
              if (type == 'http' || type == 'socks5') ...[
                field(t('Username', '用户名'), 'username'),
                field(t('Password', '密码'), 'password', secret: true),
              ],
              if (type != 'ss')
                for (final e in [
                  ('tls', 'TLS'),
                  (
                    'skip-cert-verify',
                    t('Skip certificate verification', '跳过证书验证'),
                  ),
                ])
                  CheckboxListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    value: data[e.$1] == true,
                    title: Text(e.$2),
                    onChanged: (v) => setState(() => data[e.$1] = v),
                  ),
            ],
            if (error.isNotEmpty)
              Text(
                error,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(t('Cancel', '取消')),
      ),
      TextButton(onPressed: submit, child: Text(t('OK', '确定'))),
    ],
  );
}
