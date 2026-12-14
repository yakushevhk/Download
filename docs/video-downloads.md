# Video and audio site downloads

SwiftLoad routes recognized video, audio and social-media pages to [`yt-dlp`](https://github.com/yt-dlp/yt-dlp). This is separate from the native segmented HTTP engine: the page is first resolved by `yt-dlp`, then the media is downloaded with the selected quality, optional subtitles and optional thumbnail.

## Built-in site coverage

SwiftLoad includes routing for 100+ popular domains, including these groups:

| Group | Examples |
| --- | --- |
| Large video platforms | YouTube, YouTube Music, Vimeo, TikTok, Twitch, Dailymotion |
| Social networks and communities | Facebook, Instagram, X/Twitter, Reddit, Pinterest, Tumblr, Imgur, 9GAG, Snapchat Spotlight, Coub, Likee, Weibo, Telegram (`t.me`), Bluesky, LinkedIn, Substack |
| Russian/CIS platforms | VK, VK Video, VK Play, OK.ru/Odnoklassniki, RuTube, Dzen, Mail.ru video, Yandex Video/Music |
| Asian platforms | Bilibili, Niconico, Naver TV, Youku, iQiyi, Tencent Video (`v.qq.com`), Kakao TV, QQ Music |
| Independent video and embedding | Rumble, Odysee/LBRY, BitChute, Streamable, Loom, Wistia, Brightcove |
| Music/audio | SoundCloud, Bandcamp, Mixcloud, Audiomack |
| Archives, news, culture and education | Archive.org, Wikimedia Commons, Arte, BBC, IMDb, TED, Vox/The Verge, Kickstarter, Tubi, ABC, CBC, CNN, CNBC, Fox News, NBC, New York Times, Washington Post, PBS, Le Monde, DW, ZDF, ARD, France.tv, ITV, Channel 4, RaiPlay, NRK, SVT, DR, Yle, RTVE |

The exact extractor behavior still belongs to `yt-dlp`. Some sites can require login, cookies, a region-specific network path, or can temporarily break when the site changes. DRM-protected media is not supported.

## Adding another site or a PeerTube instance

Use **Settings → Integrations → Torrent и видео → Доп. видео-домены через запятую** and add a domain such as:

```text
videos.example.org, peertube.example.com
```

Subdomains are matched automatically, so `videos.example.org` also covers `media.videos.example.org`. You can paste a full URL there too; SwiftLoad keeps only its host. This is especially useful for self-hosted PeerTube, MediaCMS, corporate video portals and other less common `yt-dlp`-compatible sites.

## Authenticated or cookie-protected videos

When a site requires authorization, open **Add Download** and provide request headers, one per line:

```text
Cookie: sessionid=example; other_cookie=example
Referer: https://example.com/watch/123
```

These headers are forwarded to `yt-dlp` both when downloading the video and when resolving a direct-playback stream through stdin configuration rather than visible command-line arguments. They are stored locally in the download metadata with user-only file permissions, and API list responses redact their values. Treat cookies like passwords and avoid using them on shared machines.

## Quality, subtitles and thumbnails

The video format selector is in **Settings → Integrations → Torrent и видео**:

- best quality;
- up to 1080p;
- up to 720p;
- audio only.

Optional switches download subtitles and thumbnails where the site provides them. `ffmpeg` is required when separate video/audio streams have to be merged or when a selected output needs conversion.

## Direct playback

For supported video pages, **Смотреть** can resolve a direct media URL through `yt-dlp -g` and play it in the built-in player without waiting for the download to finish. Direct playback prefers MP4 with both video and audio when available and falls back to the best playable representation.

## Troubleshooting

1. Update `yt-dlp` first: `brew upgrade yt-dlp`.
2. Check whether the exact URL works in Terminal: `yt-dlp --no-playlist "URL"`.
3. If the site asks for login, add a `Cookie` header as described above.
4. If the domain is missing from SwiftLoad's built-in list, add it as an additional video domain.
5. If `yt-dlp` itself reports `Unsupported URL`, the site is not currently supported by the upstream extractor.
