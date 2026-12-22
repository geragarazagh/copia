# Ideas for Copia, 22 December 2026

New functions and better old ones: first what people complain of and ask for, then every candidate, best first. Six are
drafted, each on its own branch from main `f979a2a`.

## What people say

553 posts about Mac clipboard managers were read; 223 of them, from the last twelve months, hold a complaint or a request
and are counted here. Each is in one group, its main one, chosen by reading; the counts are a script's.

Sources: Hacker News 122, V2EX 42, ifun.de 15, MacRumors 13, Product Hunt 8, MPU Talk 7, PopClip forum 7, Setapp 4, App
Store 2, Alfred forum, Keyboard Maestro forum and Digital Trends 1 each. **GitHub issues and Reddit are missing** (collecting
was stopped before them), so the counts lean to developers, and they say what is talked about, not how many people want it.

| Group | Posts |
|---|---|
| Trust: the Accessibility permission, secrets in the history, who can read it | 36 |
| The system's own history: awkward to open, not found, or missing | 26 |
| Copy and paste itself, or Universal Clipboard, fails | 26 |
| Apps too heavy, too many alike, abandoned or broken by an update | 19 |
| The panel: its look, place, size, shortcut | 19 |
| Sync between devices, an iPhone app | 18 |
| Formatting that comes along, text that pastes spoiled | 17 |
| Price and subscriptions | 16 |
| Finding a thing again | 12 |
| Pictures and screenshots | 11 |
| Doing something with what was copied | 7 |
| Several things at once, a queue | 6 |
| Other | 10 |

- **Trust.** «You need it for clipboard managers. There's a whole lot more locked behind that permission than should be.»
  ([HN](https://news.ycombinator.com/item?id=50755595)) Copia's queue already pastes without that permission.
- **The system's history.** «You can open Spotlight with ⌘Space, and within Spotlight open the clipboard manager with ⌘4.»
  ([HN](https://news.ycombinator.com/item?id=49011530)) «I still use Alfred because it's one shortcut directly to the history
  menu.» ([PopClip forum](https://forum.popclip.app/t/feature-suggestion-clipboard-history-menu/3621/14))
- **Failing copies.** «Universal Clipboard works half of the time.» ([HN](https://news.ycombinator.com/item?id=47931272))
  Most of ifun.de's are about [copying on Tahoe](https://www.ifun.de/macos-tahoe-probleme-beim-kopieren-und-einfuegen-haeufen-sich-276779/). The system's, not an app's to mend.
- **Heavy.** «the database keeps growing to >10 GB and RAM usage spikes to 1 GB» ([HN, of Maccy](https://news.ycombinator.com/item?id=49362799)).
  «It was so simple but did everything I wanted.» ([PopClip forum](https://forum.popclip.app/t/feature-suggestion-clipboard-history-menu/3621/10))
- **The panel.** People pull both ways: «paste 这种 ui 太重了» (Paste's interface is too heavy) and, of Maccy's list,
  «对我来说比较乱» (too cluttered for me), both on [one V2EX page](https://www.v2ex.com/t/1251897). No case for a second layout.
- **Sync.** «Still would like a proper Pastebot iOS app.» ([MPU Talk](https://talk.macpowerusers.com/t/pastebot-alternative-no-upgrade-offered-for-previous-version-mas/46263/5))
- **Formatting.** «Countless times I've used the browser address bar to reduce text to plain text.» ([HN](https://news.ycombinator.com/item?id=49918500))
  «text that looks right in the terminal but pastes like garbage» ([HN](https://news.ycombinator.com/item?id=47540678)). A copy from
  OneNote that comes as a picture without its text ([V2EX](https://www.v2ex.com/t/1201250)).
- **Price.** «$39 a year for a clipboard? The world is crazy.» ([MacRumors](https://forums.macrumors.com/threads/2486126/post-34704216))
- **Finding again.** «people weren't just looking for an item, they were looking for a session» ([HN, Paste's
  maker](https://news.ycombinator.com/item?id=48047489)). «历史是存下来了，可我根本找不回来» (the history is kept, but I cannot find things in it
  again, [V2EX](https://www.v2ex.com/t/1219461)). A manager that keeps «a deep link/URI that points to the cursor's current
  location» ([HN](https://news.ycombinator.com/item?id=49829168)).
- **Pictures.** «i have to make 4 steps in order to take a screenshot and paste» ([HN](https://news.ycombinator.com/item?id=49161607)).
- **Actions.** «always the same follow-up steps after copying» ([HN](https://news.ycombinator.com/item?id=47048991)).
- **Several.** «I got tired of manually switching between different apps, copying and pasting various chunks of text, and
  assembling them all together somewhere.» ([HN](https://news.ycombinator.com/item?id=48361054)) «多选是个硬需求» (picking
  several is a must, [V2EX](https://www.v2ex.com/t/1201250)).

What this comes to for Copia: it already answers price, weight, the one shortcut, pictures and picking several. The room left
is in **finding a thing again**, in **getting text out clean**, and in **using what was picked**. The drafts are there.

## Drafted

In the order I would take them. None adds a setting; only the third adds a word to a menu, in a place that was empty. The
pure logic of each was compiled and tested on Linux; no window was compiled or seen. Each commit says what was not compiled
and how to try it.

1. **Found in its place** (`draft/found-in-place`). Esc after a search keeps the found row picked, in the middle of the whole
   list, so what was copied just before and after it is there. *Whom:* anyone who remembers one thing and needs its neighbour;
   weekly. *Cost:* about 40 lines, nothing on screen. *Wrong:* Return after that Esc pastes the found row, not the newest.
2. **Text of a picture as plain text** (`draft/picture-text`). Paste as Plain Text on a copied picture gives the text already
   read in it; for a copy from a spreadsheet or OneNote, the words the app put beside the picture. *Whom:* everybody who copies
   screenshots; several times a week. *Cost:* about 30 lines, a short note in the facts line when there is no text. *Wrong:* a
   misread letter goes unnoticed; a picture just copied may not be read yet, and then it says so.
3. **The page it came from** (`draft/source-page`). Show in Browser (⌘R, where files have Show in Finder) opens the page a text
   was copied from, at those words. *Whom:* anyone who copies from the web; a few times a week. *Cost:* a new file, about 90
   lines, one menu word. *Wrong:* pages behind a sign-in or rewritten since open at their top; other browsers may give no address.
   *Told no before:* a source line in the footer. This is the preview's facts and a menu word instead, nothing in the list.
4. **The wrong keyboard layout** (`draft/search-layout`). A search that finds nothing is read as the same keys on the other
   layouts turned on: «ghbdtn» finds «привет». *Whom:* everybody who types in two alphabets; daily for them. Nobody asked for it
   in the posts. *Cost:* about 90 lines, nothing on screen. *Wrong:* a search that should find nothing now and then finds a thing.
5. **The line that was found** (`draft/found-line`). A found row shows the line that holds the match when the match is deep in
   a long text. *Whom:* anyone who searches; each time the word is not in the title. *Cost:* about 35 lines. *Wrong:* the row looks
   different while searching than in the list.
6. **Picks into the queue** (`draft/queue-picks`). The queue's key ⌃⌥C with rows picked puts them into the queue by their
   numbers. *Whom:* anyone who fills forms from the history; weekly. *Cost:* about 45 lines, no new key. *Wrong:* one key does two
   things, depending on whether something is picked.

Any two merge cleanly or conflict only where both add lines at one place (AGENTS.md; `build` and `test`; the end of
`selection.swift`; one spot in `store.swift`): keep both.

## Next five, not drafted

7. **Words in any order, and the app's name.** «invoice safari» finds a text with both, or one copied from Safari. *Whom:*
   anyone who searches; often. *Cost:* small in SQL, and the time of a key must be measured again. *Wrong:* a phrase with a
   space finds more than it did; the whole phrase must stay first.
8. **Copied files are followed.** A file moved or renamed after copying still pastes; one deleted is dimmed. *Whom:* those who
   tidy Downloads; monthly, but then it saves the day. *Cost:* a bookmark kept with each file. *Wrong:* a bookmark can wake a
   disk that is not there; it must be read off the main thread, and only when needed.
9. **Space shows the picks as they will paste.** With several picked, the preview is the one text they make, in their order.
   *Whom:* those who put texts together; weekly. *Cost:* one more kind of preview. *Wrong:* mixed kinds (text, a file, a picture)
   have no one look, and need a plain rule.
10. **A day's heading picks its day.** A click on the heading picks what is under it; while searching, only what was found.
    «all links of the last half hour at once» was asked on [ifun.de](https://www.ifun.de/clipboard-manager-flowclip-erweitert-maccy-um-warteschlange-274153/). *Whom:* few; monthly. *Cost:* about 15 lines. *Wrong:* a stray
    click picks fifty rows, though Esc lets them go.
11. **The history on one's own Macs, through iCloud.** 18 posts ask for sync of some kind, and it is «later» by the owner's own word. *Cost:* the
    largest of all: merging, deletions, pictures, an Apple entitlement. *Wrong:* it takes the history off the Mac, so it must be
    off until turned on: one setting that is worth it.

## Looked at, lower

12. **⌘⇥'s rule for Return:** on a fresh panel Return pastes the copy before the current one, since ⌘V already gives the
    current. True, but it breaks «the first row is the one», which people see.
13. **The sum of picked numbers** in the facts line, as Numbers shows it. Nice and rare; decimal commas and points are a trap.
14. **Text from a terminal, unwrapped.** Two posts. A text transform, turned down before; only a copy that is surely a wrapped
    paragraph could change that, and nothing on the clipboard says so.
15. **Links without tracking parts.** One post, by the maker of such a tool. Also a transform; removing the wrong part breaks a link. No.
16. **New screenshots put on the clipboard.** Five posts about the shortcut's four keys. It would change the clipboard without a
    copy, against «the clipboard is literally the clipboard». No.
17. **A second layout, another place, themes, groups, own names.** Asked by single people, each against the fewest settings. No.
