#ifndef ATV_CORE_H
#define ATV_CORE_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Progress / log callback. `stage` is a short machine-readable label.
/// `progress` is 0-100, or -1 when the event is log-only.
typedef void (*atv_log_cb)(const char *stage, int32_t progress, const char *message, void *ctx);

/// Blocking Apple ID 2FA prompt.
/// `request_json` describes the challenge (method, trusted phone numbers).
/// Write a JSON action into `out_action_json` and return 0.
/// Return non-zero to cancel login.
/// Actions:
///   {"type":"code","code":"123456"}
///   {"type":"sms","phone_id":1}
typedef int32_t (*atv_tfa_cb)(const char *request_json, char *out_action_json, size_t out_len, void *ctx);

/// Blocking 6-digit Apple TV PIN prompt. Write the PIN into `out_pin`.
/// Return 0 on success, non-zero to cancel pairing.
typedef int32_t (*atv_pin_cb)(char *out_pin, size_t out_len, void *ctx);

/// Blocking certificate-limit prompt. `certs_json` is an array of
/// {serial, name, machine}. Write the serial to revoke into `out_serial`.
/// Return 0 to revoke, non-zero to cancel signing.
typedef int32_t (*atv_cert_cb)(const char *certs_json, char *out_serial, size_t out_len, void *ctx);

/// Initialize the core with an absolute sandbox directory.
/// Returns 0 on success.
int32_t atv_core_init(const char *data_dir, char *err, size_t err_len);

/// Default remote Anisette v3 URL (`https://mac-ani.jkcoxson.com`).
int32_t atv_core_default_anisette_url(char *out, size_t out_len);

/// Fallback remote Anisette v3 URL (`https://ani.sidestore.io`).
int32_t atv_core_fallback_anisette_url(char *out, size_t out_len);

/// Apple ID SRP-6a login with interactive 2FA.
/// `anisette_url` may be NULL/empty to use the default, then the fallback.
int32_t atv_core_login(
    const char *email,
    const char *password,
    const char *anisette_url,
    atv_tfa_cb tfa_cb,
    atv_log_cb log_cb,
    void *ctx,
    char *err,
    size_t err_len
);

/// JSON: {"signed_in":true,"email":"...","first_name":"...","team_id":"..."}
int32_t atv_core_session_status(char *out_json, size_t out_len, char *err, size_t err_len);

int32_t atv_core_logout(char *err, size_t err_len);

/// Wireless Remote Pairing. Saves the pairing record under the data directory.
/// On success writes JSON with udid, name, model, ip, port.
int32_t atv_core_pair(
    const char *ip,
    uint16_t port,
    const char *host_name,
    int32_t manual,
    atv_pin_cb pin_cb,
    atv_log_cb log_cb,
    void *ctx,
    char *out_json,
    size_t out_len,
    char *err,
    size_t err_len
);

/// JSON array of saved pairing records.
int32_t atv_core_list_pairings(char *out_json, size_t out_len, char *err, size_t err_len);

int32_t atv_core_forget_pairing(const char *udid, char *err, size_t err_len);

/// Scan `ip` for open Remote Pairing ports in 49152..=65535.
/// On success writes a JSON array of open ports, for example `[50187]`.
int32_t atv_core_scan_pairing_ports(
    const char *ip,
    atv_log_cb log_cb,
    void *ctx,
    char *out_json,
    size_t out_len,
    char *err,
    size_t err_len
);

/// Open the userspace CoreDevice tunnel and return lockdown identity JSON.
int32_t atv_core_probe_device(
    const char *ip,
    uint16_t port,
    uint16_t tunnel_port,
    const char *udid,
    atv_log_cb log_cb,
    void *ctx,
    char *out_json,
    size_t out_len,
    char *err,
    size_t err_len
);

/// Sign a tvOS IPA with the signed-in Apple ID and install it over the
/// userspace RemotePairing / RSD tunnel (AFC + installation_proxy).
int32_t atv_core_sign_and_install(
    const char *ipa_path,
    const char *ip,
    uint16_t port,
    uint16_t tunnel_port,
    const char *udid,
    atv_cert_cb cert_cb,
    atv_log_cb log_cb,
    void *ctx,
    char *err,
    size_t err_len
);

#ifdef __cplusplus
}
#endif

#endif /* ATV_CORE_H */
