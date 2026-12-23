# cheetah-gnssd

GPS on the Pixel 7 Pro without Broadcom's daemons. The receiver, a BCM47765, computes the position
itself; this service boots it, runs its session while someone wants location, and passes the fixes on:

* **GeoClue** reads NMEA from `/run/cheetah-gnss/nmea.sock`, so every application that uses GeoClue
  or the location portal gets GPS.
* **droidloom** (Android applications) reads `org.dmail.Location1` on the system bus.

The receiver has power only while the service has a client, and for 10 seconds after.

The engine (`src/bcm`), the NMEA server and the bus interface come from
[phonewave](https://github.com/denialwm/phonewave)'s `dmail` (MIT), which wrote them for the Pixel 6;
the chip and its firmware are the same. The protocol was worked out by the
[pixel6-mainline-nura](https://github.com/TheNoswad/pixel6-mainline-nura) port. The kernel driver is
`drivers/gnss/bcm47765.c`.

The receiver needs two files of Broadcom's from the phone's own vendor image: see
`nix/pkgs/gnss-firmware.nix`.
