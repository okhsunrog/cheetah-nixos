# /// script
# requires-python = ">=3.12"
# dependencies = ["matplotlib", "polars"]
# ///
"""Charge cycle report from tools' on-phone telemetry (/root/chg-log/<tag>.csv, 5 s rows).

Usage: uv run tools/chg-report.py logs/chg/full-1211-2322.csv [--out PREFIX]
Prints a table per 10 % of charge (time, battery current and power, input power, how much
of it direct charging, temperatures) and writes PREFIX.png with the curves over time.
"""

import argparse
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt
import polars as pl


def load(path: Path) -> pl.DataFrame:
    df = pl.read_csv(path, infer_schema_length=0)
    num = [c for c in df.columns if c not in ("time", "dc_status", "chg_status")]
    df = df.with_columns([pl.col(c).cast(pl.Float64, strict=False) for c in num])
    t0 = df["uptime"][0]
    return df.with_columns(
        ((pl.col("uptime") - t0) / 60).alias("min"),
        (pl.col("vbat_uv") / 1e6).alias("vbat"),
        (pl.col("ibat_ua") / 1e6).alias("ibat"),
        (pl.col("tbat_dc") / 10).alias("tbat"),
        (pl.col("vbat_uv") * pl.col("ibat_ua") / 1e12).alias("pbat"),
        # input power of the direct charger when it runs, else unknown here (main charger)
        pl.when(pl.col("dc_online") == 1)
        .then(pl.col("dc_vin_uv") * pl.col("dc_iin_ua") / 1e12)
        .otherwise(None)
        .alias("pin_dc"),
        (pl.col("dc_online") == 1).alias("direct"),
        (pl.col("t_pca") / 1000).alias("tpca"),
        (pl.max_horizontal("t_big", "t_mid", "t_little") / 1000).alias("tcpu"),
    )


def table(df: pl.DataFrame) -> None:
    dt = df["uptime"].diff().fill_null(0).clip(0, 30)
    df = df.with_columns(dt.alias("dt"), ((pl.col("cap") // 10) * 10).alias("band"))
    agg = (
        df.group_by("band")
        .agg(
            (pl.col("dt").sum() / 60).alias("minutes"),
            pl.col("ibat").mean().alias("ibat_A"),
            pl.col("pbat").mean().alias("pbat_W"),
            pl.col("pin_dc").mean().alias("pin_dc_W"),
            (pl.col("direct").mean() * 100).alias("direct_%"),
            pl.col("tbat").max().alias("tbat_max"),
            pl.col("tpca").max().alias("tpca_max"),
            pl.col("tcpu").max().alias("tcpu_max"),
        )
        .sort("band")
    )
    with pl.Config(tbl_rows=20, float_precision=2, tbl_width_chars=140):
        print(agg)
    total = df["dt"].sum() / 60
    print(f"total {total:.1f} min, {df['cap'][0]:.0f} -> {df['cap'][-1]:.0f} %")


def plot(df: pl.DataFrame, out: Path) -> None:
    fig, ax = plt.subplots(4, 1, figsize=(12, 13), sharex=True)
    m = df["min"]
    ax[0].plot(m, df["cap"], label="charge %")
    ax[0].set_ylabel("%")
    a2 = ax[0].twinx()
    a2.plot(m, df["vbat"], color="tab:red", label="Vbat")
    a2.set_ylabel("V")
    ax[1].plot(m, df["ibat"], label="battery current (A)")
    ax[1].plot(m, df["cc_ua"] / 1e6, "--", label="limit: battery current (A)")
    ax[1].legend()
    ax[2].plot(m, df["pbat"], label="into battery (W)")
    ax[2].plot(m, df["pin_dc"], label="direct charger input (W)")
    ax[2].legend()
    ax[3].plot(m, df["tbat"], label="battery")
    ax[3].plot(m, df["tpca"], label="PCA9468 die")
    ax[3].plot(m, df["tcpu"], label="CPU max")
    ax[3].set_ylabel("°C")
    ax[3].set_xlabel("minutes")
    ax[3].legend()
    for a in ax:
        a.grid(alpha=0.3)
    fig.tight_layout()
    fig.savefig(out, dpi=110)
    print(f"plot: {out}")


def main() -> None:
    p = argparse.ArgumentParser()
    p.add_argument("csv", type=Path)
    p.add_argument("--out", type=Path)
    a = p.parse_args()
    df = load(a.csv)
    table(df)
    plot(df, a.out or a.csv.with_suffix(".png"))


if __name__ == "__main__":
    main()
