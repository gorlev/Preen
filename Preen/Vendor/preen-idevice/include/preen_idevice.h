// SPDX-License-Identifier: GPL-3.0-or-later
#ifndef PREEN_IDEVICE_H
#define PREEN_IDEVICE_H

#ifdef __cplusplus
extern "C" {
#endif

// Registers the function that receives the library's log lines (no
// credentials, no full UDIDs). It is called from any thread and must copy the
// text. Only the first call has an effect.
void preen_set_log_handler(void (*handler)(const char *message));

// Returns a malloc'd JSON array of connected devices, or {"error":"..."}.
// A device found over Wi-Fi by its lockdown record carries "needsPairing":
// true when its system only installs and lists apps for a paired computer
// (iOS 26.4 and later); pair it with preen_idevice_start_device_pairing. Free the result with preen_string_free.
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
// A session started with preen_idevice_start_device_pairing reports
// {"state":"advertising","name":...} and {"state":"showingCode","code":...}
// before "paired" or "error".
char *preen_idevice_apple_tv_pairing_status_json(void);

// Supplies the six-digit code after status becomes "awaitingPin".
char *preen_idevice_submit_apple_tv_pairing_pin(const char *pin);

// Cancels an in-progress pairing session. Safe to call repeatedly.
char *preen_idevice_cancel_apple_tv_pairing(void);

// Passes the Bonjour services the app itself has found, in place of the ones
// before. For iOS, which does not let this library browse: there the calls
// that look for an Apple TV see only what was passed here, so keep browsing for
// _remotepairing-manual-pairing._tcp and _remotepairing._tcp while one runs.
// JSON: [{"type","name","port","addresses":[{"ip","scope"}],"txt":{}}], scope
// being the interface index of a link-local address. The Mac app must not call
// it. Returns {"ok":true} or {"error":"..."}.
char *preen_idevice_set_nearby_services(const char *services);

// The Apple TVs with a pairing record, without looking for them:
// [{"udid","name","model","productVersion"}] or {"error":"..."}.
char *preen_idevice_paired_apple_tvs_json(void);

// Deletes a pairing record here; the device still lists this computer or
// phone. Returns {"ok":true}, also without a record, or {"error":"..."}.
char *preen_idevice_forget_remote_device(const char *udid);

// Pairs an iPhone or iPad for wireless use without a cable (iOS 27 and later).
// Makes this Mac show up on the device under Settings > Privacy & Security >
// Developer Mode > Devices as host_name (empty: "Preen") for up to five
// minutes. Once the user picks it there, the status becomes "showingCode"
// with the six-digit code to type on the device, then "paired" with the
// device's name and udid. One pairing session (this or Apple TV) runs at a
// time; the Apple TV status and cancel calls serve both.
char *preen_idevice_start_device_pairing(const char *host_name);

// Installs the signed .ipa at ipa_path onto the device with the given udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_install(const char *udid, const char *ipa_path);

// Enables Wi-Fi (network) visibility for the USB-connected device with udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_enable_wifi(const char *udid);

// Uninstalls the app with bundle_id from the device with udid.
// Returns a malloc'd {"ok":true} or {"error":"..."}. Free with preen_string_free.
char *preen_idevice_uninstall(const char *udid, const char *bundle_id);

// Lists the user-installed apps on the device with udid (USB and Wi-Fi devices
// through usbmuxd, paired Apple TVs through the RemotePairing tunnel). Returns
// a JSON array of {bundleId,name,version,build,sideloaded,teamId|null} sorted
// by name, or {"error":"..."}. "sideloaded" is false for App Store and
// TestFlight installs. Free with preen_string_free.
char *preen_idevice_installed_apps_json(const char *udid);

// Lists the provisioning profiles on the paired Apple TV with udid, in the
// format of preen_local_profiles_json without "route", or returns
// {"error":"..."}. Free with preen_string_free.
char *preen_idevice_profiles_json(const char *udid);

// Installs the .mobileprovision at path on the paired Apple TV with udid; the
// profiles it has stay. Returns {"ok":true} or {"error":"..."}.
// Free with preen_string_free.
char *preen_idevice_install_profile(const char *udid, const char *path);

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

// Launches the app with bundle_id on the device with udid and lets it use JIT
// (just-in-time compilation): the app is started suspended (a running copy is
// replaced), the device's debug server attaches to it and detaches again.
// Works for development-signed apps (get-task-allow) on iOS, iPadOS and tvOS
// 17.4 and later with Developer Mode on; paired devices are reached over the
// network, others through usbmuxd. If the Developer Disk Image is not mounted
// yet, it is mounted from image_root, the folder Xcode keeps the images in
// (NULL or empty: /Library/Developer/DeveloperDiskImages); Apple's signing
// server personalizes it, so mounting needs the internet.
//
// Blocking. Returns {"ok":true,"pid":N,"needsAppSupport":bool,"requests":N,
// "outcome":"detached|unanswered|cancelled|exited"}. "needsAppSupport" is true
// on chips with a Trusted Execution Monitor (A15, M2 and later) from iOS 26:
// there the debugger stays attached and prepares each executable region the
// app asks for (brk #0xf00d, request number in x16: 0 detach, 1 prepare the
// region x0/x1) until the app detaches ("detached", with "requests" regions
// prepared), nothing was asked for ten minutes ("unanswered"),
// preen_idevice_cancel_jit was called ("cancelled") or the app quit
// ("exited"). An app that never asks cannot use JIT on those devices.
// Elsewhere the outcome is always "detached" and JIT is available at once.
//
// Errors are {"error":"...","kind":"imageMissing|developerModeOff|
// deviceLocked|notDebuggable|appMissing|unsupportedSystem|network|busy|
// cancelled|other"}. One call runs at a time ("busy").
char *preen_idevice_enable_jit(const char *udid, const char *bundle_id,
                               const char *image_root);

// Progress of the running preen_idevice_enable_jit call:
// {"stage":"idle|connecting|mounting|launching|attaching|waiting",
// "requests":N}. Cheap; safe to poll from any thread.
char *preen_idevice_jit_status_json(void);

// Ends the running preen_idevice_enable_jit call: the debugger detaches and
// the app keeps running. Safe to call repeatedly. Returns {"ok":true}.
char *preen_idevice_cancel_jit(void);

// --- App data (backup and restore) ------------------------------------------
// One export or restore runs at a time; a second call returns an error.

// Copies the data of the installed app with bundle_id into output_dir, an
// existing empty folder. Apps signed for development (get-task-allow) give
// their whole container (without tmp, caches and system folders), apps with
// file sharing only Documents; other apps are refused. Blocking. Returns
// {"ok":true,"scope":"container|documents","files":N,"bytes":N,"skipped":N}
// or {"error":"..."}. "skipped" counts symbolic links and special files; any
// other item that cannot be read fails the whole export.
//
// Writes files/<n> (n = 1, 2, 3...) and, last, index.json:
// {"formatVersion":1,"bundleIdentifier":"...","scope":"...","entries":[
// {"path":"Documents/a.txt","kind":"file","blob":n,"size":N,"modified":N|null},
// {"path":"Documents","kind":"directory","modified":N|null}]}, times in Unix
// seconds. A folder without index.json is an interrupted export; what it
// holds is left for the caller to delete.
char *preen_idevice_app_data_export(const char *udid, const char *bundle_id,
                                    const char *output_dir);

// Writes a folder made by preen_idevice_app_data_export into the data of the
// installed app with bundle_id. The backup is checked completely before the
// device is touched. Files with the same path are replaced, others stay; a
// failed or cancelled restore leaves what it had already written. A
// "container" backup needs an app signed for development. Blocking; the app
// should not be running. Returns {"ok":true,"files":N,"bytes":N} or
// {"error":"..."}.
char *preen_idevice_app_data_restore(const char *udid, const char *bundle_id,
                                     const char *input_dir);

// Progress of the running export or restore: {"phase":"idle|exporting|
// restoring","files":N,"bytes":N,"totalBytes":N}. "totalBytes" is 0 until the
// files are listed. Cheap; safe to poll from any thread.
char *preen_idevice_app_data_status_json(void);

// Makes the running export or restore end soon with the error "cancelled".
// Does nothing when none is running. Returns {"ok":true}.
char *preen_idevice_app_data_cancel(void);

// --- This phone (from inside an iPhone app) ---------------------------------
// The app reaches the services of the phone it runs on with a classic
// Lockdown pairing record made once on a computer. Every call blocks, so call
// from a background thread, and returns {"ok":true,...} or {"error":"..."}.
// Free the results with preen_string_free.
//
// "route" in the results names the way that worked: {"transport":"direct|
// scoped|vpn","source":"en0 192.168.1.20","service":"lockdown|tunnel"}.
// "direct" is plain TCP to the phone's own network address, "scoped" the same
// kept on the loopback interface, "vpn" goes through a loopback VPN app
// (10.7.0.1). "tunnel" means the service was opened inside a CoreDeviceProxy
// tunnel. The route is remembered and looked for again when it stops working.

// Loads the pairing record (a property list file). Call before the others.
char *preen_local_configure(const char *pairing_record_path);

// Returns {"ok":true,"interfaces":[{"name":"en0","address":"192.168.1.20",
// "netmask":"255.255.255.0","up":bool,"loopback":bool,"pointToPoint":bool}]}.
// IPv4 only. Needs no pairing record.
char *preen_local_interfaces_json(void);

// Asks this phone who it is, in a session opened with the loaded pairing
// record. Returns {"ok":true,"udid":"...","name":"..."|null,
// "deviceClass":"iPhone"|null} or {"error":"...","kind":"otherPhone|
// unreachable"}: "otherPhone" when the phone answers but does not know the
// record.
char *preen_local_identity_json(void);

// Tries every transport and every service, one after the other, and never
// stops at a failure. Each stage is given up after 6 seconds, so this can take
// a few minutes when much is blocked. Returns {"ok":true,"attempts":[{
// "transport":"...","source":"...","stages":[{"name":"...","ok":bool,
// "detail":"...","ms":N}]}]}. Stages: "tcp connect", "QueryType",
// "TLS session", "installation_proxy", "afc", "misagent", "CoreDeviceProxy",
// "tunnel RSD", "tunnel installation_proxy", "tunnel afc", "tunnel misagent".
// A service is ok only if it answered a harmless request. A stage whose
// "detail" starts with "not tried" needed an earlier one that failed.
char *preen_local_check_json(void);

/// Tries this phone's RemotePairing service with the RemotePairing record at
/// `path`. Answers in the format of `preen_local_check_json`.
char *preen_local_remote_check_json(const char *path);

// Returns {"ok":true,"route":{...},"apps":[...]}: the user-installed apps with
// the fields of preen_idevice_installed_apps_json (bundleId, name, version...).
char *preen_local_apps_json(void);

// Returns {"ok":true,"route":{...},"profiles":[{"uuid":"...","name":"...",
// "applicationIdentifier":"TEAMID.bundle.id","teamId":"...",
// "createdAt":"2026-01-31T12:00:00Z","expiresAt":"...",
// "certificateSerials":["…"]}]}, soonest expiry
// first. A field the profile does not have is null. "unreadable" counts
// installed profiles that could not be parsed.
char *preen_local_profiles_json(void);

// Installs the .mobileprovision at path. Returns {"ok":true,"route":{...}}.
char *preen_local_install_profile(const char *path);

// Uploads and installs the signed .ipa at path. Returns {"ok":true,
// "route":{...},"uploadRoute":{...}}; the two differ only when the upload and
// the installation service are reachable in different ways. Installing over
// the calling app itself makes the system quit it, so no result arrives then.
char *preen_local_install_ipa(const char *path);

// The same for the calling app itself. iOS replaces it only once it has quit,
// so this returns as soon as iOS waits for that; quit then. Whether it worked
// shows at the next start.
char *preen_local_replace_self(const char *path);

// Removes the app bundle_id and its data. Returns {"ok":true,"route":{...}}.
char *preen_local_uninstall(const char *bundle_id);

// --- Apple ID (free account signing) ---------------------------------------
// Errors from these calls are {"error":"...","kind":"wrongPassword|wrongCode|
// anisette|locked|appIDLimit|appIDMissing|certificateLimit|
// distributionCertificateLimit|network|other",
// "code":N|null}. The calls for Preen on the iPhone add "sessionExpired" and
// "sessionMissing".

// Sets the owner-only storage directory (anisette state, certificate key) and
// the anisette servers as a JSON array of URLs, tried in order. Call at launch.
char *preen_appleid_configure(const char *directory, const char *servers_json);

// Starts signing in on a worker thread and returns at once; poll the status.
// The password is used for this sign-in only and never stored.
char *preen_appleid_login_start(const char *email, const char *password);

// Returns {"state":"idle"} | {"state":"loggingIn"} |
// {"state":"needsCode","smsNumbers":[{id,number}],"lastError":...,
//  "chooseMethod":bool} | {"state":"loggedIn","email":...,"teams":[{id,name,
// isFree}]} | {"state":"failed","kind":...,"code":...,"message":...}. Cheap.
char *preen_appleid_login_status_json(void);

// Submits the six-digit code while the state is "needsCode".
char *preen_appleid_submit_code(const char *code);

// Asks Apple to text the code to a trusted number while in "needsCode".
char *preen_appleid_request_sms(unsigned int number_id);

// Cancels a sign-in in progress or clears a failure. Safe to call repeatedly.
char *preen_appleid_cancel_login(void);

// Signs out and deletes a stored session (stored anisette state and
// certificate key are kept).
char *preen_appleid_logout(void);

// Blocking, network only. Registers the device, ensures the certificate, App
// ID (<bundle_id>.<TEAMID>) and app group, and writes certificate.p12 and the
// .mobileprovision into the existing output_dir. device_kind is "iphone",
// "ipad" or "appletv". Returns {p12Path,p12Password,profilePath,
// bundleIdentifier,appGroupIdentifier,expiresAt (Unix seconds),teamID,
// certificateSerial}. With existing_app_id (may be NULL) the profile is for that
// App ID of the team, bundle_id stays as given and no app group is set up.
// capabilities (may be NULL) is a JSON list of {suffix,entitlements}: what the
// app ("") and its extensions (".tunnel") need a paid team's App IDs to allow.
// The extensions in it get an App ID and profile of their own, returned as
// extensions:[{bundleIdentifier,profilePath,applicationIdentifier,
// certificateSerials,expiresAt}]. missingEntitlements lists what Apple did not
// allow. expiresAt is the earliest of all profiles.
// With "aps-environment" among the app's entitlements it is signed for push
// notifications: bundle_id stays as given, the App ID is still
// <bundle_id>.<TEAMID>, and the certificate and profile are for distribution
// (Ad Hoc). Missing certificates are requested, none is revoked.
char *preen_appleid_provision(const char *team_id, const char *device_udid,
                              const char *device_name, const char *device_kind,
                              const char *bundle_id, const char *existing_app_id,
                              const char *app_name, const char *capabilities,
                              const char *output_dir);

// Blocking. Returns {appIDsAvailable,appIDsUsed,devices,certificates:[{serial,
// name,machineName,expires}],appIDs:[{identifier,name,expires}]}. "expires" is
// in Unix seconds or null; the App IDs that expire soonest come first.
char *preen_appleid_usage_json(const char *team_id);

// Blocking. Revokes the development certificate with the given serial number.
char *preen_appleid_revoke_certificate(const char *team_id, const char *serial);

// --- Preen on the iPhone ----------------------------------------------------

/// Writes the signed-in account's session, without the password, into the
/// Apple ID storage folder `directory` (created if needed) together with the
/// anisette state and certificate key it belongs to. Owner-only files.
/// Returns {"ok":true} or {"error","kind","code"}.
char *preen_appleid_export_session(const char *directory);

/// Signs in with the session stored in the configured Apple ID storage
/// instead of a password. Blocking. Returns
/// {"ok":true,"email":"…","teams":[{"id","name","isFree"}]} or
/// {"error","kind","code"}; kind "sessionExpired" means Apple wants a new
/// sign-in and "sessionMissing" that nothing is stored. After success
/// `preen_appleid_login_status_json` reports "loggedIn".
char *preen_appleid_restore_session(void);

/// Fetches a fresh provisioning profile for an app that is already installed,
/// so that installing the profile alone renews it. Never touches certificates.
/// With `existing_app_id` that App ID is only looked up; otherwise
/// `bundle_id`'s own App ID and app group are created again if they expired.
/// Writes the profile into `output_dir`, which must exist. Returns
/// {"profilePath","bundleIdentifier","expiresAt","teamID","profileUUID",
/// "applicationIdentifier","certificateSerials":["…"]} or
/// {"error","kind","code"}. Serials are uppercase hex without leading zeros.
/// `capabilities`, "extensions" and "missingEntitlements" are as for
/// preen_appleid_provision; the extensions' profiles have to be installed too.
/// `device_kind` is as for preen_appleid_provision: "appletv" gets a tvOS
/// profile.
char *preen_appleid_renew_profile(const char *team_id, const char *device_udid,
                                  const char *device_name,
                                  const char *device_kind,
                                  const char *bundle_id,
                                  const char *existing_app_id,
                                  const char *app_name, const char *capabilities,
                                  const char *output_dir);

/// Like preen_appleid_provision, for an app signed on the iPhone with the
/// certificate it shares with the Mac. That certificate is only looked up:
/// none is ever revoked and no key is created, and only an app with push
/// notifications may get a new one, a distribution certificate. When the stored key
/// belongs to none of the team's certificates, the call fails with kind
/// "certificateMissing" before anything was changed. The result has
/// "applicationIdentifier" and "certificateSerials" of the profile in addition;
/// serials are uppercase hex without leading zeros. `device_kind` is as for
/// preen_appleid_provision: "appletv" registers the device as an Apple TV and
/// makes a tvOS profile.
char *preen_appleid_provision_shared(const char *team_id,
                                     const char *device_udid,
                                     const char *device_name,
                                     const char *device_kind,
                                     const char *bundle_id,
                                     const char *existing_app_id,
                                     const char *app_name,
                                     const char *capabilities,
                                     const char *output_dir);

/// Makes a signing certificate for the team, for an iPhone that shares none
/// with a Mac. A certificate that one of the stored keys belongs to is kept
/// instead. Never revokes anything: fails with kind "certificateLimit" when
/// Apple allows no more. Returns {"certificateSerial":"…","created":bool}.
char *preen_appleid_create_certificate(const char *team_id);

/// Copies the folder `directory` to `container_path` inside the container of
/// the development-signed app `bundle_id`, replacing what is there, and adds
/// this computer's Lockdown pairing record as "pairing.plist". The file named
/// `last_file` is written after all others. Also lets the phone answer over
/// Wi-Fi. Returns {"ok":true} or {"error"}; the error starts with
/// "no pairing record" when the phone was never connected by cable.
char *preen_phone_push(const char *udid, const char *bundle_id,
                       const char *directory, const char *container_path,
                       const char *last_file);

/// Tells whether this computer has the pairing record preen_phone_push needs.
/// Asks this computer only, not the phone. Returns {"ok":true} or {"error"},
/// which starts with "no pairing record" when a cable is needed once.
char *preen_phone_check_pairing(const char *udid);

/// Reads the file `container_path` of the app's container into `output_path`.
/// Returns {"ok":true,"found":true|false} or {"error"}.
char *preen_phone_pull(const char *udid, const char *bundle_id,
                       const char *container_path, const char *output_path);


// Frees a string returned by any function above (every one returns a malloc'd
// string the caller owns). NULL is ignored; free each string exactly once.
void preen_string_free(char *ptr);

#ifdef __cplusplus
}
#endif

#endif // PREEN_IDEVICE_H
