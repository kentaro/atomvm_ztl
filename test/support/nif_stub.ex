defmodule ZTL.NifStub do
  @moduledoc """
  Scriptable stand-in for the `ztl` NIF module.

  On a device the `ztl:*` functions are provided by the C NIF collection;
  on the host they merely throw. Tests configure this module as the NIF
  backend (see `config/test.exs`) and script its behavior per test with
  `configure/1`:

      ZTL.NifStub.configure(vpn_ip: {100, 64, 0, 7})
      assert ZTL.vpn_ip() == {100, 64, 0, 7}

  Every call is recorded and can be asserted on with `calls/0`.
  """

  @app :atomvm_ztl

  @doc "Reset state and script the stub's replies for the current test."
  @spec configure(Enumerable.t()) :: :ok
  def configure(overrides \\ []) do
    Application.put_env(@app, :stub, Map.new(overrides))
    Application.put_env(@app, :stub_calls, [])
    :ok
  end

  @doc "Calls received so far, oldest first."
  @spec calls() :: [tuple()]
  def calls, do: Application.get_env(@app, :stub_calls, []) |> Enum.reverse()

  # NIF surface

  def provisioned do
    record(:provisioned)
    scripted(:provisioned, false)
  end

  def provision(ctrl_host, auth_key, device_name) do
    record({:provision, ctrl_host, auth_key, device_name})
    scripted(:provision_result, :ok)
  end

  def erase_config do
    record(:erase_config)
    scripted(:erase_config_result, :ok)
  end

  def connect do
    record(:connect)
    scripted(:connect_result, :ok)
  end

  # credo:disable-for-next-line Credo.Check.Readability.PredicateFunctionNames
  def is_connected do
    record(:is_connected)

    case scripted(:connected, false) do
      values when is_list(values) -> shift_connected(values)
      value -> value
    end
  end

  def state do
    record(:state)
    scripted(:state, :not_started)
  end

  def vpn_ip do
    record(:vpn_ip)
    scripted(:vpn_ip, :undefined)
  end

  def peer_count do
    record(:peer_count)
    length(scripted(:peers, []))
  end

  def peers do
    record(:peers)
    scripted(:peers, [])
  end

  def resolve(hostname) do
    record({:resolve, hostname})
    scripted(:resolve, :undefined)
  end

  def device_auth_start(hostname, os) do
    record({:device_auth_start, hostname, os})

    case scripted(:device_auth_start_result, :ok) do
      :ok ->
        for msg <- scripted(:device_auth_messages, []) do
          send(self(), {:ztl_device_auth, msg})
        end

        :ok

      error ->
        error
    end
  end

  def device_auth_cancel do
    record(:device_auth_cancel)
    :ok
  end

  # Internals

  defp scripted(key, default) do
    Application.get_env(@app, :stub, %{}) |> Map.get(key, default)
  end

  defp record(call) do
    calls = Application.get_env(@app, :stub_calls, [])
    Application.put_env(@app, :stub_calls, [call | calls])
    true
  end

  # `connected: [false, false, true]` scripts successive is_connected
  # replies, holding the last value once the list is exhausted.
  defp shift_connected([last]), do: last

  defp shift_connected([value | rest]) do
    stub = Application.get_env(@app, :stub, %{})
    Application.put_env(@app, :stub, Map.put(stub, :connected, rest))
    value
  end
end
