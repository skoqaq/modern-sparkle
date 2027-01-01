/// TUN may be turned on only when Windows Service Mode is healthy.
bool canTurnTunOn({required bool serviceHealthy}) => serviceHealthy;
