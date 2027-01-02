// Hand-written typed Engine Protocol client, pinned to core/protocol.json by
// test/protocol_test.dart. ADR 0001 keeps these wrappers hand-written; add a
// method here and in protocol.json together.

import 'core_client.dart';
import 'models.dart';

class RpcMethodSpec {
  const RpcMethodSpec(this.args, this.result);

  final Map<String, String> args;
  final String result;
}

/// Canonical RPC method names. Never spell an RPC method as a raw string.
abstract final class Rpc {
  static const quit = 'quit';
  static const preferencesSchema = 'preferences-schema';
  static const resetPreferences = 'reset-preferences';
  static const renewSecret = 'renew-secret';
  static const clearFakeip = 'clear-fakeip';
  static const clearDns = 'clear-dns';
  static const subconverterStatus = 'subconverter-status';
  static const subconverterStart = 'subconverter-start';
  static const subconverterStop = 'subconverter-stop';
  static const profilesConvertDownload = 'profiles-convert-download';
  static const parserLog = 'parser-log';
  static const actionsLog = 'actions-log';
  static const trayRun = 'tray-run';
  static const runAction = 'run-action';
  static const refreshRuleProvider = 'refresh-rule-provider';
  static const providers = 'providers';
  static const providerRead = 'provider-read';
  static const providerWrite = 'provider-write';
  static const detachService = 'detach-service';
  static const profileInfo = 'profile-info';
  static const profileSettings = 'profile-settings';
  static const profileCopy = 'profile-copy';
  static const profileReveal = 'profile-reveal';
  static const profileExternal = 'profile-external';
  static const profileHome = 'profile-home';
  static const profileQr = 'profile-qr';
  static const profileParsers = 'profile-parsers';
  static const profileDiff = 'profile-diff';
  static const profileSection = 'profile-section';
  static const profileAddRule = 'profile-add-rule';
  static const profileModel = 'profile-model';
  static const profileModelSave = 'profile-model-save';
  static const profileTimes = 'profile-times';
  static const updateGeo = 'update-geo';
  static const dashboard = 'dashboard';
  static const mixinDocs = 'mixin-docs';
  static const scriptDocs = 'script-docs';
  static const openLogs = 'open-logs';
  static const openDownloads = 'open-downloads';
  static const networkInterfaces = 'network-interfaces';
  static const scriptTest = 'script-test';
  static const dnsQuery = 'dns-query';
  static const previewConfig = 'preview-config';
  static const repairCore = 'repair-core';
  static const reconcileTap = 'reconcile-tap';
  static const generalOptions = 'general-options';
  static const geoOptions = 'geo-options';
  static const updateMmdb = 'update-mmdb';
  static const state = 'state';
  static const serviceStatus = 'service-status';
  static const serviceMode = 'service-mode';
  static const checkCore = 'check-core';
  static const updateCore = 'update-core';
  static const rollbackCore = 'rollback-core';
  static const importFolder = 'import-folder';
  static const linkFolder = 'link-folder';
  static const linkDefaultProfiles = 'link-default-profiles';
  static const dismissProfilesLink = 'dismiss-profiles-link';
  static const validate = 'validate';
  static const restart = 'restart';
  static const logs = 'logs';
  static const trafficTotals = 'traffic-totals';
  static const connectionList = 'connection-list';
  static const proxies = 'proxies';
  static const connections = 'connections';
  static const configs = 'configs';
  static const rules = 'rules';
  static const ruleProviders = 'rule-providers';
  static const closeConnection = 'close';
  static const groupDelay = 'group-delay';
  static const delay = 'delay';
  static const choice = 'choice';
  static const select = 'select';
  static const importProfile = 'import';
  static const download = 'download';
  static const refresh = 'refresh';
  static const edit = 'edit';
  static const read = 'read';
  static const rename = 'rename';
  static const delete = 'delete';
  static const reorder = 'reorder';
  static const setting = 'setting';
  static const proxyOn = 'proxy-on';
  static const proxyOff = 'proxy-off';
  static const proxyStatus = 'proxy-status';
  static const openFolder = 'open-folder';
  static const androidRenderRuntime = 'android-render-runtime';
  static const androidVpnState = 'android-vpn-state';
  static const backupExport = 'backup-export';
  static const backupKeygen = 'backup-keygen';
  static const backupImport = 'backup-import';
  static const trimRpcMemory = 'trim-memory';

  static const all = <String>[
    quit,
    preferencesSchema,
    resetPreferences,
    renewSecret,
    clearFakeip,
    clearDns,
    subconverterStatus,
    subconverterStart,
    subconverterStop,
    profilesConvertDownload,
    parserLog,
    actionsLog,
    trayRun,
    runAction,
    refreshRuleProvider,
    providers,
    providerRead,
    providerWrite,
    detachService,
    profileInfo,
    profileSettings,
    profileCopy,
    profileReveal,
    profileExternal,
    profileHome,
    profileQr,
    profileParsers,
    profileDiff,
    profileSection,
    profileAddRule,
    profileModel,
    profileModelSave,
    profileTimes,
    updateGeo,
    dashboard,
    mixinDocs,
    scriptDocs,
    openLogs,
    openDownloads,
    networkInterfaces,
    scriptTest,
    dnsQuery,
    previewConfig,
    repairCore,
    reconcileTap,
    generalOptions,
    geoOptions,
    updateMmdb,
    state,
    serviceStatus,
    serviceMode,
    checkCore,
    updateCore,
    rollbackCore,
    importFolder,
    linkFolder,
    linkDefaultProfiles,
    dismissProfilesLink,
    validate,
    restart,
    logs,
    trafficTotals,
    connectionList,
    proxies,
    connections,
    configs,
    rules,
    ruleProviders,
    closeConnection,
    groupDelay,
    delay,
    choice,
    select,
    importProfile,
    download,
    refresh,
    edit,
    read,
    rename,
    delete,
    reorder,
    setting,
    proxyOn,
    proxyOff,
    proxyStatus,
    openFolder,
    androidRenderRuntime,
    androidVpnState,
    backupExport,
    backupKeygen,
    backupImport,
    trimRpcMemory,
  ];
}

/// Registry copy pinned to core/protocol.json by protocol_test.dart.
const Map<String, RpcMethodSpec> rpcRegistry = <String, RpcMethodSpec>{
  'quit': RpcMethodSpec(<String, String>{}, 'bool'),
  'preferences-schema': RpcMethodSpec(<String, String>{}, 'array'),
  'reset-preferences': RpcMethodSpec(<String, String>{}, 'null'),
  'renew-secret': RpcMethodSpec(<String, String>{}, 'string'),
  'clear-fakeip': RpcMethodSpec(<String, String>{}, 'null'),
  'clear-dns': RpcMethodSpec(<String, String>{}, 'null'),
  'subconverter-status': RpcMethodSpec(<String, String>{}, 'object'),
  'subconverter-start': RpcMethodSpec(<String, String>{
    'key': 'string',
  }, 'object'),
  'subconverter-stop': RpcMethodSpec(<String, String>{}, 'object'),
  'profiles-convert-download': RpcMethodSpec(<String, String>{
    'url': 'string',
    'key': 'string',
    'name': 'string',
  }, 'object'),
  'parser-log': RpcMethodSpec(<String, String>{}, 'string'),
  'actions-log': RpcMethodSpec(<String, String>{}, 'string'),
  'tray-run': RpcMethodSpec(<String, String>{}, 'string'),
  'run-action': RpcMethodSpec(<String, String>{
    'key': 'string',
    'id': 'string',
    'name': 'string',
  }, 'any'),
  'refresh-rule-provider': RpcMethodSpec(<String, String>{
    'name': 'string',
  }, 'any'),
  'providers': RpcMethodSpec(<String, String>{}, 'object'),
  'provider-read': RpcMethodSpec(<String, String>{'name': 'string'}, 'string'),
  'provider-write': RpcMethodSpec(<String, String>{
    'name': 'string',
    'text': 'string',
  }, 'null'),
  'detach-service': RpcMethodSpec(<String, String>{}, 'bool'),
  'profile-info': RpcMethodSpec(<String, String>{'id': 'string'}, 'object'),
  'profile-settings': RpcMethodSpec(<String, String>{
    'id': 'string',
    'value': 'object',
  }, 'null'),
  'profile-copy': RpcMethodSpec(<String, String>{
    'id': 'string',
    'name': 'string',
  }, 'object'),
  'profile-reveal': RpcMethodSpec(<String, String>{'id': 'string'}, 'null'),
  'profile-external': RpcMethodSpec(<String, String>{'id': 'string'}, 'null'),
  'profile-home': RpcMethodSpec(<String, String>{'id': 'string'}, 'null'),
  'profile-qr': RpcMethodSpec(<String, String>{
    'id': 'string',
    'key': 'string',
  }, 'string'),
  'profile-parsers': RpcMethodSpec(<String, String>{'id': 'string'}, 'array'),
  'profile-diff': RpcMethodSpec(<String, String>{
    'id': 'string',
    'key': 'string',
    'text': 'string',
  }, 'object|null'),
  'profile-section': RpcMethodSpec(<String, String>{
    'id': 'string',
    'key': 'string',
    'value': 'string',
  }, 'any'),
  'profile-add-rule': RpcMethodSpec(<String, String>{
    'id': 'string',
    'text': 'string',
  }, 'object'),
  'profile-model': RpcMethodSpec(<String, String>{'id': 'string'}, 'object'),
  'profile-model-save': RpcMethodSpec(<String, String>{
    'id': 'string',
    'text': 'string',
    'value': 'object',
  }, 'any'),
  'profile-times': RpcMethodSpec(<String, String>{}, 'object'),
  'update-geo': RpcMethodSpec(<String, String>{}, 'null'),
  'dashboard': RpcMethodSpec(<String, String>{}, 'null'),
  'mixin-docs': RpcMethodSpec(<String, String>{}, 'null'),
  'script-docs': RpcMethodSpec(<String, String>{}, 'null'),
  'open-logs': RpcMethodSpec(<String, String>{}, 'null'),
  'open-downloads': RpcMethodSpec(<String, String>{}, 'null'),
  'network-interfaces': RpcMethodSpec(<String, String>{}, 'array'),
  'script-test': RpcMethodSpec(<String, String>{
    'text': 'string',
    'value': 'object',
  }, 'object'),
  'dns-query': RpcMethodSpec(<String, String>{
    'name': 'string',
    'key': 'string',
  }, 'object'),
  'preview-config': RpcMethodSpec(<String, String>{}, 'string'),
  'repair-core': RpcMethodSpec(<String, String>{}, 'null'),
  'reconcile-tap': RpcMethodSpec(<String, String>{}, 'null'),
  'general-options': RpcMethodSpec(<String, String>{'key': 'string'}, 'object'),
  'geo-options': RpcMethodSpec(<String, String>{}, 'object'),
  'update-mmdb': RpcMethodSpec(<String, String>{
    'url': 'string',
    'text': 'string',
    'choice': 'string',
  }, 'null'),
  'state': RpcMethodSpec(<String, String>{}, 'object'),
  'service-status': RpcMethodSpec(<String, String>{}, 'bool'),
  'service-mode': RpcMethodSpec(<String, String>{
    'value': 'bool',
    'key': 'string',
  }, 'null'),
  'check-core': RpcMethodSpec(<String, String>{}, 'string'),
  'update-core': RpcMethodSpec(<String, String>{}, 'string'),
  'rollback-core': RpcMethodSpec(<String, String>{}, 'string'),
  'import-folder': RpcMethodSpec(<String, String>{'path': 'string'}, 'null'),
  'link-folder': RpcMethodSpec(<String, String>{'path': 'string'}, 'null'),
  'link-default-profiles': RpcMethodSpec(<String, String>{}, 'object'),
  'dismiss-profiles-link': RpcMethodSpec(<String, String>{}, 'null'),
  'validate': RpcMethodSpec(<String, String>{}, 'null'),
  'restart': RpcMethodSpec(<String, String>{}, 'null'),
  'logs': RpcMethodSpec(<String, String>{'cursor': 'int'}, 'array'),
  'traffic-totals': RpcMethodSpec(<String, String>{}, 'object'),
  'connection-list': RpcMethodSpec(<String, String>{
    'text': 'string',
    'key': 'string',
    'offset': 'int',
    'limit': 'int',
    'frozen': 'bool',
    'reverse': 'bool',
  }, 'object'),
  'proxies': RpcMethodSpec(<String, String>{}, 'object'),
  'connections': RpcMethodSpec(<String, String>{}, 'object'),
  'configs': RpcMethodSpec(<String, String>{}, 'object'),
  'rules': RpcMethodSpec(<String, String>{}, 'object'),
  'rule-providers': RpcMethodSpec(<String, String>{}, 'object'),
  'close': RpcMethodSpec(<String, String>{'id': 'string'}, 'null'),
  'group-delay': RpcMethodSpec(<String, String>{'name': 'string'}, 'any'),
  'delay': RpcMethodSpec(<String, String>{'name': 'string'}, 'any'),
  'choice': RpcMethodSpec(<String, String>{
    'group': 'string',
    'choice': 'string',
  }, 'null'),
  'select': RpcMethodSpec(<String, String>{'id': 'string'}, 'null'),
  'import': RpcMethodSpec(<String, String>{'path': 'string'}, 'object'),
  'download': RpcMethodSpec(<String, String>{
    'url': 'string',
    'name': 'string',
  }, 'object'),
  'refresh': RpcMethodSpec(<String, String>{'id': 'string'}, 'object'),
  'edit': RpcMethodSpec(<String, String>{
    'id': 'string',
    'text': 'string',
  }, 'object'),
  'read': RpcMethodSpec(<String, String>{'id': 'string'}, 'string'),
  'rename': RpcMethodSpec(<String, String>{
    'id': 'string',
    'name': 'string',
  }, 'null'),
  'delete': RpcMethodSpec(<String, String>{'id': 'string'}, 'null'),
  'reorder': RpcMethodSpec(<String, String>{'order': 'array'}, 'null'),
  'setting': RpcMethodSpec(<String, String>{
    'key': 'string',
    'value': 'any',
  }, 'null'),
  'proxy-on': RpcMethodSpec(<String, String>{}, 'any'),
  'proxy-off': RpcMethodSpec(<String, String>{}, 'any'),
  'proxy-status': RpcMethodSpec(<String, String>{}, 'any'),
  'open-folder': RpcMethodSpec(<String, String>{'key': 'string'}, 'null'),
  'android-render-runtime': RpcMethodSpec(<String, String>{
    'dnsServers': 'array',
    'tunFd': 'int',
    'fileDescriptor': 'int',
  }, 'object'),
  'android-vpn-state': RpcMethodSpec(<String, String>{
    'active': 'bool',
    'controllerEndpoint': 'string',
    'coreSecret': 'string',
    'startedAt': 'int',
  }, 'any'),
  'backup-export': RpcMethodSpec(<String, String>{}, 'object'),
  'backup-keygen': RpcMethodSpec(<String, String>{}, 'object'),
  'backup-import': RpcMethodSpec(<String, String>{'path': 'string'}, 'object'),
  'trim-memory': RpcMethodSpec(<String, String>{}, 'null'),
};

Json _rpcObject(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};
Json? _rpcObjectOrNull(dynamic value) =>
    value is Map ? Map<String, dynamic>.from(value) : null;
List<Json> _rpcObjects(dynamic value) => value is List
    ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
    : <Json>[];
List<String> _rpcStrings(dynamic value) =>
    value is List ? value.map((e) => e.toString()).toList() : <String>[];
String _rpcText(dynamic value) => value == null ? '' : value.toString();
bool _rpcFlag(dynamic value) => value == true || value == 'true';
Json _rpcArgs(Map<String, Object?> args) => <String, dynamic>{
  for (final entry in args.entries)
    if (entry.value != null) entry.key: entry.value,
};

/// Typed wrappers over [CoreClient.call], generated from protocol.json.
/// The [CoreClient] seam and both adapters stay unchanged.
extension CoreRpc on CoreClient {
  Future<bool> quit() async => _rpcFlag(await call(Rpc.quit));
  Future<List<Json>> preferencesSchema() async =>
      _rpcObjects(await call(Rpc.preferencesSchema));
  Future<void> resetPreferences() async {
    await call(Rpc.resetPreferences);
  }

  Future<String> renewSecret() async => _rpcText(await call(Rpc.renewSecret));
  Future<void> clearFakeip() async {
    await call(Rpc.clearFakeip);
  }

  Future<void> clearDns() async {
    await call(Rpc.clearDns);
  }

  Future<Json> subconverterStatus() async =>
      _rpcObject(await call(Rpc.subconverterStatus));
  Future<Json> subconverterStart({String? key}) async =>
      _rpcObject(await call(Rpc.subconverterStart, _rpcArgs({'key': key})));
  Future<Json> subconverterStop() async =>
      _rpcObject(await call(Rpc.subconverterStop));
  Future<Json> profilesConvertDownload({
    String? url,
    String? key,
    String? name,
  }) async => _rpcObject(
    await call(
      Rpc.profilesConvertDownload,
      _rpcArgs({'url': url, 'key': key, 'name': name}),
    ),
  );
  Future<String> parserLog() async => _rpcText(await call(Rpc.parserLog));
  Future<String> actionsLog() async => _rpcText(await call(Rpc.actionsLog));
  Future<String> trayRun() async => _rpcText(await call(Rpc.trayRun));
  Future<dynamic> runAction({String? key, String? id, String? name}) =>
      call(Rpc.runAction, _rpcArgs({'key': key, 'id': id, 'name': name}));
  Future<dynamic> refreshRuleProvider({String? name}) =>
      call(Rpc.refreshRuleProvider, _rpcArgs({'name': name}));
  Future<Json> providers() async => _rpcObject(await call(Rpc.providers));
  Future<String> providerRead({String? name}) async =>
      _rpcText(await call(Rpc.providerRead, _rpcArgs({'name': name})));
  Future<void> providerWrite({String? name, String? text}) async {
    await call(Rpc.providerWrite, _rpcArgs({'name': name, 'text': text}));
  }

  Future<bool> detachService() async => _rpcFlag(await call(Rpc.detachService));
  Future<Json> profileInfo({String? id}) async =>
      _rpcObject(await call(Rpc.profileInfo, _rpcArgs({'id': id})));
  Future<void> profileSettings({String? id, Json? value}) async {
    await call(Rpc.profileSettings, _rpcArgs({'id': id, 'value': value}));
  }

  Future<Json> profileCopy({String? id, String? name}) async => _rpcObject(
    await call(Rpc.profileCopy, _rpcArgs({'id': id, 'name': name})),
  );
  Future<void> profileReveal({String? id}) async {
    await call(Rpc.profileReveal, _rpcArgs({'id': id}));
  }

  Future<void> profileExternal({String? id}) async {
    await call(Rpc.profileExternal, _rpcArgs({'id': id}));
  }

  Future<void> profileHome({String? id}) async {
    await call(Rpc.profileHome, _rpcArgs({'id': id}));
  }

  Future<String> profileQr({String? id, String? key}) async =>
      _rpcText(await call(Rpc.profileQr, _rpcArgs({'id': id, 'key': key})));
  Future<List<String>> profileParsers({String? id}) async =>
      _rpcStrings(await call(Rpc.profileParsers, _rpcArgs({'id': id})));
  Future<Json?> profileDiff({String? id, String? key, String? text}) async =>
      _rpcObjectOrNull(
        await call(
          Rpc.profileDiff,
          _rpcArgs({'id': id, 'key': key, 'text': text}),
        ),
      );
  Future<dynamic> profileSection({String? id, String? key, String? value}) =>
      call(
        Rpc.profileSection,
        _rpcArgs({'id': id, 'key': key, 'value': value}),
      );
  Future<Json> profileAddRule({String? id, String? text}) async => _rpcObject(
    await call(Rpc.profileAddRule, _rpcArgs({'id': id, 'text': text})),
  );
  Future<Json> profileModel({String? id}) async =>
      _rpcObject(await call(Rpc.profileModel, _rpcArgs({'id': id})));
  Future<dynamic> profileModelSave({String? id, String? text, Json? value}) =>
      call(
        Rpc.profileModelSave,
        _rpcArgs({'id': id, 'text': text, 'value': value}),
      );
  Future<Json> profileTimes() async => _rpcObject(await call(Rpc.profileTimes));
  Future<void> updateGeo() async {
    await call(Rpc.updateGeo);
  }

  Future<void> dashboard() async {
    await call(Rpc.dashboard);
  }

  Future<void> mixinDocs() async {
    await call(Rpc.mixinDocs);
  }

  Future<void> scriptDocs() async {
    await call(Rpc.scriptDocs);
  }

  Future<void> openLogs() async {
    await call(Rpc.openLogs);
  }

  Future<void> openDownloads() async {
    await call(Rpc.openDownloads);
  }

  Future<List<Json>> networkInterfaces() async =>
      _rpcObjects(await call(Rpc.networkInterfaces));
  Future<Json> scriptTest({String? text, Json? value}) async => _rpcObject(
    await call(Rpc.scriptTest, _rpcArgs({'text': text, 'value': value})),
  );
  Future<Json> dnsQuery({String? name, String? key}) async => _rpcObject(
    await call(Rpc.dnsQuery, _rpcArgs({'name': name, 'key': key})),
  );
  Future<String> previewConfig() async =>
      _rpcText(await call(Rpc.previewConfig));
  Future<void> repairCore() async {
    await call(Rpc.repairCore);
  }

  Future<void> reconcileTap() async {
    await call(Rpc.reconcileTap);
  }

  Future<Json> generalOptions({String? key}) async =>
      _rpcObject(await call(Rpc.generalOptions, _rpcArgs({'key': key})));
  Future<Json> geoOptions() async => _rpcObject(await call(Rpc.geoOptions));
  Future<void> updateMmdb({String? url, String? text, String? choice}) async {
    await call(
      Rpc.updateMmdb,
      _rpcArgs({'url': url, 'text': text, 'choice': choice}),
    );
  }

  Future<Json> state() async => _rpcObject(await call(Rpc.state));
  Future<bool> serviceStatus() async => _rpcFlag(await call(Rpc.serviceStatus));
  Future<void> serviceMode({bool? value, String? key}) async {
    await call(Rpc.serviceMode, _rpcArgs({'value': value, 'key': key}));
  }

  Future<String> checkCore() async => _rpcText(await call(Rpc.checkCore));
  Future<String> updateCore() async => _rpcText(await call(Rpc.updateCore));
  Future<String> rollbackCore() async => _rpcText(await call(Rpc.rollbackCore));
  Future<void> importFolder({String? path}) async {
    await call(Rpc.importFolder, _rpcArgs({'path': path}));
  }

  Future<void> linkFolder({String? path}) async {
    await call(Rpc.linkFolder, _rpcArgs({'path': path}));
  }

  Future<Json> linkDefaultProfiles() async =>
      _rpcObject(await call(Rpc.linkDefaultProfiles));
  Future<void> dismissProfilesLink() async {
    await call(Rpc.dismissProfilesLink);
  }

  Future<void> validate() async {
    await call(Rpc.validate);
  }

  Future<void> restart() async {
    await call(Rpc.restart);
  }

  Future<List<String>> logs({int? cursor}) async =>
      _rpcStrings(await call(Rpc.logs, _rpcArgs({'cursor': cursor})));
  Future<Json> trafficTotals() async =>
      _rpcObject(await call(Rpc.trafficTotals));
  Future<Json> connectionList({
    String? text,
    String? key,
    int? offset,
    int? limit,
    bool? frozen,
    bool? reverse,
  }) async => _rpcObject(
    await call(
      Rpc.connectionList,
      _rpcArgs({
        'text': text,
        'key': key,
        'offset': offset,
        'limit': limit,
        'frozen': frozen,
        'reverse': reverse,
      }),
    ),
  );
  Future<Json> proxies() async => _rpcObject(await call(Rpc.proxies));
  Future<Json> connections() async => _rpcObject(await call(Rpc.connections));
  Future<Json> configs() async => _rpcObject(await call(Rpc.configs));
  Future<Json> rules() async => _rpcObject(await call(Rpc.rules));
  Future<Json> ruleProviders() async =>
      _rpcObject(await call(Rpc.ruleProviders));
  Future<void> closeConnection({String? id}) async {
    await call(Rpc.closeConnection, _rpcArgs({'id': id}));
  }

  Future<dynamic> groupDelay({String? name}) =>
      call(Rpc.groupDelay, _rpcArgs({'name': name}));
  Future<dynamic> delay({String? name}) =>
      call(Rpc.delay, _rpcArgs({'name': name}));
  Future<void> choice({String? group, String? choice}) async {
    await call(Rpc.choice, _rpcArgs({'group': group, 'choice': choice}));
  }

  Future<void> select({String? id}) async {
    await call(Rpc.select, _rpcArgs({'id': id}));
  }

  Future<Json> importProfile({String? path}) async =>
      _rpcObject(await call(Rpc.importProfile, _rpcArgs({'path': path})));
  Future<Json> download({String? url, String? name}) async => _rpcObject(
    await call(Rpc.download, _rpcArgs({'url': url, 'name': name})),
  );
  Future<Json> refresh({String? id}) async =>
      _rpcObject(await call(Rpc.refresh, _rpcArgs({'id': id})));
  Future<Json> edit({String? id, String? text}) async =>
      _rpcObject(await call(Rpc.edit, _rpcArgs({'id': id, 'text': text})));
  Future<String> read({String? id}) async =>
      _rpcText(await call(Rpc.read, _rpcArgs({'id': id})));
  Future<void> rename({String? id, String? name}) async {
    await call(Rpc.rename, _rpcArgs({'id': id, 'name': name}));
  }

  Future<void> delete({String? id}) async {
    await call(Rpc.delete, _rpcArgs({'id': id}));
  }

  Future<void> reorder({List<Object?>? order}) async {
    await call(Rpc.reorder, _rpcArgs({'order': order}));
  }

  Future<void> setting({String? key, Object? value}) async {
    await call(Rpc.setting, _rpcArgs({'key': key, 'value': value}));
  }

  Future<dynamic> proxyOn() => call(Rpc.proxyOn);
  Future<dynamic> proxyOff() => call(Rpc.proxyOff);
  Future<dynamic> proxyStatus() => call(Rpc.proxyStatus);
  Future<void> openFolder({String? key}) async {
    await call(Rpc.openFolder, _rpcArgs({'key': key}));
  }

  Future<Json> androidRenderRuntime({
    List<Object?>? dnsServers,
    int? tunFd,
    int? fileDescriptor,
  }) async => _rpcObject(
    await call(
      Rpc.androidRenderRuntime,
      _rpcArgs({
        'dnsServers': dnsServers,
        'tunFd': tunFd,
        'fileDescriptor': fileDescriptor,
      }),
    ),
  );
  Future<dynamic> androidVpnState({
    bool? active,
    String? controllerEndpoint,
    String? coreSecret,
    int? startedAt,
  }) => call(
    Rpc.androidVpnState,
    _rpcArgs({
      'active': active,
      'controllerEndpoint': controllerEndpoint,
      'coreSecret': coreSecret,
      'startedAt': startedAt,
    }),
  );
  Future<Json> backupExport({String? passphrase, String? recipient}) async =>
      _rpcObject(
        await call(
          Rpc.backupExport,
          _rpcArgs({'passphrase': passphrase, 'recipient': recipient}),
        ),
      );
  Future<Json> backupKeygen() async => _rpcObject(await call(Rpc.backupKeygen));
  Future<Json> backupImport({
    String? path,
    String? passphrase,
    String? identity,
  }) async => _rpcObject(
    await call(
      Rpc.backupImport,
      _rpcArgs({'path': path, 'passphrase': passphrase, 'identity': identity}),
    ),
  );
  Future<void> trimRpcMemory() async {
    await call(Rpc.trimRpcMemory);
  }
}
