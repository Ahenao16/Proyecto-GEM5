#!/usr/bin/env python3
"""plot_e6.py - gráficos de E6 a partir de results/e6_resumen.csv.

Genera en results/e6/graficas/:
  costo_tiempo_n<N>.png        tiempo de GEMM vs. costo (cada punto una config.)
  rend_costo_n<N>.png          GFLOP/s por unidad de costo, por configuración
Uso: python3 scripts/plot_e6.py   (desde la raíz del repo; necesita matplotlib)
"""
import csv
import os
import sys

import matplotlib.pyplot as plt

CSV_FILE = sys.argv[1] if len(sys.argv) > 1 else "results/e6_resumen.csv"
OUT_DIR = sys.argv[2] if len(sys.argv) > 2 else "results/e6/graficas"
os.makedirs(OUT_DIR, exist_ok=True)

with open(CSV_FILE, newline="") as f:
    data = list(csv.DictReader(f))
if not data:
    raise SystemExit("El CSV no contiene datos.")


def etiqueta(r):
    return f"{r['cores']}n/W{r['width']}/VL{r['VL_bits']}"


def guardar(nombre):
    plt.tight_layout()
    plt.savefig(os.path.join(OUT_DIR, nombre), dpi=150)
    plt.close()
    print("Guardado:", os.path.join(OUT_DIR, nombre))


for N in sorted({int(r["N"]) for r in data}):
    g = [r for r in data if int(r["N"]) == N and r["protocol"] == "mesi"
         and int(r["l2_banks"]) == 1] or [r for r in data if int(r["N"]) == N]
    best = min(g, key=lambda r: float(r["time_ms"]))

    # Tiempo vs. costo
    plt.figure(figsize=(6.5, 4.5))
    for r in g:
        x, y = float(r["cost"]), float(r["time_ms"])
        es_mejor = r is best
        plt.scatter(x, y, s=50 if es_mejor else 30,
                    color="tab:blue" if es_mejor else "gray", zorder=3)
        plt.annotate(etiqueta(r), (x, y), textcoords="offset points",
                     xytext=(5, 4), fontsize=7)
    plt.axvline(16, color="gray", ls=":", lw=1)
    plt.axvline(32, color="gray", ls="--", lw=1)
    plt.text(16.3, plt.ylim()[1] * 0.95, "presupuesto 16", fontsize=7, color="gray")
    plt.text(32.3, plt.ylim()[1] * 0.95, "32", fontsize=7, color="gray")
    plt.xlabel("Costo (unidades)")
    plt.ylabel("Tiempo de GEMM, ROI (ms)")
    plt.title(f"E6: tiempo vs. costo, N = {N} (n=núcleos, W=ancho, VL en bits)")
    plt.grid(alpha=0.3)
    plt.xlim(0, 36)
    guardar(f"costo_tiempo_n{N}.png")

    # Rendimiento por costo
    g2 = sorted(g, key=lambda r: float(r["GFLOPs_per_cost"]), reverse=True)
    plt.figure(figsize=(6.5, 4.5))
    vals = [float(r["GFLOPs_per_cost"]) for r in g2]
    cols = ["tab:blue" if i == 0 else "gray" for i in range(len(g2))]
    plt.barh([etiqueta(r) for r in g2][::-1], vals[::-1], color=cols[::-1])
    plt.xlabel("GFLOP/s por unidad de costo")
    plt.title(f"E6: rendimiento/costo, N = {N}")
    plt.grid(axis="x", alpha=0.3)
    guardar(f"rend_costo_n{N}.png")
