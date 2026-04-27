# Integrations Guide

The default system writes everything to its own Postgres tables. Many teams want it synced to their existing CRM instead. This document covers the most common swaps.

## HubSpot

**Pattern:** keep Postgres as the source of truth for the funnel state machine, sync key milestones to HubSpot.

**Required HubSpot setup:**
- Private app with `crm.objects.contacts.write`, `crm.objects.companies.write`, `crm.objects.deals.write` scopes
- API token

**What to sync:**

| Event in our system | HubSpot action |
|---|---|
| `leads.status = enriched` | Create/update HubSpot Company with industry, size, fit_score |
| `outreach_log.status = sent` | Log activity (Email Engagement) on the Company |
| `conversations.classification = interested` | Create HubSpot Deal in "Lead" stage with the lead |
| `meetings.status = booked` | Move Deal to "Meeting Booked" stage, attach the meeting |

**Implementation:** add a new workflow `09-hubspot-sync.json` triggered by Postgres LISTEN/NOTIFY on the relevant rows. Use n8n's native HubSpot node (which handles auth and rate limiting).

**Rate limits to watch:** HubSpot Free has 250 API calls/day, Starter has 40k/day. The sync workflow batches updates every 15 minutes to stay well below.

## Salesforce

**Pattern:** same as HubSpot. Salesforce is more painful because of OAuth refresh tokens and field-level security.

**Required setup:**
- Salesforce Connected App with OAuth + offline access
- Refresh token (n8n stores it; expires after 90 days of inactivity)
- Custom fields on Lead/Account objects (n8n's Salesforce node won't auto-create these — set them up in Salesforce Setup first)

**Recommendation:** map our `leads` to Salesforce `Lead` object initially, convert to `Account` + `Contact` when status moves to `replied`.

For Premium custom builds, I usually skip Salesforce's Lead → Account conversion and just write directly to Account/Contact + Opportunity. Cleaner and avoids Salesforce's lead routing rules from interfering.

## Pipedrive

**Pattern:** simpler than the above two. Pipedrive's API is forgiving.

**Required setup:**
- Pipedrive API token (Personal Settings → API)

**Mapping:**
- `leads` → Pipedrive Persons + Organizations
- Create a Pipedrive Pipeline called "AI Outbound" with stages matching our state machine
- `outreach_log` rows become Pipedrive Activities
- `meetings.status = booked` advances the Deal stage

**Why Pipedrive is easier:** flat object model, no field-level security, generous rate limits (100 req/sec).

## Airtable (lightweight CRM alternative)

If the team uses Airtable as a CRM, this is the easiest sync.

**Setup:**
- Airtable Personal Access Token with read/write scope to specific bases
- Create a base with tables: Leads, Outreach, Replies, Meetings (mirroring our schema)

**Sync pattern:** every Postgres write also fires an Airtable upsert via n8n's Airtable node. Two-way sync gets gnarly (conflict resolution), so I recommend Postgres → Airtable one-way. Edits in Airtable don't flow back.

**Limitation:** Airtable Free is 1000 records per base. Tracks fine for solo operators or small teams; commercial use needs the $20/mo Team plan.

## Notion (lightest weight)

Notion is the worst CRM but the best knowledge base. Use it as a read-only dashboard:

**Setup:**
- Notion integration with read/write access to a specific database
- Database fields matching key columns: Company, Status, Fit Score, Last Touched

**Sync:** weekly job (could fold into Workflow 8) writes a snapshot of the past week's activity to Notion. Owner reviews in Notion, but does NOT edit (edits won't sync back).

## Webhooks (for any custom CRM or internal API)

The most flexible pattern: fire webhooks on state changes, let your existing system consume them.

**Add to Workflow 2/4/5:** at each meaningful state change, add an HTTP Request node that POSTs to your webhook URL with the lead context.

**Webhook payload shape:**

```json
{
  "event": "lead.enriched",
  "timestamp": "2026-04-27T14:30:00Z",
  "lead": {
    "id": 1234,
    "company_url": "https://example.com",
    "company_name": "Example Corp",
    "industry": "FinTech",
    "fit_score": 8,
    "buyer_persona": "VP of Engineering",
    "pitch_angle": "..."
  }
}
```

**Events you might subscribe to:**
- `lead.discovered`
- `lead.enriched`
- `outreach.queued`
- `outreach.sent`
- `reply.received` (with classification)
- `meeting.booked`

This lets your CRM, your internal Slack, your data warehouse, your analytics tool — anything — react to system events without n8n needing to know about them.

## Email warm-up services

Required for new sending domains. The system rate-limits to 20/day already, but inbox reputation matters.

**Recommended:** [Lemwarm](https://lemlist.com/lemwarm) ($30/mo) or [Warmup Inbox](https://warmupinbox.com) ($15/mo).

**How to wire in:** these services run independently of n8n. Just connect your sending Gmail account to them; they exchange test emails with their network to build reputation. Run them for 2-3 weeks before any cold outbound.

## Calendar alternatives

Default uses Google Calendar + Cal.com. Other options:

- **Calendly:** API exists but read-only for free tier; need Pro plan ($16/mo) for write access. Pattern: WF6 generates the response with Calendly link, prospect books on Calendly, you watch Calendly webhooks for booking events.
- **Outlook Calendar:** swap Google Calendar nodes for Microsoft Graph nodes. Same logic, different auth.
- **Cal.com self-hosted:** advanced. Run Cal.com in Docker, point at your Postgres. Removes any external SaaS dependency for booking. Setup is ~30 minutes.

## Slack alternatives

Default uses Slack incoming webhooks. Alternatives:

- **Discord:** swap webhook URL. Same JSON shape mostly works.
- **Microsoft Teams:** use Power Automate webhook or Teams native incoming webhook. Different JSON shape, need to update message format.
- **Email-only notifications:** disable the Slack ping node, the Telegram bot is your primary alert channel.

## Multi-tenant deployments

If you're running the system for multiple clients (SaaS-style), the schema needs a `tenant_id` column added to every table. Then every workflow filters by tenant_id from the Telegram chat or webhook auth.

**This is non-trivial.** It's a Premium custom build ($3,000+) and adds:
- Per-tenant Postgres row-level security policies
- Per-tenant credentials (each client's own Gmail OAuth)
- Per-tenant Telegram bot tokens (each client gets their own bot or one bot routes by chat_id)
- Billing/usage tracking per tenant

Don't try to retrofit multi-tenancy onto a single-tenant install. Start clean.
