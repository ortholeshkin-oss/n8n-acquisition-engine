# Setup Guide

Total time: about 30 minutes from zero to your first lead getting drafted.

## What you'll need

1. **n8n instance** — self-hosted (free) or n8n Cloud ($20/mo). Either works.
2. **Postgres database** — Supabase free tier (500MB) is the easiest path. Any Postgres 14+ works.
3. **DeepSeek API key** — sign up at deepseek.com, top up $2 (covers thousands of runs).
4. **Gmail account** — with Gmail API access enabled (free).
5. **Telegram bot** — created via [@BotFather](https://t.me/BotFather) (free).
6. **Slack webhook** — for notifications (free).
7. *Optional:* Cal.com account for booking, Apify account for lead scraping.

## Step 1 — Database

Easiest path: Supabase.

1. Sign up at [supabase.com](https://supabase.com)
2. New project (free tier, name it "acquisition-engine")
3. Once provisioned, go to **SQL Editor**
4. Open `db/schema.sql` from this repo, paste it in, click Run
5. *(Optional)* Open `db/seed.sql`, paste, Run — gives the Telegram bot something to show on day one
6. From **Project Settings → Database**, copy the connection string (URI format). Looks like `postgresql://postgres:[YOUR-PASSWORD]@db.xxxxx.supabase.co:5432/postgres`

Save that connection string somewhere — you'll paste it into n8n credentials in step 4.

## Step 2 — n8n credentials

Open your n8n instance. Go to **Credentials → New Credential** for each:

### Postgres
- Type: PostgreSQL
- Host: `db.xxxxx.supabase.co` (from your connection string)
- Database: `postgres`
- User: `postgres`
- Password: from the connection string
- Port: `5432`
- SSL: `enable` (Supabase requires it)
- Test connection — should be green

### DeepSeek (HTTP Header Auth)
- Type: HTTP Header Auth
- Name: `Authorization`
- Value: `Bearer sk-YOUR_DEEPSEEK_KEY`

### Gmail (OAuth2)
1. Go to [Google Cloud Console](https://console.cloud.google.com), create a project
2. Enable Gmail API
3. Create OAuth 2.0 credentials (Web application)
4. Add `https://your-n8n-instance/rest/oauth2-credential/callback` to redirect URIs (or `http://localhost:5678/...` for local)
5. In n8n: Credentials → Gmail OAuth2 — paste Client ID and Secret, click Sign in
6. The OAuth flow grants n8n access to your Gmail account

### Telegram bot
1. Open [@BotFather](https://t.me/BotFather), `/newbot`, follow prompts
2. Save the bot token
3. In n8n: Credentials → Telegram → paste token

### Slack (Webhook)
1. Go to [api.slack.com/apps](https://api.slack.com/apps), Create New App → From Scratch
2. Add Incoming Webhooks, activate, add to a channel
3. Copy the webhook URL
4. In n8n: Credentials → HTTP Request OR Slack → use webhook URL

### Google Calendar (same as Gmail OAuth, add Calendar API scope)

### *Optional:* Apify
- Sign up at [apify.com](https://apify.com)
- Get API token from Settings → Integrations
- In n8n: Credentials → HTTP Header Auth → `Authorization: Bearer apify_api_xxx`

## Step 3 — Import workflows

For each file in `workflows/`:

1. n8n UI → **Workflows → Add Workflow → Import from File**
2. Select the JSON file
3. After import, open the workflow
4. Replace credential references with the ones you just set up (n8n usually prompts when a node has missing credentials)
5. Save (don't activate yet)

Repeat for all eight workflows.

## Step 4 — Configure environment variables

A few workflows reference env vars or hardcoded values that need your specifics. Open each and update where indicated:

- **Workflow 1 (Discovery):** if using Apify cron mode, set the Actor ID and run inputs
- **Workflow 4 (Dispatcher):** Set the daily email cap (default 20) in the Code node `Quota Check`
- **Workflow 5 (Reply Classifier):** Set the Gmail label name (default `Outbound-Replies`) — make sure this label exists in your Gmail
- **Workflow 7 (Telegram bot):** Set your owner Telegram chat ID (so only you can run commands). Get yours by messaging [@userinfobot](https://t.me/userinfobot)
- **Workflow 8 (Analytics):** Set the Slack channel where you want the weekly report posted

## Step 5 — Activate

Once all credentials are wired, activate each workflow (toggle in top-right of workflow editor). Recommended order:

1. Activate WF7 (Telegram) first — confirm `/stats` works (returns the seed data if you ran seed.sql)
2. Activate WF2, WF3 (the LLM enrichment + personalization) — they'll do nothing until WF1 produces leads
3. Activate WF1 (Discovery) — pick webhook mode, send a test CSV
4. Activate WF4 (Dispatcher) — drafts will appear in your Gmail
5. Activate WF5, WF6, WF8

## Step 6 — Smoke test

The fastest way to verify the system end-to-end:

1. POST a small CSV via `curl`:

```bash
curl -X POST https://your-n8n/webhook/discover \
  -H "Content-Type: application/json" \
  -d '{"urls":["https://stripe.com","https://supabase.com","https://linear.app"]}'
```

2. Within 5 minutes, run `/leads` in your Telegram bot. You should see the 3 companies enriched with fit scores and pitch angles.

3. Within 10 minutes, run `/stats` — `leads_this_week` should show 3.

4. Within 1 hour, check your Gmail Drafts folder. You should have 3 drafted cold emails.

5. Approve one via `/approve <id>` in Telegram. The email sends and `outreach_log.status` becomes `sent`.

If any step fails, check `docs/troubleshooting.md`.

## Common gotchas

- **Supabase connection refused:** the free tier pauses inactive projects after 7 days of no activity. Open the dashboard and resume.
- **Gmail OAuth redirect mismatch:** the redirect URI in Google Cloud must EXACTLY match your n8n instance URL (including http vs https, port, no trailing slash).
- **Telegram bot doesn't reply:** the bot trigger only fires for users in `allowed_chat_ids` (set in Workflow 7). Add yourself.
- **DeepSeek 401 errors:** check the API key starts with `sk-` and you topped up the balance (free tier has zero credit).
- **n8n local URL not accessible from outside:** if you're running n8n on `localhost:5678` and need Gmail / Telegram webhooks to reach it, use [ngrok](https://ngrok.com) free tier to tunnel.

## Self-hosting n8n on Windows (PM2)

If you don't have n8n running yet, the cleanest local setup is PM2:

```powershell
# Install Node 20+ first
npm install -g n8n
npm install -g pm2

# Start n8n with PM2 so it survives reboot
[Environment]::SetEnvironmentVariable("N8N_USER_FOLDER", "D:\n8n-data", "Process")
pm2 start "C:\Users\YOU\AppData\Roaming\npm\node_modules\n8n\bin\n8n" --name n8n --interpreter node
pm2 save
```

For Linux/Mac, just `pm2 start n8n --name n8n` works after `npm install -g n8n`.

Open `http://localhost:5678`, complete setup, you're in.

## Next steps

Once the system is running:
- See `docs/customization.md` for adapting the workflows to your specific stack
- See `docs/integrations.md` for swapping the CRM layer (HubSpot, Salesforce, Pipedrive)
- See `docs/troubleshooting.md` if things break
