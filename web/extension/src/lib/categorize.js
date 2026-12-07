/**
 * Domain → activity category for digital sensing and productivity analytics.
 * Rule-based, deterministic — same classification the timeline shows.
 */

const RULES = [
  [
    "development",
    [
      "github.com",
      "gitlab.com",
      "bitbucket.org",
      "stackoverflow.com",
      "stackexchange.com",
      "developer.mozilla.org",
      "docs.python.org",
      "devdocs.io",
      "npmjs.com",
      "pypi.org",
      "crates.io",
      "hub.docker.com",
      "vercel.app",
      "vercel.com",
      "netlify.com",
      "railway.app",
      "fly.io",
      "localhost",
      "127.0.0.1",
      "codepen.io",
      "codesandbox.io",
      "replit.com",
      "huggingface.co",
      "colab.research.google.com",
      "kaggle.com",
      "linear.app",
      "jira.atlassian.com",
      "atlassian.net",
    ],
  ],
  [
    "research",
    [
      "scholar.google.com",
      "arxiv.org",
      "pubmed.ncbi.nlm.nih.gov",
      "wikipedia.org",
      "sciencedirect.com",
      "springer.com",
      "nature.com",
      "researchgate.net",
      "semanticscholar.org",
      "jstor.org",
      "ieee.org",
      "acm.org",
      "doaj.org",
      "crossref.org",
      "openlibrary.org",
      "perplexity.ai",
      "consensus.app",
      "elicit.com",
      "docs.google.com",
      "notion.so",
      "overleaf.com",
      "medium.com",
      "substack.com",
    ],
  ],
  [
    "communication",
    [
      "mail.google.com",
      "gmail.com",
      "outlook.com",
      "outlook.live.com",
      "slack.com",
      "discord.com",
      "discordapp.com",
      "teams.microsoft.com",
      "zoom.us",
      "meet.google.com",
      "web.whatsapp.com",
      "telegram.org",
      "web.telegram.org",
      "messenger.com",
      "proton.me",
      "protonmail.com",
    ],
  ],
  [
    "social",
    [
      "twitter.com",
      "x.com",
      "facebook.com",
      "instagram.com",
      "tiktok.com",
      "reddit.com",
      "linkedin.com",
      "mastodon.social",
      "bsky.app",
      "threads.net",
      "snapchat.com",
      "pinterest.com",
      "tumblr.com",
    ],
  ],
  [
    "entertainment",
    [
      "youtube.com",
      "youtu.be",
      "netflix.com",
      "twitch.tv",
      "spotify.com",
      "music.youtube.com",
      "hulu.com",
      "disneyplus.com",
      "primevideo.com",
      "crunchyroll.com",
      "vimeo.com",
      "soundcloud.com",
      "steam.com",
      "steampowered.com",
      "epicgames.com",
      "chess.com",
      "lichess.org",
    ],
  ],
  [
    "news",
    [
      "news.ycombinator.com",
      "bbc.com",
      "bbc.co.uk",
      "cnn.com",
      "nytimes.com",
      "theguardian.com",
      "reuters.com",
      "apnews.com",
      "bloomberg.com",
      "wsj.com",
      "washingtonpost.com",
      "techcrunch.com",
      "theverge.com",
      "arstechnica.com",
      "wired.com",
    ],
  ],
  [
    "shopping",
    [
      "amazon.com",
      "ebay.com",
      "etsy.com",
      "aliexpress.com",
      "shopify.com",
      "walmart.com",
      "bestbuy.com",
      "target.com",
      "ikea.com",
      "paypal.com",
      "stripe.com",
      "newegg.com",
    ],
  ],
  [
    "productivity",
    [
      "calendar.google.com",
      "drive.google.com",
      "dropbox.com",
      "office.com",
      "microsoft365.com",
      "icloud.com",
      "trello.com",
      "asana.com",
      "todoist.com",
      "evernote.com",
      "figma.com",
      "canva.com",
      "miro.com",
      "github.dev",
      "vscode.dev",
      "chatgpt.com",
      "chat.openai.com",
      "claude.ai",
      "gemini.google.com",
      "docs.thothcraft.com",
      "hub.thothcraft.com",
      "thothcraft.com",
    ],
  ],
];

const CATEGORY_LABELS = {
  development: "Developing",
  research: "Researching",
  communication: "Communicating",
  social: "On social media",
  entertainment: "Entertainment",
  news: "Reading the news",
  shopping: "Shopping",
  productivity: "Working",
  other: "Browsing",
};

export function hostOf(url) {
  try {
    const { protocol, hostname } = new URL(url);
    if (protocol !== "http:" && protocol !== "https:") return "";
    return hostname.replace(/^www\./, "").toLowerCase();
  } catch {
    return "";
  }
}

export function categorizeDomain(host) {
  const h = (host || "").replace(/^www\./, "").toLowerCase();
  if (!h) return "other";
  for (const [category, domains] of RULES) {
    for (const domain of domains) {
      if (h === domain || h.endsWith(`.${domain}`)) return category;
    }
  }
  return "other";
}

export function categoryLabel(category) {
  return CATEGORY_LABELS[category] || CATEGORY_LABELS.other;
}

export const CATEGORIES = Object.keys(CATEGORY_LABELS);
