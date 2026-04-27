# Customization Guide

The eight workflows ship as a generic foundation. Real-world deployments need tweaks. This document covers the most common adjustments — what to change, where to change it, and how to test the change.

## Tuning the ICP fit score

The default scoring (in Workflow 2's DeepSeek prompt) is calibrated for "B2B SaaS targeting 50-1000 employee companies with recent Series A or B funding". Almost certainly wrong for your business.

**Where to change:** `workflows/02-lead-enrichment.json` — the `DeepSeek Enrich` node, prompt field.

**What to change:** the prompt section that defines the scoring rubric. Swap in your ICP definition. Examples:

- E-commerce agency targeting Shopify stores: "Score 10 if Shopify-powered, has between 100 and 5000 SKUs, and shows recent traffic growth signals"
- DevTools selling to SREs: "Score 10 if engineering team >20 people, uses Kubernetes (look for k8s mentions in /careers), and has a status page"
- Real estate VA service targeting agents: "Score 10 if independent broker with their own website, has at least one testimonial, and shows recent listings"

**How to test:** run 5 manual companies you know well through the workflow. Spot-check the scores. Iterate the prompt until they match your judgment.

## Adjusting the message tone

The default tone is "casual professional" — fits most B2B sales contexts but might be wrong for your industry.

**Where to change:** `workflows/03-personalization.json` — each of the four DeepSeek calls has a system prompt. Look for lines like "Tone: friendly and direct, no exclamation marks, no jargon."

**Common alternatives:**
- **Formal / enterprise:** "Tone: formal, third-person where natural, use full company name on first reference"
- **Founder-to-founder:** "Tone: casual peer-to-peer, first-person, can use 'we' to refer to your team, can mention specific work the prospect's company did"
- **Technical:** "Tone: skip pleasantries, lead with the technical problem, assume the reader is a senior engineer"

**Important:** you also need to update the example outputs in the prompt (few-shot examples) to match the new tone. The model leans heavily on those.

## Changing the number of follow-ups

Default is 3 follow-up messages (initial, day-4, day-8). For some industries, more touches work better.

**Where to change:**
- `workflows/03-personalization.json` — add or remove DeepSeek call nodes
- `db/schema.sql` — extend `outreach_sequences` table with more email_4_subject, email_4_body columns (and run a migration)
- `workflows/04-dispatcher.json` — extend the queue logic to schedule the new touches

**Recommendation:** stay at 3. Open rates above 30% on touch #4 are unicorn territory; most cold sequences die after touch #3.

## Adding a phone call channel

The system is email + LinkedIn (drafts) + Telegram (control). Adding cold calls is non-trivial but doable.

**What you need:**
- Twilio account ($1/mo + $0.013/min)
- Either a voice clone service (ElevenLabs $5+/mo, Bland.ai usage-based, VAPI similar) OR a human SDR who calls
- Compliance check for your jurisdiction (TCPA in the US, GDPR in EU — cold calling has stricter rules than cold email)

**How to wire it in:**
- Add a new column `outreach_log.call_attempted_at`
- Build a new workflow `09-cold-call-agent.json` triggered by `status='sent' AND opened_at IS NULL AND days_since_sent >= 2`
- The workflow generates a script via DeepSeek using the lead's pitch_angle, places the call via Bland.ai, transcribes the result back into `conversations`

This is roughly the scope of a Premium custom build ($1,500-3,000 add-on).

## Replacing DeepSeek with another LLM

DeepSeek is the default because of cost. Sometimes a client wants Claude or GPT-4o specifically (compliance, contractual relationship with OpenAI, etc).

**Where to change:** every DeepSeek HTTP Request node in workflows 2, 3, 5, 6, 8.

**For OpenAI:**
- Swap the URL from `https://api.deepseek.com/v1/chat/completions` to `https://api.openai.com/v1/chat/completions`
- Swap the model from `deepseek-chat` to `gpt-4o-mini` (or `gpt-4o` for higher quality)
- The credential is the same shape (HTTP Header Auth, `Authorization: Bearer sk-...`)
- Cost goes up roughly 10-30x at GPT-4o pricing

**For Claude:**
- URL: `https://api.anthropic.com/v1/messages`
- Different request shape (Anthropic uses `messages` and `system` fields, not the OpenAI-style `messages` array)
- Header: `x-api-key` not `Authorization`
- Add `anthropic-version: 2023-06-01` header
- Recommend you use n8n's native Anthropic node instead of HTTP Request to avoid manual schema work

**For Gemini:** has a generous free tier. URL `https://generativelanguage.googleapis.com/v1beta/models/gemini-2.5-flash:generateContent`. Different request shape again. Use n8n's native Gemini node.

**Mixed strategy (advanced):** use the "AI Orchestrator" pattern from the n8n template library — DeepSeek for high-volume cheap calls (classification, extraction), GPT-4o for high-quality calls (initial cold email subject lines, executive summary), Gemini Flash for free-tier overflow.

## Multi-language outbound

Default workflows write English output. For non-English markets:

**Where to change:** every DeepSeek prompt that produces user-facing text (workflows 3, 5, 6, 8).

**Pattern:** add an instruction like "Output in {language} based on the prospect's signals (company website language, signature language). Default to English if uncertain."

**Where to detect language:** in Workflow 2 enrichment, ask the LLM to add a `detected_language` field. Pass that downstream.

**Watch out for:**
- Subject line conventions vary (German prefers no exclamation, French uses formal "vous" by default)
- Calendar invites need timezone + locale
- Out-of-office detection (workflow 5) needs language-specific patterns

## Adapting for Cyrillic / Czech / non-Latin markets

The n8n template library has Russian-language templates (you can see them in the bundled folder). Two changes:

1. **Reply classifier (WF5)** — add language detection upstream so the DeepSeek prompt receives the language hint
2. **Email body (WF3)** — add an instruction "If the company website is primarily in Czech/Russian/etc, write the email in that language"

DeepSeek handles 30+ languages well. Test with 5-10 sample companies in your target language before scaling.

## Capping spend

The system can process more leads than your sanity allows. Add hard caps to avoid surprise bills.

**Where to change:** `db/schema.sql` — owner_preferences table.

```sql
INSERT INTO owner_preferences (key, value) VALUES
    ('max_enrichments_per_day', '100'::jsonb),
    ('max_total_deepseek_spend_usd_per_month', '20'::jsonb)
ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
```

Then in Workflow 2 (Enrichment), add a check at the top:

```javascript
// Code node: Quota check
const today = new Date().toISOString().slice(0, 10);
const todayCount = await pgQuery(
  "SELECT COUNT(*) FROM leads WHERE enriched_at::date = $1",
  [today]
);
const cap = await pgQuery(
  "SELECT value FROM owner_preferences WHERE key = 'max_enrichments_per_day'"
);
if (todayCount[0].count >= cap[0].value) {
  throw new Error(`Daily enrichment cap of ${cap[0].value} reached`);
}
```

Same pattern for monthly spend (track tokens + cost in outreach_log, sum and check).

## Adding a "first look" filter before LLM enrichment

If you're scraping LinkedIn or Apollo and getting a lot of obvious mismatches (wrong industry, wrong size), add a pre-filter to save LLM costs.

**Where to add:** between Workflow 1 (Discovery) and Workflow 2 (Enrichment).

**Pattern:** a new tiny workflow that runs cheap heuristics on the URL alone:
- Domain parse: skip if `*.gov`, `*.edu`, `*.mil` (probably not your buyer)
- Quick HEAD request: skip if the homepage is <2KB (likely a parked domain)
- Cached blacklist: skip if domain matches a previous `rejected` lead

This costs ~$0 but prunes 20-30% of obviously bad leads before the LLM ever sees them.

## Letting the system auto-send instead of drafting

**This is risky and recommended only for warmed-up sending accounts.**

If you're confident the system is producing high-quality output and you have proper email warm-up, you can skip the human-approval step.

**Where to change:** `workflows/04-dispatcher.json` — replace the "Create Draft" Gmail node with "Send Email", and adjust the status flow so `outreach_log.status` goes directly to `sent` instead of `awaiting_approval`.

**Strongly recommended:** keep human review for the FIRST 50 emails after any prompt change. The LLM occasionally produces something off-tone or factually wrong, and once it goes out you can't unsend.

## Backing up state

Postgres is your ledger. Lose it, lose the system's memory of every lead, every reply, every preference.

**Recommendation:** Supabase has automated daily backups on the Pro plan ($25/mo). On free tier, set up your own pg_dump cron.

For self-hosted Postgres:

```bash
# Daily backup at 2 AM
0 2 * * * pg_dump -h localhost -U postgres acquisition_engine | gzip > /backups/ae-$(date +\%Y\%m\%d).sql.gz
```

Keep 30 days of backups, more if you have storage.
