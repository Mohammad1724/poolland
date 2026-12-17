# Record-sales deep link (`poolland://record-sales`)

Another app (the panel manager) can hand poolland a batch of sales
that already happened on the panel. Opening the link shows a
confirmation queue; **nothing is recorded automatically**. Each
event opens the ordinary sale form prefilled, where the user checks
the customer, plan, amount, and payment type (cash / credit /
partial) and saves exactly like a manual sale.

## URI

```
poolland://record-sales?v=1&events=<base64url UTF-8 JSON array>
```

- `v` is required and must be `1`.
- `events` is required, exactly once: base64url (URL-safe alphabet,
  padding optional) of a UTF-8 JSON array.
- At most **50 events** per link; send larger batches in several
  links. The whole link is capped at 70,000 characters.
- The batch is atomic: one malformed event refuses the whole link
  with a message and queues nothing. Refused or cancelled events
  are **not** consumed, so fixing/re-opening the same link works.

## Event

```json
{
  "event_id": "9b1d…",
  "kind": "purchase",
  "username": "ali_vpn",
  "template_id": 7,
  "template_name": "Gold 50",
  "volume_gb": 50,
  "duration_days": 30,
  "expiry_epoch_ms": 1798761600000
}
```

All eight keys are required; the last four are nullable.

| Field | Type | Notes |
|---|---|---|
| `event_id` | string, 1–128 chars | Sender-side identity; the deduplication key. Must be stable per sale across re-sends. |
| `kind` | `"purchase"` \| `"renewal"` | Wording only; both record through the same sale form. |
| `username` | string, 1–128 chars | Panel username, matched exactly (after normalisation) against customer name and Telegram handle. |
| `template_id` | int ≥ 0 \| null | Display/audit only; plans are matched by volume + duration, not by this id. |
| `template_name` | string, ≤ 256 chars | Shown in the queue; becomes the service name when no plan matches. |
| `volume_gb` | number \| null | Total GB. `null` (or panel-style `0`) = unlimited/unknown. |
| `duration_days` | int 1–3650 \| null | `null` (or `0`) = unknown. |
| `expiry_epoch_ms` | int \| null | Panel expiry instant, epoch **milliseconds**. `null` (or `0`) = unknown. Seconds are refused as a unit error. |

## Behaviour in poolland

- **PIN lock**: the queue and any link messages wait until the app
  is unlocked (and setup is finished). Nothing about the link is
  shown on the lock screen.
- **Deduplication**: an event id is remembered (on-device, capped
  at the newest 1000) only **after** its sale is saved. Re-opening
  a link skips recorded events with a message. Dismissing an event,
  cancelling the form, or closing the queue records and consumes
  nothing. Undoing a just-saved sale un-consumes its event and
  returns it to the queue.
- **Customer**: exact normalised match on name or Telegram handle
  (case, leading `@`, Arabic/Persian letter and digit variants, and
  whitespace/ZWNJ are folded; nothing fuzzier). No match → creating
  the customer is an explicit tap. Several matches → the user picks
  in the form. Archived-only → restoring is an explicit tap.
- **Plan**: auto-matched only when exactly one active plan has the
  event's exact volume **and** duration (duration may be derived
  from the expiry). Otherwise the user selects a plan in the form.
  The amount always comes from the plan/form, never from the link.
- **Dates**: start is today; end is the expiry date when sent,
  otherwise today + duration − 1. Picking a plan in the form never
  moves a panel expiry.
- **Payment**: chosen in the form (cash / credit / partial), like a
  manual sale. The link carries no money fields by design.

## Sender checklist

- Use a stable, unique `event_id` per sale (e.g. panel operation id
  or a UUID stored with the sale). Re-sending the same batch is
  safe and expected after a cancel.
- Send `expiry_epoch_ms` in milliseconds, `volume_gb: null` for
  unlimited templates.
- Keep batches ≤ 50 events.
