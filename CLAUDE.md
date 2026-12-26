# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project overview

OpenStax Accounts is the centralized user-account/authentication service for OpenStax products: login, signup, OAuth (via Doorkeeper), profile/personal data, email notifications, and Salesforce sync for leads/students/schools. It's a Rails 6.1 monolith (Ruby 3.1.6, PostgreSQL, `repeatable read` isolation level required).

## Commands

### Setup
```sh
bundle install --without production
rake db:create db:setup      # or db:migrate if the DB already exists
cp .env.example .env
rails server                 # runs on http://localhost:2999
```
Docker alternative: `docker-compose up -d` (or `docker-compose run --rm app /bin/bash` for a shell).

### Tests
```sh
rspec                                   # full suite
rspec ./spec/features                   # one directory
rspec ./spec/some/specific_spec.rb:42   # one spec at a line
rake spec:fast                          # excludes specs tagged speed:slow
rake spec:slow                          # only specs tagged speed:slow
RAISE=true rspec                        # don't rescue exceptions in feature specs (easier debugging)
```
Feature specs use Selenium Manager (built into `selenium-webdriver` ≥ 4.11) to resolve chromedriver — no `webdrivers` gem, no manual driver install; Chrome must be present. Use `bundle exec rspec` (bare `rspec` can hit a date-gem activation clash). Note: no specs currently carry the `speed:slow` tag, so `spec:slow` is a no-op and `spec:fast` runs everything.

Rake tasks read `DRY_RUN` and `UNDO` through `EnvUtilities.flag`: `true`/`1`/`yes`/`y`/`on` are on, unset/empty/`false`/`0`/`no`/`n`/`off` are off (case-insensitive), and any other value (a typo like `ture`) aborts the task before it writes anything.

### Background jobs
Jobs run inline in development by default. To run them out-of-process, set `USE_REAL_BACKGROUND_JOBS=true` in `.env` and start the worker: `bin/rake jobs:work`.

### Debugging
Set `DEBUGGER=byebug` in `.env` to use byebug instead of the VS Code debugger.

### Linting
Rubocop config is in `.rubocop.yml` (excludes `config/**/*.rb`). Any new disabled cop must be accompanied by a comment explaining why.

## Architecture

### Legacy vs. Newflow
There are two parallel implementations of login/signup, both live in production and routed in `config/routes.rb`:
- `app/controllers/legacy/*` — original controllers (`SessionsController`, `SignupController`, `IdentitiesController`, etc.).
- `app/controllers/newflow/*` — the current, actively-developed login/signup/password-management flow (routes prefixed `/i/...`), with matching helpers in `app/helpers/newflow/*` and handlers in `app/handlers/`. New auth/signup work should target `newflow`, not `legacy`.

Both flows converge on the same core models: `User`, `Authentication`, `Identity`, `ContactInfo`, `ApplicationUser`.

### Lev handlers and routines
Business logic is not written directly in controllers — it uses [Lev](https://github.com/lml/lev) ("ride the rails but don't touch them"):
- **Handlers** (`app/handlers/`) process a user-submitted form/request. They implement `handle` (do the work, populate `outputs`/`errors`) and `authorized?`. Controllers invoke them via `handle_with(success:, failure:)`, and the lambdas see a `@handler_result`.
- **Routines** (`app/routines/`) encapsulate one use case (e.g. `PushSalesforceLead`) and are callable outside a request/controller context (e.g. from rake tasks or other routines). Handlers are a superset of routines.
- Both wrap their work in a DB transaction; use `fatal_error`/`transfer_errors_from` to add to the `errors` object.

### Account creation paths
A `User` is created via one of: direct signup (`newflow_signup_path`), signed params (`sp`/`authenticate_user!`, used for LMS-driven logins from Tutor), OAuth authorization (`/oauth/authorize`, Doorkeeper), the API (`POST /user/find-or-create`), or an admin rake import (`lib/tasks/accounts/import_users.rake`). Signup produces a `User`, an `Authentication` (login method), optionally an `Identity` (password), an optional `ApplicationUser` (association to the OAuth app that created the user), and a `ContactInfo` (email).

**Gate email availability with `EmailAddress.claimed?`, never `LookupUsers.by_verified_email`.** `ContactInfo`'s uniqueness validation is case-insensitive and ignores `verified`, so an abandoned unverified signup holds an address as firmly as a finished account. Any check that gates on verified-only lets the request through to `CreateEmailForUser`, where the validation rejects it with Rails' raw "has already been taken" — and since password reset couldn't see the account either, the address became permanently unusable (support case 00128408). `claimed?` mirrors the validation exactly; pass `excluding_user_id:` wherever the user may legitimately retype their own address (changing a signup email, confirming OAuth info, external credentials).

`EmailAddressValidations` also rejects control and invisible characters (zero-width space, soft hyphen, BOM) anywhere in the address. `squish!` in the signup handlers strips Unicode *whitespace* only, so such an address used to pass, the signup was created, and SES refused the PIN email with `InvalidParameterValue: Local address contains control or whitespace` -- 25 delayed_job retries per address and a user stuck on the verify screen. `ApplicationMailer` rescues that SES error (reports to Sentry as a warning, no re-raise) because SES only returns it for a malformed request, never a transient fault, so a retry can never succeed. `EmailAddress` runs these format rules and the MX check only when `value` is new or changing (`will_save_change_to_value?`). The rules have grown over time (bidi marks were added in #1792), and re-checking an unchanged address made rows accepted under older rules fail every later save, such as marking them verified.

The other half of that dead end is `SendResetPasswordEmail`. Its fallback gates on **"no verified address anywhere on the account"**, not `state == unverified` — accounts abandoned at the PIN screen turn up in whatever state their era's signup left them in, and state told us nothing about whether anyone had proven control of the address. Keying on verified addresses is also the stricter test: it can never route a visitor into an account whose owner already confirmed an address, which is the case `ConfirmByPin`'s short-circuit makes dangerous. Everything downstream (`ConfirmByPin` → `Activate*` → `sign_in!`) is state-agnostic already.

**The PIN screen.** `ConfirmByPin` spends an attempt (`SequentialFailure#increment!`, one atomic upsert in its own short transaction) **before** comparing the PIN, and refuses once more than 12 are spent, even for the right PIN; only a successful confirmation or the email's link (`ConfirmByCode`) resets it. It is `transaction: :no_transaction`, and so are the newflow `VerifyEmailByPin` handlers that call it: inside any Lev transaction a wrong PIN rolls the count back, which is how the signup forms used to allow unlimited guesses, and check-then-count let a burst of parallel guesses all pass. Confirming and activating are each idempotent, so losing the shared transaction is safe. **Production Postgres defaults to `repeatable read`; dev and test do not.** Under it, a statement that waited on another request's row lock raises `TransactionIsolationConflict` once that request commits (a double-clicked PIN submit or "Send it again"), and the `openstax_transaction_retry` gem only retries `ActiveRecord::Base.transaction`. So every write that runs outside a Lev transaction here (`increment!`, `reset!`, `claim_send`) wraps itself in `Model.transaction { }`: the retry takes a fresh snapshot, so a retried `claim_send` finds its `WHERE` no longer true and reports `resent_too_soon`, and a retried `increment!` counts the attempt. Inside a caller's transaction (legacy `SignupVerifyEmail`) the block nests and the outer retry applies. An autocommit statement is not retried and does not re-check its `WHERE` after the winner commits; that is read committed behavior. `spec/concurrency/pin_screen_repeatable_read_spec.rb` reproduces the race with real connections and needs `use_transactional_tests = false`. Counters are keyed by the **downcased** address, so recasing an address can't buy fresh guesses. `VerifyUserEmailByPin` reports a used-up PIN as `no_pin_confirmation_attempts_remaining` (copy points at the email's link) and strips non-digits. Every signup confirmation email goes through `Newflow::SendSignupConfirmationEmail` (delayed_job priority -20, ahead of everything on `default`). The PIN screen's resend (`Newflow::ResendSignupEmail`) **keeps the same PIN**, claims `confirmation_sent_at` with a conditional `UPDATE` in its own short transaction, and caps at one per minute and 5 per hour (counted from `signup_email_resent` and `signup_email_changed` security logs). The change-email form shares those limits: re-entering the same address is handed to the resend, and a real change rotates the PIN and spends from the same hourly cap, so the form can't be used to flood an inbox. Both return to the one PIN page per role with a flash message: the card shows flash above its form, except that `flash[:message_placement] = 'resend'` puts it beside the resend button. That button counts down from `ResendSignupEmail.seconds_until_allowed`, which is display only; `claim_send` enforces the limit; there is no separate "updated email" page. The `*_verified_email_failed` events carry an allowlisted `reason` (`pin_not_correct`, `attempts_exhausted`, `pin_blank`, `other`) -- never the PIN, address or message.

### Switching account type mid-signup
`POST /i/signup/switch_role` (`Newflow::SignupController#switch_role` → `Newflow::SwitchSignupRole`) flips an in-progress signup between student and educator. Direction is derived from the user's current role, never from a param. The account is resolved once, in `signup_in_progress_user`: `unverified_user` (session-held, pre-PIN) or the signed-in `current_user` — anonymous requests resolve to `nil`, since `current_user` is an `AnonymousUser`, not `nil`.

Switching *away* from educator resets every column the educator flow wrote (the `sheerid_*` fields, `is_educator_pending_cs_verification`, `requested_cs_verification_at`, `is_profile_complete`, and `school_id` when it is the `Find Me A Home` placeholder -- see pass 1 below) and sets `faculty_status` to `rejected_faculty` — a leftover flag would bounce the user straight back into `exit_signup_if_steps_complete` — and enqueues `Newflow::UpdateExistingSalesforceLead`. The SheerID webhook (`sheerid_webhook.rb`) pushes a lead at step 3, before step 4 exists, so any educator who reached SheerID already has a lead in Salesforce carrying their SheerID outcome. The lead is **updated, not deleted**: it's the only record of how often people pick the wrong role. `UpdateExistingSalesforceLead` never creates one, so a user who bailed before SheerID stays absent from Salesforce.

`Delayed::Worker.delay_jobs` is **only true in production** (`config/initializers/delayed_job.rb`), so everywhere else `perform_later` runs inline, inside the caller's request and transaction. Anything a handler fires that way must swallow its own failures: `UpdateExistingSalesforceLead` reports to Sentry and returns rather than raising, because an escaping error would 500 the switch and roll the role change back, leaving the user exactly as stuck as before. It also distinguishes "Salesforce says there is no lead" (clear `salesforce_lead_id`) from "Salesforce didn't answer" (change nothing) — reading an outage as absence would discard a known association.

`rejected_faculty` (not `no_faculty_info`) is deliberate: **student role + a Salesforce lead + `rejected_faculty`** is this codebase's existing marker for "came through the educator funnel, isn't faculty". `UpdateUserLeadInfo` already excludes that exact triple from the nightly resync, and `UpdateUserContactInfo` refuses to downgrade `rejected_faculty` to `incomplete_signup`/`no_faculty_info`, so the marker survives both syncs and stays queryable as `Role__c = 'Student' AND FV_Status__c = 'rejected_faculty'`. It does inflate the admin report's "Rejected Faculty" count. `CreateOrUpdateSalesforceLead` writes `faculty_status` exactly as stored (see the ladder below), so the switch's `rejected_faculty` reaches the lead untouched. `confirmed_faculty` users are refused; a stray click must not undo a passed verification.

Both signup escape hatches — "Verify another way" (the manual CS path) and "Switch to a student/educator account" — render from one component, `newflow/_signup_alternatives`, which takes a `heading` and an `actions` array (`label`, `description`, `path`, `method`, `ga_label`). On the SheerID step it sits **above** the iframe: that frame is floored at 110rem (117rem on phones) and grows to whatever height SheerID reports, so anything below it is effectively invisible.

### SheerID instructor verification (step 3)
The step-3 iframe loads a **program verification URL** built by
`Settings::SheerId` (`https://services.sheerid.com/verify/<programId>/`). The
program id is not a secret -- it ships in the iframe URL -- so the default is a
checked-in constant (`DEFAULT_PROGRAM_ID`, a TEST MODE program) with a
`SHEERID_PROGRAM_ID` env override, not a row in the admin settings store. The old
admin-editable `sheer_id_base_url` field is gone.

**The live site must set `SHEERID_PROGRAM_ID`.** `Settings::SheerId.program_id`
raises there rather than send real educators through the test program, and step 3
returns a 500 until it is set. "Live" means `Rails.env.production?` with
`secrets.environment_name` (`ENV_NAME`) of `production`, `prod` or blank; QA and
staging also run as `RAILS_ENV=production` but fall back to the default. A
production deploy with no `ENV_NAME` counts as live, so a missing name fails
closed.

**The frame sizes itself.** SheerID posts `updateHeight` messages and
`newflow/sheerid_iframe.js` applies them, clearing the CSS `min-height` floor as
it does. Two things this depends on, both easy to break:
- The URL must carry `installType=cdn_inline_iframe` and a
  `verificationIframeUid` matching the iframe's `data-sheerid-uid`. Without
  them no height is reported.
- Only a program verification URL speaks this protocol. A hosted
  `offers.sheerid.com` page renders the same form and never reports a height
  (`updateHeight` appears nowhere in its bundle), which is what left the frame
  pinned at a hardcoded size and ~20rem of dead space under it. Never restore a
  fixed `height`; the floor exists only for the pre-message moment and the
  no-JS case.

We deliberately do **not** load SheerID's `sheerid-install.js`: it is ES-module
only (older institutional browsers would get no iframe at all), it is a
third-party script in the origin that handles passwords, and it copies every
query param on the page into the third-party URL, which here would include `r`,
`sp` and `client_id`. Its entire contribution to auto-height is the three lines
we reimplemented.

**Prefill goes over postMessage, not the URL.** A program verification URL
ignores prefill query params, so name and email are passed as `data-sheerid-*`
attributes and sent via `setViewModel` on `ON_VERIFICATION_READY`. Do not put
them back in the URL: it leaked the user's email to a third party for nothing.

**Step 4 attaches the verification id; it never applies the outcome.** The
success hook submits a hidden GET form to step 4 with `verificationid`, so
`store_sheerid_verification_for_user` can tie the attempt to the signed-in user
even when the educator changed the email inside SheerID's form. The id comes from
the query string and nothing proves it belongs to that user, so applying the
stored outcome would let one account claim another educator's approval. An
educator the webhook couldn't match reaches the CX queue at step 4 instead.

**Don't assert on copy inside the frame.** Headings, button labels, the
"can't find your school" hints and whether Country comes preselected are all
Program Builder settings that differ per program, so `expect_sheerid_iframe`
checks only that the form rendered and that our prefill reached it.

### Faculty status is a ladder
`users.faculty_status` (mirrored to Salesforce as `FV_Status__c`) only ever moves **up** automatically: `incomplete_signup` → a SheerID state (`pending_sheerid`, `rejected_by_sheerid`, `sheerid_expired`, `sheerid_error`) → `pending_faculty` (CX queue) → `confirmed_faculty` / `rejected_faculty`. `FacultyStatusLadder` (`app/models/faculty_status_ladder.rb`) is the single arbiter and `User#advance_faculty_status!(to, source:)` the single automated writer: it applies an allowed move and logs `faculty_status_advanced`, or logs `faculty_status_downgrade_refused` and leaves the row alone. SheerID states may evolve among themselves; only `source: :salesforce` may flip between the terminal two (CX reversing a decision); reaching a terminal status also clears `is_educator_pending_cs_verification`. Deliberate writers -- `SwitchSignupRole`, the admin user form, `CompleteProfile`'s CS branch -- assign the column directly and bypass the ladder on purpose.

**Step 4 promotes to `pending_faculty` when there is no SheerID outcome.** `CompleteProfile` advances any user still below the SheerID tier (`incomplete_signup`/`no_faculty_info`) to `pending_faculty` through the ladder, so an educator who skipped SheerID ("my school isn't supported", `is_sheerid_unviable`) or whose webhook never landed reaches the CX queue. This used to be a side effect of the lead push recomputing the status; when that computation was removed, nothing replaced it, and skip-SheerID educators shipped to Salesforce as `incomplete_signup` (fixed after v17.3.3). Users SheerID already ranked keep that outcome. `rake accounts:repair_profile_complete_faculty_status` (`DRY_RUN=true`-able) repairs the ones left behind: `profile_completed_at` set, still `incomplete_signup`, not a student.

Why: the SheerID webhook used to set `confirmed_faculty` and then enqueue `CreateOrUpdateSalesforceLead`, which recomputed the status from `is_profile_complete` and stamped `incomplete_signup` over it on both the User and the Lead; step 4 was the only repair, and a failed step-4 save (picklist drift, a 129-char `Title`) or an abandoned step 4 left the Lead stuck there, after which the Lead→Accounts sync demoted the confirmed instructor. **`CreateOrUpdateSalesforceLead` never computes a status now** -- it writes what is stored -- and both back-syncs (`UpdateUserLeadInfo`, `UpdateUserContactInfo`) go through the ladder.

The webhook (`Newflow::EducatorSignup::SheeridWebhook`) persists **every** delivery on `sheerid_verifications` (`current_step`, `error_ids`, `rejection_reasons`, `segment`, `last_response`, `webhook_received_at`, `webhook_count`), including `error` steps that used to return before a row existed; `SheeridVerification#faculty_status_for_step` is the one step→status mapping. The user is resolved by `sheerid_verification_id` first (error steps carry no `personInfo`), then by verified email. An `expiredVerification` with no user is an anonymous attempt aging out and stays silent; one that changes a real user's status is reported to Sentry. A delivery with no user **and no email** is the verification-created ping SheerID sends the moment the iframe opens, before any personal info exists; nothing can match yet and the later delivery resolves by the prefilled verified email, so it stays silent too (it was ~130 Sentry events a day). A no-user delivery that *does* carry an email is still reported: that educator typed an address that isn't their verified one and will never match. The admin user form shows the stored verification. `FV_Status__c` is a **restricted picklist** on Lead (its own value list) and Contact (global value set `FV_Status`): a new enum value must be added in Salesforce before the code that writes it deploys, or every lead save fails. Both enums are positional -- append only.

`CreateOrUpdateSalesforceLead` retries a save once without a field Salesforce rejected as an invalid restricted-picklist value, but only for the allowlisted profile fields (`subject_interest`, `adoption_status`, `expected_start_semester`, `who_chooses_books`, `position`) and only when *every* rejected field is allowlisted; `verification_status` failing must surface. `Title` is truncated to Salesforce's 128, and step 4 refuses a longer `other_role_name`.

**Nightly `SyncEducatorLeads`** (`cron:day`): pass 1 creates an `incomplete_signup` Lead for newflow educators who verified email ≥ 24 h ago (≤ 90 days), have no Lead or Contact, capped at 500/run and gated by `Settings::Salesforce.push_incomplete_signup_leads_enabled`; pass 2 runs `UpdateUserLeadInfo`, which is watermark-based (`leads_synced_through`, 15-minute overlap, paged by Id) and was previously not scheduled at all. Repair tasks, both `DRY_RUN=true`-able: `rake accounts:repair_faculty_status_from_sheerid` re-derives statuses from stored verifications and re-pushes; `rake accounts:repush_incomplete_signup_leads` re-pushes every Lead still at `incomplete_signup` whose user ranks higher.

**Profile nudge.** A user who got a SheerID outcome but never finished step 4 (`User#needs_profile_nudge?`) is redirected to step 4 **once** (login or `/i/profile`, stamped in `profile_nudge_redirected_at`) and sees a dismissible banner after that; `profile_completed_at` is stamped by `CompleteProfile` so the lag is measurable. `is_newflow` defaults to **false** in the schema, so factory users in specs need it set explicitly wherever a newflow-only predicate is under test.

### Escape hatches out of a signup step
Where the switch is offered is deliberate: **never on the PIN screens** (nobody
has hit a wall yet), on the educator steps after it (3, 4, pending-CS -- where
students posing as instructors get stuck), and on `signup_done` **only for
social signups** (`current_user.identity.nil?`). Social signup always creates a
student -- there is no educator social flow -- so that is an instructor's only
way into the educator funnel from there; everyone else picked a role on the
welcome page, and a user who just switched to student must not be offered the
way straight back.

`newflow/_signup_alternatives` has two shapes. The default is an always-visible
tinted panel, for where people actually get stuck: the SheerID step and the
The SheerID version used to be collapsed behind a `<summary>`, and people walked
past it. Passing `collapsible: true` renders a quiet `<details>`/`<summary>`
disclosure for pages where it sits alongside a real task -- step 4 and the
pending-CS screen. Both shapes are card slices whose content sits in the body's
centered 55.5rem column.

The card is drawn in **slices**: `.step-counter`, `.page-header` and the body
form each paint their own left/right rails, and nothing paints a shared
container. A block placed between them must continue those rails or the card
visibly comes apart into stacked boxes, and whichever slice ends the card must
close it -- hence `.signup-alternatives:last-child`, and the
`form:has(+ .signup-alternatives)` rule that drops the body form's rounded
bottom border when the block follows it. The card's form and submit chrome is
painted at ID specificity, so all of this lives under `#login-signup-form` and
below those rules; a class-only rule silently loses.

`newflow/index.js` autofocuses the first input of the first form on the page,
and on SheerID that is the panel's `button_to` -- a stray Enter would switch the
account to student. The selector skips `.signup-alternatives__form`; keep it
that way. (Controls inside a closed `<details>` can't take focus, which is why
this only surfaced once the panel became visible.)

Collapsed, the actions are invisible to Capybara: open the disclosure first,
and note `click_on` will not match a `<summary>`.

### Signup view gotchas
Three traps, all of which cost real debugging time:

- **`button_to` inside a `<form>` is invalid HTML** and browsers silently drop the inner form, so the button does nothing. `_signup_alternatives` must stay outside every `lev_form_for` and outside the card's own `<form>`.
- **`newflow.scss` has no global `border-box` reset**, and it styles forms and submits at ID specificity: `#login-signup-form form` paints the card body (grid, border, 3rem top padding), `#login-signup-form [type="submit"]` adds `min-width: 17.2rem` plus vertical margins, and the global `form, .form` paints an 80rem white box with 4rem padding. A `button_to` wrapper inherits all of it. Opting out needs a matching-specificity selector, not a class — see `.signup-alternatives__form`.
- **`educator_complete_dynamic.js.coffee` must bind its validation to the profile form only.** The card also contains the switch-role `button_to`, and `@form.find('form')` matched it too, so the exit refused to submit until every profile question was answered. It binds via `@continue.closest('form')` now.
- **Per-page height rules used a comma**: `.educator-sheerid-form-page { form, iframe { height: 80rem !important } }` matched *every* form on the page, so a nested `button_to` became an 800px phantom box. It's scoped to `iframe` now; keep it that way.

### Login tracking
`sign_in!` (`lib/user_session_management.rb`) is the single choke point every login path funnels through, and it stamps `users.last_signed_in_at` via `update_column` -- skipping validations, leaving `updated_at` untouched, and swallowing any write error so a bookkeeping failure can never break a login. Admin "become user" passes the trailing `record_login = false` so impersonation doesn't count as the user logging in. `record_login` is a **trailing positional argument, not a keyword** -- making it a keyword breaks existing specs, because rspec-mocks' `verify_partial_doubles` reinterprets existing positional-Hash call sites (`sign_in!(user, log_data)`) as keyword arguments and raises inside its own mock dispatch, which surfaces as a login silently failing rather than as an obvious error.

`record_last_seen` (same file) is the activity counterpart, wired as a `before_action` on `ActionController::Base` in `config/initializers/controllers.rb` rather than on `ApplicationController` -- `OpenStax::Api::V1::ApiController` serves `/api/user` (hit on every osweb/REX page load) and inherits from `ActionController::Base` only, so that is the one hook reaching both. It stamps `users.last_seen_at` at most once per UTC day, via `update_column`, swallowing write errors for the same reason `sign_in!` does. Two traps: that ApiController **undef's `current_user`** to force API code onto `current_api_user`, so the method falls back to `current_session_user`, its pre-undef alias -- and `respond_to?` needs the `true` argument, because some controllers (`ExternalUserCredentialsController`) override `current_user` as *protected* rather than undef it. It also skips impersonated sessions: `sign_in!` sets `session[:impersonated]` whenever `record_login` is false, so admin "become" can't write a visit date onto the user being debugged. It must stay **ahead of** `complete_signup_profile` in the callback chain, whose redirect halts the chain for `is_needs_profile?` users.

### Admin console
Bootstrap 3, its own `admin` layout and `admin.scss` bundle. Per-screen styles live in their own partial (`_admin_user_details.scss`, `_admin_security_log.scss`) with a single `@import` in `admin.scss`, so two people editing different screens don't collide in one file.

**`admin/users/_form.html.erb` is one `form_for` and must stay that way.** `Admin::UsersController#update` reads a long list of `params[:user][...]` keys straight out of that single submit, and several of the page's controls sit *outside* the `<form>` tag on purpose: `button_to` renders its own `<form>`, and a nested form is invalid HTML that browsers silently drop, so the External IDs and De-identify controls are deliberately below the form's `end`. Clearing the Salesforce contact is the odd one out -- it needs to submit *with* the form, so it's a plain `<button type="button">` whose JS writes the string `remove` into `user[salesforce_contact_id]` and submits. That string is the contract `change_salesforce_contact` has always honored; the input renders empty so the field reads as "paste a new ID" rather than "edit this one".

**Every step in `Admin::UsersController#update` must return literal `false` when it fails.** The steps are chained with `&&`, and a method that ends on `flash[:alert] = "..."` returns that string, which is truthy, so the update carries on past the failure. A failed step re-renders the form with the alert and rolls back the whole submit, including steps that had already succeeded. The steps run in `apply_update`'s transaction and the form renders only after it has rolled back, with the email and external-uuid lists reloaded; rendered inside the transaction, the page listed an email the rollback was about to delete.

**Old security log rows used other numberings.** `SecurityLog.event_type` is a positional enum, and releases up to v12.1 inserted events into the middle of it. Production rows written before 2022-02-23 14:35 UTC with `event_type >= 44` (about 4M) show the wrong event name until `rake accounts:repair_security_log_event_types` has run. `DRY_RUN=true` previews it. Each era is one `UPDATE` in its own transaction, and six fingerprint rows renumbered by that same `UPDATE` record which eras are done, so a rerun skips them and `UNDO=true` reverses only those. Its cut-over times are production deploy times read from the data, so it refuses any other database.

**Never `raw` the security log's `event_data`.** It carries user-supplied values -- email addresses, admin search terms, redirect URLs -- so rendering it unescaped is XSS against whoever is reading the log. `<pre>` plus `white-space: pre-wrap` gives the formatting that the old `gsub(" ", "&nbsp;")` was reaching for.

`SecurityLog.preloaded` is `preload(:application, user: :email_addresses)`. The log table shows each user's email, so dropping `email_addresses` from that scope reintroduces a query per row.

The log's query grammar (`id: user_id: user: app: ip: type: time:`, spaces AND, commas OR) is implemented in `Admin::SearchSecurityLog` and documented both in its header comment and on the page itself. Keep the two in step, and don't advertise a keyword the routine doesn't implement. `type:` (and bare terms) match a full event type name exactly and anything else by substring, because clicking an entry's event type filters on its name and would otherwise pull in longer names like `user_updated_by_admin`.

The log's active-filter chips come from `Admin::SearchSecurityLog.parse_filter_terms` / `remove_filter_term`, so a chip can never read the grammar differently than the search does. Filter links (quick filters and the user/IP/type cells) go through `add_filter_term`, which builds on the current query and replaces any term of the same keyword while keeping the rest: staff drill into one user's log, and a quick filter that replaced the whole query used to drop that user. Filter links, chips and Clear all carry `per_page` but never `page`. `per_page` is clamped to `Admin::SecurityLogsController::PER_PAGE_OPTIONS`, and the selector submits through an Apply button rather than `onchange` (auto-submitting on change fails WCAG 3.2.2).

**User search (`/admin/users`).** `#search-results-list` is both the full page's `<table>` and the empty `<div>` the quick-search dialog (`admin/base/_users`) fills over AJAX, so `_admin_user_search.scss` styles it for both. In specs, `.expand` also matches the `<th class="expand">` header: use `button.expand`. The email badge is `text-transform: uppercase`, which Capybara matches as rendered, so assert it case-insensitively.

**SheerID block on the user page** (`admin/users/_sheerid_verification`) keeps the status badge and verification id visible and puts the details and recent activity in a `<details>` that starts closed, because it ran to a dozen rows on every educator's page. Specs must click its `<summary>` (`find('summary', text: ...)`) before asserting on anything inside.

A **new** helper file under `app/helpers/` is not picked up by a running dev server -- Rails builds its helper list at boot, and the reloader only tracks changes to files that already existed. Adding a helper means restarting the server, and a phased puma restart re-forks the same preloaded image, so it has to be a full one.

### OAuth / Doorkeeper
`config/initializers/doorkeeper.rb` and `config/initializers/doorkeeper_models.rb` wire Doorkeeper into the User/ApplicationUser models. Trusted `oauth_applications` skip the authorization screen. `FindOrCreateApplicationUser` associates users with the app that created them; non-trusted apps may only manage their own users.

### Salesforce integration
`app/models/openstax/salesforce/remote/*` defines remote models (e.g. `Student__c`) synced to Salesforce; `lib/settings/salesforce.rb` holds feature-flag-style toggles (`push_leads_enabled`, `push_students_enabled`, etc.). New signups (especially educators) become Salesforce leads (see `PushSalesforceLead`) so marketing/verification can track adoption. Design/implementation specs for sync work live in `docs/superpowers/` (specs and plans, not committed — working-tree only).

Auth is the OAuth **client credentials** flow (`openstax_salesforce` ≥ 9.0, which requires Ruby ≥ 3.0 / Rails ≥ 6.1 / Restforce ≥ 7.1 — Restforce only gained the client-credentials middleware in 7.1), configured in `config/initializers/openstax_salesforce.rb` from `SALESFORCE_CONSUMER_KEY`/`SALESFORCE_CONSUMER_SECRET` only. `SALESFORCE_LOGIN_DOMAIN` must be the org's My Domain — Salesforce rejects this flow at `login.salesforce.com`/`test.salesforce.com`, and the gem raises on those. Everything runs as the connected app's **Run As** user, so a permission gap there shows up as silently missing writes. The retired username-password flow (Salesforce enforcement Feb 20, 2027) still works if `username`/`password`/`security_token` are set; don't reintroduce them.

**Leads convert into Contacts, and Accounts follows them.** `Lead_Flow_Trigger` in Salesforce dedupes a new lead against Contacts by email/UUID and converts it into an existing Contact when one matches; the org also allows updates to converted leads, so a second `CreateOrUpdateSalesforceLead` run (SheerID webhook, then profile completion) used to write onto a dead lead. The routine now checks `lead.is_converted`, stores `converted_contact_id` as `salesforce_contact_id`, and writes the signup profile to the Contact instead. Accounts writes **only signup-profile fields** to a Contact (`update_contact`) and **never** `FV_Status__c`, `Adoption_Status__c` or name -- those belong to Customer Experience once a Contact exists. Contact's `Adoption_Status__c` is also a *different* restricted picklist (adopter status, set by flow) from the Lead's adoption stage, so the Lead value would be rejected there anyway. A Contact's `AccountId` is Customer Experience's too: it asserts the person is verified at that school. A user's own answer goes to `Self_Reported_School__c` for review (see "School-change push" below). `Newsletter_Opt_In__c` is the one newsletter field on both objects; `Newsletter__c`/`Newsletter_Opt_Out__c` are being retired. The `openstax_salesforce` gem keeps Lead and Contact attribute names identical for the shared fields so one assignment block serves both.

**Nightly user-activity sync.** `PushUserActivityToSalesforce` (`app/routines/push_user_activity_to_salesforce.rb`) runs five bounded passes, each gated by its own feature flag and backed by its own partial index on `users`: (1) student link/create -- resolves or creates each student's `Student__c` by uuid and stamps `salesforce_student_id`; (2) student login refresh -- updates `Last_Account_Login_Date__c` straight from the stored `salesforce_student_id`, no SOQL lookup; (3) instructor Contact login refresh -- same idea via the existing `salesforce_contact_id`; (4) last-seen refresh -- updates `Last_Website_Visit__c` from `users.last_seen_at` on both populations (students via `salesforce_student_id`, instructors via `salesforce_contact_id`), again with no SOQL lookup. Passes 1-2 are gated on `push_students_enabled`, pass 3 on `push_contact_logins_enabled`, pass 4 on `push_last_seen_enabled`, with its student half *additionally* gated on `push_students_enabled` so that flag stays a complete kill switch for `Student__c` writes. Passes 2-4 **never create** a record -- a user without a linked record is skipped deliberately, so `Student__c`/`Contact` doesn't balloon with rows whose only content is a date. Writes batch through the Restforce Composite/Batch API at 25 records per call. Pass 4 writes `Last_Website_Visit__c` as a raw Salesforce API name directly in the Composite payload, the same way passes 2-3 write `Last_Account_Login_Date__c` -- this keeps the pass independent of the gem's attribute mapping. (5) student signup date -- writes `Student__c.Signup_Date__c` (the user's `created_at` as a UTC date) once per linked student, after the link steps so new links get it the same night; stamped in `salesforce_student_signup_pushed_at` (cleared on unlink so a re-linked record is sent again), gated only on `push_students_enabled`, again as a raw API name. It is capped at `SIGNUP_DATE_MAX_PER_RUN` (50,000) students per run, highest `id` first, so recent signups get dates on the first night and the ~290K backlog drains over about six nights without delaying `SyncEducatorLeads`. **`Signup_Date__c` must exist in Salesforce before this deploys**: until it does, every batch returns `INVALID_FIELD`, which counts as a failure (one Sentry message, stamps stay NULL, no unlink) and retries the next night.

**Initial-book matching.** `Student__c.Initial_Book__c` comes from the slug in the earliest `student_signed_up` security log's `redirect`, resolved by `InitialBookResolver` (`app/routines/initial_book_resolver.rb`). `Book__c.OSC_URL__c` holds only first-edition slugs (`psychology`, not `psychology-2e`) and two `Book__c` rows can share a URL, so the resolver also asks the CMS (`FetchBookData#abbreviations_by_slug`: every book page in any state, slug -> `salesforce_abbreviation`, which equals `Book__c.Name`) and lets those entries override the OSC ones. This matches every edition, retired ones included. If the CMS returns nothing it falls back to OSC URLs alone and reports once to Sentry. To fill historical students, run `rake accounts:backfill_student_initial_books` once after deploy (`DRY_RUN=true` first); it only writes where `Initial_Book__c` is empty in Salesforce. Writes go through Composite Batch, where each subrequest counts against the org's daily API limit, so one run is capped by `MAX_UPDATES` (default 50,000) and stops when `/limits` shows fewer than `API_FLOOR` (default 100,000) `DailyApiRequests` left or cannot be read; `DRY_RUN=true` prints the headroom. Rerun to continue.

A `*_pushed_at` column that is NULL means "never sent" -- and SQL's `last_signed_in_at > pushed_at` evaluates to NULL, not true, so a naive predicate silently excludes exactly the records a backfill exists to reach. Every refresh pass tests `pushed_at IS NULL OR ...` for this reason. Every refresh pass also stamps the value it actually sent (`last_signed_in_at` / `last_seen_at`) rather than `Time.current`: a login or visit landing between loading a batch and stamping it would otherwise sit under a newer watermark and never be pushed. Pass 1 is the exception and keeps `Time.current` -- its login date can be nil, and a nil stamp would re-select the user for linking forever. Pass 4 keeps a **separate** stamp per population (`salesforce_student_last_seen_pushed_at`, `salesforce_contact_last_seen_pushed_at`) rather than one shared column: a user can hold both links at once -- an educator who switches to the student role keeps the Contact their lead converted into, and nothing clears `salesforce_contact_id` on a role change -- so a shared stamp would let the student half permanently suppress the Contact half.

**A missing Salesforce record unlinks the user.** When a refresh pass gets a 404 / `INVALID_CROSS_REFERENCE_KEY` / `ENTITY_IS_DELETED` back (the Contact was merged or deleted; ~1.7K users held such ids in Oct 2026), the pass clears the id *and* that population's `*_pushed_at` stamps and writes a `salesforce_record_unlinked` security log instead of reporting it -- otherwise the same users fail in two passes every night forever, which produced 14K Sentry events in six days. Clearing the stamps matters because the 5-minute Contact sync re-links by `Accounts_UUID__c` and pass 1 re-resolves students by uuid; a stale stamp would leave the new record without its dates until the next login. Every other failure is reported once per pass with a sample, not once per user.

**Link-only step for externally created `Student__c`.** Between passes 1 and 2, `link_new_salesforce_students` pages `Student__c` records created since `Settings::Salesforce.students_linked_through` (15-minute overlap; 30 days back when blank), matches `Name` to a user uuid, and sets `salesforce_student_id` only where it is NULL. It never re-points a linked user because the external Assignable loader has created 2-4 `Student__c` per uuid (the lowest Id wins); it touches no `*_pushed_at` stamp, so pass 2 sends the dates in the same run. A failure is reported to Sentry and leaves the watermark, and the later passes still run.

One-time backfills, run in order (each is inert before the one above it): `rake accounts:backfill_last_signed_in_at` (from `sign_in_successful` security logs), then `rake accounts:backfill_last_seen_at` (seeds `last_seen_at` from `last_signed_in_at` so pass 4's first run isn't operating on an all-NULL column), then `rake accounts:reconcile_salesforce_student_ids` (links pre-existing `Student__c` records to users by uuid -- see `ReconcileSalesforceStudentIds`; only needed for records older than the link step's 30-day first-run window), then enable the flags above. Instructors need no reconciliation step: `salesforce_contact_id` is already populated by the lead/contact sync.

**Pass 1 only sees students with a `school_id`.** The student signup school field is free text with an autocomplete that fills a hidden `school_id` only when a suggestion is picked, so a typed-only school used to leave the student out of Salesforce for good. Signup now resolves a typed name with `School.match_self_reported` and keeps what they typed in `self_reported_school`. The `Find Me A Home` placeholder is excluded everywhere a student can reach it -- the autocomplete, the typed-name match, and a submitted `school_id` -- through `School.not_placeholder` (case-insensitive), since a student linked to it would get a `Student__c` pointing at that Account. `rake accounts:match_student_self_reported_schools` (`DRY_RUN=true` to count first) does the same for existing students; the next nightly pass 1 then creates their records, one Salesforce create per student, so check the dry-run count against the org's API headroom before a large run. The 0.25 trigram threshold is tight: a dropped letter ("Rice Universty", 0.28) or an abbreviation ("Rice Univ", 0.47) stays unmatched.

Signup is not the only route onto the placeholder, so **pass 1 excludes it too** (`School.not_placeholder` on the schools join) as the backstop. `CreateOrUpdateSalesforceLead` puts the placeholder Account on a school-less educator's *Lead*; it used to save it onto `users.school_id` as well, and an educator who then switched to student arrived on it -- the source of almost every placeholder `Student__c` after the first run. The lead routine no longer writes it locally and `SwitchSignupRole` clears it, but the Contact sync still copies a Contact's Account, placeholder included, so the pass-1 filter has to stay. Until it existed, pass 1 created such records every night from 2026-09-27 (143 by 2026-12-20). Their cleanup is a one-time Salesforce-side delete keyed on `School__c` + `CreatedById` (the Tracking User, which had created no `Student__c` before pass 1). Don't select cleanup candidates by a user's *current* local school: school merges and role switches move it, so it doesn't tell you what pass 1 saw. A deleted `Student__c` needs no Accounts-side cleanup: passes 2-4 unlink it.

**School-change push.** `UpdateSelfReportedSchool` (profile page and admin console) links a School from an explicit autocomplete pick, or from `School.fuzzy_search` on free text — the same resolution `EducatorSignup::CompleteProfile` applies. `self_reported_school` always keeps the user's typed words; only an explicit pick's canonical name overwrites them. A save that actually changes the school enqueues `PushUserSchoolToSalesforce`, which picks one case: student with `salesforce_student_id`, instructor with `salesforce_contact_id`, or instructor with only `salesforce_lead_id`. Linked to none of the three, nothing is written.

Each branch writes only the fields that describe the school, on the record the user is already linked to. `Student__c#School__c` fills a blank only (same never-overwrite rule as pass 1), taking the School's `salesforce_id` or the `Find Me A Home` fallback Account, so an unmatched school lands the student in the review bucket. A Lead takes `school`, `city`, `country`, `self_reported_school`, `account_id`/`school_id` and state (via `SalesforceLeadState`, shared with `CreateOrUpdateSalesforceLead`), found by the stored id alone -- a lookup miss is nothing to do here, since `UpdateExistingSalesforceLead` owns reconciling a stale `salesforce_lead_id`. The fallback resolves to a Salesforce Account id only; `user.school` keeps whatever `UpdateSelfReportedSchool` linked.

A Contact takes `Self_Reported_School__c`: the user's answer, with the resolved Account's id in parentheses when Accounts matched one, and the name alone when it didn't. That trailing id is what makes the drift between a Contact's stated school and its `AccountId` measurable. A converted Lead is followed to its Contact and handled the same way -- `converted_contact_id` is stored as `salesforce_contact_id`, then the Contact branch runs.

`CreateOrUpdateSalesforceLead` belongs to the signup funnel: it recomputes `faculty_status` for every non-student and puts the `Find Me A Home` Account on the Lead when nothing resolves, without saving it onto `user.school`.

**Educator step 4 must not unlink a SheerID-matched school.** The step-4 school field only appears once a user leaves the SheerID path ("Verify another way", `is_sheerid_unviable`), and by then the webhook may already have linked their school. The field's autocomplete fills `school_id` only when a suggestion is picked, so a retyped name arrives with `school_id` blank -- and `CompleteProfile` used to read that as "edited pick, clear the link". The next `CreateOrUpdateSalesforceLead` then found no school and stamped the Find Me A Home Account onto the Lead's `School__c` (labelled "Organization"), with that Account's Abu Dhabi address, while `Company` (labelled "School") kept the real name via `most_accurate_school_name`. `CompleteProfile#school_for_typed_name` now keeps the current school when the typed name fuzzy-matches it, otherwise falls back to `School.match_self_reported`, and the placeholder is excluded from every branch. A picked `school_id` still wins; `self_reported_school` keeps the typed text unless a suggestion was picked.

Remote models (`Student`, `Book#osc_url`, `Contact#last_account_login_date`, `Contact#last_website_visit`, `Contact#self_reported_school`, all from gem 11.0.0) live in the `openstax_salesforce` gem, not the app. The gem requires each remote model explicitly in its own `lib/openstax_salesforce.rb` -- it does not autoload them, and a model missing from that require list fails as a confusing "duplicate factory" error far from the real cause.

**A gem bump that adds a remote field needs the Run As user to read it first.** ActiveForce selects every declared field on every query, so one unreadable column fails all of that model's queries (for `Remote::School`: the school sync *and* the `Find Me A Home` lookup in lead creation). Check `UserFieldAccess` one object per query; with an `IN` on the entity it returned only one object's rows. The cassettes that query the model match on URI and need the new columns in the gem's field order. The user API's `assignable_school_integrated` reads `Assignable_Integrated__c`, not `Has_Assignable_Contacts__c`, which a flow recomputes only when the Account is saved.

**Nightly cron steps are independent.** Every `lib/tasks/cron/*.rake` step runs through `cron_step(name) { ... }` (`lib/tasks/cron/helpers.rake`), which logs, rescues `StandardError`, reports to Sentry tagged `cron_step:`, and moves on. It replaced `OpenStax::RescueFrom.this`, which reports and then **re-raises** in background context (`raise_background_exceptions` defaults to true and the app never turns it off), so the first failing step aborted the rest of the rake task. That is how `cron:day` silently ran only its first two steps from 2026-08-19 to 2026-09-27: `UpdateSalesforceAssignableFields` raised every morning and `PushUserActivityToSalesforce` / `SyncEducatorLeads` never executed, even with their flags on. If a nightly sync "isn't running", check Sentry for an earlier step in the same task before suspecting the sync.

**`UpdateSalesforceAssignableFields`** (in `cron:day`) marks the Contact of every user with an Assignable `ExternalId` from the past month as `Assignable_Interest__c = 'Fully Integrated'` and stamps `Assignable_Adoption_Date__c` from the earliest `ExternalId`. Fully Integrated is the terminal value and Salesforce owns the field from then on, so the routine only ever raises a Contact to it, never assigns when it is already there, skips the save when nothing changed (the adoption date loads as a `DateTime` but is assigned as a string, so compare on `to_date` first or dirty tracking always sees a change), and reports one Contact's failure to Sentry without stopping the rest. Salesforce's `UnableToRevertFullyIntegratedStatus` validation rule on Contact is what raised here; its formula must test `PRIORVALUE(Assignable_Interest__c)`, not the new value, or it blocks the promotion into Fully Integrated instead of the regression out of it.

**Salesforce → Accounts contact sync.** `UpdateUserContactInfo` fetches Contacts modified since a watermark, `Settings::Salesforce.contacts_synced_through`, minus a 15-minute overlap for clock skew, and pages them by `Id` 2,000 at a time. Only after every page succeeds does it advance the watermark, to the run's *start* time, so a Contact modified mid-run isn't skipped. With no watermark (first run, or after clearing it in admin settings to force a resync) it falls back to `number_of_days_contacts_modified` (default 7). This replaced a fixed 7-day window: a 9/23/2026 bulk update of ~150k Contacts was re-fetched by every run for a week, taking runs from ~70s to over 2h. An unknown `faculty_verified` value or a `save!` validation failure is reported to Sentry and skipped rather than aborting the run -- with a watermark, one bad record would otherwise pin it forever. The contact sync (`cron:5-minutes`, running every 5 minutes) and school sync (`cron:5-past-half-hour`) sit on separate crontab lines on purpose: bit-deployment wraps each line in its own `flock --nonblock`, so a slow run silently skips every later run of the same line. The contact sync's check-in sends its own `MONITOR_CONFIG`, so change that constant along with the schedule. The Lead-side sync (`UpdateUserLeadInfo`, run by `SyncEducatorLeads` in `cron:day`) works the same way with its own watermark and check-in; both apply `FV_Status__c` through the faculty-status ladder.

### Cloudfront path prefix
Accounts can run entirely under an `/accounts` path prefix (for Cloudfront routing). `SIMULATE_CLOUDFRONT=true` makes the server raise if a request ever escapes that prefix — useful for verifying new routes don't leak out of the prefix.

`openstax_path_prefixer` strips the prefix from `PATH_INFO` and sets `SCRIPT_NAME`, so only helpers that read the request add it back: `main_app.admin_users_path`, `link_to ... some_path`. A literal `"/admin/..."` and `main_app.routes.url_helpers.*_path` both drop it, and on openstax.org `/admin` is the CMS's admin, so such a link leaves Accounts. The whole admin header was built that way until December 2026; `spec/features/admin/path_prefix_spec.rb` now checks it.

### Special request parameters
Behavior-changing query params handled across controllers (see README for full detail): `go` (skip to signup/student signup), `sp` (signed params — auto-login or prefill signup), `signup_at` + `client_id` (custom signup link on the login page), `r` (trusted redirect-back target, stored via a `before_action` in `config/initializers/controllers.rb`), `redirect_uri` (OAuth exit-back target).

**External-user credentials page** (`/external_user_credentials/new?token=<Doorkeeper token>&return_to=`): API-created users (`is_external?`) set a password or link a social login here. `render_form` stores the access token's **id** (never the token: it is a JWE from the `SsoCookie` generator and on its own overflows the 4KB cookie session) and `return_to` in `session[:external_user_credentials]` so that when the social callback fails (`SocialAuthController#error_path`) the user is sent back to this page with its alert; it used to redirect to the bare path, `Host.trusted?(nil)` raised, and the user saw a 500 instead of "that sign-in option is already used". `Host.trusted?` returns false for a blank or unparseable URL, which `validate_return_param!` turns into a quiet 403.

### GDPR
Logged-in-user API responses (`/api/user`) include `is_not_gdpr_location`; override the detected IP in development with `IP_ADDRESS_FOR_GDPR`.

### Account-flow redesign (dm-account-features branch)
The 2026 redesign (Claude Design project "Accounts Redesign") reshaped signup + account pages:
- **Four signup funnels** off role selection (`newflow/signup/welcome.html.erb`): student, instructor (4 steps: account → verify email → SheerID → "about your teaching"), staff ("I support instruction" → `StaffSignupController`, skips SheerID, staff roles map onto existing `User::VALID_ROLES` with the label preserved in `other_role_name`), and lifelong learner (quiet text link; minimal signup; `role: :self_learner`, excluded from Salesforce lead push and all impact counts).
- Choosing "Other staff" on instructor step 4 redirects to the staff questionnaire (`data-staff-details-path` + `onRoleChange` in `educator_complete_dynamic.js.coffee`).
- **SheerID school-email gate**: `EmailAddress.looks_like_school_email?` (guidance-only heuristic) drives a banner on step 3 for personal-email users; adds school email via `EducatorSignup::AddSchoolEmail` → `CreateEmailForUser`.
- **Account pages** (`AccountController`, `/i/account/...`): tabbed shell; students get a single-column overview (saved books + instructor-connect) with instructor-only tabs hidden. `InstructorConnection` stores student→instructor claims, always `status: 'unverified'`, never pushed to Salesforce, never counted in impact.
- **Annual check-in** (`Account::CheckInController`): confirm-first rows, 7-day snooze dismissable twice then required, streak banner from `User#check_in_streak_years`.
- **Impact tab**: `ImpactMilestones` PORO derives earned/next milestones purely from Adoption data. **Overview**: LMS question card persists to `users.lms_used`/`lms_prompt_dismissed_at`.
- `SecurityLog.event_type` and `users.role` are **positional integer enums** — only ever append new values at the end.

### `/i/profile` renders under the `application` layout
`OtherController#profile_newflow` calls `render layout: 'application'`, overriding the `newflow_layout` it inherits from `Newflow::BaseController` despite its template living in `app/views/newflow/base/`. So the page loads the `application`/`profile` bundles, **not** `newflow.js`/`newflow.scss` — anything it needs from newflow must be required from `app/assets/javascripts/profile/index.js` and `app/assets/stylesheets/profile.scss`. The `PUT /profile` save is a different controller again: `legacy/users#update`.

### View gotcha: lev_form_for needs `<%=`
`capture` falls back to a block's return value only when the output buffer is empty, so a bare `<% lev_form_for ... do %>` renders only while the form is the sole printed content in its capture scope — adding any sibling `<%= %>` silently drops the whole form (no error, empty <form>). Always use `<%= lev_form_for ... do %>`. Related: never write literal ERB delimiters inside an ERB comment — a `%​>` sequence in the comment text terminates the comment early and the rest renders/compiles as template code (this has caused a whole-page 500).

### Test-suite gotchas worth knowing
- **`config.order = :random` (`spec/spec_helper.rb`) is the detector, not the cause, of intermittent failures.** Pinning it would hide real order dependencies. Reproduce with the printed `--seed`.
- **`perform_later` does not run inline in specs.** `ActiveJob::TestHelper` swaps in `TestAdapter`, so a job is only enqueued. Any spec asserting on a routine fired via `perform_later` must wrap the call in `perform_enqueued_jobs { ... }` or it passes vacuously.
- **`Delayed::Worker.delay_jobs` is only true in production**, so in dev a `perform_later` routine runs inline in the request and inside the caller's transaction.
- **`use_transactional_fixtures = true`**: every example runs in a transaction that rolls back, `:js` specs included — Rails 6.1 sets `connection.pool.lock_thread = true`, so Capybara's server thread shares the example's connection. Seeds are truncated and loaded **once** in `before(:suite)` and nothing truncates after that.
- **`before(:all)` still needs the DatabaseCleaner wrapper** in spec_helper. Transactional fixtures only wrap examples, so a `before(:all)` write would otherwise commit and leak into every later example — removing that wrapper produced 110 failures.
- **A full-page POST is not tracked by `wait_for_ajax`/`wait_for_animations`.** This is the single biggest source of feature-spec flakiness here, and it has three faces:
  - Before `perform_enqueued_jobs` — it only drains what is *already* queued, so assert on the resulting page first (`have_current_path`/`have_text`, which Capybara polls) or the mail isn't enqueued yet and `open_email` finds nothing.
  - After logging in — call `wait_for_successful_log_in` before navigating away, or the session cookie may not be set and the next page loads anonymous. It is a separate helper rather than part of `complete_newflow_log_in_screen` because several specs submit bad credentials on purpose and expect to stay on the form.
  - After signing out — call `wait_for_log_in_form`, because `newflow_log_in_user` decides whether to visit the login page from a `page.current_url` that is stale until the navigation lands.
  - Before asserting on query params — `page.current_url` doesn't wait, and a waiting assertion on something both pages share (a select already showing the new value) passes before the navigation lands. Use `have_current_path(path, ignore_query: true) { |uri| ... }`, which polls; `spec/features/admin/security_log_spec.rb` wraps it as `expect_query_param`.
- **Capybara's puma server is pinned to `Threads: '0:1'`.** Its default is `'0:4'`, and `use_transactional_fixtures` shares one connection across threads (`lock_thread`), so a request served by a second puma thread leaves that connection owned by it — teardown then raises `Cannot expire connection, it is owned by a different thread` and poisons the following examples. Rails pins its own system-test server the same way. Do not remove the `Threads` option while transactional fixtures are on.
- **Driver setup**: `selenium-webdriver >= 4.11` with Selenium Manager resolving chromedriver; no `webdrivers` gem. Headless Chrome is pinned to `CAPYBARA_WINDOW_SIZE` (1400×1400) because the 800×600 default puts controls outside the viewport, and `Capybara.disable_animation` is on.
- CI runs `WORKERS=4 bin/rake parallel:spec`, so specs must tolerate parallel workers with separate databases.
- **Every Ruby workflow runs on `ubuntu-24.04`, not `ubuntu-latest`.** `ubuntu-latest` became Ubuntu 26.04 in October 2026, and `ruby/setup-ruby` has no Ruby 3.1 build for it, so every job failed at "Set up Ruby". Unpin only after the Ruby upgrade, and pin any new workflow that installs Ruby.

### Parallel test runs
`config/database.yml` honors `OXA_DEV_DB`/`OXA_TEST_DB`. Concurrent rspec runs (multiple worktrees/agents) MUST each use a unique `OXA_TEST_DB=ox_accounts_test_<name>` (`rake db:create db:schema:load` first) — sharing the default test DB causes deadlocks and can corrupt `db/schema.rb` via out-of-sync `db:migrate` dumps. Feature specs disable Chrome's password manager in `spec/rails_helper.rb` (`CHROME_TEST_PREFS`); without it, the second login in a shared browser session silently loses its password field.

### Migrations on busy tables
`ALTER TABLE` takes an exclusive lock, and while it waits for one, every later query on that table queues behind it. Column changes on `users` or `schools` start with `execute "SET LOCAL lock_timeout = '5s'"` in both `up` and `down`, so a long transaction open during a deploy fails the migration after 5 seconds instead of stalling logins; rerun the deploy. Indexes on those tables use `algorithm: :concurrently`, and a failed concurrent build leaves an invalid index that `if_not_exists` will keep, so drop an invalid leftover first (`20261112000200` shows how).

### Migration timestamps on long-lived branches
CI's `migrations` job builds the database from the base branch's schema, and `ActiveRecord::Schema.define(version:)` calls `assume_migrated_upto_version`, which marks every migration older than that version as already applied. A long-lived branch whose migrations predate main's current schema version will have them silently skipped rather than run — check a branch's migration timestamps against main's `db/schema.rb` `version:` before merging, and renumber forward if they're behind.
