# Blog posts

Posts here publish to https://grepawk.com/blog/<slug> through the finalcut build
([build-blog.mjs](https://github.com/yishengjiang99/finalcut/blob/main/scripts/build-blog.mjs)).
Only `blog/` is published; never copy internal docs in. One post per folder:
`blog/<slug>/index.md`, images next to it.

`npm run lint:blog` runs the same lint finalcut runs (any error fails its deploy): folder slug,
front matter (`title`, `description` 70 to 160 chars, `date`, `product: protune`, `publish: true`),
sentence case headings, no `# ` heading, no em dashes, no AI vocabulary, no internal details
(hosts, secrets, API paths, App Store Connect or TestFlight details), image alt text, local
images under 1.5 MB, video blocks with title and poster. Warnings cover the SEO fields `keyword`
(put it in the title, first paragraph and one `##` heading) and `hero` plus `heroAlt`.

Judgment calls the lint can't make:
- Only facts from the code, docs or live site. Invent no numbers or features.
- Plain, concise words. Say FinalCap, never "Final Cut".
- In the text, link the App Store page (https://apps.apple.com/us/app/protune-ai-camera/id6813991381)
  and one or two related posts on https://grepawk.com/blog. ProTune articles stay canonical at
  https://photo.grepawk.com/articles; link to them, never copy them.
- Set `updated` when you change a published post.
- Videos play inline: use a `video`, `youtube` or `x` block, never a bare link. Upload MP4s
  (H.264, faststart, under 60 MB) with `gh release upload blog-media <file> -R yishengjiang99/finalcut`;
  don't commit them. Add captions (`captions: file.vtt`) or a transcript.
- Commits that add images carry `[skip ci]`, since only `.md` is ignored by the iOS workflows.
- Voiceovers: finalcut's elevenlabs-voiceover.py script runs ElevenLabs TTS on the server so the
  key never leaves it. Never print, log or commit the key.

Publishing: push to `main` with only `blog/**` changed; finalcut's hourly Blog sync deploys it.
Block syntax and examples: https://grepawk.com/blog/reference.
