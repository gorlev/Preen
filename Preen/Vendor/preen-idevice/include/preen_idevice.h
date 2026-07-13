// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef PREEN_IDEVICE_H
#define PREEN_IDEVICE_H

#ifdef __cplusplus
extern "C" {
#endif

// Returns a malloc'd JSON array of connected devices, or {"error":"..."}.
// Free the result with preen_string_free.
char *preen_idevice_list_json(void);

// Installs the signed .ipa at ipa_path onto the device with the given udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_install(const char *udid, const char *ipa_path);

// Enables Wi-Fi (network) visibility for the USB-connected device with udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_enable_wifi(const char *udid);

// Uninstalls the app with bundle_id from the device with udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_uninstall(const char *udid, const char *bundle_id);

// Frees a string returned by this library.
void preen_string_free(char *ptr);

#ifdef __cplusplus
}
#endif

#endif // PREEN_IDEVICE_H
