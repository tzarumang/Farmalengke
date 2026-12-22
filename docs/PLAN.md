# Build Plan

Working plan for delivery. The authoritative scope is [`PRD.md`](../PRD.md); this tracks
what is being built right now and what comes next.

## Now (this slice) — M3: bagsakan operations

**Done = produce can be received, agreed by its farmer, held, moved and written
off at a trading post, with every kilogram accounted for by a recorded movement.**

- [x] Sites, and staff assigned to them: the operator role says what somebody may
      do, the assignment says where. Neither alone grants anything
- [x] Intake (FR-13): farmer, commodity, gross and net weight, grade, arrival
      time, operator taken from the session; matched to a listing, a confirmed
      order, or a walk-in. The farmer is found by exact mobile number through a
      logged lookup that returns a name and nothing else
- [x] Offline capture and sync (FR-13): a record saved without signal is kept on
      the device and replayed; a replay is recognised and changes nothing; a
      clash is **held for a person to resolve, never merged and never dropped**
- [x] Grading (FR-14): the standard applied is recorded and immutable; the farmer
      agrees or disagrees on their own device; a photograph of the lot is required
      before agreement; agreeing issues a receipt number in-app at once
- [x] Inventory (FR-15): a lot's quantity is the sum of its movements and the
      database refuses any other value, from any role; per-commodity age limits
      flag lots held too long; transfers leave one site and count at the other
      only on receipt
- [x] Write-offs (FR-16): quantity, reason, responsible stage and value; above a
      threshold — measured across one person's last 24 hours, so splitting a loss
      does not avoid review — a second person must approve. Loss is reported
      against G2's 5% target
- [x] 126 further database assertions; 264 in total

## Next (ordered backlog)

- [ ] **M5 — Logistics.** Provider onboarding, job assignment, tracking, proof of
      delivery (FR-17 to FR-20)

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
