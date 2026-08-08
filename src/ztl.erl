%%
%% This file is part of atomvm_ztl.
%%
%% Copyright 2026 Kentaro Kuribayashi <kentarok@gmail.com>
%%
%% Licensed under the Apache License, Version 2.0 (the "License");
%% you may not use this file except in compliance with the License.
%% You may obtain a copy of the License at
%%
%%    http://www.apache.org/licenses/LICENSE-2.0
%%
%% Unless required by applicable law or agreed to in writing, software
%% distributed under the License is distributed on an "AS IS" BASIS,
%% WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
%% See the License for the specific language governing permissions and
%% limitations under the License.
%%
%% SPDX-License-Identifier: Apache-2.0
%%

%% @doc LOLIPOP Zero Trust Link client NIFs.
%%
%% The functions in this module are implemented by the atomvm_ztl
%% ESP-IDF component. Wi-Fi (STA) must be up before connect/0 (use
%% network:wait_for_sta/2).
-module(ztl).

-export([
    provisioned/0,
    provision/3,
    erase_config/0,
    connect/0,
    is_connected/0,
    state/0,
    vpn_ip/0,
    peer_count/0,
    peer_info/1,
    resolve/1,
    peers/0,
    device_auth_start/2,
    device_auth_cancel/0
]).

-type ip4() :: {0..255, 0..255, 0..255, 0..255}.
-type peer() :: {Hostname :: binary(), ip4(), Online :: boolean(), Direct :: boolean()}.
-type ztl_state() ::
    not_started
    | idle
    | wifi_wait
    | connecting
    | registering
    | connected
    | reconnecting
    | error
    | auth_failed.

%% @doc Returns true if connection credentials are stored in NVS.
-spec provisioned() -> boolean().
provisioned() ->
    erlang:nif_error(undefined).

%% @doc Store connection credentials (controller host, auth key, device
%% name) in NVS. An empty device name defaults to ztl-esp32.
-spec provision(CtrlHost :: iodata(), AuthKey :: iodata(), DeviceName :: iodata()) ->
    ok | {error, term()}.
provision(_CtrlHost, _AuthKey, _DeviceName) ->
    erlang:nif_error(undefined).

%% @doc Erase stored credentials (for re-provisioning).
-spec erase_config() -> ok | {error, term()}.
erase_config() ->
    erlang:nif_error(undefined).

%% @doc Connect to the mesh using stored credentials. Callable once per
%% boot; reconnection afterwards is automatic. Completion is polled with
%% is_connected/0 or state/0.
-spec connect() -> ok | {error, not_provisioned | already_started}.
connect() ->
    erlang:nif_error(undefined).

-spec is_connected() -> boolean().
is_connected() ->
    erlang:nif_error(undefined).

-spec state() -> ztl_state().
state() ->
    erlang:nif_error(undefined).

%% @doc This node's VPN IP, or undefined when not connected.
-spec vpn_ip() -> ip4() | undefined.
vpn_ip() ->
    erlang:nif_error(undefined).

-spec peer_count() -> non_neg_integer().
peer_count() ->
    erlang:nif_error(undefined).

%% @doc Snapshot of the peer at Index (0-based), or undefined.
-spec peer_info(Index :: non_neg_integer()) -> peer() | undefined.
peer_info(_Index) ->
    erlang:nif_error(undefined).

%% @doc Resolve a peer hostname (MagicDNS name) to its VPN IP.
-spec resolve(Hostname :: iodata()) -> ip4() | undefined.
resolve(_Hostname) ->
    erlang:nif_error(undefined).

%% @doc Start the OAuth 2.0 device authorization flow (RFC 8628) on a
%% dedicated task. Wi-Fi (STA) must be up. The calling process receives:
%%
%%   {ztl_device_auth, {code, UserCode, VerificationUri, VerificationUriComplete}}
%%   {ztl_device_auth, ok | denied | timeout | cancelled | {error, N}}
%%
%% Display the code/URI to the user (serial, screen, QR); on ok the
%% credentials are stored in NVS, ready for connect/0.
-spec device_auth_start(Hostname :: iodata(), Os :: iodata()) -> ok | {error, busy}.
device_auth_start(_Hostname, _Os) ->
    erlang:nif_error(undefined).

%% @doc Cancel an in-flight device authorization flow.
-spec device_auth_cancel() -> ok.
device_auth_cancel() ->
    erlang:nif_error(undefined).

%% @doc Convenience: snapshot of all peers.
-spec peers() -> [peer()].
peers() ->
    peers(0, peer_count(), []).

peers(Index, Count, Acc) when Index >= Count ->
    lists:reverse(Acc);
peers(Index, Count, Acc) ->
    case peer_info(Index) of
        undefined -> peers(Index + 1, Count, Acc);
        Peer -> peers(Index + 1, Count, [Peer | Acc])
    end.
