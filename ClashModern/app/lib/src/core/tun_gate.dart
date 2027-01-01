/// Desktop TUN on requires Service Mode. Android uses the VPN path instead.
bool canTurnTunOn({required bool serviceHealthy, bool android = false}) {
  if (android) return true;
  return serviceHealthy;
}
