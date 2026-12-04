// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

#include "../Sources/CEngine/resample.h"
#include <stdio.h>
#include <stdlib.h>
#include <math.h>
#include <time.h>
/* Betragsfrequenzgang |H(f)| einer IR bei Samplerate sr */
static double mag(const float*h,int n,double f,double sr){double re=0,im=0;for(int i=0;i<n;i++){double a=-2*M_PI*f*i/sr;re+=h[i]*cos(a);im+=h[i]*sin(a);}return sqrt(re*re+im*im);}
int main(void){
  int n=48000; float*h=calloc(n,4);
  /* Testfilter: Dirac + Resonanz-Dip (gedämpfte Sinus-Komponente) */
  for(int i=0;i<n;i++) h[i]=(i==100?1.0f:0.0f) - 0.4f*expf(-i/2000.0f)*sinf(2*M_PI*60*i/48000.0f)*0.01f;
  double rates[]={44100,88200,96000,192000,32000}; int ok=1;
  for(int k=0;k<5;k++){clock_t t=clock();int m;float*g=vc_resample_ir(h,n,48000,rates[k],&m);double dt=(double)(clock()-t)/CLOCKS_PER_SEC;
    double maxdb=0; double fs[]={20,60,200,1000,5000,15000};
    for(int j=0;j<6;j++){if(fs[j]>rates[k]*0.45)continue;double a=20*log10(mag(h,n,fs[j],48000)),b=20*log10(mag(g,m,fs[j],rates[k]));if(fabs(a-b)>maxdb)maxdb=fabs(a-b);}
    int good=maxdb<0.05; ok&=good;
    printf("48k -> %6.0f Hz: %6d Samples, max. Abweichung %.4f dB, %.2f s  %s\n",rates[k],m,maxdb,dt,good?"OK":"FEHLER"); free(g);}
  puts(ok?"Resampler OK":"Resampler FEHLER"); return !ok;}
