// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef PREEN_IDEVICE_H
#define PREEN_IDEVICE_H

#ifdef __cplusplus
extern "C" {
#endif

// Returns a malloc'd JSON array of connected devices, or {"error":"..."}.
// Free the result with preen_string_free.
char *preen_idevice_list_json(void);

// Loads persisted RemotePairing records from the supplied app-owned directory.
// Safe to call repeatedly. Returns {"ok":true} or {"error":"..."}.
char *preen_idevice_configure_remote_storage(const char *directory);

// Discovers Apple TVs currently showing Settings > Remotes and Devices >
// Remote App and Devices. Returns a JSON array of {id,name} objects.
char *preen_idevice_discover_apple_tvs_json(void);

// Starts RemotePairing. The Apple TV displays its code only after this call
// advances far enough; poll status until state is "awaitingPin".
char *preen_idevice_start_apple_tv_pairing(const char *candidate_id);

// Returns {"state":"idle|connecting|awaitingPin|pairing|paired|error",...}.
char *preen_idevice_apple_tv_pairing_status_json(void);

// Supplies the six-digit code after status becomes "awaitingPin".
char *preen_idevice_submit_apple_tv_pairing_pin(const char *pin);

// Cancels an in-progress pairing session. Safe to call repeatedly.
char *preen_idevice_cancel_apple_tv_pairing(void);

// Installs the signed .ipa at ipa_path onto the device with the given udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_install(const char *udid, const char *ipa_path);

// Enables Wi-Fi (network) visibility for the USB-connected device with udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_enable_wifi(const char *udid);

// Uninstalls the app with bundle_id from the device with udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_uninstall(const char *udid, const char *bundle_id);

// Starts streaming the syslog of the device with udid (USB and Wi-Fi devices
// through usbmuxd, paired Apple TVs through the RemotePairing tunnel). Stops
// any previous session first; one session runs at a time. Blocks until the
// connection is established. Returns {"ok":true} or {"error":"..."}.
char *preen_idevice_syslog_start(const char *udid);

// Drains up to max_lines buffered log records. Never blocks on the device;
// safe to poll from any thread. Returns
// {"lines":[...],"dropped":N,"running":bool,"error":"..."} where "dropped"
// counts records discarded (buffer full) since the previous read and "error"
// is present only after the session ended abnormally.
char *preen_idevice_syslog_read(unsigned int max_lines);

// Stops the current syslog session. Buffered records stay readable until the
// next start. Safe to call repeatedly. Returns {"ok":true}.
char *preen_idevice_syslog_stop(void);

// Frees a string returned by any function above (every one returns a malloc'd
// string the caller owns). NULL is ignored; free each string exactly once.
void preen_string_free(char *ptr);

#ifdef __cplusplus
}
#endif

#endif // PREEN_IDEVICE_H
