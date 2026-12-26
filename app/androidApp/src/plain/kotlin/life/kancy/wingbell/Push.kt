package life.kancy.wingbell

// Builds without vendor credentials use the always-on WebSocket transport.
internal fun BellApplication.registerPush() = Unit
