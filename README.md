# Proyecto gem5 GEMM: arquitecturas paralelas y coherencia de caché (MESI vs MOESI) en ARM

Este repositorio contiene los programas, scripts, resultados y gráficas de seis experimentos (E1–E6) hechos con **gem5** (modo SE, ARMv8 + SVE) sobre la multiplicación de matrices densas en precisión simple, `C = A × B` (GEMM).

La pregunta que guía el proyecto es: con un presupuesto de **32 unidades de costo**, ¿qué combinación de núcleos, ancho superescalar, longitud vectorial (VL) y protocolo de coherencia minimiza el tiempo de ejecución de GEMM?

```
Costo = N_núcleos × ( W_issue / 2 + VL / 128 )
```

Se incluye una imagen de Docker con gem5 ya compilado, de modo que quien lo use **no necesita compilar gem5** (la compilación completa tarda más de una hora y consume muchos GB de RAM).

## Tabla de contenidos

1. [Qué contiene la imagen](#qué-contiene-la-imagen)
2. [Requisitos](#requisitos)
3. [Instalación paso a paso](#instalación-paso-a-paso)
4. [Estructura del repositorio](#estructura-del-repositorio)
5. [Experimentos](#experimentos)
6. [Organización de los resultados](#organización-de-los-resultados)

---

## Qué contiene la imagen

| Elemento | Detalle |
|---|---|
| gem5 | v24.0.0.0, binarios `gem5.opt` |
| Build 1 | ARM + `MESI_Two_Level` |
| Build 2 | ARM + `MOESI_CMP_directory` |
| Compilador | `aarch64-linux-gnu-gcc` / `g++` (cross-compiler) |
| m5ops | headers y `libm5.a` para arm64 |
| Scripts de gem5 | `configs/` oficiales (incluye `deprecated/example/se.py`) |

Variables de entorno disponibles dentro del contenedor (los scripts `run_eN.sh` las exigen):

| Variable | Valor |
|---|---|
| `$GEM5_MESI` | binario ARM con MESI_Two_Level |
| `$GEM5_MOESI` | binario ARM con MOESI_CMP_directory |
| `$GEM5_CONFIGS` | scripts de configuración de gem5 |
| `$CC_ARM` | cross-compiler de C para aarch64 |
| `$M5_INC` / `$M5_LIB` | headers y librería de m5ops |

## Requisitos

- Linux con Docker instalado (`docker --version` debe funcionar).
- Unos 3 GB libres de disco para la imagen.
- Conexión a internet solo para clonar el repositorio y para el primer `docker pull`.
- Git, para clonar este repositorio.
- Python 3 con **matplotlib** en el equipo anfitrión (fuera del contenedor), solo para generar las gráficas.

## Instalación paso a paso

### 1. Instalar Docker (si no está instalado)

En Ubuntu/Debian:

```bash
sudo apt update
sudo apt install -y docker.io git
sudo systemctl enable --now docker
```

Para comprobar que funciona:

```bash
docker --version
```

Para no tener que escribir `sudo` en cada comando, se añade el usuario al grupo `docker` y se reinicia la sesión:

```bash
sudo usermod -aG docker $USER
```

> Si el usuario no pertenece al grupo `docker`, debe anteponer `sudo` a **todos** los comandos `docker` de este README.

### 2. Clonar el repositorio

```bash
git clone https://github.com/Ahenao16/Proyecto-GEM5.git
cd Proyecto-GEM5
```

### 3. Descargar la imagen de Docker

La imagen está publicada en el registro de GitHub (GHCR). Para descargarla:

```bash
docker pull ghcr.io/ahenao16/gem5-coherencia:1.0
```

La descarga son unos 3 GB y solo se hace una vez. Para confirmar que la imagen quedó en el equipo:

```bash
docker images ghcr.io/ahenao16/gem5-coherencia
```

Debe aparecer una fila con la etiqueta `1.0`.

**Si el `pull` falla con `denied` o `unauthorized`**, el paquete es privado y hay que autenticarse en GHCR con un *Personal Access Token* de GitHub que tenga el permiso `read:packages`:

```bash
echo TOKEN | docker login ghcr.io -u USUARIO_GITHUB --password-stdin
docker pull ghcr.io/ahenao16/gem5-coherencia:1.0
```

### 4. Entrar al contenedor

Desde la raíz del proyecto:

```bash
docker run -it --rm --user $(id -u):$(id -g) \
    -v $(pwd):/gem5_container ghcr.io/ahenao16/gem5-coherencia:1.0
```

La carpeta del proyecto queda montada en `/gem5_container`, así que todo lo que se genere (binarios, `results/`) aparece también en el equipo anfitrión. El aviso `I have no name!` que aparece al entrar es normal e inofensivo.

Para salir del contenedor: `exit`.

### 5. Prueba rápida: un programa `hola` en ARM (opcional)

Sirve para confirmar que compilador y simulador funcionan antes de lanzar los experimentos.

```bash
$CC_ARM -O2 -static src/hola.c -o hola -I$M5_INC -L$M5_LIB -lm5
file hola

mkdir -p results
$GEM5_MESI  -d results/hola_mesi  $GEM5_CONFIGS/deprecated/example/se.py \
    --ruby --num-cpus=2 --cpu-type=TimingSimpleCPU -c hola
$GEM5_MOESI -d results/hola_moesi $GEM5_CONFIGS/deprecated/example/se.py \
    --ruby --num-cpus=2 --cpu-type=TimingSimpleCPU -c hola

grep -E "simSeconds|simTicks|simInsts" results/hola_mesi/stats.txt
```

`file hola` debe indicar `ARM aarch64`. Cada simulación debe terminar con un mensaje del tipo `Exiting @ tick ... because exiting with last active thread context`.

- Se usa `-static` porque en modo SE el simulador no dispone de librerías dinámicas del guest.
- El binario resultante es para ARM y **solo se ejecuta dentro de gem5**, no directamente en el contenedor.
- `se.py` muestra un aviso de que está deprecado. Es normal en gem5 v24.0 y no afecta al resultado.

---

## Estructura del repositorio

```
.
├── Dockerfile              # cómo se construyó la imagen
├── src/                    # programas en C (código fuente)
│   ├── hola.c              # prueba inicial en gem5
│   ├── gemm_escalar.c      # GEMM escalar            (E1, E2, E3)
│   ├── gemm_sve.c          # GEMM con SVE            (E3)
│   ├── gemm_paralelo.c     # GEMM con pthreads       (E4)
│   ├── false_sharing.c     # contadores compartidos  (E5)
│   ├── gemm_omp.c          # GEMM paralelo           (E5)
│   └── gemm_e6.c           # GEMM con SVE + pthreads (E6)
├── scripts/
│   ├── run_e1.sh ... run_e6.sh   # un lanzador por experimento
│   ├── parse_stats.py            # extrae las métricas de la ROI de stats.txt (E1, E2, E3, E4, E6)
│   ├── parse_e5.py               # parser de E5 (incluye invalidaciones)
│   └── plot_e3.py, plot_e4.py, plot_e6.py   # gráficas
├── results/                # una carpeta por corrida + CSV de resumen por experimento
└── README.md
```

Los binarios ARM (`gemm_escalar`, `gemm_sve`, `gemm_paralelo`, `false_sharing`, `gemm_omp`, `gemm_e6`) se generan en la raíz del proyecto cuando corre cada `run_eN.sh`.

## Experimentos

Todos los experimentos usan programas en C compilados de forma estática para AArch64. Las métricas se toman solo de la **región de interés (ROI)**, delimitada por `m5_reset_stats()` y `m5_dump_stats()`.

| Exp. | Tema | Qué se estudia | Lanzador |
|---|---|---|---|
| E1 | Línea base | TimingSimple, Minor y O3 con un núcleo | `scripts/run_e1.sh` |
| E2 | Superescalar | Ancho del pipeline y tamaño del ROB | `scripts/run_e2.sh` |
| E3 | Vectorial | GEMM escalar vs SVE | `scripts/run_e3.sh` |
| E4 | Multiprocesador | Speedup con 1, 2, 4 y 8 núcleos | `scripts/run_e4.sh` |
| E5 | Coherencia | MESI vs MOESI y falso compartido | `scripts/run_e5.sh` |
| E6 | Integración | Mejor arquitectura con costo ≤ 32 | `scripts/run_e6.sh` |

### Cómo ejecutar

1. Se entra al contenedor (paso 4 de la instalación).
2. Desde la raíz del proyecto se lanza el script del experimento:

```bash
./scripts/run_eN.sh
```

Si aparece `Permission denied`, se usa `bash scripts/run_eN.sh` o se ejecuta `chmod +x scripts/*.sh`.

Cada script compila el programa que necesita, lanza todas las simulaciones del experimento, genera el CSV de resumen en `results/` y muestra una tabla al terminar. Si una corrida ya terminó bien, no la repite; si alguna falla, lo indica y deja el detalle en el `run.log` de su carpeta.

---

### Extracción de métricas: `parse_stats.py`

Los lanzadores de E1, E2, E3, E4 y E6 lo usan automáticamente para convertir los `stats.txt` de gem5 en un CSV con las métricas de la ROI (instrucciones, ciclos, tiempo, IPC, CPI y fallos de caché). E5 usa `scripts/parse_e5.py`. Solo necesita Python 3.

También se puede usar a mano. Para generar el CSV:

```bash
python3 scripts/parse_stats.py results/e1 > results/e1.csv
```

---

### E1 — Línea base de un núcleo

```bash
./scripts/run_e1.sh
```

Mide GEMM escalar en un núcleo con TimingSimple, Minor (en orden) y O3 (fuera de orden), con MESI y MOESI. Genera `results/e1.csv`.

Script de Python: `scripts/parse_stats.py` (extrae las métricas; el lanzador lo ejecuta solo).

### E2 — Superescalar

```bash
./scripts/run_e2.sh
```

Barre el ancho del pipeline y el tamaño del ROB en un núcleo O3 para ver dónde se satura el IPC. Genera `results/e2.csv`.

Script de Python: `scripts/parse_stats.py` (extrae las métricas; el lanzador lo ejecuta solo).

### E3 — Vectorial: escalar vs SVE

```bash
./scripts/run_e3.sh
python3 scripts/plot_e3.py
```

Compara GEMM escalar con GEMM SVE para distintas longitudes vectoriales. Genera `results/e3.csv` y `results/e3_speedup.csv` (speedup y reducción de instrucciones), y `plot_e3.py` dibuja las gráficas.

Scripts de Python: `scripts/parse_stats.py` (métricas, se ejecuta solo) y `scripts/plot_e3.py` (gráficas).

### E4 — Multiprocesador

```bash
./scripts/run_e4.sh
python3 scripts/plot_e4.py
```

Ejecuta un GEMM paralelo con pthreads en 1, 2, 4 y 8 núcleos y calcula el speedup, la eficiencia y la fracción serial (Amdahl). Genera `results/e4.csv` y `results/e4_speedup.csv`, y `plot_e4.py` dibuja las gráficas.

Scripts de Python: `scripts/parse_stats.py` (métricas, se ejecuta solo) y `scripts/plot_e4.py` (gráficas).

### E5 — Coherencia: MESI vs MOESI

```bash
./scripts/run_e5.sh
```

Compara MESI y MOESI con un microbenchmark de falso compartido (sin y con relleno) y con un GEMM paralelo. Mide invalidaciones, mensajes y latencia de fallo. Genera `results/e5.csv`.

Script de Python: `scripts/parse_e5.py` (extrae las métricas, incluidas las invalidaciones; el lanzador lo ejecuta solo).

### E6 — Integración: exploración bajo presupuesto

```bash
./scripts/run_e6.sh
python3 scripts/plot_e6.py
```

Ejecuta GEMM con SVE y pthreads en 14 configuraciones de núcleos, ancho y longitud vectorial con costo ≤ 32. Calcula tiempo, GFLOP/s y rendimiento por unidad de costo, y señala la mejor configuración. Genera `results/e6.csv` y `results/e6_resumen.csv`, y `plot_e6.py` dibuja las gráficas.

Scripts de Python: `scripts/parse_stats.py` (métricas, se ejecuta solo) y `scripts/plot_e6.py` (gráficas).

---

## Organización de los resultados

Hay **una carpeta por cada corrida** dentro de `results/eN/`, nombrada con los parámetros de esa corrida, más un CSV de resumen por experimento en `results/`:

| Exp. | Carpetas de corrida | Resúmenes |
|---|---|---|
| E1 | `results/e1/<protocolo>_n<N>_<cpu>/` | `results/e1.csv` |
| E2 | `results/e2/<protocolo>_n<N>_w<ancho>_rob<ROB>/` | `results/e2.csv` |
| E3 | `results/e3/mesi_n<N>_scalar/`, `results/e3/mesi_n<N>_sve_vl<VL>/` | `results/e3.csv`, `results/e3_speedup.csv` |
| E4 | `results/e4/<protocolo>_n<N>_c<núcleos>[_b<bancos>]/` | `results/e4.csv`, `results/e4_speedup.csv` |
| E5 | `results/e5/<protocolo>_<carga>_n<núcleos>/` | `results/e5.csv` |
| E6 | `results/e6/<protocolo>_n<N>_c<núcleos>_w<ancho>_vl<VL>[_b<bancos>]/` | `results/e6.csv`, `results/e6_resumen.csv` |

Dentro de cada carpeta de corrida:

- `stats.txt`: estadísticas de gem5 (un bloque por cada `m5_dump_stats`).
- `run.log`: salida del programa y de gem5; ahí aparece `Resultado correcto`.
- Los archivos de configuración que genera gem5 (`config.ini`, `config.json`, ...).

En cada `results/eN/` también hay un archivo `.status` con el estado (`ok` o `fallo`) de cada corrida del último lanzamiento.
El .gitignore solo deja pasar los archivos .txt y .csv, de modo que en el repositorio quedan los stats.txt y los CSV de resumen, y no el resto de archivos que genera cada corrida (run.log, configuración de gem5 y .status).
