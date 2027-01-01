# Install manifest

iOS installs an app over the air from an `itms-services` link. The link points to
a property list that must be served over HTTPS. This small Cloudflare Worker
builds that property list. It runs at `install.getpreen.app` and has no
dependencies.

```
GET /manifest?bundle=<id>&version=<v>&name=<title>&url=<app address>
```

Percent-encode every value. A `+` that is not encoded means a space.

| Value     | Rule                                                        |
|-----------|-------------------------------------------------------------|
| `bundle`  | 1 to 155 of `A-Z a-z 0-9 . -`                               |
| `version` | 1 to 64 of `A-Z a-z 0-9 . + _ -`                            |
| `name`    | 1 to 100 characters, no control characters                  |
| `url`     | `http://127.0.0.1:PORT/TOKEN/app.ipa`, TOKEN is 32 of `0-9a-f` |

## Privacy

The Worker receives the app's name, bundle id, version and a loopback address.
The app file itself is never sent to it: iOS downloads it from the device's own
`127.0.0.1`. The service only accepts loopback addresses, so it cannot point iOS
at another host.

The Worker stores nothing and logs nothing. Cloudflare hosts it, so Cloudflare
handles each request.

## Test

```
node --test
```

On macOS the tests also check the output with `plutil -lint`.

## Deploy

```
npx wrangler deploy
```

Run it in this folder. It needs access to the Cloudflare account that holds
`getpreen.app`.
