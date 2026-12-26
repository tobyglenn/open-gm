# Helper protocol (1.1)

Open GM Helper runs on the Gym Monster and answers the same requests over Wi-Fi (HTTP, port `8765`) and Bluetooth.
The full field list is in [helper-api.schema.json](../contracts/helper-api.schema.json).

## Signing in

Everything except `GET /health` needs the header `X-GM-Token: <pairing code>`. The three streams (`/ws`, `/mirror.mjpeg`,
`/audio.pcm`) also accept `?token=`, because browsers and players cannot set headers. No other request does.

## Requests

| Request | What it does |
| --- | --- |
| `GET /health` | Version, and which parts are running (screen control, touch, overlays, mirror, audio, Bluetooth) |
| `GET /state` | What the Speediance screen shows now. A value that cannot be read is `null` |
| `POST /command` | Run one command, or `{"type":"tap","nx":0.5,"ny":0.5}` for a tap at a point from 0 to 1 |
| `PUT /notes` | `{notes, names, replace}`: exercise notes, up to 500 characters each |
| `PUT /exercise-context` | Setup, last sets and trends for the exercise and progress cards |
| `GET`, `PUT /overlays` | Which cards are shown, and in which corner |
| `GET`, `PUT /auto-extra-weight` | Automatic extra weight for Chain and Eccentric |
| `GET`, `PUT`, `DELETE /selectors` | Where the helper looks for each control |
| `POST /selectors/teach` | `{action or reader, nx, ny}`: learn a control from one point on the screen |
| `POST /scan` | `{only_current, only_missing}`: learn Speediance's screens. Needs its home page, the weight off, and English the first time |
| `GET /scan`, `DELETE /scan` | How the scan is going, or stop it |
| `GET /scan/map` | What it learned: the words for each control, per language |
| `GET /debug/ui-tree` | Everything the helper can see on the screen |
| `GET /ws` | The state again each time it changes |
| `GET /mirror.mjpeg` | The screen as JPEG frames |
| `GET /audio.pcm` | The machine's sound: 16-bit PCM, with rate and channels in the reply headers |

## Commands

```json
{"type": "command", "command_id": "a1b2", "action": "add_weight", "params": {"delta": 5, "unit": "lbs"}}
```

The reply is `{ok, action, reason, confirmed, detail, state}`. `ok: false` means the control was not found or could not be
pressed. `confirmed: true` means the screen showed the change afterwards.

`command_id` makes a retry safe. If the reply is lost and the phone sends the command again over the other link, the helper returns
the first result and does not press twice.

## Bluetooth

Service `8f0e6a10-6d1c-4c1b-9b1e-0f6a4f50474d`, with characteristics for the nonce (`…6a11`), request (`…6a12`) and response (`…6a13`).
Messages are JSON split into packets of `[flags, payload]`; flag 1 marks the first packet and 2 the last.

The pairing code is never sent. Each connection gets a random nonce, and every request carries a growing `id` and
`HMAC-SHA256(code, nonce|id|method|path|body)`, so a recorded request cannot be replayed. Mirror and audio need Wi-Fi.

## Safety

The helper is for your own home network. Do not forward port `8765` to the internet: plain HTTP carries the pairing code readably.
