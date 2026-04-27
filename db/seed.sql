-- AI Acquisition Engine — Seed data
-- Run this AFTER schema.sql to load realistic sample data
-- so the Telegram bot and analytics views show something useful out of the box.

-- 5 sample leads at different funnel stages
INSERT INTO leads (company_url, company_name, one_liner, industry, employee_size, funding_stage, buyer_persona, fit_score, pitch_angle, contact_emails, status) VALUES
    ('https://notion.so', 'Notion', 'All-in-one workspace for docs and projects', 'Productivity Software', '1000+', 'series_b_plus', 'Head of IT', 9, 'Help your team automate repetitive workflows across Notion docs', '["sales@notion.so"]'::jsonb, 'personalized'),
    ('https://airtable.com', 'Airtable', 'Cloud-based collaboration with database functionality', 'Database Software', '501-1000', 'series_b_plus', 'VP of Engineering', 8, 'Connect Airtable to the rest of your stack with custom no-code workflows', '["partnerships@airtable.com"]'::jsonb, 'enriched'),
    ('https://stripe.com', 'Stripe', 'Online payment processing for internet businesses', 'FinTech', '1000+', 'public', 'Director of Operations', 9, 'Reconcile Stripe events with your CRM and accounting in real time', '[]'::jsonb, 'sent'),
    ('https://supabase.com', 'Supabase', 'Open-source Firebase alternative', 'Developer Tools', '51-200', 'series_b_plus', 'CTO', 10, 'Build internal tools on top of your Supabase data without writing code', '["hello@supabase.com"]'::jsonb, 'replied'),
    ('https://linear.app', 'Linear', 'Issue tracking tool for software teams', 'Developer Tools', '51-200', 'series_a', 'Engineering Manager', 8, 'Sync Linear with your support inbox to surface customer-reported bugs', '["sales@linear.app"]'::jsonb, 'discovered');

-- A drafted outreach sequence for the personalized one (Notion)
INSERT INTO outreach_sequences (lead_id, email_1_subject, email_1_body, linkedin_dm, email_2_subject, email_2_body, email_3_subject, email_3_body, tokens_used)
SELECT
    id,
    'Quick idea for the Notion ops team',
    E'Hi Notion team,\n\nNoticed you shipped custom AI agents recently. The teams I work with are building n8n workflows that hook those agents into their broader stack — Slack, Gmail, Airtable, you name it.\n\nWould a 15-min walkthrough of three patterns we''ve seen work be useful?\n\nBest,\nAlex',
    'Saw the new AI agents launch. We''ve been wiring those into wider automation stacks via n8n. Open to a quick walkthrough?',
    'Following up — three patterns that hooked Notion agents into wider stacks',
    E'Hi again,\n\nQuick follow-up. Here''s a one-pager covering the three patterns:\n\n1. Slack triage routing through Notion AI\n2. Gmail draft pre-population from Notion docs\n3. Airtable sync via Notion AI agents\n\nWorth 15 minutes?\n\n— Alex',
    'One last note',
    E'Hi,\n\nNo worries if the timing isn''t right. I''ll close this thread but feel free to ping me anytime — happy to share what we''re seeing in the Notion automation space.\n\n— Alex',
    1840
FROM leads WHERE company_url = 'https://notion.so';

-- An outreach log entry showing the email was sent
INSERT INTO outreach_log (lead_id, channel, step, status, sent_to, gmail_draft_id, sent_at)
SELECT id, 'email', 1, 'sent', 'sales@notion.so', 'r-1234567890', NOW() - INTERVAL '2 days'
FROM leads WHERE company_url = 'https://stripe.com';

-- A reply from Supabase classified as 'interested'
INSERT INTO conversations (lead_id, from_email, subject, body_text, classification, confidence, summary, received_at)
SELECT
    id,
    'hello@supabase.com',
    'Re: Internal tools on Supabase data',
    E'Hi Alex,\n\nThis is interesting — we''ve been thinking about exactly this for our internal team. What times work next week? I''m in PST.\n\nBest,\nSupabase team',
    'interested',
    0.94,
    'Supabase team open to a meeting next week, in PST',
    NOW() - INTERVAL '1 day'
FROM leads WHERE company_url = 'https://supabase.com';

-- Sample weekly analytics snapshot
INSERT INTO analytics_snapshots (
    week_starting, leads_discovered, leads_enriched, sequences_drafted,
    emails_sent, replies_received, interested_count, objection_count, booked_count,
    deepseek_cost_usd, summary_text, recommendations
) VALUES (
    DATE_TRUNC('week', NOW())::DATE - INTERVAL '7 days',
    47, 47, 32, 28, 6, 2, 1, 1,
    0.04,
    'Solid first week. Reply rate 21% is well above the 5-8% cold-outbound benchmark. The "internal tools" pitch angle outperformed "automation" 3:1.',
    'Double down on Developer Tools and Productivity Software industries — both showed >25% reply rates. Pause Industrial / Manufacturing leads for now, 0/8 replies.'
);
