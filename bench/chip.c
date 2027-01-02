#include <stdio.h>
#include <stdint.h>
#include <string.h>
#include <stdlib.h>
extern void start(int64_t),endmark(int64_t),emit(void),clearall(void),consume(const void *);
// Independent integer arithmetic: throughput rather than a dependent critical path.
static void adds(uint64_t reps){
  asm volatile("1:\n"
  ".rept 32\n"
  "add x1,x1,#1\nadd x2,x2,#2\nadd x3,x3,#3\nadd x4,x4,#4\n"
  "add x5,x5,#5\nadd x6,x6,#6\nadd x7,x7,#7\nadd x8,x8,#8\n"
  ".endr\nsubs %0,%0,#1\nb.ne 1b" : "+r"(reps)::"x1","x2","x3","x4","x5","x6","x7","x8","cc");
}
int main(){
 for(int j=0;j<9;j++){
  unsigned long size=16464,blocks=30000, facts=1024*(176+96);void *a=malloc(facts),*b=malloc(facts); memset(a,3,facts);memset(b,7,facts);
  clearall();start(0);adds(200000);endmark(0);
  start(1);for(int i=0;i<blocks;i++){memcpy(b,a,size);consume(b);}endmark(1);
  start(2);for(int i=0;i<2000;i++){memcpy(b,a,facts);consume(b);}endmark(2);
  start(15);endmark(15);emit();free(a);free(b);
 }
}
