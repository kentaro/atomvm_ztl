# atomvm_ztl

AtomVM NIFs for [LOLIPOP Zero Trust Link](https://ztna.lolipop.jp/) on ESP32.

Wraps the [`gmo-pepabo/lolipop-ztl`](https://components.espressif.com/components/gmo-pepabo/lolipop-ztl)
ESP-IDF component so that Erlang/Elixir code running on
[AtomVM](https://www.atomvm.net/) can join a ZTL mesh network: provision via
the browser device authorization flow, connect with stored credentials,
inspect connection state, and enumerate/resolve peers.

Combined with AtomVM's distributed Erlang support, this lets an ESP32 running
Elixir participate in the same mesh as full BEAM nodes — the missing piece for
[libcluster_mesh](https://github.com/kentaro/libcluster_mesh)-style clusters
that reach down to microcontrollers.

## Status

Experimental, pre-release. API surface (v0.1):

| NIF | Description |
|---|---|
| `ztl:provisioned/0` | credentials stored in NVS? |
| `ztl:provision/3` | store controller host / auth key / device name |
| `ztl:erase_config/0` | erase stored credentials |
| `ztl:connect/0` | connect using stored credentials (once per boot) |
| `ztl:is_connected/0` | connected? |
| `ztl:state/0` | `idle \| wifi_wait \| connecting \| registering \| connected \| reconnecting \| error \| auth_failed \| not_started` |
| `ztl:vpn_ip/0` | this node's VPN IP as `{A,B,C,D}` |
| `ztl:peer_count/0`, `ztl:peer_info/1`, `ztl:peers/0` | peer snapshots `{Hostname, Ip, Online, Direct}` |
| `ztl:resolve/1` | MagicDNS hostname → VPN IP |
| `ztl:device_auth_start/2`, `ztl:device_auth_cancel/0` | OAuth 2.0 Device Authorization Grant (RFC 8628), asynchronous |

The Elixir wrapper (`ZTL`, in `lib/`) adds the blocking conveniences
`ZTL.device_auth/4` and `ZTL.await_connected/1`.

Not yet covered (planned):

- Tunnel sockets (`ztl_tcp_*` / `ztl_udp_*`) as an Erlang socket-ish API
- Distribution carrier over the tunnel (custom `proto_dist`), so disterl
  itself can run inside the mesh

## Architecture

```
┌─────────────────────────── AtomVM firmware ───────────────────────────┐
│                                                                       │
│  your .avm app ──▶ ZTL (Elixir) ──▶ ztl.erl stubs                     │
│                                        │  (shadowed on device by...)  │
│  atomvm_ztl component:  nifs/atomvm_ztl.c  ── REGISTER_NIF_COLLECTION │
│                              │                                        │
│  lolipop-ztl component:  ztl_* API ──▶ microlink (ts2021/DERP/DISCO)  │
│                                          └──▶ wireguard_lwip          │
└───────────────────────────────────────────────────────────────────────┘
```

The device authorization flow runs on a dedicated FreeRTOS task (the
underlying C call blocks for up to 15 minutes polling the controller);
progress is delivered to the calling Erlang process as
`{ztl_device_auth, ...}` messages, which `ZTL.device_auth/4` folds into a
blocking call.

## Building the firmware

This is an ESP-IDF component that must be compiled into an AtomVM firmware
image (AtomVM NIFs are registered at build time; there is no dynamic
loading).

1. Check out [AtomVM](https://github.com/atomvm/AtomVM) (v0.7.0-alpha.1 or
   later) and set up ESP-IDF (>= 5.0) per its
   [ESP32 build instructions](https://www.atomvm.net/doc/main/build-instructions.html)
2. Clone (or symlink) this repository into `src/platforms/esp32/components/`;
   the ESP-IDF component manager pulls `gmo-pepabo/lolipop-ztl` from the
   [ESP Component Registry](https://components.espressif.com/) automatically
3. Adjust `sdkconfig` — the stock AtomVM defaults disable options the ZTL
   stack needs:

   ```
   CONFIG_LWIP_IPV6=y
   CONFIG_MBEDTLS_CHACHA20_C=y
   CONFIG_MBEDTLS_POLY1305_C=y
   CONFIG_MBEDTLS_CHACHAPOLY_C=y
   CONFIG_MBEDTLS_HKDF_C=y
   # keeps the image inside the stock 0x1C0000 factory partition
   CONFIG_COMPILER_OPTIMIZATION_SIZE=y
   ```

4. `idf.py set-target esp32 && idf.py build` (only the original ESP32 target
   has been exercised so far; s2/s3/c3 should work but are unverified)

### Hardware requirement: PSRAM

**Use a board with PSRAM** (ESP32-WROVER, ESP32-S3 with PSRAM, M5Stack
Core series, ...) and enable `CONFIG_SPIRAM` in your build. The underlying
`lolipop-ztl`/`microlink` stack receives and parses the control-plane
netmap through large contiguous buffers (64KB–512KB each, see
`ML_H2_BUFFER_SIZE_KB` / `ML_JSON_BUFFER_SIZE_KB`) that are allocated
from PSRAM.

On a PSRAM-less board (e.g. a plain ESP32-D0WDQ6 DevKit) everything up to
and including node registration works — device authorization, TLS + Noise
handshakes, register — but the netmap subscription fails to allocate even
at the minimum buffer sizes, so the node endlessly cycles
register → drop → reconnect and flaps online/offline in the dashboard.

## Usage

Wi-Fi (STA) must be up first — use AtomVM's `network` module. First boot,
with nothing provisioned:

```elixir
{:ok, _} = :network.wait_for_sta(ssid: ~c"myssid", psk: ~c"mypsk")

:ok =
  ZTL.device_auth("my-esp32", fn {code, uri, _uri_complete} ->
    :io.format(~c"open ~s and enter ~s~n", [uri, code])
  end)

:ok = ZTL.connect()
:ok = ZTL.await_connected(30_000)

ZTL.vpn_ip()
#=> {100, 64, 0, 7}

ZTL.peers()
#=> [%{hostname: "engawa-nerves", ip: {100, 64, 0, 3}, online: true, direct: true}]

ZTL.resolve("engawa-nerves")
#=> {100, 64, 0, 3}
```

Credentials are stored in NVS, so subsequent boots skip straight to
`ZTL.connect/0`. See `ZTL`'s moduledoc for the full API, and note the
security caveat: NVS is plain text unless flash encryption is enabled —
revoke the node from the dashboard when a device leaves your hands.

## Development

The Erlang/Elixir layer is an ordinary Mix project and is fully testable on
the host: the NIF module is injected at compile time
(`config :atomvm_ztl, nif_module: ...`), and the test suite drives the
wrapper through a scriptable stub (`ZTL.NifStub`).

```
mix deps.get
mix check    # format, compile --warnings-as-errors, test --cover, credo --strict, dialyzer
```

The C layer can only be verified inside an AtomVM ESP32 build (see
*Building the firmware* above).

## License

Apache-2.0
