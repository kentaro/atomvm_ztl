defmodule ZTL do
  @moduledoc """
  Join a [LOLIPOP Zero Trust Link](https://ztna.lolipop.jp/) mesh network
  from Elixir running on [AtomVM](https://www.atomvm.net/).

  This module is the Elixir face of the `atomvm_ztl` ESP-IDF component,
  which registers a set of `ztl:*` NIFs into the AtomVM firmware. The
  heavy lifting — WireGuard, the ts2021 control protocol, DERP relaying —
  is done by the vendored `lolipop-ztl` C component; this module exposes
  its lifecycle and peer table to Elixir code.

  ## Lifecycle

  Wi-Fi (STA) must be up before connecting — use AtomVM's `:network`
  module. A device is *provisioned* once connection credentials are
  stored in NVS; that happens either through the browser-based device
  authorization flow (`device_auth/4`, recommended) or by injecting a
  pre-issued auth key (`provision/3`):

      {:ok, _} = :network.wait_for_sta(ssid: ~c"myssid", psk: ~c"mypsk")

      unless ZTL.provisioned?() do
        :ok =
          ZTL.device_auth("my-esp32", fn {code, uri, _uri_complete} ->
            :io.format(~c"open ~s and enter ~s~n", [uri, code])
          end)
      end

      :ok = ZTL.connect()
      :ok = ZTL.await_connected(30_000)

  ## Reading mesh state

      ZTL.vpn_ip()
      #=> {100, 64, 0, 7}

      ZTL.peers()
      #=> [%{hostname: "engawa-nerves", ip: {100, 64, 0, 3}, online: true, direct: true}]

      ZTL.resolve("engawa-nerves")
      #=> {100, 64, 0, 3}

  ## Constraints inherited from the C component

    * `connect/0` may be called once per boot; reconnection afterwards is
      automatic (`state/0` reports `:reconnecting`).
    * Only one device authorization flow may be in flight at a time.
    * Credentials live in NVS in plain text by default — revoke the node
      from the dashboard when a device leaves your hands.
  """

  # Resolved at compile time; on-device builds use the ztl NIFs, tests
  # inject a stub (see test/support).
  @nif Application.compile_env(:atomvm_ztl, :nif_module, :ztl)

  @typedoc "An IPv4 address in tuple form, as used by `:inet`."
  @type ip4 :: {0..255, 0..255, 0..255, 0..255}

  @typedoc """
  A read-only snapshot of a mesh peer.

  `direct` is `true` when traffic flows over a direct UDP path rather
  than a DERP relay.
  """
  @type peer :: %{hostname: binary(), ip: ip4(), online: boolean(), direct: boolean()}

  @typedoc "Connection state as reported by the underlying stack."
  @type state ::
          :not_started
          | :idle
          | :wifi_wait
          | :connecting
          | :registering
          | :connected
          | :reconnecting
          | :error
          | :auth_failed

  @typedoc "Terminal result of a device authorization flow."
  @type device_auth_result ::
          :ok | :denied | :timeout | :cancelled | {:error, term()}

  @doc """
  Returns `true` if connection credentials are stored in NVS.
  """
  @spec provisioned?() :: boolean()
  def provisioned?, do: @nif.provisioned()

  @doc """
  Store connection credentials in NVS.

  Prefer `device_auth/4`, which obtains and stores credentials without
  ever typing a key. Use this function when a pre-issued auth key is
  available (tests, fleet provisioning). An empty `device_name` defaults
  to `ztl-esp32`.
  """
  @spec provision(binary(), binary(), binary()) :: :ok | {:error, term()}
  def provision(ctrl_host, auth_key, device_name \\ "") do
    @nif.provision(ctrl_host, auth_key, device_name)
  end

  @doc """
  Erase stored credentials, so the next boot starts unprovisioned.
  """
  @spec erase_config() :: :ok | {:error, term()}
  def erase_config, do: @nif.erase_config()

  @doc """
  Connect to the mesh using stored credentials.

  Returns as soon as the connection process is started; poll completion
  with `connected?/0`, `state/0` or `await_connected/1`. Callable once
  per boot — the stack reconnects on its own afterwards.
  """
  @spec connect() :: :ok | {:error, :not_provisioned | :already_started}
  def connect, do: @nif.connect()

  @doc """
  Returns `true` when the node is registered and the tunnel is up.
  """
  @spec connected?() :: boolean()
  def connected?, do: @nif.is_connected()

  @doc """
  Current connection state.

  `:not_started` is reported before `connect/0`; `:auth_failed` means the
  auth key was revoked or expired and the device needs re-provisioning
  (`erase_config/0` + `device_auth/4`).
  """
  @spec state() :: state()
  def state, do: @nif.state()

  @doc """
  This node's VPN IP, or `nil` when not connected.
  """
  @spec vpn_ip() :: ip4() | nil
  def vpn_ip, do: undefined_to_nil(@nif.vpn_ip())

  @doc """
  Number of peers in the netmap.
  """
  @spec peer_count() :: non_neg_integer()
  def peer_count, do: @nif.peer_count()

  @doc """
  Snapshot of all peers in the netmap.
  """
  @spec peers() :: [peer()]
  def peers do
    for {hostname, ip, online, direct} <- @nif.peers() do
      %{hostname: hostname, ip: ip, online: online, direct: direct}
    end
  end

  @doc """
  Resolve a peer hostname (MagicDNS name) to its VPN IP.

  Returns `nil` when the name is not in the netmap.
  """
  @spec resolve(binary()) :: ip4() | nil
  def resolve(hostname), do: undefined_to_nil(@nif.resolve(hostname))

  @doc """
  Run the OAuth 2.0 Device Authorization Grant (RFC 8628) and block
  until it finishes.

  The flow runs on a dedicated task inside the VM; this function waits
  for its messages in the calling process. `on_code` is invoked with
  `{user_code, verification_uri, verification_uri_complete}` — display
  it to the user however the device can (serial console, screen, QR
  code). Once the user approves the code in a browser, credentials are
  stored in NVS and `:ok` is returned; the device is then ready for
  `connect/0`.

  The code is valid for 15 minutes; the flow ends with `:timeout` when
  it expires. Pass `timeout_ms` to give up earlier from the caller's
  side (the in-flight flow is cancelled, and `{:error, :caller_timeout}`
  is returned).

  Only one flow may be in flight at a time; a second call returns
  `{:error, :busy}`.
  """
  @spec device_auth(binary(), binary(), (tuple() -> any()), timeout()) ::
          device_auth_result() | {:error, :busy | :caller_timeout}
  def device_auth(hostname, os \\ "esp32 (atomvm)", on_code, timeout_ms \\ :infinity) do
    case @nif.device_auth_start(hostname, os) do
      :ok -> device_auth_wait(on_code, timeout_ms)
      error -> error
    end
  end

  defp device_auth_wait(on_code, timeout_ms) do
    receive do
      {:ztl_device_auth, {:code, user_code, uri, uri_complete}} ->
        on_code.({user_code, uri, uri_complete})
        device_auth_wait(on_code, timeout_ms)

      {:ztl_device_auth, result} ->
        result
    after
      timeout_ms ->
        @nif.device_auth_cancel()
        {:error, :caller_timeout}
    end
  end

  @doc """
  Block until `connected?/0` returns `true`, polling every 500 ms.

  Returns `{:error, :timeout}` when `timeout_ms` elapses first.
  """
  @spec await_connected(pos_integer()) :: :ok | {:error, :timeout}
  def await_connected(timeout_ms \\ 30_000) do
    deadline = :erlang.system_time(:millisecond) + timeout_ms
    poll_connected(deadline)
  end

  defp poll_connected(deadline) do
    cond do
      connected?() ->
        :ok

      :erlang.system_time(:millisecond) > deadline ->
        {:error, :timeout}

      true ->
        Process.sleep(500)
        poll_connected(deadline)
    end
  end

  defp undefined_to_nil(:undefined), do: nil
  defp undefined_to_nil(other), do: other
end
