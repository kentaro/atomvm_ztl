defmodule ZTLTest do
  use ExUnit.Case, async: false

  alias ZTL.NifStub

  setup do
    NifStub.configure()
    :ok
  end

  describe "provisioning" do
    test "provisioned?/0 reflects the NIF" do
      NifStub.configure(provisioned: true)
      assert ZTL.provisioned?()

      NifStub.configure(provisioned: false)
      refute ZTL.provisioned?()
    end

    test "provision/3 passes credentials through" do
      assert ZTL.provision("ctrl.example.com", "authkey-x", "my-device") == :ok
      assert {:provision, "ctrl.example.com", "authkey-x", "my-device"} in NifStub.calls()
    end

    test "provision/2 defaults the device name to empty" do
      assert ZTL.provision("ctrl.example.com", "authkey-x") == :ok
      assert {:provision, "ctrl.example.com", "authkey-x", ""} in NifStub.calls()
    end

    test "provision/3 surfaces NIF errors" do
      NifStub.configure(provision_result: {:error, 261})
      assert ZTL.provision("ctrl.example.com", "authkey-x") == {:error, 261}
    end

    test "erase_config/0 delegates" do
      assert ZTL.erase_config() == :ok
      assert :erase_config in NifStub.calls()
    end
  end

  describe "connection lifecycle" do
    test "connect/0 delegates" do
      assert ZTL.connect() == :ok
      assert :connect in NifStub.calls()
    end

    test "connect/0 surfaces lifecycle errors" do
      for reason <- [:not_provisioned, :already_started, :connect_failed] do
        NifStub.configure(connect_result: {:error, reason})
        assert ZTL.connect() == {:error, reason}
      end
    end

    test "connected?/0 reflects the NIF" do
      NifStub.configure(connected: true)
      assert ZTL.connected?()
    end

    test "state/0 reflects the NIF" do
      NifStub.configure(state: :registering)
      assert ZTL.state() == :registering
    end

    test "await_connected/1 returns ok once the stack reports connected" do
      NifStub.configure(connected: [false, true])
      assert ZTL.await_connected(5_000) == :ok
    end

    test "await_connected/1 gives up after the timeout" do
      NifStub.configure(connected: false)
      assert ZTL.await_connected(0) == {:error, :timeout}
    end
  end

  describe "mesh state" do
    test "vpn_ip/0 maps :undefined to nil" do
      assert ZTL.vpn_ip() == nil

      NifStub.configure(vpn_ip: {100, 64, 0, 7})
      assert ZTL.vpn_ip() == {100, 64, 0, 7}
    end

    test "peers/0 maps peer tuples to maps" do
      NifStub.configure(
        peers: [
          {"engawa-nerves", {100, 64, 0, 3}, true, true},
          {"krabby", {100, 64, 0, 4}, true, false},
          {"laptop", {100, 64, 0, 5}, false, false}
        ]
      )

      assert ZTL.peers() == [
               %{hostname: "engawa-nerves", ip: {100, 64, 0, 3}, online: true, direct: true},
               %{hostname: "krabby", ip: {100, 64, 0, 4}, online: true, direct: false},
               %{hostname: "laptop", ip: {100, 64, 0, 5}, online: false, direct: false}
             ]
    end

    test "peer_count/0 reflects the netmap size" do
      NifStub.configure(peers: [{"a", {1, 2, 3, 4}, true, true}])
      assert ZTL.peer_count() == 1
    end

    test "resolve/1 maps :undefined to nil" do
      assert ZTL.resolve("nowhere") == nil

      NifStub.configure(resolve: {100, 64, 0, 3})
      assert ZTL.resolve("engawa-nerves") == {100, 64, 0, 3}
    end
  end

  describe "device authorization" do
    test "invokes on_code and returns the terminal result" do
      NifStub.configure(
        device_auth_messages: [
          {:code, "ABCD-EFGH", "https://ztl.example/verify",
           "https://ztl.example/verify?c=ABCD-EFGH"},
          :ok
        ]
      )

      test_pid = self()

      assert ZTL.device_auth("my-esp32", fn code -> send(test_pid, {:shown, code}) end) == :ok

      assert_received {:shown,
                       {"ABCD-EFGH", "https://ztl.example/verify",
                        "https://ztl.example/verify?c=ABCD-EFGH"}}

      assert {:device_auth_start, "my-esp32", "esp32 (atomvm)"} in NifStub.calls()
    end

    test "passes a custom os string" do
      NifStub.configure(device_auth_messages: [:ok])
      assert ZTL.device_auth("my-esp32", "esp32 (custom)", fn _ -> :ok end) == :ok
      assert {:device_auth_start, "my-esp32", "esp32 (custom)"} in NifStub.calls()
    end

    test "returns terminal denials as-is" do
      for result <- [:denied, :timeout, :cancelled, {:error, -1}] do
        NifStub.configure(device_auth_messages: [result])
        assert ZTL.device_auth("my-esp32", fn _ -> :ok end) == result
      end
    end

    test "returns busy when a flow is already in flight" do
      NifStub.configure(device_auth_start_result: {:error, :busy})
      assert ZTL.device_auth("my-esp32", fn _ -> :ok end) == {:error, :busy}
    end

    test "cancels the flow when the caller-side timeout fires" do
      NifStub.configure(
        device_auth_messages: [
          {:code, "ABCD-EFGH", "https://ztl.example/verify", ""}
        ]
      )

      assert ZTL.device_auth("my-esp32", "esp32 (atomvm)", fn _ -> :ok end, 10) ==
               {:error, :caller_timeout}

      assert :device_auth_cancel in NifStub.calls()
    end
  end
end
