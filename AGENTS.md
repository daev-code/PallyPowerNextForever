# AGENTS.md - PallyPowerNextForever

The WoW Forever version of [PallyPowerNext](https://github.com/daev-code/PallyPowerNext), which
is for WoW 1.12 and lives in its own repo. It extends the Forever port of
[Aegis: RallyPower](https://github.com/daev-code/Aegis_RallyPower-Forever). What it does for players
(clicks, combat, settings) is in `README.md`; this file covers internals and how to work on it.

Files: `PallyPowerNextForever.toc`, `PallyPowerNextForever.lua`, `Bindings.xml` (loaded by the
game itself, not listed in the `.toc`), `README.md` (user docs), this file.

## How it works

- Reads the globals of RallyPower's PallyPower engine: `AllPallys` (spellbook slots: `id` =
  Greater, `idsmall` = normal), `AllPallysAuras`, `PallyPower_Assignments`,
  `PallyPower_AuraAssignments`, `GetNormalBlessings`, `CurrentBuffs` (only for who is in the
  group), `PallyPower_CastingSalvationOnTank`, `PALLYPOWER_*BLESSINGDURATION`, and the icon
  tables. It writes `LastCast` / `LastCastPlayer` after a cast, so the bar's timers agree.
- Steps: `collect` builds the work list, the `try*` functions look at one entry and return a
  step (one cast) or a note, and `clickStep` picks the step for a click. The click lines and the
  click itself both use `clickStep`, so they can't disagree. Clicks work on `status.subject`
  (what the button shows).
- Buffs: `look` reads a unit's buffs by name, so Greater and normal versions are told apart.
  Someone with only the normal version is `single`: covered on a plain click. The result stays
  in `known` while buffs can't be read, with confirmed casts added (`noteCast`). When the game
  gives no end time, a blessing that has just appeared gets the full duration, and one with an
  unknown time counts as owed.
- A cast only counts once `UNIT_SPELLCAST_SUCCEEDED` confirms it (`pending`). In combat the
  spell can be hidden; then the first cast within 0.6 s of the click is taken as ours.

## The secure button

- `PPNextButton` is a `SecureActionButtonTemplate` button of type `macro`. Out of combat,
  `PreClick` writes the macro for the step.
- A Greater Blessing cast at a unit token (`[@raid5]`, or the `unit` attribute) lands on the
  caster on this client. `stepMacro` therefore uses `/target`, `/cast` and then
  `/targetlasttarget` or `/cleartarget`. `/stopmacro` in front keeps it from casting when the
  player is gone or dead. Normal blessings work with `[@unit]`.
- `C_Spell.IsSpellInRange` returns nil for Greater Blessings (the normal one is used), and must
  not be called in combat.
- `PLAYER_REGEN_DISABLED` comes just before the lockdown: `enterCombat` writes four queues as
  attributes (`pp-L`, `pp-LS`, `pp-R`, `pp-RS`, S = Shift) and sets `pp-armed`. `COMBAT_CLICK`
  and `COMBAT_WHEEL` are wrapped around the handlers and run as restricted code: no braces, no
  `function`, only what the restricted environment offers. They report to Lua through
  `CallMethod`. They can't see whether a cast worked, so a click always moves on.
- Queue entries hold unit tokens. If the group changes during a fight the tokens can shift; the
  button then shows a warning.
- The bar and the button are protected in combat: no moving, sizing, showing, hiding, scaling
  or `EnableMouse`. Everything is therefore drawn on `PPNextPanel`, a child that isn't secure.
  Never anchor a secure frame to it, or it becomes protected too.

## The bar and the settings

- Collapsed bar: RallyPower's buttons are faded and made click-through rather than hidden,
  because it shows and hides them itself on every update.
- RallyPower's options code is all local, so `addSection` works from outside: see the comment
  above it.
- `PPNext_Settings` (per character) has the same keys as the 1.12 version, plus `pets` and
  `timers` (known times, saved at logout). A missing value means the default.

## Environment

- Client: WoW Forever (Interface 16001), Lua 5.1, with the modern game API. Values can be secret
  in combat: check them with `secret()` before comparing.
- The class spells are the WoW 1.12 ones. Don't assume changes made elsewhere (new seals,
  60-minute blessings).

## Working copy vs repo

Edit the files in this repo, not the game's copy. To test, copy the changed files into the
game's `Interface\AddOns\PallyPowerNextForever` folder and `/reload` in game. Before copying, check
that the game's copy still matches the last commit (for example by comparing hashes), so you
don't overwrite changes made there; if it doesn't, ask first.

The game folder's location is in your local, private instructions. If it isn't there, ask
for it. Never write it into this repo (it's public).

## Rules

- Never edit the addon this extends (`Aegis_RallyPower`). Everything goes in this companion
  addon.
- UI conventions: prefer buttons and settings over slash commands (slash commands only as
  show/hide/toggle shortcuts); muted, darkened status colours.
- Nothing here needs network access; go easy on external APIs.

## Pre-commit checklist

1. Update `README.md` for any user-visible change (settings, clicks, behaviour) and this file
   for internals (hooks, stored values, timing). Don't repeat one in the other.
2. Keep the header comment in the `.lua` in sync with what the code does.
3. This repo has no tests of its own, but the Forever port of RallyPower we keep in a repo of its
   own does: with both repos next to each other, its `tests/test_rallypower.py` also loads this addon.
   Run it, then verify in game (`/reload`, and a full relog when SavedVariables or the `.toc`
   changed). Say in the report what wasn't tested.
4. Copy the changed files into the game folder and test there, then commit code and docs
   together.
5. Don't commit scratch notes, logs or downloaded third-party files. The repo is public:
   keep personal details (names, local paths, account or character names) out of files and
   commit messages, and don't name the specific client, launcher, server or realm this is
   played on. Say "WoW Forever" and link the repo of the addon being extended instead.
6. Use [Conventional Commits](https://www.conventionalcommits.org/) for commit messages
   and PR titles (`feat:`, `fix:`, `docs:`, `refactor:`, `chore:`). See `CONTRIBUTING.md`.
7. Before pushing a change players will notice, bump `## Version:` in the `.toc` once
   per push: minor (1.1.0 -> 1.2.0) when there's a `feat:`, patch (1.1.0 -> 1.1.1) for fixes
   only. Docs-only and other changes players don't notice don't need a bump.
