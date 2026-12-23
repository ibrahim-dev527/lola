// Serves the public sign-up page with the class name in the link preview (WhatsApp, Telegram, etc.).
// The page itself is join.html; this only adds the title and preview tags, then returns it.
const API = 'https://ovjwgfvjzsdvwedfnmny.supabase.co/functions/v1/lola-api';
const KEY = 'sb_publishable_oLemIrYM5rKkTTOysqCPAg_hgYREYRE'; // public by design
const esc = s => String(s).replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));

module.exports = async (req, res) => {
  const slug = String((req.query && req.query.slug) || '').toLowerCase();
  const host = req.headers['x-forwarded-host'] || req.headers.host || 'lola-dun.vercel.app';
  const origin = `https://${host}`;
  const valid = /^[a-z0-9][a-z0-9-]{2,79}$/.test(slug);
  let name = '';
  if (valid) {
    try {
      const r = await fetch(API, { method: 'POST', headers: { 'Content-Type': 'application/json', apikey: KEY }, body: JSON.stringify({ action: 'join_info', token: slug }) });
      const j = await r.json();
      if (r.status === 200 && j.name) name = String(j.name).slice(0, 80);
    } catch (e) { /* preview falls back to a generic title */ }
  }
  try {
    const page = await fetch(`${origin}/join.html`);
    if (!page.ok) throw new Error('page');
    let html = await page.text();
    const title = name ? `Join ${name}` : 'Join your class list';
    const desc = name ? `${name}: just your name and number. Takes 10 seconds.` : 'Just your name and number. Takes 10 seconds.';
    const tags = `<title>${esc(title)}</title>
<meta property="og:type" content="website"><meta property="og:title" content="${esc(title)}"><meta property="og:description" content="${esc(desc)}">
<meta property="og:image" content="${origin}/join-og.png"><meta property="og:image:width" content="1200"><meta property="og:image:height" content="630">
<meta name="twitter:card" content="summary_large_image"><meta name="twitter:title" content="${esc(title)}"><meta name="twitter:description" content="${esc(desc)}"><meta name="twitter:image" content="${origin}/join-og.png">`;
    html = html.replace(/<title>[\s\S]*?<\/title>/, () => tags);
    res.setHeader('Content-Type', 'text/html; charset=utf-8');
    res.setHeader('Cache-Control', 'public, s-maxage=60, stale-while-revalidate=300');
    res.status(200).send(html);
  } catch (e) {
    res.redirect(302, `/join.html?c=${encodeURIComponent(slug)}`);
  }
};
