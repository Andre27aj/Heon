// Données d'import réalistes (format déjà converti par parseArcSidebar)
module.exports = {
  favorites: [
    { type: 'tab', url: 'https://mail.google.com/mail/u/0/', title: 'Gmail' },
    { type: 'tab', url: 'https://calendar.google.com/', title: 'Agenda' },
    { type: 'tab', url: 'https://www.youtube.com/', title: 'YouTube' },
    { type: 'tab', url: 'https://open.spotify.com/', title: 'Spotify' },
    { type: 'tab', url: 'https://claude.ai/', title: 'Claude' },
    { type: 'tab', url: 'https://web.whatsapp.com/', title: 'WhatsApp' },
    { type: 'tab', url: 'https://github.com/', title: 'GitHub' },
    { type: 'tab', url: 'https://www.notion.so/', title: 'Notion' },
  ],
  spaces: [
    {
      name: 'Perso', emoji: '🏠', color: '#B9A9F0',
      pinned: [
        { type: 'folder', name: 'Projets', children: [
          { type: 'tab', url: 'https://ajoaquim.com/', title: 'ajoaquim.com' },
          { type: 'tab', url: 'https://dash.cloudflare.com/', title: 'Cloudflare' },
          { type: 'tab', url: 'https://vercel.com/dashboard', title: 'Vercel' },
        ] },
        { type: 'tab', url: 'https://www.boursorama.com/', title: 'Boursorama' },
        { type: 'tab', url: 'https://www.reddit.com/r/portugal/', title: 'r/portugal' },
      ],
      today: [
        { type: 'tab', url: 'https://news.ycombinator.com/', title: 'Hacker News' },
        { type: 'tab', url: 'https://www.lemonde.fr/', title: 'Le Monde' },
      ],
    },
    {
      name: 'EFREI', emoji: '🎓', color: '#9CC8F2',
      pinned: [
        { type: 'tab', url: 'https://moodle.efrei.fr/', title: 'Moodle' },
        { type: 'tab', url: 'https://www.myefrei.fr/', title: 'MyEfrei' },
        { type: 'folder', name: 'Cours', children: [
          { type: 'tab', url: 'https://docs.python.org/3/', title: 'Python docs' },
          { type: 'tab', url: 'https://developer.mozilla.org/', title: 'MDN' },
        ] },
      ],
      today: [],
    },
    {
      name: 'Coaching', emoji: '💪', color: '#2F5D50',
      pinned: [
        { type: 'tab', url: 'https://docs.google.com/spreadsheets/', title: 'Programmes clients' },
        { type: 'tab', url: 'https://www.instagram.com/', title: 'Instagram' },
        { type: 'tab', url: 'https://discord.com/channels/@me', title: 'Discord' },
      ],
      today: [{ type: 'tab', url: 'https://stronglifts.com/', title: 'StrongLifts' }],
    },
  ],
};
