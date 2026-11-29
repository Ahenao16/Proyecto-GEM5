/*
 * gemm_e6.c - GEMM C = A x B (float) para E6: SVE + multinúcleo.
 *
 * Combina el núcleo vectorial de gemm_sve.c (E3) con el reparto por filas
 * de gemm_paralelo.c (E4): el hilo t calcula las filas [t*N/T, (t+1)*N/T)
 * y, dentro de cada fila, vectoriza j con SVE (B se recorre por filas).
 * El código es agnóstico a la longitud vectorial: el VL lo fija gem5
 * (parámetro sve_vl_se), sin recompilar.
 *
 * Uso:   gemm_e6 N T     (N = tamaño, T = hilos = núcleos simulados)
 *
 * ROI: los hilos se crean antes; el hilo principal (hilo 0) hace
 * m5_reset_stats, suelta la barrera, calcula su bloque, espera a todos en
 * la segunda barrera y hace m5_dump_stats.
 *
 * Compilar (dentro del contenedor):
 *   $CC_ARM -O3 -march=armv8-a+sve -static -pthread src/gemm_e6.c \
 *       -o gemm_e6 -I$M5_INC -L$M5_LIB -lm5 -lm
 */
#include <arm_sve.h>
#include <math.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

#ifdef NO_M5
#define m5_reset_stats(a, b) ((void)0)
#define m5_dump_stats(a, b)  ((void)0)
#else
#include <gem5/m5ops.h>
#endif

typedef struct {
    int id, T, N;
    const float *A, *B;
    float *C;
} args_t;

static pthread_barrier_t inicio, fin;

/* Mismo núcleo que gemm_sve.c, solo para las filas [f0, f1). */
static void gemm_filas_sve(const float *A, const float *B, float *C, int N,
                           int f0, int f1) {
    const int vl = (int)svcntw();           /* floats por vector */
    for (int i = f0; i < f1; i++) {
        for (int j = 0; j < N; j += vl) {
            svbool_t pg = svwhilelt_b32((uint64_t)j, (uint64_t)N);
            svfloat32_t suma = svdup_f32(0.0f);
            for (int k = 0; k < N; k++) {
                svfloat32_t va = svdup_f32(A[i * N + k]);
                svfloat32_t vb = svld1_f32(pg, &B[k * N + j]);
                suma = svmla_f32_m(pg, suma, va, vb);
            }
            svst1_f32(pg, &C[i * N + j], suma);
        }
    }
}

static void *trabajador(void *p) {
    args_t *a = (args_t *)p;
    int f0 = (int)((long)a->id * a->N / a->T);
    int f1 = (int)((long)(a->id + 1) * a->N / a->T);
    pthread_barrier_wait(&inicio);
    gemm_filas_sve(a->A, a->B, a->C, a->N, f0, f1);
    pthread_barrier_wait(&fin);
    return NULL;
}

static void init(float *A, float *B, int N) {
    for (int i = 0; i < N * N; i++) {
        A[i] = 1.0f + i;
        B[i] = 2.0f + i;
    }
}

static int check(const float *A, const float *B, const float *C, int N) {
    for (int i = 0; i < N; i++) {
        for (int j = 0; j < N; j++) {
            double esperado = 0.0;
            for (int k = 0; k < N; k++) {
                esperado += (double)A[i * N + k] * (double)B[k * N + j];
            }
            double dif = fabs((double)C[i * N + j] - esperado);
            double tol = 1e-5 * (fabs(esperado) > 1.0 ? fabs(esperado) : 1.0);
            if (dif > tol) {
                printf("Error en C[%d][%d]: obtenido=%f, esperado=%f\n",
                       i, j, C[i * N + j], esperado);
                return 1;
            }
        }
    }
    printf("Resultado correcto\n");
    return 0;
}

int main(int argc, char *argv[]) {
    int N = (argc > 1) ? atoi(argv[1]) : 16;
    int T = (argc > 2) ? atoi(argv[2]) : 1;
    if (N <= 0 || T <= 0 || T > N) {
        fprintf(stderr, "Uso: %s N T  (N > 0, 1 <= T <= N)\n", argv[0]);
        return 1;
    }

    float *A = malloc((size_t)N * N * sizeof(float));
    float *B = malloc((size_t)N * N * sizeof(float));
    float *C = malloc((size_t)N * N * sizeof(float));
    pthread_t *hilos = malloc((size_t)T * sizeof(pthread_t));
    args_t *args = malloc((size_t)T * sizeof(args_t));
    if (!A || !B || !C || !hilos || !args) {
        fprintf(stderr, "Error al reservar memoria\n");
        return 1;
    }

    init(A, B, N);
    pthread_barrier_init(&inicio, NULL, (unsigned)T);
    pthread_barrier_init(&fin, NULL, (unsigned)T);
    for (int t = 0; t < T; t++) {
        args[t] = (args_t){t, T, N, A, B, C};
    }
    for (int t = 1; t < T; t++) {
        if (pthread_create(&hilos[t], NULL, trabajador, &args[t]) != 0) {
            fprintf(stderr, "Error creando el hilo %d\n", t);
            return 1;
        }
    }

    m5_reset_stats(0, 0);                   /* inicio ROI */
    trabajador(&args[0]);
    m5_dump_stats(0, 0);                    /* fin ROI */

    for (int t = 1; t < T; t++) {
        pthread_join(hilos[t], NULL);
    }

    printf("N=%d hilos=%d VL=%d floats\n", N, T, (int)svcntw());
    int r = check(A, B, C, N);
    pthread_barrier_destroy(&inicio);
    pthread_barrier_destroy(&fin);
    free(A); free(B); free(C); free(hilos); free(args);
    return r;
}
