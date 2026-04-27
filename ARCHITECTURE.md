# Architecture

The system is eight n8n workflows sharing one Postgres database. They communicate by writing rows into the database with a `status` field that drives a state machine. Each workflow watches for the rows it cares about and pushes them to the next stage.

This document describes each workflow in detail: trigger, processing steps, output, and how it hands off to the next.

---

## Data flow at a glance

```
   ┌─────────────────────────────────────────────────────────────┐
   │                    Postgres (Supabase)                      │
   │                                                             │
   │  leads ─┬─ status=discovered ─→ WF2                         │
   │         ├─ status=enriching   (in flight)                   │
   │         ├─ status=enriched    ─→ WF3                        │
   │         ├─ status=personalizing                             │
   │         ├─ status=personalized ─→ WF4                       │
   │         ├─ status=sent         ─→ WF5 watches replies       │
   │         ├─ status=replied      ─→ WF6                       │
   │         └─ status=booked       (terminal)                   │
   │                                                             │
   │  outreach_sequences ─ written by WF3, read by WF4           │
   │  outreach_log       ─ written by WF4, joined for analytics  │
   │  conversations      ─ written by WF5, read by WF6           │
   │  meetings           ─ written by WF6                        │
   │  analytics_snapshots─ written by WF8 (Friday cron)          │
   └─────────────────────────────────────────────────────────────┘
```

---

## Workflow 1 — Lead Discovery

**Purpose:** get raw company URLs into the system, either uploaded by the operator or scraped from a source.

**Triggers (two modes):**
- **Webhook mode:** `POST /webhook/discover` with body `{"urls": ["..."]}` or CSV file upload
- **Cron mode:** runs daily at 09:00 local, scrapes a configured Apify actor (LinkedIn search, industry directory, etc.)

**Nodes:**
1. **Trigger** (Webhook OR Schedule)
2. **Branch on input type** (CSV vs URL list vs Apify run)
3. **Apify** (cron mode) — runs configured actor, awaits results
4. **Parse + normalize** (Code node) — dedup, lowercase domains, drop invalid URLs, cap at 500 per run
5. **Postgres INSERT** with `ON CONFLICT (company_url) DO NOTHING`
6. **Slack ping** — "Discovery added N new leads"
7. **Respond to Webhook** with `{ added: N, skipped: M }`

**Output:** rows in `leads` table with `status='discovered'` and only `company_url` populated.

**Hands off to:** Workflow 2 picks them up via a Postgres trigger or polling.

**Templates leveraged:** "Автоматизация поиска лидов через Telegram", "Apify scraping examples"

---

## Workflow 2 — Lead Enrichment

**Purpose:** turn a bare URL into a structured B2B record with ICP fit score and personalized pitch angle.

**Trigger:** Cron every 5 minutes, polls `SELECT * FROM leads WHERE status='discovered' LIMIT 10`. Could also be Postgres LISTEN/NOTIFY for instant pickup, but polling keeps it simpler and cheaper.

**Nodes:**
1. **Schedule trigger** (every 5 min)
2. **Postgres SELECT** — pull up to 10 `discovered` leads
3. **Postgres UPDATE** — bulk set status to `enriching` (claim them so a parallel run doesn't double-process)
4. **Loop over items**
   - **HTTP Request** — fetch homepage (12s timeout, 1 retry on fail)
   - **HTTP Request** — fetch `/about` (8s timeout, continue on fail)
   - **Code node** — strip HTML, extract emails via regex, junk-filter
   - **DeepSeek HTTP Request** — structured JSON output (response_format) extracting:
     - `company_name`, `one_liner`, `industry`, `employee_size_range`
     - `funding_stage` (one of: bootstrapped/seed/series_a/series_b_plus/public/unknown)
     - `main_product`, `buyer_persona`, `fit_score_b2b_saas` (1-10)
     - `recommended_pitch_angle`, `key_signals` (3 items)
   - **Postgres UPDATE** — populate fields, set status to `enriched`
5. **Error handler** — on any failure, increment `error_count`, set status back to `discovered` if count<3, else `failed`
6. **Slack ping** — "Enriched N leads, M now in `personalized` queue with score>=7"

**Output:** `leads` rows with all enrichment fields, `status='enriched'`.

**Hands off to:** Workflow 3 polls for `status='enriched' AND fit_score >= 7`.

**Base:** copies the core logic from `n8n-lead-enrichment-pipeline` (Demo 1 in the portfolio), adds DB write.

---

## Workflow 3 — Personalization Engine

**Purpose:** for each high-fit lead, draft a 4-message multi-channel sequence.

**Trigger:** Schedule every 5 min, polls `SELECT * FROM leads WHERE status='enriched' AND fit_score >= owner_pref('min_fit_score')`.

**Nodes:**
1. **Schedule trigger**
2. **Postgres SELECT + claim** (set to `personalizing`)
3. **Loop over items**
   - **DeepSeek call #1** — initial cold email (subject + body, 90-130 words, uses `pitch_angle`)
   - **DeepSeek call #2** — LinkedIn DM variant (50-70 words, more casual)
   - **DeepSeek call #3** — day-4 follow-up email (different angle, references blog/case study slot)
   - **DeepSeek call #4** — day-8 break-up email (final ask + soft close)
   - **Postgres INSERT** into `outreach_sequences`
   - **Postgres UPDATE** lead status to `personalized`
4. **Error handler** — on LLM failure, retry once with reduced context

**Why 4 LLM calls instead of 1 with structured output?** Because each message has a different tone target and the model performs better with focused prompts than a single mega-prompt. Cost is still under $0.005 per lead.

**Output:** `outreach_sequences` row with all 4 messages drafted.

**Hands off to:** Workflow 4 watches for `personalized` leads with valid emails.

**Base:** copies the cold email logic from `n8n-cold-email-generator` (Demo 7), adds the 3 follow-up generations.

---

## Workflow 4 — Multi-Channel Dispatcher

**Purpose:** turn drafted sequences into Gmail drafts ready for human approval, schedule the follow-ups.

**Trigger:** Schedule every hour during business hours (configurable). Strict rate limit: 20 emails/day per sending Gmail account.

**Nodes:**
1. **Schedule trigger** (hourly, 09:00-18:00 local)
2. **Postgres SELECT** — leads with status=`personalized` AND emails populated, ordered by `fit_score DESC`, limited by today's remaining quota
3. **Postgres SELECT** — daily quota check (count of `outreach_log.sent_at >= today`)
4. **Loop over leads**
   - **Code node** — MX record check on each contact email (skips invalid)
   - **Gmail node — Create Draft** — initial email (step=1)
   - **Postgres INSERT** into `outreach_log` with status=`awaiting_approval`, `gmail_draft_id` populated
   - **Postgres UPDATE** lead status to `sent`
5. **Telegram bot ping** — "5 new drafts ready for review. /replies to see them."
6. **Schedule follow-ups** — pseudo-code: write rows to `outreach_log` with `queued_at` = now+4days, now+8days, status=`queued`

**Critical: NEVER auto-send.** Gmail drafts are created. Owner approves through Telegram (`/approve <id>`) or directly in Gmail. The workflow that fires send only triggers when the operator clicks send in the Gmail UI or runs `/approve` from Telegram.

**Output:** Gmail drafts in your account, `outreach_log` rows tracking each.

**Hands off to:** Workflow 5 watches the inbox for replies.

---

## Workflow 5 — Reply Classifier (Inbound)

**Purpose:** when a reply lands, classify the intent and route to the right next step.

**Trigger:** Gmail trigger node watching a dedicated label `Outbound-Replies` (set up via Gmail filter on the From: of your sending account or specific subject prefixes). Polls every 1-2 minutes.

**Nodes:**
1. **Gmail trigger** — new message in `Outbound-Replies` label
2. **Code node** — extract message_id, from_email, subject, body_text. Match `from_email` to existing lead by checking `leads.contact_emails`.
3. **DeepSeek classifier call** — structured output:
   ```json
   {
     "classification": "interested|objection|not_interested|out_of_office|spam|auto_reply|wrong_person",
     "confidence": 0.92,
     "objection_type": "pricing|timing|authority|need|null",
     "availability_hints": ["next Tuesday afternoon", "EST timezone"],
     "referral": "the marketing team",
     "return_date": "2026-05-15",
     "summary": "One-line context for Slack"
   }
   ```
4. **Postgres INSERT** into `conversations`
5. **Postgres UPDATE** lead status:
   - `interested` → `replied` (triggers WF6)
   - `not_interested` or `wrong_person` → `rejected`
   - `out_of_office` → keep `sent`, schedule a re-poke at `return_date`
   - `objection` → `replied` but Slack pings owner with NO booking draft (judgment call)
5. **Routing branch:**
   - `interested` → Slack ping with summary + suggested next step
   - `objection` → Slack ping with objection_type, owner handles
   - `out_of_office` → silent, just logged
   - `spam`/`auto_reply` → silent, archived
6. **Update `outreach_log.replied_at`** on the matching row

**Confidence threshold:** if `confidence < 0.7`, classification is `unclassified` and the message routes to human via Telegram with the raw text.

**Output:** `conversations` row + lead status updated.

**Hands off to:** Workflow 6 watches for leads with `status='replied'` and conversations classified as `interested`.

---

## Workflow 6 — Meeting Booking Agent

**Purpose:** turn an "interested" reply into a booked meeting with minimal owner effort.

**Trigger:** Postgres polling every 2 min for `conversations.classification='interested' AND meetings.id IS NULL` (no meeting yet for this lead).

**Nodes:**
1. **Schedule trigger** (every 2 min)
2. **Postgres SELECT** with JOIN — find conversations needing a booking response
3. **Loop over items**
   - **Code node** — detect prospect timezone from email signature (regex for "EST", "PST", "Europe/London") → fallback to IP geolocation via `geoip-lite` if no signal in signature → fallback to `Europe/Prague` (configurable)
   - **Google Calendar list events** — pull next 7 days busy blocks
   - **Code node** — compute 3 free 30-min slots, biased toward 10-12am and 2-4pm in prospect's tz
   - **DeepSeek call** — draft reply email with the 3 slots in their tz, pulls in `availability_hints` from conversation
   - **Gmail Create Draft** — reply to original thread (uses In-Reply-To header)
   - **Postgres INSERT** into `meetings` with status=`awaiting_approval`, `proposed_slots` populated
   - **Telegram bot ping** — "Booking draft ready for Notion. /approve_meeting <id> to send"
4. **Workflow split:** approval triggers a separate sub-workflow (`6b-send-booking`) that:
   - Listens for `/approve_meeting` from Telegram
   - Sends the Gmail draft, updates `meetings.status='sent'`
   - Polls Cal.com (or Google Calendar invite acceptance) for actual booking confirmation
   - When booked, updates `meetings.status='booked'`, lead status=`booked`

**Output:** `meetings` row, eventually status=`booked`.

**Hands off to:** Workflow 8 picks up booked meetings for analytics.

---

## Workflow 7 — Telegram Command Center

**Purpose:** the operator's entire interface to the system. Lives in Telegram so you can run sales ops from your phone.

**Base template:** "DeepSeek AI Agent + Telegram + Долговременная память" from the n8n template library — provides long-term memory pattern out of the box.

**Trigger:** Telegram bot trigger for new messages.

**Commands:**

### `/leads`
Shows top 10 leads in `personalized` state ranked by `fit_score`. Each as a card with company name, industry, score, and a button to "Approve outreach" (sends Gmail draft).

### `/replies`
Shows unhandled `conversations` ordered by classification priority (interested first). Each as a card with summary and suggested action.

### `/approve <id>`
Sends the Gmail draft for the given outreach_log id. Updates `outreach_log.status='sent'`.

### `/approve_meeting <id>`
Sends the booking-reply draft for the given meeting id.

### `/pause <company>`
Sets matching leads to `status='paused'`. Sequences halt.

### `/resume <company>`
Reverses /pause.

### `/stats`
Calls the `v_funnel_snapshot` view, shows leads/sent/replied/interested/booked for the last 7 days as a single message with bars.

### `/prefs <key> <value>`
Updates `owner_preferences` table. Examples: `/prefs min_fit_score 8`, `/prefs daily_email_limit 30`.

### Voice messages
- Whisper transcribes the audio
- DeepSeek parses intent: "approve the second one" / "pause Notion" / "what's my best lead today"
- Routes to the matching command

### Long-term memory
Every command and the lead/decision context gets logged. When you later say "the company that was interested last Tuesday", the bot can search history. Implementation: each Telegram message stored in `telegram_history` with embeddings (Supabase pgvector if you set it up, or simple text search if not).

**Output:** updates to leads/outreach_log/meetings tables based on operator commands.

---

## Workflow 8 — Weekly Analytics Report

**Purpose:** Friday afternoon executive summary. Read it on the train home, plan next week.

**Trigger:** Schedule, every Friday at 17:00.

**Nodes:**
1. **Schedule trigger**
2. **Postgres SELECT** aggregates over the past 7 days:
   - Leads discovered, enriched, by industry
   - Sequences sent, by step (1/2/3)
   - Replies received, by classification
   - Meetings booked
   - Top 5 industries by reply rate
   - Top 3 pitch_angle phrasings (by reply rate)
3. **Postgres SELECT** historical data (past 8 weeks) for trend lines
4. **DeepSeek call** — generate an executive summary:
   - What worked well
   - What didn't
   - Recommendations for next week (which industries to push, which pitch angles to retire)
5. **Code node** — generate PDF using `pdfkit` or `puppeteer` from a template (charts + summary text)
6. **Postgres INSERT** into `analytics_snapshots`
7. **Slack post** in `#sales-ops` channel — summary text + PDF attachment + 3 key bullets
8. **Email to owner** (via Gmail) — same content, useful for archive

**Output:** PDF report + Slack post + `analytics_snapshots` row.

---

## State machine summary

```
┌──────────────────────────────────────────────────────────────┐
│                                                              │
│   discovered  ──WF2──►  enriching  ──►  enriched             │
│                                            │                 │
│                                            ▼                 │
│                                       personalizing          │
│                                            │                 │
│                                            ▼                 │
│                                      personalized            │
│                                            │                 │
│                                            ▼ (WF4 dispatch)  │
│                                          sent                │
│                                            │                 │
│                                            ▼ (WF5 reply)     │
│                                          replied             │
│                                            │                 │
│                                            ▼ (WF6 booking)   │
│                                          booked  (terminal)  │
│                                                              │
│   any state ──/pause──►  paused                              │
│   any state ──errors──►  failed (parked, manual review)      │
│                                                              │
└──────────────────────────────────────────────────────────────┘
```

---

## Why these architectural choices

**Why Postgres state instead of in-workflow data?**
- Workflows can crash; Postgres state survives.
- The state machine is auditable: at any point, you can SELECT what's where.
- Multiple workflows can read/write without race conditions (using the `status` field as a claim mechanism).

**Why polling instead of LISTEN/NOTIFY?**
- LISTEN/NOTIFY requires a long-lived connection. n8n schedule triggers are simpler and good enough at 5-min intervals.
- For Premium customer builds, we can swap in LISTEN/NOTIFY for instant pickup if they need <30s latency.

**Why Gmail drafts instead of auto-send?**
- Cold emails sent by automated systems get flagged as spam much more aggressively.
- Compliance: human-in-the-loop reduces legal exposure (CAN-SPAM, GDPR).
- Quality: catches edge cases the LLM gets wrong before the prospect sees it.

**Why DeepSeek as primary?**
- 35x cheaper than GPT-4o for the same JSON-extraction quality.
- Drop-in OpenAI-compatible — switching providers is a credential change.

**Why Telegram for the control panel?**
- You always have your phone; you don't always have your laptop.
- Voice commands close the loop on "I just thought of something" while walking.
- Free, no per-user pricing.

---

## Customization paths

The most common adaptations:

| Need | Where to change |
|---|---|
| Use HubSpot instead of Postgres | Replace WF2/WF3/WF4 Postgres nodes with HubSpot CRM nodes |
| Use Salesforce | Same as above with Salesforce nodes |
| Outbound from Outlook instead of Gmail | Replace Gmail nodes in WF4 with Microsoft Graph |
| WhatsApp instead of LinkedIn | Add WhatsApp Cloud API node in WF4 (requires Meta Business verification) |
| Phone calls (AI SDR) | Add Twilio + voice clone (Bland.ai or VAPI) layer; new workflow not in v1 |
| Custom CRM webhook | WF2 can write to your endpoint via HTTP Request node instead of Postgres |

See `docs/integrations.md` for swap-in workflows for each.
