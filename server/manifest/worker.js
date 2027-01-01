// SPDX-License-Identifier: GPL-3.0-or-later
// Returns the property list iOS reads for an itms-services install.
// It keeps no state and writes no logs.

// Without the "m" flag, ^ and $ match only at the very start and end.
const BUNDLE = /^[A-Za-z0-9.-]{1,155}$/;
const VERSION = /^[0-9A-Za-z.+_-]{1,64}$/;
// Control characters, and code points that XML does not allow.
const BAD_NAME = /[\p{Cc}\p{Cs}\uFFFE\uFFFF]/u;
// Only this device's loopback address, so iOS is never sent to another host.
const APP_URL = /^http:\/\/127\.0\.0\.1:([1-9][0-9]{0,4})\/[0-9a-f]{32}\/app\.ipa$/;

const CHECKS = {
  bundle: (value) => BUNDLE.test(value),
  version: (value) => VERSION.test(value),
  name: (value) => {
    const length = [...value].length;
    return length >= 1 && length <= 100 && !BAD_NAME.test(value);
  },
  url: (value) => {
    const match = APP_URL.exec(value);
    return match !== null && Number(match[1]) <= 65535;
  },
};

const ENTITIES = { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&apos;" };

function escapeXML(text) {
  return text.replace(/[&<>"']/g, (character) => ENTITIES[character]);
}

function plist({ bundle, version, name, url }) {
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>items</key>
  <array>
    <dict>
      <key>assets</key>
      <array>
        <dict>
          <key>kind</key>
          <string>software-package</string>
          <key>url</key>
          <string>${escapeXML(url)}</string>
        </dict>
      </array>
      <key>metadata</key>
      <dict>
        <key>bundle-identifier</key>
        <string>${escapeXML(bundle)}</string>
        <key>bundle-version</key>
        <string>${escapeXML(version)}</string>
        <key>kind</key>
        <string>software</string>
        <key>title</key>
        <string>${escapeXML(name)}</string>
      </dict>
    </dict>
  </array>
</dict>
</plist>
`;
}

function reply(request, status, body, type = "text/plain; charset=utf-8", extra = {}) {
  return new Response(request.method === "HEAD" ? null : body, {
    status,
    headers: { "Content-Type": type, "Cache-Control": "no-store", ...extra },
  });
}

export default {
  fetch(request) {
    const { pathname, searchParams } = new URL(request.url);
    if (pathname !== "/manifest") {
      return reply(request, 404, "Not found\n");
    }
    if (request.method !== "GET" && request.method !== "HEAD") {
      return reply(request, 405, "Method not allowed\n", undefined, { Allow: "GET, HEAD" });
    }

    const values = {};
    for (const [key, isValid] of Object.entries(CHECKS)) {
      // The reasons name our own parameters only and never repeat the input.
      const all = searchParams.getAll(key);
      if (all.length === 0) return reply(request, 400, `Missing parameter: ${key}\n`);
      if (all.length > 1) return reply(request, 400, `Repeated parameter: ${key}\n`);
      if (!isValid(all[0])) return reply(request, 400, `Invalid parameter: ${key}\n`);
      values[key] = all[0];
    }
    return reply(request, 200, plist(values), "text/xml; charset=utf-8");
  },
};
