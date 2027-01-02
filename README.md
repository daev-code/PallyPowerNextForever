# PallyPower Next Blessing (WoW Forever)

One button, or one key, for
[Aegis: RallyPower](https://github.com/daev-code/Aegis_RallyPower-Forever) that casts the next
blessing you still owe from your assignments, one per click. For the WoW Forever client
(Interface 16001) with that Forever port of RallyPower. Not tested on Blizzard's servers.
Playing on WoW 1.12? Use
[PallyPowerNext](https://github.com/daev-code/PallyPowerNext) instead.

It works through your list in this order: your aura and Righteous Fury, then Greater
Blessings, then individual overrides (per-player assignments). A Greater Blessing waits while
someone in the class is out of range. Hold Shift to cast it anyway.

## Clicks

Clicks only ever cast the step the button shows.

| Click | Does |
|---|---|
| L-click | Casts the shown step |
| Shift L-click | Casts the shown Greater Blessing anyway: past anyone out of range, and over blessings that are still up (refreshes them and upgrades normal ones) |
| R-click | Normal single-target blessing, one player per click: overrides first, then anyone in range who's missing it |
| Shift R-click | Like R-click, but also refreshes blessings that are still up, soonest to run out first |
| Wheel | Picks a step (Personal, each Greater Blessing group, Individual), shown as `2/4`, until the mouse leaves the button |

To use keys, look under Options > Keybindings > AddOns. There's one for each mouse button.

## In combat

The game hides buffs and range from addons during a fight, and only lets a button do what was
prepared before it. So when a fight starts, the button queues what you owe at that moment:

- Each click casts the next step in the queue and starts over at the end. `2/3` shows where
  you are.
- Shift L-click steps through all your Greater Blessings, R-click through the normal blessings
  you owe, Shift R-click through everyone's.
- A click counts even if the cast fails (out of range, global cooldown). Use the wheel to go
  back a step.
- Someone who loses a blessing during the fight isn't added until it's over. Dead players are
  skipped.
- A Greater Blessing targets the player for a moment and then gives you your target back. That
  can interrupt your auto-attack.

## The button

It sits on RallyPower's buff bar and moves, scales and hides with it.

```
Applied (6)  Missing (2)  OOR (3)
[class][blessing] G. Might - Paladin   6:22
> Kael  6:22                                  OK
  Brom  missing                               OOR
R-click: Might -> Brom
```

- **Top line:** totals for everyone you bless.
- **Header:** the step the next click is for and its time left.
- **List:** who the click affects, with your blessing's time left and whether a cast can reach
  them. `>` marks who the next click is cast on.
- **Click line:** when an L-click can't do anything, what an R-click would cast instead. Hold
  Shift to see what the Shift-clicks would cast.

Red means something is missing, yellow means a time is unknown or under 5 minutes, green
means all is well.

## Settings

In the "PallyPower Next" section at the bottom of the Buttons tab in RallyPower's options
window. Hover a setting to see what it does. The Help button there repeats all of this.

| Setting | Default | What it does |
|---|---|---|
| Collapsed bar | On | Hides RallyPower's own buttons until you hover the "Rally Buffs" title. The bar stays folded in combat |
| Below layout | On | Puts this button under the title and makes the bar grow upwards |
| Out-of-combat opacity | 70% | Fades the bar out of combat. Fully visible in combat and on mouseover |
| Other blessing types in the tooltip | Off | Also lists each player's other blessings in the tooltip |
| Include pets | On | Counts pets that have a blessing assigned |

`/ppnext` shows or hides the button (also `show`, `hide`, `options` and `help`).

## Differences from the 1.12 version

- Combat works as described above. On 1.12 every click works out the next blessing live.
- No line-of-sight check: this client has none.
- Greater Blessings use the normal blessing's range (30 yd), because the client doesn't give
  theirs. Between 30 and 40 yd, use Shift.
- Time left comes from the buffs themselves, and known times survive a reload.
- Works with Aegis: RallyPower only, not PallyPowerTW.

## Install

Add `https://github.com/daev-code/PallyPowerNextForever` to your launcher, or `git clone` it
into `Interface\AddOns`. Leave the `.git` folder in place: launchers that install from git need
it to pull updates.

You can also copy the folder to `Interface\AddOns\PallyPowerNextForever` yourself, but then
you'll need to update it yourself too.

## Credits

Builds on [Aegis: RallyPower](https://github.com/Torchlite-bit/Aegis_RallyPower) by Subtilizer
(Torchlite), which carries the engine of
[PallyPowerTW](https://github.com/ShikawaLePaladin/PallyPowerTW) and the original PallyPower.
