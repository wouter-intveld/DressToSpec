# Dress to Spec

Change your spec, change your clothes. Dress to Spec puts on the right
equipment set when you switch spec, and your riding gear when you mount. For
World of Warcraft Forever.

## Set up

1. Save an equipment set for each spec in the Equipment Manager.
2. Save an equipment set with your riding gear.
3. In the riding set, ignore every slot that must not change.
4. Point at a set in the Equipment Manager and click its cog.
5. Select Primary spec, Secondary spec or Riding.
6. Do steps 4 and 5 for each set.

You can also choose the sets in the settings (`/dts options`). Choices are
saved per character. The Riding set is optional. When you choose a set that
belongs on now, the addon puts it on at once.

## What it does

- When you switch spec, the addon puts on the set of the new spec.
- When you mount outside an instance, the addon puts on the riding set. This
  needs a set on your active spec, so there is something to go back to.
- When you dismount, the addon puts on the full set of your active spec. A
  piece you swapped by hand before the ride is replaced.
- When you put on another set yourself while riding, that set stays on, also
  after you dismount. Your spec set comes back at the next spec switch or
  after the next ride. A set that leaves riding gear on, such as weapons
  alone, does not count.
- When the spec set cannot fill a slot that the riding set used, you get back
  what you wore there before the ride. This happens when the spec set ignores
  the slot, or when its item is in your bank or gone. When you wore nothing
  there, or no longer carry the item, the riding gear goes to your bags. With
  full bags, the riding gear stays on and the addon says so.
- The game blocks gear swaps in combat. When you are knocked off your mount
  into a fight, the riding gear stays on until the fight ends.
- A spec without a set leaves your gear alone.
- When you delete a linked set, the addon removes the link.

Do not use this addon together with another addon that swaps gear on a spec
change or on mounting, such as the EllesmereUI Loadout Manager.

## Commands

- `/dts` - show the linked sets, and why the riding set stays off
- `/dts options` - open the settings (also under Options > AddOns), not in combat
