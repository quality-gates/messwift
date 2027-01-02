#include <libproc.h>
#include <sys/resource.h>
#include <unistd.h>
#include <stdio.h>
#include <stdint.h>
#include <assert.h>
static struct rusage_info_v4 last[20];
static uint64_t cycles[20],ins[20],n[20];
void start(int64_t i){assert(!proc_pid_rusage(getpid(),RUSAGE_INFO_V4,(rusage_info_t*)&last[i]));}
void endmark(int64_t i){struct rusage_info_v4 r;assert(!proc_pid_rusage(getpid(),RUSAGE_INFO_V4,(rusage_info_t*)&r));cycles[i]+=r.ri_cycles-last[i].ri_cycles;ins[i]+=r.ri_instructions-last[i].ri_instructions;n[i]++;}
void clearall(void){for(int i=0;i<20;i++){cycles[i]=ins[i]=n[i]=0;}}
void emit(void){char *s[]={"total","parse","diagnostics","converter","index","extract","file","statements","lower","usage","nested","coupling","outer","loop","proof","overhead","rule"};for(int i=0;i<17;i++)if(n[i])printf("%-12s %4llu %12llu %12llu\n",s[i],n[i],ins[i],cycles[i]);}
