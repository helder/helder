// plain C doubles: the hardware floor (no JS checks)
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
typedef struct { double x, y, z, vx, vy, vz, mass; } B;
__attribute__((noinline)) void multiply(double **a, double **b, double **c, int n) {
	for (int i = 0; i < n; i++) for (int j = 0; j < n; j++) { double s = 0; for (int k = 0; k < n; k++) s += a[i][k] * b[k][j]; c[i][j] = s; }
}
__attribute__((noinline)) void advance(B **bs, int n, double dt) {
	for (int i = 0; i < n; i++) { B *bi = bs[i]; for (int j = i + 1; j < n; j++) { B *bj = bs[j];
		double dx = bi->x - bj->x, dy = bi->y - bj->y, dz = bi->z - bj->z, d2 = dx*dx+dy*dy+dz*dz, mag = dt / (d2 * sqrt(d2));
		bi->vx -= dx*bj->mass*mag; bi->vy -= dy*bj->mass*mag; bi->vz -= dz*bj->mass*mag;
		bj->vx += dx*bi->mass*mag; bj->vy += dy*bi->mass*mag; bj->vz += dz*bi->mass*mag; } }
	for (int i = 0; i < n; i++) { B *b = bs[i]; b->x += dt*b->vx; b->y += dt*b->vy; b->z += dt*b->vz; }
}
int main(int argc, char **argv) {
	int reps = atoi(argv[2]);
	if (argv[1][0] == 'm') {
		double **m[3];
		for (int s = 0; s < 3; s++) { m[s] = malloc(64 * sizeof(double *)); for (int i = 0; i < 64; i++) { m[s][i] = malloc(64 * 8); for (int j = 0; j < 64; j++) m[s][i][j] = ((i*7+j*3+(s==2?0:s+1))%11)*0.5; } }
		double t = 0;
		for (int r = 0; r < reps; r++) { multiply(m[0], m[1], m[2], 64); for (int i = 0; i < 64; i++) t += m[2][i][(i*5+r)%64]; }
		printf("%.2f\n", t);
	} else {
		B *bs[5]; double PI = 3.141592653589793, SM = 4*PI*PI, D = 365.24;
		B init[5] = {{1e-9,1e-9,1e-9,0,0,0,SM},
			{4.84143144246472090e+00,-1.16032004402742839e+00,-1.03622044471123109e-01,1.66007664274403694e-03*D,7.69901118419740425e-03*D,-6.90460016972063023e-05*D,9.54791938424326609e-04*SM},
			{8.34336671824457987e+00,4.12479856412430479e+00,-4.03523417114321381e-01,-2.76742510726862411e-03*D,4.99852801234917238e-03*D,2.30417297573763929e-05*D,2.85885980666130812e-04*SM},
			{1.28943695621391310e+01,-1.51111514016986312e+01,-2.23307578892655734e-01,2.96460137564761618e-03*D,2.37847173959480950e-03*D,-2.96589568540237556e-05*D,4.36624404335156298e-05*SM},
			{1.53796971148509165e+01,-2.59193146099879641e+01,1.79258772950371181e-01,2.68067772490389322e-03*D,1.62824170038242295e-03*D,-9.51592254519715870e-05*D,5.15138902046611451e-05*SM}};
		double px=0,py=0,pz=0; for (int i=0;i<5;i++){px+=init[i].vx*init[i].mass;py+=init[i].vy*init[i].mass;pz+=init[i].vz*init[i].mass;}
		init[0].vx=-px/SM; init[0].vy=-py/SM; init[0].vz=-pz/SM;
		for (int i = 0; i < 5; i++) { bs[i] = malloc(sizeof(B)); *bs[i] = init[i]; }
		for (int r = 0; r < reps; r++) advance(bs, 5, 0.01);
		double e = 0;
		for (int i=0;i<5;i++){B*bi=bs[i]; e+=0.5*bi->mass*(bi->vx*bi->vx+bi->vy*bi->vy+bi->vz*bi->vz); for(int j=i+1;j<5;j++){B*bj=bs[j];double dx=bi->x-bj->x,dy=bi->y-bj->y,dz=bi->z-bj->z; e-=bi->mass*bj->mass/sqrt(dx*dx+dy*dy+dz*dz);}}
		printf("%.12f\n", e);
	}
}
