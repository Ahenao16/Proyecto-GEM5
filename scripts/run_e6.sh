#!/usr/bin/env bash
# run_e6.sh - E6: exploración bajo presupuesto. GEMM con SVE + pthreads
# (src/gemm_e6.c) en varias combinaciones de núcleos, ancho y VL con
# costo <= 32 (Costo = núcleos x (ancho/2 + VL/128)).
#
# Ejecutar DENTRO del contenedor, desde la raíz del repositorio:
#     ./scripts/run_e6.sh
#
# Variables opcionales:
#     SIZES="128"          tamaños N (sensibilidad: SIZES=256)
#     CONFIGS="n:w:vl ..." configuraciones núcleos:ancho:VL(bits)
#     PROTOS="mesi"        protocolos Ruby (mesi y/o moesi)
#     L2BANKS=1            bancos de L2: 1 o "cores" (tantos como núcleos)
#     BUDGET=32            presupuesto máximo (rechaza configs que lo excedan)
#     JOBS=4               corridas en paralelo
#     FORCE=1              repetir aunque la corrida ya exista
#
# Prueba rápida:
#     SIZES=16 CONFIGS="1:2:128 2:2:256" ./scripts/run_e6.sh
#
# Salida:
#     results/e6/<protocolo>_n<N>_c<núcleos>_w<ancho>_vl<VL>[_b<bancos>]/
#     results/e6.csv          métricas de cada corrida (ROI)
#     results/e6_resumen.csv  costo, tiempo, GFLOP/s y rendimiento/costo

set -u
cd "$(dirname "${BASH_SOURCE[0]}")/.."

for v in GEM5_MESI GEM5_MOESI GEM5_CONFIGS CC_ARM M5_INC M5_LIB; do
    if [[ -z "${!v:-}" ]]; then
        echo "Error: la variable $v no está definida. ¿Estás dentro del contenedor?" >&2
        exit 1
    fi
done

# Costos: 6, 12, 12, 12, 12, 16, 16, 16, 20, 20, 24, 24, 32, 32
DEFAULT_CONFIGS="1:4:512 1:8:1024 2:4:512 4:2:256 8:1:128 2:8:512 4:4:256 8:2:128 \
2:4:1024 4:2:512 4:4:512 8:2:256 4:8:512 8:4:256"

SIZES=${SIZES:-"128"}
CONFIGS=${CONFIGS:-$DEFAULT_CONFIGS}
PROTOS=${PROTOS:-"mesi"}
L2BANKS=${L2BANKS:-1}
BUDGET=${BUDGET:-32}
JOBS=${JOBS:-4}
FORCE=${FORCE:-0}

OUT=results/e6
SE="$GEM5_CONFIGS/deprecated/example/se.py"

proto_bin() {
    case "$1" in
        mesi)  echo "$GEM5_MESI" ;;
        moesi) echo "$GEM5_MOESI" ;;
        *)     echo "Protocolo desconocido: $1" >&2; return 1 ;;
    esac
}

# costo en medias unidades para usar aritmética entera: 2*costo = n*(w + VL/64)
cost2() { local n=$1 w=$2 vl=$3; echo $(( n * (w + vl / 64) )); }

for p in $PROTOS; do proto_bin "$p" >/dev/null || exit 1; done
if ! [[ "$L2BANKS" == cores || "$L2BANKS" =~ ^(1|2|4|8|16)$ ]]; then
    echo "L2BANKS inválido: $L2BANKS" >&2; exit 1
fi
for cfg in $CONFIGS; do
    if ! [[ "$cfg" =~ ^([1-9][0-9]*):(1|2|4|8):(128|256|512|1024|2048)$ ]]; then
        echo "Configuración inválida: $cfg (formato núcleos:ancho:VL)" >&2; exit 1
    fi
    IFS=: read -r n w vl <<< "$cfg"
    c2=$(cost2 "$n" "$w" "$vl")
    if (( c2 > 2 * BUDGET )); then
        echo "Configuración $cfg cuesta $(( c2 / 2 )).$(( c2 % 2 * 5 )), excede el presupuesto de $BUDGET" >&2
        exit 1
    fi
done

echo "Compilando src/gemm_e6.c ..."
"$CC_ARM" -O3 -march=armv8-a+sve -static -pthread \
    src/gemm_e6.c -o gemm_e6 \
    -I"$M5_INC" -L"$M5_LIB" -lm5 -lm \
    || { echo "Error de compilación" >&2; exit 1; }

mkdir -p "$OUT"
STATUS="$OUT/.status"
: > "$STATUS"

run_one() {
    local proto=$1 N=$2 n=$3 w=$4 vl=$5
    local b=$L2BANKS
    [[ $b == cores ]] && b=$n
    local d="$OUT/${proto}_n${N}_c${n}_w${w}_vl${vl}"
    (( b > 1 )) && d="${d}_b${b}"

    if [[ $FORCE != 1 && -f "$d/run.log" ]] \
        && grep -q "Exiting @ tick" "$d/run.log" \
        && grep -q "Resultado correcto" "$d/run.log"; then
        echo "[ya existe] $d"
        echo "ok $d" >> "$STATUS"
        return 0
    fi
    mkdir -p "$d"
    echo "[corriendo] $d"

    "$(proto_bin "$proto")" -d "$d" "$SE" \
        --ruby \
        -n "$n" \
        --num-l2caches="$b" \
        --cpu-type=O3CPU \
        -P "system.cpu[:].fetchWidth=$w" \
        -P "system.cpu[:].decodeWidth=$w" \
        -P "system.cpu[:].renameWidth=$w" \
        -P "system.cpu[:].issueWidth=$w" \
        -P "system.cpu[:].commitWidth=$w" \
        -P "system.cpu[:].isa[:].sve_vl_se=$(( vl / 128 ))" \
        -c gemm_e6 \
        -o "$N $n" \
        > "$d/run.log" 2>&1

    if grep -q "Resultado correcto" "$d/run.log" \
        && grep -q "Exiting @ tick" "$d/run.log"; then
        echo "[ok]        $d"
        echo "ok $d" >> "$STATUS"
    else
        echo "[FALLO]     $d (ver $d/run.log)"
        echo "fallo $d" >> "$STATUS"
    fi
}

for N in $SIZES; do
    for proto in $PROTOS; do
        for cfg in $CONFIGS; do
            IFS=: read -r n w vl <<< "$cfg"
            run_one "$proto" "$N" "$n" "$w" "$vl" &
            while (( $(jobs -rp | wc -l) >= JOBS )); do wait -n || true; done
        done
    done
done
wait

echo
echo "Generando resumen..."
L2RX='^system\.ruby\.l2_cntrl[0-9]+\.L2cache\.m_demand_misses$'
python3 scripts/parse_stats.py "$OUT" --extra "$L2RX" > results/e6.csv || exit 1

# Resumen: costo, tiempo, GFLOP/s (2N^3 operaciones), rendimiento/costo y
# speedup frente a la línea base de E1 (O3 escalar, 1 núcleo, mismo N y protocolo).
python3 - results/e6.csv results/e6_resumen.csv "$L2RX" "$BUDGET" <<'PY'
import csv, re, sys
from pathlib import Path

src, dst, l2rx, budget = sys.argv[1], sys.argv[2], sys.argv[3], float(sys.argv[4])
rows = list(csv.DictReader(open(src, newline="")))

def e1_base_ms(proto, n):
    """Tiempo de la ROI de E1 (O3 escalar, 1 núcleo) si existe."""
    f = Path(f"results/e1/{proto}_n{n}_o3/stats.txt")
    if not f.exists():
        return None
    for line in open(f, errors="replace"):
        if line.startswith("simTicks"):
            return float(line.split()[1]) / 1e9
    return None

out = []
for r in rows:
    m = re.fullmatch(r"c(\d+)_w(\d+)_vl(\d+)(?:_b(\d+))?", r["tag"])
    if not m or not r["simTicks"]:
        continue
    cores, w, vl = int(m.group(1)), int(m.group(2)), int(m.group(3))
    banks = int(m.group(4) or 1)
    N = int(r["N"])
    cost = cores * (w / 2 + vl / 128)
    t_ms = float(r["simTicks"]) / 1e9
    gflops = 2 * N**3 / (t_ms / 1e3) / 1e9
    base = e1_base_ms(r["protocol"], N)
    out.append({
        "protocol": r["protocol"], "N": N, "cores": cores, "width": w,
        "VL_bits": vl, "l2_banks": banks, "cost": cost,
        "time_ms": round(t_ms, 4),
        "GFLOPs": round(gflops, 3),
        "GFLOPs_per_cost": round(gflops / cost, 4),
        "speedup_vs_E1": round(base / t_ms, 2) if base else "",
        "IPC": r["IPC"], "L1_misses": r["L1_misses"],
        "L1_miss_lat_mean": r["L1_miss_lat_mean"],
        "L2_misses": r.get("extra:" + l2rx, ""),
    })

out.sort(key=lambda r: (r["protocol"], r["N"], r["l2_banks"] > 1, r["time_ms"]))
fields = list(out[0].keys()) if out else []
with open(dst, "w", newline="") as f:
    w = csv.DictWriter(f, fieldnames=fields)
    w.writeheader()
    w.writerows(out)

groups = {}
for r in out:
    groups.setdefault((r["protocol"], r["N"], r["l2_banks"] > 1), []).append(r)

for (proto, N, banked), g in groups.items():
    l2 = "L2 con n bancos" if banked else "L2 de 1 banco"
    print(f"\n=== {proto.upper()}  N={N}  {l2}  (ordenado por tiempo) ===")
    print(f"{'núcl':>4} {'ancho':>5} {'VL':>5} {'costo':>6} {'tiempo(ms)':>11} "
          f"{'GFLOP/s':>8} {'GFLOP/s/u':>10} {'vs E1':>7} {'lat.fallo':>9}")
    for r in g:
        print(f"{r['cores']:>4} {r['width']:>5} {r['VL_bits']:>5} {r['cost']:>6.1f} "
              f"{r['time_ms']:>11.4f} {r['GFLOPs']:>8.2f} {r['GFLOPs_per_cost']:>10.3f} "
              f"{str(r['speedup_vs_E1']):>7} {float(r['L1_miss_lat_mean'] or 0):>9.1f}")
    best_t = min(g, key=lambda r: r["time_ms"])
    best_pc = max(g, key=lambda r: r["GFLOPs_per_cost"])
    print(f"  Mejor tiempo:          {best_t['cores']} núcleos, ancho {best_t['width']}, "
          f"VL {best_t['VL_bits']} (costo {best_t['cost']:g}) -> {best_t['time_ms']} ms")
    print(f"  Mejor rendimiento/costo: {best_pc['cores']} núcleos, ancho {best_pc['width']}, "
          f"VL {best_pc['VL_bits']} (costo {best_pc['cost']:g}) -> "
          f"{best_pc['GFLOPs_per_cost']} GFLOP/s por unidad")
    for b in (16, budget):
        sub = [r for r in g if r["cost"] <= b]
        if sub:
            bt = min(sub, key=lambda r: r["time_ms"])
            print(f"  Mejor con presupuesto {b:g}: {bt['cores']} núcleos, ancho {bt['width']}, "
                  f"VL {bt['VL_bits']} (costo {bt['cost']:g}) -> {bt['time_ms']} ms")
PY

nfail=$(grep -c '^fallo' "$STATUS" || true)
echo
if (( nfail > 0 )); then
    echo "$nfail corrida(s) fallaron:"; grep '^fallo' "$STATUS"
    exit 1
fi
echo "E6 completo: $(grep -c '^ok' "$STATUS") corridas."
echo "Métricas: results/e6.csv   Resumen: results/e6_resumen.csv"
