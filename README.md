# Dress to Spec

Change your spec, change your clothes. Dress to Spec puts on the right
equipment set when you switch spec, and your riding gear when you mount. For
World of Warcraft Forever.

## Set up

1. Save an equipment set for each spec in the Equipment Manager.
2. Save an equipment set with your riding gear.
3. In the riding set, ignore every slot that must not change. Your spec sets
   must not ignore a slot that the riding set uses.
4. Point at a set in the Equipment Manager and click its cog.
5. Select Primary spec, Secondary spec or Riding.
6. Do steps 4 and 5 for each set.

You can also choose the sets in the settings (`/dts options`). Choices are
saved per character. The Riding set is optional.

## What it does

- When you switch spec, the addon puts on the set of the new spec.
- When you mount outside an instance, the addon puts on the riding set. This
  needs a set on your active spec, so there is something to go back to.
- When you dismount, the addon puts on the full set of your active spec. A
  piece you swapped by hand before the ride is replaced.
- When you put on another set yourself while riding, that set stays on for
  the rest of the ride. A set that leaves riding gear on, such as weapons
  alone, does not count.
- When a spec set ignores a slot that the riding set uses, or misses its item
  for that slot, the riding set stays off. The addon could not take that
  riding gear off again. An item in your bank counts as missing.
- The game blocks gear swaps in combat. When you are knocked off your mount
  into a fight, the riding gear stays on until the fight ends.
- A spec without a set leaves your gear alone.
- When you delete a linked set, the addon removes the link. When no set is left
  to go back to after a ride, the riding gear stays on and the addon says so.

Do not use this addon together with another addon that swaps gear on a spec
change or on mounting, such as the EllesmereUI Loadout Manager.

## Commands

- `/dts` - show the linked sets, and why the riding set stays off
- `/dts options` - open the settings (also under Options > AddOns)
