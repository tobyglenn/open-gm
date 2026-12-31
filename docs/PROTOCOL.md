# Open GM Helper protocol 1.4

Use a matching controller and helper. The helper exposes authenticated Wi-Fi and Bluetooth connections. The [helper schema](../contracts/helper-api.schema.json) lists the requests.

## Wi-Fi

The Android app defaults to encrypted Wi-Fi, and always uses it for `/notes` and `/exercise-context`. Other clients default to Original, using direct HTTP on the configured private network port (normally 8765). Send `X-GM-Token` with every private request, including streams. Never follow redirects. This exposes the pairing code and contents on the LAN. Only use a trusted network. The helper's **Require encrypted Wi-Fi** option closes original clients and blocks further HTTP control. Bluetooth and Manager transport are independent.

The Manager's `/api/v1/helper/config` stores a boolean `encrypted`, default false. Omitting it on update preserves the existing selection. Nearby pairing returns `helper_encrypted`. Each client can change its own preference.

### Encrypted Wi-Fi

1. Request `GET /opengm-tls` at the local helper address and the configured discovery port (default `8765`) without cookies, credentials or redirects. This is the only HTTP request in encrypted mode.
2. Require version `1`, a TLS port exactly one higher (default `8766`), and lowercase 64-character hexadecimal `pin` and `proof` values. The pin is SHA-256 of the DER-encoded leaf certificate. Compare the proof in constant time with the lowercase hex HMAC-SHA256 of `opengm-helper-v1:<pin>:<port>`, using the pairing code as the key. Text is UTF-8 and the port is decimal.
3. Connect over HTTPS on the verified port and validate the exact certificate before sending any private data. Send `X-GM-Token` on every private request, including streams. Only the HTTPS health check is exempt. Reject redirects and URL tokens. Never fall back to unencrypted requests.
4. Reuse authenticated connections while voice is active. The server allows 75 seconds of idle time. Streaming and emergency release must be able to proceed independently of other commands. If a command times out, check the machine before issuing a new command.

## Desktop enrollment

The desktop browser listens on loopback. The separate phone listener accepts bearer-authenticated API requests over HTTPS. The Mac advertises `_opengm._tcp.` with `pairing=2`, `manager_port` and `manager_pin`. The phone verifies the advertised certificate and sends a device label and the SHA-256 hex digest of a fresh random proof. For a pending request the phone shows the first eight uppercase SHA-256 hex characters of `opengm-manager-v1:<manager_pin>:<id>:<proof_hash>`. The person pairing enters those characters on the computer. A wrong code or an account change blocks enrollment. Only the original requester can claim an approved request with its proof. A local USB installation may approve directly on the computer.

For manual setup, use a phone code from **GM Hub → Access & exports**. The local token format is `opengm1.<pin>.<token>`. Pin the desktop leaf certificate and send only the final token as the bearer. A separately hosted Manager uses HTTPS with system trust and an ordinary API token.

## Mobile workout drafts

Manager requires a secure write-enabled phone token or a local desktop session. All paths below start with `/api/v1/workout-builder`. A remote client cannot select a provider.

- `GET /providers` and `PUT /providers` are local desktop operations. Choose ChatGPT, Claude, Google Antigravity or the empty string to disconnect. Google also requires `subscription_confirmed: true`.
- `GET /status` returns `enabled`, `provider`, `reason` and `unit`.
- `POST /draft` takes `prompt` (up to 2,000 characters), `consent: true` and the selected `provider`. It returns a preview with a single-use `draft_id`, name, unit, summary, warnings and exercises with Custom sets.
- `POST /save` takes only `draft_id`. The latest preview for this device is valid for 15 minutes in this Manager process. A profile, session, unit or selection change invalidates it. Only a new workout can be created. Check Speediance before doing anything after an uncertain save.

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
| `GET /debugging` | Whether the helper may open Wireless debugging, and whether it is on |
| `POST /debugging` | `{enabled}`: open Wireless debugging for the paired computer, or close it again. Closes by itself after 3 minutes |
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

Use a unique `command_id`. The helper remembers recent IDs to prevent duplicate presses. Never repeat a request of uncertain outcome on another transport.

## Bluetooth

Service `8f0e6a20-6d1c-4c1b-9b1e-0f6a4f50474d`, with characteristics for the nonce (`…6a11`), request (`…6a12`) and response (`…6a13`).
GATT reads, writes and notification setup require link encryption. Messages are JSON split into packets of `[flags, payload]`. Flag 1 marks the first packet and 2 the last.

The pairing code is never sent. Each connection gets a random nonce, and every request carries a growing `id` and
`HMAC-SHA256(code, nonce|id|method|path|body)`, so a recorded request cannot be replayed. Mirror and audio need Wi-Fi.

## Safety

Keep both ports on your trusted home network. Never forward them to the internet. Keep the machine’s physical stop control in reach. A network connection or success response does not establish that resistance is safe.
