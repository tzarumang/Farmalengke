# Build Plan

Working plan for delivery. The authoritative scope is [`PRD.md`](../PRD.md); this tracks
what is being built right now and what comes next.

## Now (this slice) — M5: logistics

**Done = somebody with a vehicle can register, be checked, take a job they can
actually do, carry it, and prove they delivered it — and the buyer can watch.**

- [x] Provider registration (FR-17): vehicle type, plate, capacity, refrigeration,
      service area; licence and registration images with expiry dates, reviewed by
      compliance. **Eligibility is computed, never stored**, so a document that
      lapsed this morning stops new jobs this morning with nobody acting. Changing
      the vehicle sends a verified provider back to the queue
- [x] Jobs (FR-18): pickup, destination, commodity, weight, required vehicle,
      window and payment shown before acceptance. First-come or assigned, by a
      setting. One rule decides both what a provider can see and what they can
      take, so an accepted job leaves everyone else's view. Declining is recorded
      only to stop showing that job; nothing reads it against the provider
- [x] Tracking (FR-19): assigned, collected, in transit, delivered, failed — each
      an append-only event with the device's time, the server's time and who made
      it. A failed delivery needs a reason. Location only with the provider's
      standing consent, only while carrying, only when they press the button
- [x] Proof of delivery (FR-20): recipient name, signature or photograph, and the
      time of handover. A signature captured without signal is kept on the device
      and sent later; a resend is recognised. The buyer confirms it — the provider
      cannot confirm their own
- [x] 88 further database assertions; 352 in total

M1, M2, M3 and M5 are complete. Everything still unbuilt is listed under
"Blocked" and "Later" below, with what it is waiting for.

## Next (ordered backlog)

Nothing is buildable without an outside decision. In the order they unblock work:

- [ ] **PRD Q6 — legal opinion on fund custody.** Unblocks M4 (the Vault), and
      with it payment to providers against confirmed proof (FR-26), settlement
      variance (FR-32) and splitting a cooperative's proceeds
- [ ] **PRD Q8 — SMS gateway.** Unblocks every "nobody is told" item below
- [ ] **PRD Q11 — grading standards.** Intake cannot start at a real site without it

### Open from the security review

A review of everything built through M5 found and closed the holes listed in
`supabase/migrations/20261223000100_security_hardening.sql` (each has a test in
`supabase/tests/09_security_hardening_test.sql`). What it found and did **not**
close, because each needs a decision or a running stack:

- [ ] **No captcha on requesting a sign-in code.** Each request costs an SMS.
      Rate limits are set for the local stack in `supabase/config.toml`; a deployed
      auth server needs the same limits in its own `GOTRUE_RATE_LIMIT_*` settings,
      and a captcha provider chosen and wired into the login form
- [ ] **Sign-in requests all come from the app server's address**, so the auth
      server's per-address limits treat every user as one. Forward the client
      address, or throttle in front of the app
- [ ] **A revoked role lasts until the token refreshes** (up to an hour) for
      screens gated in the app. The database functions are gated by the same token
- [ ] **Dispatching stock needs no second person.** One operator can dispatch any
      quantity with a typed reason, which sidesteps write-off approval. Tying a
      dispatch to an order or delivery job (see "Open from M5") closes it
- [ ] **An admin can assign themselves to a site.** Admins are trusted today;
      separation of duties for admins is not designed
- [ ] **Account status is never set to active.** Suspended and closed accounts are
      now stopped from trading; nothing requires `active`, because nothing sets it
- [ ] **The auth server's access to the token hook is untested.** The grants it
      needs are in the migration but only take effect on a real Supabase stack,
      which this project has not yet been run against
- [ ] **The Content-Security-Policy was tested on the sign-in page only**, in a
      real browser. The signed-in screens need the same check against a live stack

### Open from M5

- [ ] **Nothing is paid.** A job records what it pays and the proof it will be
      released against. The release is FR-26 and waits on the Vault
- [ ] **Which papers the law requires is a placeholder.** Every vehicle needs a
      licence and a registration and none needs insurance, until counsel says
      which is required where (FR-17: "where required")
- [ ] **Only proof of delivery works offline.** Collecting and in-transit updates
      need a connection, though they are safe to replay. A photograph as proof
      also needs one; a signature does not
- [ ] **Location is a button, not tracking.** One position each time the provider
      presses it. Continuous tracking is a background-permission and battery
      decision for the pilot, and retention of positions is not yet scheduled
- [ ] **A job is not tied to the stock it carries.** Dispatch (M3) and a delivery
      job are recorded separately; nothing checks they agree
- [ ] **Nobody is told** a job is available, accepted, or delivered — Q8 again
- [ ] **A signature is drawn with a pointer.** Somebody who cannot use one is
      covered by the photograph option, which needs a connection

### Open from M3

- [ ] **No grading standard is seeded.** PRD Q11 is unanswered, and a made-up
      grade scale would decide what farmers are paid. Intake cannot start at a
      site until the trading desk enters the real standard for a commodity
- [ ] **The two M3 thresholds are placeholders**: 72 hours before a lot is
      flagged, and PHP 5,000 before a write-off needs approval. Both are
      `platform_settings` rows for operations to set
- [ ] **The receipt is in-app only.** FR-14 allows SMS or in-app; SMS waits on the
      gateway decision, as FR-8 does
- [ ] **Offline capture needs the page already open.** There is no service
      worker, so the intake screen cannot be *opened* without signal, and an
      offline record cannot be matched to a listing — it is saved as a walk-in
      and reconciled on sync
- [ ] **Intake cannot be matched to a forward contract.** FR-13 names contracts;
      they arrive with FR-10 at M7
- [ ] **Granting the operator role has no screen.** Sites and staff do; roles are
      still granted in the database, as every role has been since M1
- [ ] **Dispatch is not tied to a delivery job.** It records a movement with a
      reason; M5 links it to the job that carries it
- [ ] **A disputed intake has no resolution path beyond void-and-reweigh.** FR-21
      dispute handling is Vault-era work

### Carried forward

- [ ] **The KYC ceilings are placeholders.** Every threshold is a `platform_settings`
      row pending the Q6 legal opinion, so answering Q6 is a configuration change
      rather than a migration — but until it is answered the numbers are ours, not
      counsel's
- [ ] **Nobody is told their application was decided.** They see it on the
      verification page; a message needs the Q8 provider decision, same as FR-8
- [ ] **Document destruction is not scheduled.** §9 sets 5 years after the
      relationship ends. Nothing deletes them yet, and holding biometric data past
      its retention is itself a breach of the rule
- [ ] **Schedule the lapse sweep** (from slice 2)
- [ ] **Notify farmers of a reservation** (from slice 2)
- [ ] **Partial reservation**, if the pilot shows whole-listing is too coarse
- [ ] **A cooperative's proceeds are not split.** The order pays for the listing;
      dividing that between contributors by their kilograms is settlement work,
      and settlement waits on the Vault (Q6)
- [ ] **Nobody is told they were invited to a cooperative.** They see it on the
      cooperative page — the same Q8 provider gap as FR-8 and KYC decisions

## Blocked

- **M4 — Vault.** Blocked on PRD `Q6` (legal opinion on fund custody) per milestone M0.
  M1 leaves a seam for it — see "Decisions" below — but implements no custody.
- **M7 — Pilot.** Blocked on M0 licences.

## Later / parking lot

- M8 analytics: needs ~6 months of transaction history before forecasting can clear the
  G5 accuracy bar. Descriptive reporting comes first.
- Native mobile apps (out of scope per PRD §6)
- SMS/USSD fallback path (FR-31) — a *Should*, promoted to *Must* if PRD assumption 1
  proves wrong

## Decisions & assumptions

| | Decision | Why |
|---|---|---|
| Stack | Next.js App Router + TypeScript + self-hosted Supabase; Stellar/Soroban for the Vault | Fixed by the client |
| Auth | Phone OTP, provider-agnostic | FR-1 requires no email address; farmers are the primary user |
| Roles | Injected into the JWT by a custom access token hook, read from `app_metadata` | `user_metadata` is user-editable and unsafe to authorize from |
| Audit | Append-only by `REVOKE` + trigger + no RLS write policy | FR-28 requires records no role can edit, including administrators |
| Vault seam | M1 defines *who* may act and records *what* they did; it holds no funds | Building custody before the legal opinion (Q6) risks an unusable system |
| Regions | Both Cordillera and Central Luzon | Client answer to Q10. Widens PRD §6, which scopes the MVP to one region — see the note below |
| Commodities | Nine, seeded as reference rows rather than an enum | Changing the set is a data change, not a migration |
| KYC documents | Stored by us, in a private bucket, with a provider seam | Client decision. `kyc_documents.storage_path` is nullable so a verification provider can hold the images later without a schema change |
| Ceilings | Per transaction **and** rolling 30 days | A per-transaction limit alone is defeated by splitting one payment into several |
| Order price | The farmer's asking price, not the platform's published price | Client decision D5. FR-5 amended to carry a price |
| Reservation | Whole-listing | FR-8 aggregates listings rather than splitting them; partial reservation needs quantity bookkeeping this slice does not have |
| Order write path | `place_order()` and `respond_to_order_line()` are SECURITY DEFINER; the tables carry no write policy | The reservation invariants span several statements, so the function is the only way in and owns the authorisation it bypasses |
| Unit conversions | Only the kilogram identity is seeded | A sack weight nobody has measured is an invented number in front of a farmer. Operations records the real ones (Q11) |
| Group ceilings | Prorated per member, checked against each member's own tier | Checking only the officer would make a cooperative a route round verification; FR-4's "identities stay separate" points the same way |
| Officer exit | An officer cannot leave while they are the only one | Leaving would orphan the group and its listings |
| Branding | Neutral accessible tokens | No brand exists yet (PRD Q9); tokens swap without touching components |

## Open scope note

PRD §6 scopes the MVP to a **single bagsakan site, single region, five
commodities**. The answer to Q10 selected **both** regions, which is nine
commodities across two. That is a deliberate client decision, recorded here rather
than silently absorbed: it widens the MVP boundary and, downstream, implies two
pilot sites at M7 instead of one. Worth confirming that consequence is intended
before M7 planning.

## Verification note

Docker is unavailable in the current build environment, so the full Supabase stack cannot
be run here. Migrations and RLS policies are instead verified against a real PostgreSQL 16
server using a shim that reproduces Supabase's `auth` schema (`supabase/tests/`). The
policies are genuinely executed and asserted, not merely written.
