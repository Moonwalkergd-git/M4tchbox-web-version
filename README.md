# M4TCHB0X

Four-player social deduction. Static site (GitHub Pages) plus a Supabase database. Chromebook and browser only.

## Setup
1. At supabase.com, create a free project.
2. Open **SQL Editor > New query**, paste all of `supabase/schema.sql`, press **Run**. No Edge Functions are needed.
3. In **Project Settings**, copy the Project URL and the **publishable** (or legacy `anon`) key. Never use the secret or `service_role` key.
4. Unzip in the Chromebook Files app. On github.com, create a public repository, choose **Add file > Upload files**, and drag in everything *inside* the `M4TCHB0X` folder, so `index.html` is at the top level. Commit.
5. Open `config.js` on GitHub, press the pencil, paste your URL and key, commit.
6. **Settings > Pages > Deploy from a branch > main / (root) > Save**. Wait a few minutes and open the link shown.
7. Press **Create room**, send friends the link and six-character code. All four ready up, then the host starts.

## Troubleshooting
- "Add your Supabase URL": `config.js` is unchanged. Hard refresh with Ctrl+Shift+R.
- "Server error 401": wrong key. "Could not find the function": run `schema.sql` again.
- "Failed to fetch": check the URL, whether the free project is paused, and whether a school network blocks it.
- To reconnect, reopen the link in the same browser. To test alone, use four separate Chrome profiles (tabs share one player).

## Rule decisions
- Eliminating needs one player with strictly the most votes; ties do nothing.
- Mark, save and arrow need you to be close. A missed attempt is not used up.
- Names are hidden during action phases unless revealed by an arrow.

## Differences from the full spec
- Sync is one server call about five times a second, not Supabase Realtime.
- The server limits movement speed, but walls are only checked in the browser, so a modified client could cross them.
- No music, separate effect volume, keybind or display settings. Signs are fixed phrases.
- Art is drawn in code.
