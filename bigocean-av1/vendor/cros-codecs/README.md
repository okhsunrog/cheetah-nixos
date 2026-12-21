The AV1 bitstream parser of [cros-codecs](https://github.com/chromeos/cros-codecs) 0.0.6
(BSD-3-Clause, see LICENSE). Everything else was removed. Changes to the parser:

- `parse_global_motion_params()` and `setup_past_independence()`: the default global motion
  parameters also cover ALTREF and the sixth parameter (the ranges were exclusive).
- `decode_subexp()`: the last branch returns `subexp_final_bits + mk`, as in the specification.
