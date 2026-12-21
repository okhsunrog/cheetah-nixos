Tables of the AV1 specification, as little-endian 16-bit words, taken from the Linux drivers
`rockchip_av1_entropymode.c` and `rockchip_av1_filmgrain.c` (BSD-2-Clause, Copyright (c) 2016, Alliance
for Open Media). BigOcean uses the same memory layout.

- `cdf.bin`: `struct av1cdfs` with the default probabilities for the four quantiser ranges
- `ndvc.bin`: `struct mvcdfs`, defaults of the intra block copy vectors
- `gaussian.bin`: `gaussian_sequence`
