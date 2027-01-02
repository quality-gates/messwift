#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <time.h>
#include <stdint.h>
#include <assert.h>
#include <sched.h>
static _Atomic int ready,go;
static unsigned long long stop;
static void *worker(void *arg) {
  unsigned long long ticks=0;
  atomic_fetch_add(&ready,1);
  while (!atomic_load(&go)) sched_yield();
  while (clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)<stop){
     unsigned long long n=16000;
     asm volatile("1:\n.rept 8\nadd x1,x1,#1\nadd x2,x2,#2\nadd x3,x3,#3\nadd x4,x4,#4\nadd x5,x5,#5\nadd x6,x6,#6\nadd x7,x7,#7\nadd x8,x8,#8\n.endr\nsubs %0,%0,#1\nb.ne 1b" : "+r"(n)::"x1","x2","x3","x4","x5","x6","x7","x8","cc");ticks++;
  }
  *(unsigned long long*)arg=ticks;return NULL;
}
int main(){
  for (int k=0;k<5;k++){
    atomic_store(&ready,0);atomic_store(&go,0);
    pthread_t t[8]; unsigned long long ticks[8]={0},total=0;
    for (int i=0;i<8;i++)assert(!pthread_create(t+i,0,worker,ticks+i));
    while(atomic_load(&ready)<8)sched_yield();
    unsigned long long now=clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW),cpu=clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID);
    stop=now+750000000;atomic_store(&go,1);
    for (int i=0;i<8;i++){pthread_join(t[i],0); total+=ticks[i];}
    double wall=(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)-now)*1e-9,used=(clock_gettime_nsec_np(CLOCK_PROCESS_CPUTIME_ID)-cpu)*1e-9;
    printf("8 arithmetic threads: wall %.4f CPU %.4f cores %.3f util %.1f%% Gadd/s %.2f\n",wall,used,used/wall,100*used/wall/8,1e-9*total*16000*64/wall);
  }
}
