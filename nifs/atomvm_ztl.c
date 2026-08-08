/*
 * This file is part of atomvm_ztl.
 *
 * Copyright 2026 Kentaro Kuribayashi <kentarok@gmail.com>
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *    http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 *
 * SPDX-License-Identifier: Apache-2.0
 */

#include "atomvm_ztl.h"

#include <stdlib.h>
#include <string.h>

#include <freertos/FreeRTOS.h>
#include <freertos/task.h>

#include <context.h>
#include <defaultatoms.h>
#include <interop.h>
#include <memory.h>
#include <nifs.h>
#include <term.h>

#include <esp32_sys.h>
#include <esp_log.h>
#include <sdkconfig.h>

#include <ztl.h>

#define TAG "atomvm_ztl"

static const char *const not_provisioned_atom = ATOM_STR("\xF", "not_provisioned");
static const char *const already_started_atom = ATOM_STR("\xF", "already_started");
static const char *const not_started_atom = ATOM_STR("\xB", "not_started");
static const char *const idle_atom = ATOM_STR("\x4", "idle");
static const char *const wifi_wait_atom = ATOM_STR("\x9", "wifi_wait");
static const char *const connecting_atom = ATOM_STR("\xA", "connecting");
static const char *const registering_atom = ATOM_STR("\xB", "registering");
static const char *const connected_atom = ATOM_STR("\x9", "connected");
static const char *const reconnecting_atom = ATOM_STR("\xC", "reconnecting");
static const char *const auth_failed_atom = ATOM_STR("\xB", "auth_failed");

static const char *const ztl_device_auth_atom = ATOM_STR("\xF", "ztl_device_auth");
static const char *const code_atom = ATOM_STR("\x4", "code");
static const char *const denied_atom = ATOM_STR("\x6", "denied");
static const char *const timeout_atom = ATOM_STR("\x7", "timeout");
static const char *const cancelled_atom = ATOM_STR("\x9", "cancelled");
static const char *const busy_atom = ATOM_STR("\x4", "busy");

/* ztl_connect is one-shot per boot (the handle is process-wide), so the
 * component keeps the single connection handle here */
static ztl_t *ztl_handle = NULL;

/* For messages sent to Erlang processes from the device-auth FreeRTOS task */
static GlobalContext *ztl_global = NULL;

struct DeviceAuthCtx
{
    int32_t pid;
    char hostname[32];
    char os[32];
};

static bool device_auth_in_flight = false;
static bool connect_in_flight = false;

static term make_pair(Context *ctx, term term1, term term2)
{
    term ret = term_alloc_tuple(2, &ctx->heap);
    term_put_tuple_element(ret, 0, term1);
    term_put_tuple_element(ret, 1, term2);
    return ret;
}

static term make_error(Context *ctx, const char *const reason_atom)
{
    if (UNLIKELY(memory_ensure_free(ctx, 3) != MEMORY_GC_OK)) {
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }
    return make_pair(ctx, ERROR_ATOM, globalcontext_make_atom(ctx->global, reason_atom));
}

/* Caller must have ensured at least 5 free terms on the heap */
static term make_ip_tuple(Context *ctx, uint32_t ip)
{
    term ret = term_alloc_tuple(4, &ctx->heap);
    term_put_tuple_element(ret, 0, term_from_int((ip >> 24) & 0xFF));
    term_put_tuple_element(ret, 1, term_from_int((ip >> 16) & 0xFF));
    term_put_tuple_element(ret, 2, term_from_int((ip >> 8) & 0xFF));
    term_put_tuple_element(ret, 3, term_from_int(ip & 0xFF));
    return ret;
}

/* Copy a binary/string term into a fixed-size field. Returns false if the
 * value does not fit (dst_size includes the NUL terminator) */
static bool copy_string_arg(term t, char *dst, size_t dst_size)
{
    int ok = 0;
    char *str = interop_term_to_string(t, &ok);
    if (UNLIKELY(!ok || IS_NULL_PTR(str))) {
        return false;
    }
    size_t len = strlen(str);
    if (len >= dst_size) {
        free(str);
        return false;
    }
    memcpy(dst, str, len + 1);
    free(str);
    return true;
}

static term nif_ztl_provisioned(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);
    UNUSED(ctx);

    ztl_config_t cfg;
    return ztl_config_resolve(&cfg) ? TRUE_ATOM : FALSE_ATOM;
}

static term nif_ztl_provision(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);

    ztl_config_t cfg;
    memset(&cfg, 0, sizeof(cfg));

    if (UNLIKELY(!copy_string_arg(argv[0], cfg.ctrl_host, sizeof(cfg.ctrl_host)))) {
        RAISE_ERROR(BADARG_ATOM);
    }
    if (UNLIKELY(!copy_string_arg(argv[1], cfg.auth_key, sizeof(cfg.auth_key)))) {
        RAISE_ERROR(BADARG_ATOM);
    }
    if (UNLIKELY(!copy_string_arg(argv[2], cfg.device_name, sizeof(cfg.device_name)))) {
        RAISE_ERROR(BADARG_ATOM);
    }

    esp_err_t err = ztl_config_save(&cfg);
    if (UNLIKELY(err != ESP_OK)) {
        ESP_LOGE(TAG, "ztl_config_save failed: %d", err);
        if (UNLIKELY(memory_ensure_free(ctx, 3) != MEMORY_GC_OK)) {
            RAISE_ERROR(OUT_OF_MEMORY_ATOM);
        }
        return make_pair(ctx, ERROR_ATOM, term_from_int(err));
    }
    return OK_ATOM;
}

static term nif_ztl_erase_config(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);

    esp_err_t err = ztl_config_erase();
    if (UNLIKELY(err != ESP_OK)) {
        if (UNLIKELY(memory_ensure_free(ctx, 3) != MEMORY_GC_OK)) {
            RAISE_ERROR(OUT_OF_MEMORY_ATOM);
        }
        return make_pair(ctx, ERROR_ATOM, term_from_int(err));
    }
    return OK_ATOM;
}

/* ztl_connect fetches the controller Noise key over a full mbedTLS
 * handshake synchronously on the calling task. NIFs run on an AtomVM SMP
 * scheduler pthread whose C stack (CONFIG_ESP_MAIN_TASK_STACK_SIZE) is
 * far too small for a TLS handshake, so — like the device-auth flow — the
 * connect is offloaded to a dedicated FreeRTOS task with its own stack.
 * Completion is observed by the caller via is_connected/0 or state/0. */
static void connect_task(void *arg)
{
    ztl_config_t *cfg = (ztl_config_t *) arg;
    ztl_t *handle = ztl_connect(cfg, NULL);
    if (UNLIKELY(handle == NULL)) {
        ESP_LOGE(TAG, "ztl_connect failed");
    }
    ztl_handle = handle;
    free(cfg);
    connect_in_flight = false;
    vTaskDelete(NULL);
}

static term nif_ztl_connect(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);

    if (ztl_handle != NULL || connect_in_flight) {
        return make_error(ctx, already_started_atom);
    }

    ztl_config_t *cfg = malloc(sizeof(ztl_config_t));
    if (UNLIKELY(IS_NULL_PTR(cfg))) {
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }
    if (!ztl_config_resolve(cfg)) {
        free(cfg);
        return make_error(ctx, not_provisioned_atom);
    }

    connect_in_flight = true;
    /* The TLS handshake in ztl_connect needs a large stack (see above) */
    if (UNLIKELY(xTaskCreate(connect_task, "ztl_connect", 16384, cfg, 5, NULL) != pdPASS)) {
        connect_in_flight = false;
        free(cfg);
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }
    return OK_ATOM;
}

static term nif_ztl_is_connected(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);
    UNUSED(ctx);

    if (ztl_handle == NULL) {
        return FALSE_ATOM;
    }
    return ztl_is_connected(ztl_handle) ? TRUE_ATOM : FALSE_ATOM;
}

static term nif_ztl_state(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);

    if (ztl_handle == NULL) {
        return globalcontext_make_atom(ctx->global, not_started_atom);
    }

    const char *state_atom;
    switch (ztl_get_state(ztl_handle)) {
        case ZTL_STATE_IDLE:
            state_atom = idle_atom;
            break;
        case ZTL_STATE_WIFI_WAIT:
            state_atom = wifi_wait_atom;
            break;
        case ZTL_STATE_CONNECTING:
            state_atom = connecting_atom;
            break;
        case ZTL_STATE_REGISTERING:
            state_atom = registering_atom;
            break;
        case ZTL_STATE_CONNECTED:
            state_atom = connected_atom;
            break;
        case ZTL_STATE_RECONNECTING:
            state_atom = reconnecting_atom;
            break;
        case ZTL_STATE_AUTH_FAILED:
            state_atom = auth_failed_atom;
            break;
        default:
            return ERROR_ATOM;
    }
    return globalcontext_make_atom(ctx->global, state_atom);
}

static term nif_ztl_vpn_ip(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);

    if (ztl_handle == NULL) {
        return UNDEFINED_ATOM;
    }
    uint32_t ip = ztl_get_vpn_ip(ztl_handle);
    if (ip == 0) {
        return UNDEFINED_ATOM;
    }
    if (UNLIKELY(memory_ensure_free(ctx, 5) != MEMORY_GC_OK)) {
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }
    return make_ip_tuple(ctx, ip);
}

static term nif_ztl_peer_count(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);
    UNUSED(ctx);

    if (ztl_handle == NULL) {
        return term_from_int(0);
    }
    return term_from_int(ztl_get_peer_count(ztl_handle));
}

static term nif_ztl_peer_info(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);

    term index = argv[0];
    VALIDATE_VALUE(index, term_is_integer);

    if (ztl_handle == NULL) {
        return UNDEFINED_ATOM;
    }

    ztl_peer_info_t info;
    if (ztl_get_peer_info(ztl_handle, term_to_int(index), &info) != ESP_OK) {
        return UNDEFINED_ATOM;
    }

    size_t hostname_len = strlen(info.hostname);
    /* {Hostname, Ip, Online, Direct} = 5 terms, ip tuple = 5 terms */
    size_t heap_size = 5 + 5 + term_binary_heap_size(hostname_len);
    if (UNLIKELY(memory_ensure_free(ctx, heap_size) != MEMORY_GC_OK)) {
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }

    term hostname = term_from_literal_binary(info.hostname, hostname_len, &ctx->heap, ctx->global);
    term ip = make_ip_tuple(ctx, info.vpn_ip);

    term ret = term_alloc_tuple(4, &ctx->heap);
    term_put_tuple_element(ret, 0, hostname);
    term_put_tuple_element(ret, 1, ip);
    term_put_tuple_element(ret, 2, info.online ? TRUE_ATOM : FALSE_ATOM);
    term_put_tuple_element(ret, 3, info.direct_path ? TRUE_ATOM : FALSE_ATOM);
    return ret;
}

static term nif_ztl_resolve(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);

    if (ztl_handle == NULL) {
        return UNDEFINED_ATOM;
    }

    int ok = 0;
    char *hostname = interop_term_to_string(argv[0], &ok);
    if (UNLIKELY(!ok || IS_NULL_PTR(hostname))) {
        RAISE_ERROR(BADARG_ATOM);
    }

    uint32_t ip = ztl_resolve(ztl_handle, hostname);
    free(hostname);

    if (ip == 0) {
        return UNDEFINED_ATOM;
    }
    if (UNLIKELY(memory_ensure_free(ctx, 5) != MEMORY_GC_OK)) {
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }
    return make_ip_tuple(ctx, ip);
}

/* Runs on the auth task; heap terms live on the C stack just long enough
 * for globalcontext_send_message to copy them into the mailbox */
static void device_auth_prompt_cb(const char *user_code, const char *verification_uri,
    const char *verification_uri_complete, void *cb_arg)
{
    struct DeviceAuthCtx *auth = (struct DeviceAuthCtx *) cb_arg;

    size_t code_len = strlen(user_code);
    size_t uri_len = strlen(verification_uri);
    size_t uric_len = strlen(verification_uri_complete);

    /* {ztl_device_auth, {code, Code, Uri, UriComplete}} */
    size_t heap_size = 3 + 5 + term_binary_heap_size(code_len)
        + term_binary_heap_size(uri_len) + term_binary_heap_size(uric_len);
    BEGIN_WITH_STACK_HEAP(heap_size, heap);

    term inner = term_alloc_tuple(4, &heap);
    term_put_tuple_element(inner, 0, globalcontext_make_atom(ztl_global, code_atom));
    term_put_tuple_element(inner, 1,
        term_from_literal_binary(user_code, code_len, &heap, ztl_global));
    term_put_tuple_element(inner, 2,
        term_from_literal_binary(verification_uri, uri_len, &heap, ztl_global));
    term_put_tuple_element(inner, 3,
        term_from_literal_binary(verification_uri_complete, uric_len, &heap, ztl_global));

    term msg = term_alloc_tuple(2, &heap);
    term_put_tuple_element(msg, 0, globalcontext_make_atom(ztl_global, ztl_device_auth_atom));
    term_put_tuple_element(msg, 1, inner);

    globalcontext_send_message(ztl_global, auth->pid, msg);
    END_WITH_STACK_HEAP(heap, ztl_global);
}

static void device_auth_task(void *arg)
{
    struct DeviceAuthCtx *auth = (struct DeviceAuthCtx *) arg;

    ztl_config_t cfg;
    esp_err_t err = ztl_device_auth(auth->hostname, auth->os, device_auth_prompt_cb, auth, &cfg);
    ESP_LOGI(TAG, "device auth finished: %d", err);

    /* {ztl_device_auth, ok | denied | timeout | cancelled | {error, N}} */
    BEGIN_WITH_STACK_HEAP(3 + 3, heap);

    term result;
    switch (err) {
        case ESP_OK:
            result = OK_ATOM;
            break;
        case ESP_ERR_INVALID_STATE:
            result = globalcontext_make_atom(ztl_global, denied_atom);
            break;
        case ESP_ERR_TIMEOUT:
            result = globalcontext_make_atom(ztl_global, timeout_atom);
            break;
        case ESP_ERR_NOT_FINISHED:
            result = globalcontext_make_atom(ztl_global, cancelled_atom);
            break;
        default: {
            term pair = term_alloc_tuple(2, &heap);
            term_put_tuple_element(pair, 0, ERROR_ATOM);
            term_put_tuple_element(pair, 1, term_from_int(err));
            result = pair;
            break;
        }
    }

    term msg = term_alloc_tuple(2, &heap);
    term_put_tuple_element(msg, 0, globalcontext_make_atom(ztl_global, ztl_device_auth_atom));
    term_put_tuple_element(msg, 1, result);

    globalcontext_send_message(ztl_global, auth->pid, msg);
    END_WITH_STACK_HEAP(heap, ztl_global);

    device_auth_in_flight = false;
    free(auth);
    vTaskDelete(NULL);
}

static term nif_ztl_device_auth_start(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);

    if (device_auth_in_flight) {
        return make_error(ctx, busy_atom);
    }

    struct DeviceAuthCtx *auth = malloc(sizeof(struct DeviceAuthCtx));
    if (UNLIKELY(IS_NULL_PTR(auth))) {
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }
    memset(auth, 0, sizeof(*auth));
    auth->pid = ctx->process_id;

    if (UNLIKELY(!copy_string_arg(argv[0], auth->hostname, sizeof(auth->hostname)))) {
        free(auth);
        RAISE_ERROR(BADARG_ATOM);
    }
    if (UNLIKELY(!copy_string_arg(argv[1], auth->os, sizeof(auth->os)))) {
        free(auth);
        RAISE_ERROR(BADARG_ATOM);
    }

    device_auth_in_flight = true;
    /* ztl_device_auth runs the TLS handshake on this task's stack; its
     * docs ask for >= 8KB */
    if (UNLIKELY(xTaskCreate(device_auth_task, "ztl_auth", 10240, auth, 5, NULL) != pdPASS)) {
        device_auth_in_flight = false;
        free(auth);
        RAISE_ERROR(OUT_OF_MEMORY_ATOM);
    }
    return OK_ATOM;
}

static term nif_ztl_device_auth_cancel(Context *ctx, int argc, term argv[])
{
    UNUSED(argc);
    UNUSED(argv);
    UNUSED(ctx);

    ztl_device_auth_cancel();
    return OK_ATOM;
}

static const struct Nif ztl_provisioned_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_provisioned
};
static const struct Nif ztl_provision_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_provision
};
static const struct Nif ztl_erase_config_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_erase_config
};
static const struct Nif ztl_connect_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_connect
};
static const struct Nif ztl_is_connected_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_is_connected
};
static const struct Nif ztl_state_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_state
};
static const struct Nif ztl_vpn_ip_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_vpn_ip
};
static const struct Nif ztl_peer_count_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_peer_count
};
static const struct Nif ztl_peer_info_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_peer_info
};
static const struct Nif ztl_resolve_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_resolve
};
static const struct Nif ztl_device_auth_start_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_device_auth_start
};
static const struct Nif ztl_device_auth_cancel_nif = {
    .base.type = NIFFunctionType,
    .nif_ptr = nif_ztl_device_auth_cancel
};

void atomvm_ztl_init(GlobalContext *global)
{
    ztl_global = global;
    ESP_LOGI(TAG, "atomvm_ztl initialized");
}

const struct Nif *atomvm_ztl_get_nif(const char *nifname)
{
    if (strcmp("ztl:provisioned/0", nifname) == 0) {
        return &ztl_provisioned_nif;
    }
    if (strcmp("ztl:provision/3", nifname) == 0) {
        return &ztl_provision_nif;
    }
    if (strcmp("ztl:erase_config/0", nifname) == 0) {
        return &ztl_erase_config_nif;
    }
    if (strcmp("ztl:connect/0", nifname) == 0) {
        return &ztl_connect_nif;
    }
    if (strcmp("ztl:is_connected/0", nifname) == 0) {
        return &ztl_is_connected_nif;
    }
    if (strcmp("ztl:state/0", nifname) == 0) {
        return &ztl_state_nif;
    }
    if (strcmp("ztl:vpn_ip/0", nifname) == 0) {
        return &ztl_vpn_ip_nif;
    }
    if (strcmp("ztl:peer_count/0", nifname) == 0) {
        return &ztl_peer_count_nif;
    }
    if (strcmp("ztl:peer_info/1", nifname) == 0) {
        return &ztl_peer_info_nif;
    }
    if (strcmp("ztl:resolve/1", nifname) == 0) {
        return &ztl_resolve_nif;
    }
    if (strcmp("ztl:device_auth_start/2", nifname) == 0) {
        return &ztl_device_auth_start_nif;
    }
    if (strcmp("ztl:device_auth_cancel/0", nifname) == 0) {
        return &ztl_device_auth_cancel_nif;
    }
    return NULL;
}

#ifdef CONFIG_AVM_ZTL_ENABLE
REGISTER_NIF_COLLECTION(atomvm_ztl, atomvm_ztl_init, NULL, atomvm_ztl_get_nif)
#endif
