# True when a unit starts again by itself after Docker failed its first start at
# boot (issue 140). With `requires` or `bindsTo`, a failed start of another unit
# cancels this one, and Restart does not apply to a unit that never started.
{ lib }:
unit:
let
  docker = "docker.service";
in
lib.elem docker unit.wants
&& lib.elem docker unit.after
&& lib.elem docker unit.partOf
&& unit.requires == [ ]
&& unit.bindsTo == [ ]
# A oneshot unit cannot have Restart=always.
&&
  unit.serviceConfig.Restart
  == (if unit.serviceConfig.Type == "oneshot" then "on-failure" else "always")
&& unit.startLimitIntervalSec == 0
