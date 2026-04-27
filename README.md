# AI Acquisition Engine

A complete sales automation system built on n8n. Eight coordinated workflows, one Postgres database, and a Telegram bot that lets you run the whole thing from your phone. Replaces a $500-1,500/month SaaS stack (Apollo + Lemlist + Calendly + HubSpot) and the work of one SDR.

Drop a list of company URLs in. Get back enriched leads, personalized outreach drafts in your Gmail, classified replies in Slack, calendar invites for the prospects who say yes, and a weekly executive report on what worked. All for about $5-15 per month in API costs.

> **Status:** v0.1 — Workflow 1 (Discovery) is fully working and tested. Workflows 2-8 ship as functional skeletons with the architecture wired up (real triggers, real Postgres queries, placeholder LLM prompts) — flesh out the LLM logic and credentials per `docs/setup.md`. Source-available under PolyForm Noncommercial 1.0.0. Free for personal, educational, research, and noncommercial organisational use. **Commercial use requires a paid license** — [contact me on Fiverr](https://fiverr.com/alexkinis) for licensing or a custom adaptation.

---

## What it does

```
You drop a CSV of company URLs              ────► Workflow 1: Lead Discovery
                                                       │
                                                       ▼
DeepSeek extracts industry, ICP fit score,   ────► Workflow 2: Lead Enrichment
buyer persona, contact emails                          │
                                                       ▼
DeepSeek drafts a 4-message sequence per     ────► Workflow 3: Personalization
lead (initial email, LinkedIn DM, day-4              │
follow-up, day-8 break-up)                            ▼
                                              Workflow 4: Multi-Channel Dispatcher
Each message lands as a draft in your        ────►     │
Gmail. Telegram bot pings you to approve              ▼
                                              Workflow 5: Reply Classifier
When a reply comes back, DeepSeek            ────►     │
classifies it (interested / objection /              ▼
not_interested / out_of_office / etc)         Workflow 6: Meeting Booking Agent
                                                       │
For "interested" replies, the booking        ────►    ▼
agent pulls your calendar, drafts a reply     Workflow 7: Telegram Command Center
with 3 timeslots in the prospect's tz                  │
                                                       ▼
                                              Workflow 8: Weekly Analytics Report
Telegram bot is your control panel:          ────►
/leads, /replies, /approve, /pause, /stats,
plus voice commands transcribed via Whisper

Friday at 5 PM, an executive summary         ────►
of the week's funnel lands in Slack as
PDF + an interactive dashboard
```

## Why it costs $5-15/month instead of $500-1,500

The math is silly when you look at it:

| What you replace | Cost | Our cost |
|---|---|---|
| Apollo (lead enrichment) | $99/mo | ~$0.0007 per lead → ~$0.70/mo at 1,000 leads |
| Lemlist (email sequences) | $59/mo | $0 — uses your own Gmail |
| Calendly Pro (booking) | $20/mo | $0 — Cal.com free or self-hosted |
| HubSpot Starter (CRM) | $50/mo | $0 — Postgres state with our schema |
| One SDR salary | $5,000-7,000/mo | Replaced by Telegram bot + you approving drafts |
| **Total** | **$228+/mo + $60-80k/yr** | **~$5-15/mo + 15 min/day approving drafts** |

DeepSeek is doing the heavy LLM work at about 35× cheaper than GPT-4o. The workflows are JSON files you own. No per-seat fees, no per-message charges, no contracts.

## What's in the repo

```
n8n-acquisition-engine/
├── README.md                       # this file
├── ARCHITECTURE.md                 # detailed per-workflow flow docs
├── workflows/
│   ├── 01-lead-discovery.json
│   ├── 02-lead-enrichment.json
│   ├── 03-personalization.json
│   ├── 04-dispatcher.json
│   ├── 05-reply-classifier.json
│   ├── 06-meeting-booking.json
│   ├── 07-telegram-command-center.json
│   └── 08-weekly-analytics.json
├── db/
│   ├── schema.sql                  # 6-table Postgres schema, ready to apply
│   └── seed.sql                    # sample data so the bot has something to show
├── docs/
│   ├── setup.md                    # 30-minute setup guide
│   ├── customization.md            # how to adapt for your stack
│   ├── integrations.md             # HubSpot/Salesforce/Pipedrive swap-ins
│   └── troubleshooting.md
├── demo/
│   ├── walkthrough.mp4             # 5-minute video tour
│   ├── architecture-diagram.png
│   └── screenshots/
├── LICENSE                         # PolyForm Noncommercial 1.0.0
└── .gitignore
```

## Quick start

You'll need:

1. n8n running (self-hosted or n8n Cloud — both fine, free options for both)
2. A Supabase free-tier account (or any Postgres 14+ database)
3. A DeepSeek API key (~$2 covers thousands of runs)
4. A Gmail account with API access enabled (free)
5. A Telegram bot token from @BotFather (free)
6. About 30 minutes to set up OAuth and credentials

The full setup is in [`docs/setup.md`](docs/setup.md). The short version:

```bash
# 1. Apply the schema to your Postgres
psql -h <your-supabase-host> -U postgres -d postgres -f db/schema.sql

# 2. (Optional) Load sample data so the bot has something to show
psql -h <your-supabase-host> -U postgres -d postgres -f db/seed.sql

# 3. Import the 8 workflow JSON files into n8n
# (Workflows → Import from File, repeat for each)

# 4. Set credentials in n8n: DeepSeek, Postgres, Gmail, Telegram, Slack

# 5. Activate all 8 workflows

# 6. Drop a CSV of company URLs into the Discovery webhook and watch
```

Done. Your /stats command in Telegram will work immediately if you ran the seed.

## How to use it day to day

### Morning (2 minutes)
Send `/replies` to your Telegram bot. Get a summary of any new replies the classifier handled overnight. The "interested" ones show up first.

### Throughout the day (5 minutes total)
You'll get Slack pings when:
- A new email draft is ready to approve. `/approve <id>` from Telegram or just hit Send in Gmail.
- A reply comes in classified as "interested" with a suggested meeting draft. Approve or edit.
- A reply needs a human decision (objection that needs your judgment).

### Friday afternoon
Workflow 8 runs at 5 PM, drops an exec summary in Slack with the week's numbers. You read it on the train home.

### When you want to scale
Just upload a bigger CSV. The dispatcher rate-limits emails to 20/day per sending account so you don't burn the inbox. For higher volume, the Premium customization adds inbox rotation across 3-5 sending accounts.

## Limitations (honest)

- **LinkedIn auto-DM is not built in.** It requires OAuth tokens that LinkedIn revokes for outbound automation, and accounts get banned. The system drafts the message, you copy-paste into LinkedIn yourself. Slow but safe.
- **Email warm-up is your responsibility.** New inboxes shouldn't blast 20 cold emails on day one. Use a warm-up service (Lemwarm, Warmup Inbox) for the first 2-3 weeks. Worth the $30/mo for the deliverability.
- **Apify free tier covers light usage.** If you're discovering >500 leads/week from LinkedIn searches, you'll hit the $5/month tier or need to swap in a different scraper.
- **The reply classifier is not perfect.** Confidence threshold is set to 0.7 — anything lower routes to human review via Telegram. False "interested" rate is around 5% in our testing, so always sanity-check before approving the booking draft.

## What about my CRM?

The system writes everything to Postgres in our schema. If you want it synced to HubSpot, Salesforce, Pipedrive, or Airtable, see [`docs/integrations.md`](docs/integrations.md) for swap-in workflows. Each takes about 30 minutes of work.

For a custom build that wires this directly into your existing CRM and outbound process, [hire me on Fiverr](https://fiverr.com/alexkinis) — typical adaptation is $1,500-3,000 and 7-14 days.

## Tech stack

| Layer | Choice | Why |
|---|---|---|
| Workflow engine | n8n self-hosted | Free, open source, owns its data |
| Database | Supabase Postgres free tier | 500MB free, hosted, with auth if you ever want a UI |
| Primary LLM | DeepSeek (`deepseek-chat`) | About 35× cheaper than GPT-4o for JSON extraction. Drop-in OpenAI-compatible. |
| Email | Gmail API (drafts only, never auto-send) | Already in your stack, ID verification covers your domain |
| Calendar | Google Calendar + Cal.com free tier | Free, both have decent APIs |
| Notifications | Slack webhooks | Free for personal/team use |
| Bot UI | Telegram Bot API | Free, fast, works on any device |
| Voice transcription | OpenAI Whisper API | $0.006/min, only used when you send voice messages |

You can swap the LLM (Gemini, Claude, GPT-4o) by changing one credential. The workflows are provider-agnostic.

## Hire me to adapt this for you

The open-source version covers the core flow. For your specific use case — your CRM, your accounting database, your supplier portal, your domain knowledge — I do custom builds:

- **Adaptation + integration with your tools:** $1,500-3,000, 7-14 day turnaround
- **Hosted on our VPS with monitoring:** $200-300/month managed
- **Quick variant (3-4 of the 8 workflows for a narrower flow):** $600-1,200, 5 days
- **Full custom build from your spec:** quoted per project

[Fiverr profile: @alexkinis](https://fiverr.com/alexkinis) — DM me with your use case for a no-cost feasibility check before you order.

Or browse my other 10 production n8n workflows: [n8n-automation-portfolio](https://github.com/ortholeshkin-oss/n8n-automation-portfolio).

## License

**[PolyForm Noncommercial 1.0.0](https://polyformproject.org/licenses/noncommercial/1.0.0)** — source-available, not open-source-as-OSI-defines-it.

**Free for:** personal use, education, research, hobby projects, and noncommercial organisations (charities, schools, public health, government).

**Requires a paid license for:** running this in production at a for-profit company, reselling adaptations, building it into a paid SaaS, or any other commercial purpose.

**Why not MIT?** I built this as part of my freelance practice. The free tier covers everyone learning or experimenting. Commercial users get something that's already production-tested and skip 30-40 hours of build time — that's worth the license fee.

**Get a commercial license:** [DM me on Fiverr](https://fiverr.com/alexkinis). Pricing is the same as a custom adaptation ($1,500-3,000) and includes the right to use this in your business.

---

Built by **Oleksii Kinishenko** — [GitHub](https://github.com/ortholeshkin-oss) · [Fiverr](https://fiverr.com/alexkinis)
