/// True when turning Allow LAN from off to on (needs an explicit confirm).
bool shouldConfirmAllowLanEnable({required bool next, required bool current}) {
  return next && !current;
}
