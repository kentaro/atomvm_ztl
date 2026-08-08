# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- ESP-IDF component registering `ztl:*` NIFs into AtomVM, wrapping the
  `gmo-pepabo/lolipop-ztl` client: provisioning (`provisioned/0`,
  `provision/3`, `erase_config/0`), lifecycle (`connect/0`,
  `is_connected/0`, `state/0`), and mesh state (`vpn_ip/0`,
  `peer_count/0`, `peer_info/1`, `peers/0`, `resolve/1`)
- OAuth 2.0 Device Authorization Grant (RFC 8628) as an asynchronous
  flow (`device_auth_start/2`, `device_auth_cancel/0`) running on a
  dedicated FreeRTOS task, reporting progress by message
- Elixir wrapper `ZTL` with `device_auth/4` and `await_connected/1`
  conveniences
- Host-side test suite with a scriptable NIF stub
