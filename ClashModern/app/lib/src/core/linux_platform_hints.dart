String? friendlyLinuxServiceError(String text, {required bool zh}) {
  final lower = text.toLowerCase();
  final systemd =
      lower.contains('systemctl') ||
      lower.contains('systemd-run') ||
      lower.contains('journalctl') ||
      lower.contains('systemd is unavailable') ||
      (lower.contains('dbus') && lower.contains('bus'));

  if (systemd) {
    if (lower.contains('failed to connect to bus') ||
        lower.contains('no medium found') ||
        (lower.contains('connection refused') && lower.contains('bus'))) {
      return zh
          ? r'无法连接 systemd 用户总线。在 WSL 中请在 /etc/wsl.conf 启用 systemd，并运行 loginctl enable-linger $USER。'
          : r'Cannot reach the systemd user bus. On WSL, enable systemd in /etc/wsl.conf and run loginctl enable-linger $USER.';
    }
    if (lower.contains('not been booted with systemd') ||
        lower.contains('systemd is unavailable')) {
      return zh
          ? '当前环境未运行 systemd。Linux 服务模式与 WSL 下的 TUN 依赖 systemd 用户会话。'
          : 'systemd is not running. Linux service mode and TUN on WSL need a systemd user session.';
    }
    return zh
        ? 'systemd 用户服务不可用。请使用登录会话，或在无头环境执行 loginctl enable-linger。'
        : 'The systemd user service manager is unavailable. Use a login session or enable linger for headless setups.';
  }

  if (lower.contains('operation not permitted') &&
      (lower.contains('tun') ||
          lower.contains('/dev/net/tun') ||
          lower.contains('cap_net_admin'))) {
    return zh
        ? 'TUN 需要 cap_net_admin 权限。请启用服务模式、为内核设置 setcap，或以足够权限运行。'
        : 'TUN needs cap_net_admin. Enable service mode, use setcap on the core binary, or run with sufficient privileges.';
  }

  return null;
}

bool isLinuxTunStartFailureLog(String line) {
  final lower = line.toLowerCase();
  return lower.contains('start tun listening error') ||
      (lower.contains('configure tun interface') &&
          lower.contains('operation not permitted'));
}
