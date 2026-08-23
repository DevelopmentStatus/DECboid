# DECboid commands

Everything DECboid does in-game is either automatic (chat gets spoken) or one
of two chat commands. Both are typed into the normal chat box, and neither
needs the server to have DECboid installed — the mod is client-side. The one
thing that does travel to other players is the voice you pick for yourself;
see [Yours travels, theirs doesn't](#yours-travels-theirs-doesnt).

| Command | What it does |
| --- | --- |
| `/voice` | Open the voice window — pick a speaker's voice, speed, and pitch. |
| `/voice <name>` | Set your own voice directly, e.g. `/voice wendy`. |
| `/voice speed <n>` | Set your own speaking rate in words per minute (75–600). |
| `/voice pitch <n>` | Set your own pitch (50–250). |
| `/voice list` | Print the nine voice names. |
| `/voice reset` | Drop your own setting and go back to the automatic voice. |
| `/sing` | Open the MoonTunes song picker. |
| `/sing <name>` | Sing the song whose name matches, skipping the picker. |
| `/sing stop` | Cut the current performance short. |

Replies appear as a halo note over your character and in `console.txt`.

---

## Speaking

You don't have to do anything. Once the mod is enabled and
`PZDECtalkBridge.exe` is running, every chat message you or anyone nearby
sends is synthesized and played from that character's position, with the
game's normal distance falloff and wall muffling.

If nothing is speaking, the bridge is almost always the reason — see
[Troubleshooting](#troubleshooting).

## Changing a voice

Each speaker's voice is picked by hashing their username onto one of the nine
DECtalk voices:

    paul  betty  harry  frank  dennis  kit  ursula  rita  wendy

That's stable — a given player always sounds like the same person — but it's
arbitrary, and with nine voices two people you talk to regularly will
eventually collide onto the same one.

### The window

Type `/voice` with no arguments:

```
/voice
```

| Field | |
| --- | --- |
| **Speaker** | Whose voice you're setting. You are first in the list; everyone else you've *heard talk this session* follows. |
| **Voice** | `Automatic (from name)` or one of the nine. |
| **Speed** | Words per minute, 75–600. Default 180. |
| **Pitch** | 50–250. Default 100. |
| **Test** | Speaks a sample line at your own character with the values currently in the fields — including ones you haven't applied yet. |
| **Apply** | Saves. Takes effect on the next thing that speaker says. |
| **Reset** | Clears this speaker's override, back to automatic. |

The fields always show what the selected speaker *currently resolves to*, so
opening the window on someone you've never touched still tells you which voice
they'd speak in. The status line says where that came from — `Set by you`,
`Set by them`, or `Automatic`. Applying values that match the defaults in
every field clears the setting rather than storing a redundant one.

### From chat

Faster if you know what you want, and only ever affects your own voice:

```
/voice frank
```

```
/voice speed 250
```

```
/voice reset
```

Speed and pitch stack with the voice — setting one leaves the others alone.
Out-of-range numbers are clamped, not rejected.

### Yours travels, theirs doesn't

Setting **your own** voice publishes it. Other players hear you as Wendy too —
you don't all have to agree to install a shared config, and the server doesn't
need DECboid at all.

Setting **someone else's** voice is local to you. It changes how *you* hear
them and nobody else, and it wins over whatever they published — if two of
your regulars both hashed onto Paul, give one of them Harry and they stop
sounding like the same person, regardless of what they've chosen for
themselves.

So the resolution order for any speaker is:

1. What you set for them (local, wins)
2. What they set for themselves (published)
3. The hash of their username (the default)

Both kinds are saved in your character's mod data, so they persist across
restarts and belong to that save rather than to the install.

#### How the choice gets across

Every client synthesizes every message itself, so the only thing that can
travel is the *choice*, not the audio. It rides in the local player's mod
data: `transmitModData` sends an `ObjectModData` packet that identifies the
player by online ID, and the server relays it to every client that player is
relevant to — a much wider radius than earshot, so anyone who could hear you
has it.

That's a stock engine packet carrying plain table data, which is what lets
DECboid stay client-side: the server passes it along without needing its own
copy of the mod.

Mod data isn't re-sent on its own, though, so DECboid re-publishes yours when
you load in and again as you talk (at most once a minute). A player who joined
after you, or who walked in from the far side of the map, may hear your first
line in the hashed voice before your choice reaches them.

## Singing

`/sing` opens a dropdown of the bundled MoonTunes songs. Pick one, hit
**Sing**, and the song is performed line by line into say chat.

```
/sing
```

```
/sing daisy
```

`/sing <name>` matches an exact song name first, then a unique partial match.
An ambiguous name opens the picker instead of guessing — picking the wrong
song is a thing you then have to sit through. `/sing stop` ends it early.

Lines are posted one at a time, each waiting for the previous line's audio to
finish. That's required, not a stylistic choice: all of one player's speech
plays through that player's single emitter, so a second line would cut the
first off mid-note. If a line's audio never arrives, the sequencer gives up on
it after 20 seconds and moves to the next one.

Songs go out through the normal say-chat path, so in multiplayer everyone
else's DECboid hears them positionally like anything else you say.

To add songs, edit [songs.txt](../tools/MoonTunes/songs.txt) and re-run the
generator — see [Adding songs](../README.md#adding-songs) in the README.

## Troubleshooting

**Nothing speaks at all.** `PZDECtalkBridge.exe` isn't running, or it isn't
running from its own directory. It needs `DECtalk.dll` *and* `dtalk_us.dic` in
its working directory — DECtalk's startup call fails without the dictionary
sitting next to the exe, not merely on `PATH`. Launch through
`PZTTS/Launch-DECboid.bat` and it's handled for you.

**Chat speaks, but `/sing` skips every line** with `no audio for line N ...
(is the bridge running?)` in console. Same cause: the sequencer waited 20
seconds for audio that never came.

**Someone's speech doesn't play.** Console will say `could not find <name> to
attach speech to` — that speaker isn't a player this client can resolve to a
character, so there's no emitter to play from.

**Every message repeats the first one you heard.** The slot WAVs weren't
generated, or the pool is a single file. Run
`tools\Generate-Slots.ps1` (see the README).

**A voice you set came back after a restart.** Settings live in the
character's mod data — a new character starts with none.

**Someone hears my old voice.** Their client hasn't received your update yet;
it lands next time you speak (re-publishing is throttled to once a minute), or
immediately if you hit Apply again. If they'd set an override on you
themselves, theirs wins and yours will never reach their ears — by design.

**Server MOTD and admin messages are silent.** Deliberate. They're walls of
text with no in-world speaker to attach to.
