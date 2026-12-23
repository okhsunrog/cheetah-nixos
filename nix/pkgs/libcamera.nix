# libcamera for the phone's cameras: 0.7.2 with Omamobile's series (packages/libcamera there; its
# README has a line per patch): the gs201-csis receiver, the four sensors, autofocus, exposure, white
# balance, lens shading, noise reduction and tuning for the software ISP, which runs on the GPU.
# The series is for 0.7.2. In 0.8.0, nixpkgs' version, the IPA has another name and its own lens
# shading. There is no stable ABI: whatever links it has to be built against this one
# (nixos/camera.nix does that for PipeWire and WirePlumber).
{ lib, libcamera, fetchFromGitLab, libtiff, libjpeg, omamobile }:

let
  dir = "${omamobile}/packages/libcamera";
  # Not libcamera-fix-python3.14-*: the Python bindings aren't built.
  series = lib.filter (n: builtins.match "[0-9]{4}-.*\\.patch" n != null)
    (builtins.attrNames (builtins.readDir dir));
in
assert lib.length series == 57;
(libcamera.override { withTracing = false; }).overrideAttrs (old: {
  version = "0.7.2";
  src = fetchFromGitLab {
    domain = "gitlab.freedesktop.org";
    owner = "camera";
    repo = "libcamera";
    tag = "v0.7.2";
    hash = "sha256-vhFkeT1j2KKm+CVvGrtH5BEYJSEdaX7N7DRdA0a9EWk=";
  };
  patches = map (n: "${dir}/${n}") series;
  # DNG and JPEG files from `cam`
  buildInputs = old.buildInputs ++ [ libtiff libjpeg ];
  # Later -D wins in meson. uvcvideo: USB cameras on the USB-C port.
  mesonFlags = old.mesonFlags ++ [
    "-Dpipelines=simple,uvcvideo"
    "-Dipas=simple"
    "-Dapps-output-dng=enabled"
    "-Dcam-jpeg=enabled"
    "-Dtracing=disabled"
    "-Dpycamera=disabled"
    "-Dlc-compliance=disabled"
  ];
})
