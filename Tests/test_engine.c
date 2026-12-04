// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 The Velar Core Authors (see AUTHORS.md)

/* Simuliert CoreAudio und treibt die IOProcs der Engine direkt an. */
#define _GNU_SOURCE
#include "../Sources/CEngine/engine.c"
#include <assert.h>
#include <time.h>
Boolean CFStringGetCString(CFStringRef a, char*b, CFIndex c, CFStringEncoding d){(void)a;(void)c;(void)d;b[0]=0;return 1;}
void CFRelease(const void*p){(void)p;}
static UInt32 fakeBufOut=0, fakeTransport=0;   /* tatsächlicher Puffer des Ausgabegeräts (0 = wie angefordert), Bluetooth */
static double fakeRate=48000;
static int fakeHasVolume=0; static float fakeVolDb=0; static UInt32 fakeMute=0;
Boolean AudioObjectHasProperty(AudioObjectID o,const AudioObjectPropertyAddress*a){
  if(o!=1||!fakeHasVolume||a->mElement!=kAudioObjectPropertyElementMain) return 0;
  return a->mSelector==kAudioDevicePropertyVolumeDecibels||a->mSelector==kAudioDevicePropertyVolumeScalar||
         a->mSelector==kAudioDevicePropertyMute||a->mSelector==kAudioDevicePropertyVolumeRangeDecibels;}
OSStatus AudioObjectGetPropertyData(AudioObjectID o,const AudioObjectPropertyAddress*a,UInt32 q,const void*qd,UInt32*s,void*d){(void)o;(void)q;(void)qd;
  if(a->mSelector==kAudioDevicePropertyNominalSampleRate&&*s==8){*(double*)d=fakeRate;return 0;}
  if(a->mSelector==kAudioDevicePropertyBufferFrameSize&&o==2&&fakeBufOut){*(UInt32*)d=fakeBufOut;return 0;}
  if(a->mSelector==kAudioDevicePropertyTransportType&&o==2){*(UInt32*)d=fakeTransport;return 0;}
  if(a->mSelector==kAudioDevicePropertyAvailableNominalSampleRates&&o==2&&*s>=2*sizeof(AudioValueRange)){
    AudioValueRange*r=(AudioValueRange*)d; r[0].mMinimum=r[0].mMaximum=48000; r[1].mMinimum=44100; r[1].mMaximum=96000; *s=2*sizeof(AudioValueRange); return 0;}
  if(a->mSelector==kAudioDevicePropertyVolumeDecibels){*(float*)d=fakeVolDb;return 0;}
  if(a->mSelector==kAudioDevicePropertyMute){*(UInt32*)d=fakeMute;return 0;}
  if(a->mSelector==kAudioDevicePropertyVolumeRangeDecibels){((AudioValueRange*)d)->mMinimum=-64;((AudioValueRange*)d)->mMaximum=0;return 0;}
  return -1;}
OSStatus AudioObjectGetPropertyDataSize(AudioObjectID o,const AudioObjectPropertyAddress*a,UInt32 q,const void*qd,UInt32*s){(void)q;(void)qd;
  if(a->mSelector==kAudioDevicePropertyAvailableNominalSampleRates&&o==2){*s=2*sizeof(AudioValueRange);return 0;}
  *s=0;return -1;}
OSStatus AudioObjectSetPropertyData(AudioObjectID o,const AudioObjectPropertyAddress*a,UInt32 q,const void*qd,UInt32 s,const void*d){(void)o;(void)a;(void)q;(void)qd;(void)s;(void)d;return 0;}
OSStatus AudioDeviceCreateIOProcID(AudioObjectID a,AudioDeviceIOProc b,void*c,AudioDeviceIOProcID*d){(void)a;(void)c;*d=b;return 0;}
OSStatus AudioDeviceDestroyIOProcID(AudioObjectID a,AudioDeviceIOProcID b){(void)a;(void)b;return 0;}
OSStatus AudioDeviceStart(AudioObjectID a,AudioDeviceIOProcID b){(void)a;(void)b;return 0;}
OSStatus AudioDeviceStop(AudioObjectID a,AudioDeviceIOProcID b){(void)a;(void)b;return 0;}
OSStatus AudioObjectAddPropertyListener(AudioObjectID a,const AudioObjectPropertyAddress*b,AudioObjectPropertyListenerProc c,void*d){(void)a;(void)b;(void)c;(void)d;return 0;}
OSStatus AudioObjectRemovePropertyListener(AudioObjectID a,const AudioObjectPropertyAddress*b,AudioObjectPropertyListenerProc c,void*d){(void)a;(void)b;(void)c;(void)d;return 0;}

#define HW 512
static float inbuf[HW*2], outbuf[HW*2];
static long tIn=0;
static double g_w=0.01; static double g_phR=1.0; static double g_amp=0.3; static double g_ampR=1.0;
static float sig(long t,int ch){return (float)(g_amp*(ch?g_ampR:1.0)*sin(t*g_w+(ch?g_phR:0)));}
static void cycle(float*L,float*R){
  for(int i=0;i<HW;i++){inbuf[2*i]=sig(tIn+i,0);inbuf[2*i+1]=sig(tIn+i,1);} tIn+=HW;
  AudioBufferList bi={1,{{2,HW*8,inbuf}}}, bo={1,{{2,HW*8,outbuf}}};
  input_proc(1,0,&bi,0,0,0,0); output_proc(2,0,0,0,&bo,0,0);
  for(int i=0;i<HW;i++){L[i]=outbuf[2*i];R[i]=outbuf[2*i+1];}
}
/* korreliertes Rauschen: L = a·n0 + b·n1, R = sR·a·n0 + gR·b·n2  →  r = sR·a² / (a² + b²) (bei gR = 1) */
static unsigned long g_rng=987654321UL;
static double nrand(void){ double u,v; do{ g_rng=g_rng*6364136223846793005UL+1442695040888963407UL; u=((g_rng>>11)+1.0)/9007199254740993.0;
  g_rng=g_rng*6364136223846793005UL+1442695040888963407UL; v=(g_rng>>11)/9007199254740992.0; }while(u<=0); return sqrt(-2*log(u))*cos(2*M_PI*v); }
static void cycleN(double a,double b,double sR,double gR){
  for(int i=0;i<HW;i++){ double n0=nrand(),n1=nrand(),n2=nrand(); inbuf[2*i]=(float)(0.2*(a*n0+b*n1)); inbuf[2*i+1]=(float)(0.2*gR*(sR*a*n0+b*n2)); }
  AudioBufferList bi={1,{{2,HW*8,inbuf}}}, bo={1,{{2,HW*8,outbuf}}};
  input_proc(1,0,&bi,0,0,0,0); output_proc(2,0,0,0,&bo,0,0);
}
/* 4 Ausgangskanäle auf zwei Stereo-Puffern (wie ein Aggregat aus zwei Geräten) */
typedef struct { UInt32 mNumberBuffers; AudioBuffer mBuffers[2]; } ABL2;
static float ob0[HW*2], ob1[HW*2];
static float ch4[4][HW];
static void cycle4(void){
  for(int i=0;i<HW;i++){inbuf[2*i]=sig(tIn+i,0);inbuf[2*i+1]=sig(tIn+i,1);} tIn+=HW;
  AudioBufferList bi={1,{{2,HW*8,inbuf}}};
  ABL2 bo={2,{{2,HW*8,ob0},{2,HW*8,ob1}}};
  input_proc(1,0,&bi,0,0,0,0); output_proc(2,0,0,0,(AudioBufferList*)&bo,0,0);
  for(int i=0;i<HW;i++){ch4[0][i]=ob0[2*i];ch4[1][i]=ob0[2*i+1];ch4[2][i]=ob1[2*i];ch4[3][i]=ob1[2*i+1];}
}
/* Amplitude und Phase eines Kanals (Quadratur-Demodulation über k Puffer) bei Kreisfrequenz w */
static void measure4(int k, double *amp, double *ph, double *ampSum03){
  double I[5]={0},Q[5]={0}; long t0=tIn;
  for(int c=0;c<k;c++){ cycle4(); for(int i=0;i<HW;i++){ double t=(double)(t0+c*HW+i); double sn=sin(t*g_w), cs=cos(t*g_w);
      for(int ch=0;ch<4;ch++){ I[ch]+=ch4[ch][i]*sn; Q[ch]+=ch4[ch][i]*cs; } I[4]+=(ch4[0][i]+ch4[3][i])*sn; Q[4]+=(ch4[0][i]+ch4[3][i])*cs; } }
  double N=(double)k*HW;
  for(int ch=0;ch<4;ch++){ amp[ch]=2.0/N*sqrt(I[ch]*I[ch]+Q[ch]*Q[ch]); ph[ch]=atan2(Q[ch],I[ch]); }
  *ampSum03=2.0/N*sqrt(I[4]*I[4]+Q[4]*Q[4]);
}
static double rdb(double a){ return a>1e-12? 20*log10(a/g_amp) : -240; }

/* ---- Taktabweichung simulieren: BlackHole läuft um ppm schneller/langsamer als das Ausgabegerät ----
   Ereignisgesteuert mit Zeitstempeln (Host-Zeit in ns). Rückgabe: Aussetzer; out: letzte nOut Samples links. */
static float g_dOut[1<<20];
static int drift_run(double ppm, double seconds, double hz, int stamps, float *ppmShown, int *locked, long *nOut){
  static float ib[HW*2], ob[HW*2];
  const double fs=48000, fin=fs*(1+ppm*1e-6), win=2*M_PI*hz/fs;
  double tIn=0, tOut=0.0015; long kIn=0, kOut=0, total=(long)(seconds*fs/HW); long cap=(1<<20)/HW;
  int d0; float pk; vc_engine_stats(&d0,&pk);
  while(kOut<total){
    if(tIn<=tOut){
      for(int i=0;i<HW;i++){ double j=(double)(kIn*HW+i); float v=(float)(0.5*sin(win*j)); ib[2*i]=v; ib[2*i+1]=v; }
      AudioTimeStamp ts={0}; ts.mHostTime=(uint64_t)(tIn*1e9); ts.mFlags=stamps?kAudioTimeStampHostTimeValid:0;
      AudioBufferList bi={1,{{2,HW*8,ib}}}; input_proc(1,0,&bi,&ts,0,0,0);
      kIn++; tIn=kIn*HW/fin;
    } else {
      AudioTimeStamp ts={0}; ts.mHostTime=(uint64_t)((tOut+0.003)*1e9); ts.mFlags=stamps?kAudioTimeStampHostTimeValid:0;
      AudioBufferList bo={1,{{2,HW*8,ob}}}; output_proc(2,0,0,0,&bo,&ts,0);
      long slot=kOut-(total-cap); if(slot>=0) for(int i=0;i<HW;i++) g_dOut[slot*HW+i]=ob[2*i];
      kOut++; tOut=0.0015+kOut*HW/fs;
    }
  }
  int d1; vc_engine_stats(&d1,&pk); *ppmShown=vc_engine_clock_ppm(locked); *nOut=cap*HW; return d1-d0;
}
/* wie drift_run, aber mit beliebiger Puffergröße und zufällig verspäteten Callbacks (Planungs-Jitter).
   Rückgabe: Aussetzer in der zweiten Hälfte; *dFirst: in der ersten Hälfte */
static int jitter_run(int hwN, double ppm, double seconds, double jitterMs, int *dFirst){
  static float ib[1024*2], ob[1024*2];
  const double fs=48000, fin=fs*(1+ppm*1e-6);
  long kIn=0, kOut=0, total=(long)(seconds*fs/hwN);
  unsigned seed=12345; double jIn=0, jOut=0;
  #define RND() ((seed=seed*1103515245u+12345u)>>8 & 0xFFFF)/65535.0
  double tIn=0, tOut=0.0005; int d0,d1,dh=0; float pk; vc_engine_stats(&d0,&pk);
  while(kOut<total){
    if(tIn+jIn<=tOut+jOut){
      for(int i=0;i<hwN;i++){ double j=(double)(kIn*hwN+i); float v=(float)(0.3*sin(0.05*j)); ib[2*i]=v; ib[2*i+1]=v; }
      AudioTimeStamp ts={0}; ts.mHostTime=(uint64_t)(tIn*1e9); ts.mFlags=kAudioTimeStampHostTimeValid;
      AudioBufferList bi={1,{{2,(UInt32)hwN*8,ib}}}; input_proc(1,0,&bi,&ts,0,0,0);
      kIn++; tIn=kIn*hwN/fin; jIn=RND()*jitterMs*1e-3;
    } else {
      AudioTimeStamp ts={0}; ts.mHostTime=(uint64_t)((tOut+0.002)*1e9); ts.mFlags=kAudioTimeStampHostTimeValid;
      AudioBufferList bo={1,{{2,(UInt32)hwN*8,ob}}}; output_proc(2,0,0,0,&bo,&ts,0);
      kOut++; tOut=0.0005+kOut*hwN/fs; jOut=RND()*jitterMs*1e-3;
      if(kOut==total/2){ vc_engine_stats(&dh,&pk); }
    }
  }
  #undef RND
  vc_engine_stats(&d1,&pk); *dFirst=dh-d0; return d1-dh;
}

/* Restfehler nach bestem Sinus-Fit (Frequenz w, Amplitude, Phase, Gleichanteil) in dB unter dem Signal */
static double fit_resid_db(const float *y, long n, double w){
  double S[3][3]={{0}}, b[3]={0};
  for(long i=0;i<n;i++){ double f[3]={sin(w*i),cos(w*i),1}; for(int r=0;r<3;r++){ b[r]+=f[r]*y[i]; for(int c=0;c<3;c++) S[r][c]+=f[r]*f[c]; } }
  /* 3x3 lösen (Cramer) */
  double det=S[0][0]*(S[1][1]*S[2][2]-S[1][2]*S[2][1])-S[0][1]*(S[1][0]*S[2][2]-S[1][2]*S[2][0])+S[0][2]*(S[1][0]*S[2][1]-S[1][1]*S[2][0]);
  double x[3]; for(int k=0;k<3;k++){ double M[3][3]; for(int r=0;r<3;r++) for(int c=0;c<3;c++) M[r][c]=c==k?b[r]:S[r][c];
    x[k]=(M[0][0]*(M[1][1]*M[2][2]-M[1][2]*M[2][1])-M[0][1]*(M[1][0]*M[2][2]-M[1][2]*M[2][0])+M[0][2]*(M[1][0]*M[2][1]-M[1][1]*M[2][0]))/det; }
  double e=0,p=0; for(long i=0;i<n;i++){ double m=x[0]*sin(w*i)+x[1]*cos(w*i)+x[2]; e+=(y[i]-m)*(y[i]-m); p+=m*m; }
  return 10*log10(e/p+1e-30);
}
/* Frequenz eines Sinus über die Phasenänderung zwischen zwei Fenstern bestimmen (genauer als FFT) */
static double est_w(const float *y, long n, double w0){
  double best=w0, bestE=fit_resid_db(y,n,w0);
  for(double step=w0*2e-5; step>w0*1e-10; step*=0.5)          /* Suche mit halbierter Schrittweite bis 1e-4 ppm */
    for(int rep=0;rep<4;rep++){ int moved=0; double cand[2]={best-step,best+step};
      for(int c=0;c<2;c++){ double e=fit_resid_db(y,n,cand[c]); if(e<bestE){bestE=e;best=cand[c];moved=1;} } if(!moved) break; }
  return best;
}
/* Pegel von L und R (dB relativ zum Eingang) bei hz: einschwingen, dann Effektivwert über meas Puffer */
static void lvl2(double hz, int settle, int meas, double *dbL, double *dbR){
  float L[HW],R[HW]; g_w=2*M_PI*hz/48000.0;
  for(int k=0;k<settle;k++) cycle(L,R);
  double sl=0,sr=0; for(int k=0;k<meas;k++){ cycle(L,R); for(int i=0;i<HW;i++){ sl+=L[i]*L[i]; sr+=R[i]*R[i]; } }
  double ref=g_amp*g_amp/2*meas*HW;
  *dbL=10*log10(sl/ref+1e-30); *dbR=10*log10(sr/(ref*g_ampR*g_ampR)+1e-30);
}
/* erwarteter Betrag einer Bandkette (gleiche Auslegung wie im Audio) */
static double eqdb(const VCEqBand *b, int n, double f){
  double re=1,im=0; for(int k=0;k<n;k++){ double r,i; vc_eq_response(&b[k],48000,f,&r,&i); double nr=re*r-im*i, ni=re*i+im*r; re=nr; im=ni; }
  return 10*log10(re*re+im*im);
}
static double xodb(int type,int hp,double hz,double f){ double re,im; vc_crossover_response(type,hp,hz,48000,f,&re,&im); return 10*log10(re*re+im*im); }
/* findet Verzögerung via Kreuzkorrelation zu Eingangssignal */
static float out[400*HW];
int main(void){
  setvbuf(stdout,NULL,_IONBF,0);
  char err[256]; int dummyL=0; (void)dummyL;
  assert(vc_engine_start(1,2,512,err,256)==0);
  /* Filter: 0.5 * Dirac bei 10 Samples */
  float ir[64]={0}; ir[10]=0.5f;
  /* Filter direkt (ohne WAV) anlegen */
  VCFilter*f=calloc(1,sizeof*f); f->block=512; f->warmup=64+512; f->L=conv_create(ir,64,512); f->R=conv_create(ir,64,512);
  int nc=0; float L[HW],R[HW];
  for(int k=0;k<100;k++){cycle(L,R);memcpy(out+nc*HW,L,sizeof L);nc++;}
  /* Durchschleifen (ohne Filter): out[t] = sig(t - D), nur der Ring (Soll-Füllstand minus ein Puffer, da Ein- und
     Ausgang im selben Zyklus laufen) – keine Zusatzlatenz durch eine Faltung. */
  long D=-1; for(long d=0; d<6000 && D<0; d++){ double e=0; for(long t=20000;t<21000;t++) e+=fabs(out[t]-sig(t-d,0)); if(e<1e-3) D=d; }
  printf("Durchschleifen: Latenz %ld Samples (%.1f ms) %s\n",D,D/48.0,D==vc_engine_ring_frames()-HW?"OK":"FEHLER"); assert(D==vc_engine_ring_frames()-HW);
  vc_engine_install_filter(f);
  for(int k=0;k<100;k++){cycle(L,R);memcpy(out+nc*HW,L,sizeof L);nc++;}
  /* Faltung: eine Blocklänge (512) zusätzlich */
  double e=0; for(long t=150*HW;t<200*HW;t++) e+=fabs(out[t]-0.5f*sig(t-D-512-10,0));
  printf("Filter aktiv (0,5 · Dirac@10, Latenz +1 Block): Fehler %.2e %s\n",e,e<1e-2?"OK":"FEHLER"); assert(e<1e-2);
  /* Sprungfreiheit beim Wechsel prüfen */
  double maxJump=0; for(long t=100*HW-10;t<115*HW;t++){double j=fabs(out[t]-out[t-1]); if(j>maxJump)maxJump=j;}
  printf("Max. Sprung beim Überblenden: %.4f (Signal-Steigung ~0.003) %s\n",maxJump,maxJump<0.01?"OK":"KNACKT");
  vc_engine_set_bypass(1);
  for(int k=0;k<100;k++){cycle(L,R);memcpy(out+nc*HW,L,sizeof L);nc++;}
  e=0; for(long t=250*HW;t<300*HW;t++) e+=fabs(out[t]-sig(t-D-512,0));
  printf("Bypass (gleiche Latenz wie die Faltung): Fehler %.2e %s\n",e,e<1e-2?"OK":"FEHLER"); assert(e<1e-2);
  maxJump=0; for(long t=200*HW-10;t<210*HW;t++){double j=fabs(out[t]-out[t-1]); if(j>maxJump)maxJump=j;}
  printf("Max. Sprung beim Bypass: %.4f %s\n",maxJump,maxJump<0.01?"OK":"KNACKT");
  /* BYPASS aufheben nach langer Leerlaufzeit (Faltung hat nur mitgelesen): danach exakt, ohne Knacken */
  vc_engine_set_bypass(0);
  for(int k=0;k<30;k++){cycle(L,R);memcpy(out+nc*HW,L,sizeof L);nc++;}
  { double e2=0, mj=0; for(long t=(nc-10)*HW;t<nc*HW;t++) e2+=fabs(out[t]-0.5f*sig(t-D-512-10,0));
    for(long t=(nc-30)*HW-10;t<nc*HW;t++){double j=fabs(out[t]-out[t-1]); if(j>mj)mj=j;}
    int good=e2<1e-2&&mj<0.0035;
    printf("BYPASS aus nach Leerlauf: Fehler %.2e, max. Sprung %.4f (Signal-Steigung 0,003) %s\n",e2,mj,good?"OK":"FEHLER"); assert(good); }
  /* Rechenlast: lange Faltung (131072 Taps) im vollen BYPASS nur mitlesen */
  { static float big[131072]; for(int i=0;i<131072;i++) big[i]=(float)(((i*7919)%2001)-1000)*1e-7f; big[0]=1.0f;
    VCFilter*fb=calloc(1,sizeof*fb); fb->block=512; fb->warmup=4096; fb->L=conv_create(big,131072,512); fb->R=conv_create(big,131072,512);
    assert(vc_engine_install_filter(fb)==0); for(int k=0;k<40;k++) cycle(L,R);
    struct timespec t0,t1,t2; clock_gettime(CLOCK_MONOTONIC,&t0);
    for(int k=0;k<200;k++) cycle(L,R);
    clock_gettime(CLOCK_MONOTONIC,&t1); vc_engine_set_bypass(1); for(int k=0;k<20;k++) cycle(L,R);
    struct timespec t1b; clock_gettime(CLOCK_MONOTONIC,&t1b);
    for(int k=0;k<200;k++) cycle(L,R);
    clock_gettime(CLOCK_MONOTONIC,&t2);
    double full=(t1.tv_sec-t0.tv_sec)+(t1.tv_nsec-t0.tv_nsec)*1e-9, idle=(t2.tv_sec-t1b.tv_sec)+(t2.tv_nsec-t1b.tv_nsec)*1e-9;
    double secAudio=200.0*HW/48000;
    printf("Faltung 131072 Taps Stereo: aktiv %.2f %% eines Kerns, im BYPASS %.2f %% %s\n",full/secAudio*100,idle/secAudio*100,idle<full*0.3?"OK":"FEHLER");
    assert(idle<full*0.3);
    vc_engine_set_bypass(0); vc_engine_install_filter(NULL); for(int k=0;k<30;k++) cycle(L,R); vc_engine_poll(); }
  vc_engine_set_gain_db(-6); vc_engine_set_bypass(0);
  for(int k=0;k<20;k++){cycle(L,R);}
  int dr; float pk; vc_engine_stats(&dr,&pk); printf("Aussetzer %d, Spitze %.1f dBFS\n",dr,pk);
  /* WAV laden + Umrechnung 48k -> 96k über die öffentliche API */
  { float h[4800]={0}; h[0]=1.0f; float*ch[1]={h}; wav_write_float("/tmp/vc_ir48.wav",ch,1,4800,48000);
    VCWavInfo wi; assert(vc_wav_info("/tmp/vc_ir48.wav",&wi)==0);
    printf("WAV erkannt: %d Kanal, %d Samples, %d Hz\n",wi.channels,wi.frames,wi.sampleRate); assert(wi.sampleRate==48000);
    VCFilter*g=vc_filter_create("/tmp/vc_ir48.wav",0,"/tmp/vc_ir48.wav",0,96000,512,err,256);
    printf("Filter 48k->96k: %s\n", g?"OK":err); assert(g); assert(vc_engine_install_filter(g)==0);
    for(int k=0;k<60;k++){cycle(L,R);} vc_engine_poll(); }

  /* ---- Equalizer statt Faltung (Stereo) ---- */
  puts("Equalizer (Stereo, statt Faltung):");
  { double dl, dr; int good;
    vc_engine_set_gain_db(0); vc_engine_set_bypass(0); g_amp=0.3; g_phR=1.0; g_ampR=1.0;
    /* leerer EQ: ohne Latenz, Wert für Wert wie ohne Filter */
    VCFilter *q0=vc_filter_create_eq(NULL,0,NULL,0,0.0f,0); assert(q0); assert(vc_engine_install_filter(q0)==0);
    g_w=0.01; for(int k=0;k<40;k++) cycle(L,R);
    { double e=0; for(int k=0;k<10;k++){ long t0=tIn; cycle(L,R); for(int i=0;i<HW;i++) e+=fabs(L[i]-sig(t0+i-D,0))+fabs(R[i]-sig(t0+i-D,1)); }
      good=e/(10*HW)<1e-6; printf("  EQ ohne Bänder: keine Latenz, unverändert (Fehler %.1e) %s\n",e/(10*HW),good?"OK":"FEHLER"); assert(good); }
    /* Glocke +6 dB links, -6 dB rechts bei 1 kHz; zweites Band links aus */
    VCEqBand bl[2]={ {VC_EQ_PEAK,1000,6,1.41f,1}, {VC_EQ_LOWSHELF,80,9,0.707f,0} };
    VCEqBand br[1]={ {VC_EQ_PEAK,1000,-6,1.41f,1} };
    { VCFilter *m=vc_filter_create_eq(bl,2,NULL,0,0.0f,1); good=vc_engine_install_filter(m)==-1;
      printf("  Mono-EQ als Stereo-Filter abgewiesen %s\n",good?"OK":"FEHLER"); assert(good); }
    VCFilter *q1=vc_filter_create_eq(bl,2,br,1,0.0f,0); assert(vc_engine_install_filter(q1)==0);
    lvl2(1000,40,40,&dl,&dr); good=fabs(dl-6)<0.05&&fabs(dr+6)<0.05;
    printf("  Glocke 1 kHz: L %+.2f dB (erwartet +6), R %+.2f dB (erwartet -6) %s\n",dl,dr,good?"OK":"FEHLER"); assert(good);
    lvl2(250,10,60,&dl,&dr); good=fabs(dl-eqdb(bl,2,250))<0.05&&fabs(dr-eqdb(br,1,250))<0.05;
    printf("  250 Hz: L %+.2f (erwartet %+.2f), R %+.2f (erwartet %+.2f) – Band 2 aus %s\n",dl,eqdb(bl,2,250),dr,eqdb(br,1,250),good?"OK":"FEHLER"); assert(good);
    /* BYPASS: trocken ohne Latenz (Wert für Wert), knackfrei */
    vc_engine_set_bypass(1); g_w=0.01; for(int k=0;k<10;k++) cycle(L,R);
    { double e=0; for(int k=0;k<10;k++){ long t0=tIn; cycle(L,R); for(int i=0;i<HW;i++) e+=fabs(L[i]-sig(t0+i-D,0)); }
      good=e/(10*HW)<1e-6; printf("  BYPASS: trocken, gleiche Latenz (0) %s\n",good?"OK":"FEHLER"); assert(good); }
    vc_engine_set_bypass(0);
    /* live verstellen: +6 → -3 dB ohne Neuaufbau, ohne Sprung */
    g_w=2*M_PI*1000/48000.0; for(int k=0;k<20;k++) cycle(L,R);
    bl[0].gainDb=-3; assert(vc_engine_update_eq(-1,bl,2,br,1,0.0f)==0);
    { float prev=L[HW-1]; double mj=0; int bad=0;
      for(int k=0;k<10;k++){ cycle(L,R); for(int i=0;i<HW;i++){ if(!isfinite(L[i])) bad=1; double j=fabs(L[i]-prev); if(j>mj) mj=j; prev=L[i]; } }
      double slope=0.3*2.0*g_w;                                  /* Steigung des Sinus bei +6 dB */
      lvl2(1000,10,40,&dl,&dr); good=!bad&&mj<slope*1.02&&fabs(dl+3)<0.05;
      printf("  Live +6 → -3 dB: danach %+.2f dB, max. Sprung %.4f (Sinus-Steigung %.4f) %s\n",dl,mj,slope,good?"OK":"FEHLER"); assert(good); }
    /* Typwechsel live: Glocke → Hochpass 2 kHz (kurz aus-/eingeblendet) */
    bl[0].type=VC_EQ_HIGHPASS; bl[0].freqHz=2000; bl[0].q=0.707f; assert(vc_engine_update_eq(-1,bl,2,br,1,0.0f)==0);
    { int bad=0; for(int k=0;k<10;k++){ cycle(L,R); for(int i=0;i<HW;i++) if(!isfinite(L[i])) bad=1; }
      lvl2(1000,10,40,&dl,&dr); good=!bad&&fabs(dl-eqdb(bl,1,1000))<0.05;
      printf("  Typwechsel live → Hochpass 2 kHz: 1 kHz %+.2f dB (erwartet %+.2f) %s\n",dl,eqdb(bl,1,1000),good?"OK":"FEHLER"); assert(good); }
    /* Band aus + Vorverstärker -6 dB */
    bl[0].enabled=0; assert(vc_engine_update_eq(-1,bl,2,br,1,-6.0f)==0);
    lvl2(1000,30,40,&dl,&dr); good=fabs(dl+6)<0.05&&fabs(dr+12)<0.05;
    printf("  Band aus, Vorverstärker -6 dB: L %+.2f, R %+.2f (erwartet -6 / -12) %s\n",dl,dr,good?"OK":"FEHLER"); assert(good);
    /* Wechsel EQ → Faltung: danach kein Live-EQ mehr möglich */
    { float ir2[64]={0}; ir2[0]=1.0f; VCFilter*c2=calloc(1,sizeof*c2); c2->block=512; c2->warmup=64+512;
      c2->L=conv_create(ir2,64,512); c2->R=conv_create(ir2,64,512); assert(vc_engine_install_filter(c2)==0);
      int bad=0; for(int k=0;k<40;k++){ cycle(L,R); for(int i=0;i<HW;i++) if(!isfinite(L[i])) bad=1; }
      good=!bad&&vc_engine_update_eq(-1,bl,2,br,1,0.0f)==-1;
      printf("  Wechsel EQ → Faltung ohne Fehler, Live-EQ dann abgewiesen %s\n",good?"OK":"FEHLER"); assert(good); }
    vc_engine_poll(); }

  /* ---- Klangfilter messen (ohne Raumfilter, Gain 0 dB) ---- */
  vc_engine_install_filter(NULL); vc_engine_set_gain_db(0); vc_engine_set_bypass(0);
  for(int k=0;k<20;k++) cycle(L,R);
  #define MEAS(desc, hz, expect, tol) do{ g_w=2*M_PI*(hz)/48000.0; double sl=0,sr2=0; \
     for(int k=0;k<120;k++){cycle(L,R); if(k>=60) for(int i=0;i<HW;i++){sl+=L[i]*L[i];sr2+=R[i]*R[i];}} \
     double db=10*log10(sl/(60.0*HW)/(0.3*0.3/2)); int good=fabs(db-(expect))<(tol); \
     printf("  %-34s %7.0f Hz: %6.1f dB (erwartet %6.1f) %s\n",desc,(double)(hz),db,(double)(expect),good?"OK":"FEHLER"); assert(good);}while(0)
  puts("Klangfilter:");
  vc_engine_set_slopes(1,1); vc_engine_set_lowcut(1,100);
  MEAS("Low Cut 100 Hz, 12 dB/Okt", 25, -24.1, 0.6);
  MEAS("Low Cut 100 Hz, 12 dB/Okt", 1000, 0.0, 0.2);
  vc_engine_set_slopes(0,1);
  MEAS("Low Cut 100 Hz, 6 dB/Okt", 25, -12.3, 0.6);
  vc_engine_set_lowcut(0,100); vc_engine_set_slopes(1,1); vc_engine_set_highcut(1,2000);
  MEAS("High Cut 2 kHz, 12 dB/Okt", 8000, -25.7, 0.3);
  MEAS("High Cut 2 kHz, 12 dB/Okt", 200, 0.0, 0.2);
  vc_engine_set_highcut(0,2000); vc_engine_set_midfocus(1);
  MEAS("Mid Fokus 12 dB/Okt", 50, -24.1, 0.8);
  MEAS("Mid Fokus 12 dB/Okt", 630, -0.0, 0.5);
  MEAS("Mid Fokus 12 dB/Okt", 8000, -25.7, 0.3);
  vc_engine_set_slopes(1,0);
  MEAS("Mid Fokus 6 dB/Okt", 50, -12.3, 0.8);
  vc_engine_set_midfocus(0);
  MEAS("alles aus (Referenz)", 1000, 0.0, 0.1);
  /* Mono: L und R gegenphasig -> Summe 0 */
  g_phR=M_PI; vc_engine_set_mono(1); for(int k=0;k<30;k++) cycle(L,R);
  { double e=0; for(int i=0;i<HW;i++) e+=fabs(L[i])+fabs(R[i]);
    printf("  Mono (gegenphasiges Signal -> Stille): Restpegel %.2e %s\n",e/HW,e/HW<1e-4?"OK":"FEHLER"); assert(e/HW<1e-4); }
  g_phR=1.0; for(int k=0;k<10;k++) cycle(L,R);
  { double e=0; for(int i=0;i<HW;i++) e+=fabs(L[i]-R[i]); printf("  Mono: L == R  %s\n", e<1e-4?"OK":"FEHLER"); assert(e<1e-4); }
  vc_engine_set_mono(0);
  /* Knackfreiheit beim Einschalten des Low Cut (tiefer Ton 60 Hz) */
  g_w=2*M_PI*60/48000.0; for(int k=0;k<20;k++) cycle(L,R);
  { float prev=L[HW-1]; double mj=0; vc_engine_set_lowcut(1,120);
    for(int k=0;k<20;k++){cycle(L,R); for(int i=0;i<HW;i++){double j=fabs(L[i]-prev); if(j>mj)mj=j; prev=L[i];}}
    printf("  Low Cut einschalten: max. Sprung %.4f (Signal-Steigung 0,0024) %s\n",mj,mj<0.004?"OK":"KNACKT"); assert(mj<0.004); }
  /* ---- dBFS-Messung: bekannte Sinus-Spitzen ---- */
  puts("dBFS-Messung (Sample-Peak am Ausgang):");
  vc_engine_set_lowcut(0,120); g_phR=0; g_w=2*M_PI*997/48000.0;   /* 997 Hz: kein ganzzahliges Verhältnis zur Rate */
  { double amps[]={0.5,1.0,1.4125,0.1}; double exp_[]={-6.02,0.0,3.0,-20.0};
    for(int k=0;k<4;k++){ g_amp=amps[k]; for(int c=0;c<20;c++) cycle(L,R); int dd; float pk; vc_engine_stats(&dd,&pk);
      for(int c=0;c<10;c++) cycle(L,R); vc_engine_stats(&dd,&pk);
      int good=fabs(pk-exp_[k])<0.05; printf("  Sinus-Spitze %.4f  -> %+6.2f dBFS (erwartet %+6.2f) %s\n",amps[k],pk,exp_[k],good?"OK":"FEHLER"); assert(good);} }
  g_amp=0.3;
  /* ---- Mono-Modi ---- */
  puts("Mono-Modi:");
  g_phR=1.0; g_w=2*M_PI*440/48000.0; vc_engine_set_mono(1);
  { const char *names[]={"Dual Mono","True Mono links","True Mono rechts"};
    for(int mode=0;mode<3;mode++){ vc_engine_set_mono_mode(mode); for(int c=0;c<30;c++) cycle(L,R);
      double eL=0,eR=0,diff=0; for(int i=0;i<HW;i++){eL+=fabs(L[i]);eR+=fabs(R[i]);diff+=fabs(L[i]-R[i]);}
      eL/=HW; eR/=HW; diff/=HW;
      int good = mode==0 ? (diff<1e-5 && eL>0.05) : mode==1 ? (eR<1e-6 && eL>0.05) : (eL<1e-6 && eR>0.05);
      printf("  %-18s L %.3f  R %.3f %s\n",names[mode],eL,eR,good?"OK":"FEHLER"); assert(good);} }
  vc_engine_set_mono(0); vc_engine_set_mono_mode(0);
  /* ---- Messung zuerst: dBFS und LUFS am unbearbeiteten Eingang ---- */
  puts("Messpunkt vor jeder Bearbeitung (Pegel -12 dB, Mono links, Mid Focus, Low Cut aktiv):");
  vc_engine_set_gain_db(-12); vc_engine_set_mono(1); vc_engine_set_mono_mode(1); vc_engine_set_midfocus(1); vc_engine_set_lowcut(1,150);
  g_amp=0.5; g_phR=0; g_w=2*M_PI*997/48000.0;
  for(int c=0;c<40;c++) cycle(L,R);
  { int dd; float inPk, outPk; vc_engine_input_stats(&inPk); vc_engine_stats(&dd,&outPk);
    for(int c=0;c<10;c++) cycle(L,R);
    vc_engine_input_stats(&inPk); vc_engine_stats(&dd,&outPk);
    int good=fabs(inPk+6.02)<0.05 && outPk < -15;
    printf("  dBFS-Meter: %+.2f dBFS (Eingang 0,5 = -6,02) · Ausgang %+.2f dBFS %s\n",inPk,outPk,good?"OK":"FEHLER"); assert(good); }
  /* Lautheit (EBU Tech 3341, Fall 1) trotz Bearbeitung */
  g_amp=pow(10,-23/20.0); g_w=2*M_PI*1000/48000.0;
  for(int c=0;c<10;c++) cycle(L,R);
  vc_engine_reset_buffers(); vc_loudness_reset(); for(int c=0;c<10;c++) cycle(L,R); vc_loudness_reset();
  for(int c=0;c<(int)(20*48000/HW);c++) cycle(L,R);
  { float I=vc_loudness_integrated(); int good=fabs(I+23)<=0.1;
    printf("  LUFS-Meter: I = %.2f LUFS nach %.1f s (Eingang -23,0) %s\n",I,vc_loudness_seconds(),good?"OK":"FEHLER"); assert(good);
    vc_loudness_reset(); cycle(L,R); I=vc_loudness_integrated(); printf("  Reset -> %s %s\n", isinf(I)?"leer":"Wert", isinf(I)?"OK":"FEHLER"); assert(isinf(I)); }
  vc_engine_set_gain_db(0); vc_engine_set_mono(0); vc_engine_set_mono_mode(0); vc_engine_set_midfocus(0); vc_engine_set_lowcut(0,150);

  /* ---- BlackHole-Lautstärke wird für die Messung herausgerechnet ---- */
  puts("BlackHole-Lautstärke (Systemlautstärke) aus der Messung herausgerechnet:");
  fakeHasVolume=1; fakeVolDb=-12; fakeMute=0; update_input_volume();
  { double att=pow(10,-12/20.0);
    g_amp=0.5*att; g_w=2*M_PI*997/48000.0;                  /* so kommt das Signal bei -12 dB aus BlackHole */
    for(int c=0;c<30;c++) cycle(L,R);
    int dd; float inPk,outPk; vc_engine_input_stats(&inPk); for(int c=0;c<10;c++) cycle(L,R);
    vc_engine_input_stats(&inPk); vc_engine_stats(&dd,&outPk);
    int good=fabs(inPk+6.02)<0.05 && fabs(outPk+18.04)<0.1;
    printf("  Lautstärke -12 dB: Meter %+.2f dBFS (wie bei 100 %%: -6,02) · Wiedergabe %+.2f dBFS (leiser) %s\n",inPk,outPk,good?"OK":"FEHLER"); assert(good);
    g_amp=pow(10,-23/20.0)*att; g_w=2*M_PI*1000/48000.0;
    for(int c=0;c<20;c++) cycle(L,R);
    vc_loudness_reset(); cycle(L,R); for(int c=0;c<(int)(20*48000/HW);c++) cycle(L,R);
    float I=vc_loudness_integrated(); good=fabs(I+23)<=0.1;
    printf("  Lautstärke -12 dB: LUFS-I %.2f (wie bei 100 %%: -23,0) %s\n",I,good?"OK":"FEHLER"); assert(good);
    fakeVolDb=-30; update_input_volume(); double att2=pow(10,-30/20.0);
    g_amp=pow(10,-23/20.0)*att2;
    float before=vc_loudness_seconds(); for(int c=0;c<4;c++) cycle(L,R); float during=vc_loudness_seconds();
    for(int c=0;c<(int)(10*48000/HW);c++) cycle(L,R);
    I=vc_loudness_integrated(); good=fabs(I+23)<=0.1 && during-before<0.01;
    printf("  Wechsel auf -30 dB: 100 ms Pause (%.3f s gemessen), danach LUFS-I %.2f %s\n",during-before,I,good?"OK":"FEHLER"); assert(good);
    fakeMute=1; update_input_volume(); g_amp=0;
    float t0=vc_loudness_seconds(); for(int c=0;c<200;c++) cycle(L,R); float t1=vc_loudness_seconds();
    good=vc_engine_measure_paused()==1 && t1-t0<0.01 && fabs(vc_loudness_integrated()+23)<=0.1;
    printf("  Stumm: Messung pausiert (Zeit +%.2f s), LUFS-I bleibt %.2f %s\n",t1-t0,vc_loudness_integrated(),good?"OK":"FEHLER"); assert(good);
    fakeMute=0; fakeVolDb=-64; update_input_volume(); good=vc_engine_measure_paused()==1;
    printf("  Lautstärke 0 %% (Minimum): Messung pausiert %s\n",good?"OK":"FEHLER"); assert(good);
    fakeHasVolume=0; update_input_volume(); good=vc_engine_measure_paused()==0 && atomic_load(&g_compL)==1.0f;
    printf("  Gerät ohne Lautstärkeregler: keine Korrektur %s\n",good?"OK":"FEHLER"); assert(good); }
  g_amp=0.3;

  /* ---- Goniometer-Abgriff und Korrelationsgrad ---- */
  puts("Goniometer / Korrelationsgrad:");
  { static float sc[2*SCOPE_FRAMES]; int valid; float c;
    g_amp=0.5; g_w=2*M_PI*997/48000.0; g_phR=0; g_ampR=1.0;
    vc_scope_set_source(0); vc_scope_enable(0);
    for(int k=0;k<5;k++) cycle(L,R);
    int got=vc_scope_read(sc,SCOPE_FRAMES); c=vc_scope_correlation(&valid);
    printf("  Fenster zu: keine Daten (%d Frames), keine Anzeige %s\n",got,(got==0&&!valid)?"OK":"FEHLER"); assert(got==0&&!valid);
    vc_scope_enable(1);
    #define CORR(desc, ph, ampR, expect, tol) do{ g_phR=(ph); g_ampR=(ampR); for(int k=0;k<200;k++) cycle(L,R); \
       c=vc_scope_correlation(&valid); int good=valid && fabs(c-(expect))<(tol); \
       printf("  %-40s r = %+.3f (erwartet %+.2f) %s\n",desc,c,(double)(expect),good?"OK":"FEHLER"); assert(good);}while(0)
    CORR("L = R (Mono)", 0, 1.0, 1.0, 0.01);
    CORR("L = -R (gegenphasig)", M_PI, 1.0, -1.0, 0.01);
    CORR("90° versetzt (breites Stereo)", M_PI/2, 1.0, 0.0, 0.05);
    CORR("nur links", 0, 0.0, 0.0, 0.01);
    CORR("R leiser, gleichphasig", 0, 0.3, 1.0, 0.01);
    vc_scope_read(sc,SCOPE_FRAMES);
    g_phR=0; g_ampR=1.0; cycle(L,R); cycle(L,R);
    got=vc_scope_read(sc,SCOPE_FRAMES);
    printf("  Abgriff liefert alle Samples: %d Frames für 2 Puffer à %d %s\n",got,HW,got==2*HW?"OK":"FEHLER"); assert(got==2*HW);
    /* PRE = Messsignal: BlackHole-Lautstärke herausgerechnet */
    fakeHasVolume=1; fakeVolDb=-12; fakeMute=0; update_input_volume();
    g_amp=0.5*pow(10,-12/20.0); for(int k=0;k<10;k++) cycle(L,R);
    vc_scope_read(sc,SCOPE_FRAMES); cycle(L,R); cycle(L,R); got=vc_scope_read(sc,SCOPE_FRAMES);
    { float mx=0; for(int i=0;i<2*got;i++) if(fabsf(sc[i])>mx) mx=fabsf(sc[i]);
      int good=fabs(mx-0.5)<0.005; printf("  PRE bei BlackHole -12 dB: Spitze %.3f (wie bei 100 %%: 0,500) %s\n",mx,good?"OK":"FEHLER"); assert(good); }
    fakeHasVolume=0; update_input_volume(); g_amp=0.5;
    /* POST zeigt die Bearbeitung (Mono), PRE nicht */
    vc_engine_set_mono(1); vc_engine_set_mono_mode(0);
    vc_scope_set_source(0); CORR("PRE, Mono aktiv, Eingang 90° versetzt", M_PI/2, 1.0, 0.0, 0.05);
    vc_scope_set_source(1); CORR("POST, Mono aktiv, Eingang 90° versetzt", M_PI/2, 1.0, 1.0, 0.01);
    vc_engine_set_mono(0); for(int k=0;k<10;k++) cycle(L,R);
    CORR("POST, Mono aus", M_PI/2, 1.0, 0.0, 0.05);
    /* Stille -> keine Anzeige */
    g_amp=0; for(int k=0;k<200;k++) cycle(L,R); c=vc_scope_correlation(&valid);
    printf("  Stille: keine Korrelationsanzeige %s\n",!valid?"OK":"FEHLER"); assert(!valid);
    /* UI liest lange nicht: Ring läuft nicht über, es kommen nur die neuesten Samples */
    g_amp=0.5; for(int k=0;k<300;k++) cycle(L,R);
    got=vc_scope_read(sc,4096);
    printf("  Ring voll, UI liest 4096: %d Frames, keine Aussetzer im Audio (%d) %s\n",got,atomic_load(&g_dropouts),got==4096?"OK":"FEHLER"); assert(got==4096);
    /* Nachprüfung mit Rauschen bekannter Korrelation (Musik liegt typisch zwischen +0,3 und +0,9) */
    vc_scope_set_source(0);
    { struct { const char *d; double a,b,sR,gR,exp; } T[] = {
        { "Rauschen mono (L = R)",                1.0, 0.0,  1, 1.0,  1.00 },
        { "Rauschen mono, R 12 dB leiser",        1.0, 0.0,  1, 0.25, 1.00 },
        { "Rauschen r = 0,8 (schmales Stereo)",   sqrt(0.8), sqrt(0.2), 1, 1.0, 0.80 },
        { "Rauschen r = 0,5 (breites Stereo)",    sqrt(0.5), sqrt(0.5), 1, 1.0, 0.50 },
        { "Rauschen unabhängig (r = 0)",          0.0, 1.0,  1, 1.0,  0.00 },
        { "Rauschen r = -0,5 (teils gegenphasig)",sqrt(0.5), sqrt(0.5),-1, 1.0, -0.50 },
        { "Rauschen gegenphasig (L = -R)",        1.0, 0.0, -1, 1.0, -1.00 } };
      for(unsigned k=0;k<sizeof T/sizeof T[0];k++){
        for(int c=0;c<250;c++) cycleN(T[k].a,T[k].b,T[k].sR,T[k].gR);     /* 2,7 s */
        c=vc_scope_correlation(&valid); int good=valid&&fabs(c-T[k].exp)<0.05;
        printf("  %-40s r = %+.3f (erwartet %+.2f) %s\n",T[k].d,c,T[k].exp,good?"OK":"FEHLER"); assert(good); }
      /* Mono-Taste: PRE zeigt das Original, POST die Wirkung; True Mono L: ein Kanal leer -> 0 */
      vc_engine_set_mono(1); vc_engine_set_mono_mode(0); vc_scope_set_source(1);
      for(int c=0;c<250;c++) cycleN(sqrt(0.5),sqrt(0.5),1,1.0);
      c=vc_scope_correlation(&valid); { int good=fabs(c-1.0)<0.01;
      printf("  %-40s r = %+.3f (erwartet +1,00) %s\n","POST, Mono Dual, Eingang r = 0,5",c,good?"OK":"FEHLER"); assert(good); }
      vc_engine_set_mono_mode(1); for(int c2=0;c2<250;c2++) cycleN(sqrt(0.5),sqrt(0.5),1,1.0);
      c=vc_scope_correlation(&valid); { int good=fabs(c)<0.05;          /* R klingt mit τ 0,3 s aus; 1 LED = 0,1 */
      printf("  %-40s r = %+.3f (erwartet  0,00) %s\n","POST, True Mono links (R leer)",c,good?"OK":"FEHLER"); assert(good); }
      vc_engine_set_mono(0); vc_engine_set_mono_mode(0); vc_scope_set_source(0); for(int c2=0;c2<20;c2++) cycle(L,R); }
    vc_scope_enable(0); vc_scope_set_source(0); }
  /* ---- Spektrumanalysator-Abgriff: eigener Ring, unabhängig vom Goniometer ---- */
  puts("Spektrumanalysator-Abgriff:");
  { static float sp[2*TAP_FRAMES], sc[2*TAP_FRAMES]; g_amp=0.5; g_phR=M_PI/2; g_ampR=1.0;
    vc_spectrum_tap_enable(0); for(int k=0;k<3;k++) cycle(L,R);
    int got=vc_spectrum_tap_read(sp,TAP_FRAMES);
    printf("  Fenster zu: keine Daten (%d) %s\n",got,got==0?"OK":"FEHLER"); assert(got==0);
    vc_spectrum_tap_enable(1); vc_scope_enable(1); vc_scope_set_source(0); vc_spectrum_tap_source(1);
    vc_engine_set_mono(1); vc_engine_set_mono_mode(1);                 /* True Mono links: POST rechts = 0 */
    for(int k=0;k<20;k++) cycle(L,R);
    vc_spectrum_tap_read(sp,TAP_FRAMES); vc_scope_read(sc,TAP_FRAMES);
    for(int k=0;k<4;k++) cycle(L,R);
    int gs=vc_spectrum_tap_read(sp,TAP_FRAMES), gg=vc_scope_read(sc,TAP_FRAMES);
    double rS=0,rG=0; for(int i=0;i<gs;i++) rS+=fabs(sp[2*i+1]); for(int i=0;i<gg;i++) rG+=fabs(sc[2*i+1]);
    int good=gs==4*HW && gg==4*HW && rS/gs<1e-6 && rG/gg>0.1;
    printf("  Analyzer POST + Goniometer PRE gleichzeitig: je %d Frames, R %.3f / %.3f %s\n",gs,rS/gs,rG/gg,good?"OK":"FEHLER"); assert(good);
    printf("  Sample-Rate der Verarbeitung: %.0f Hz %s\n",vc_engine_sample_rate(),vc_engine_sample_rate()==48000?"OK":"FEHLER"); assert(vc_engine_sample_rate()==48000);
    vc_engine_set_mono(0); vc_engine_set_mono_mode(0); vc_spectrum_tap_enable(0); vc_scope_enable(0); }
  g_amp=0.3; g_ampR=1.0;

  /* ==== Lautsprechersystem: 2-Wege-Stereo auf 4 Kanälen (zwei Geräte) ==== */
  puts("Lautsprechersystem (2-Wege-Stereo, LR24 @ 2 kHz, Kanäle 1+2 auf Gerät A, 3+4 auf Gerät B):");
  vc_engine_stop();
  { VCSpeaker sp[4] = {
      { 0, 0, VC_XO_OFF, 20, VC_XO_LR24, 2000, 0, 0, 0, 0 },     /* Tieftöner L  → Kanal 1 */
      { 3, 0, VC_XO_LR24, 2000, VC_XO_OFF, 20000, 0, 0, 0, 0 },  /* Hochtöner L  → Kanal 4 */
      { 1, 1, VC_XO_OFF, 20, VC_XO_LR24, 2000, 0, 0, 0, 0 },     /* Tieftöner R  → Kanal 2 */
      { 2, 1, VC_XO_LR24, 2000, VC_XO_OFF, 20000, 0, 0, 0, 0 } };/* Hochtöner R  → Kanal 3 */
    /* Sicherheit: System wird vor dem Start gesetzt. Hochtöner liegt hier auf Kanal 1 – dort läge im
       Stereo-Betrieb das volle linke Signal. Ab dem ersten Sample darf dort kein Bass ankommen. */
    vc_engine_set_gain_db(0); vc_engine_set_bypass(0); vc_engine_install_filter(NULL);
    { VCSpeaker tw[2] = { { 0, 0, VC_XO_LR24, 2000, VC_XO_OFF, 20000, 0, 0, 0, 0 },
                          { 3, 0, VC_XO_OFF, 20, VC_XO_LR24, 2000, 0, 0, 0, 0 } };
      assert(vc_engine_set_system(tw, NULL, 2, NULL) == 0);
      assert(vc_engine_start(1,2,512,err,256)==0);
      g_amp=0.5; g_ampR=1.0; g_phR=0; g_w=2*M_PI*100/48000.0;
      double amp0[4],ph0[4],s0; measure4(40,amp0,ph0,&s0);           /* die ersten 0,43 s ab Start */
      int good=rdb(amp0[0]) < -80 && fabs(rdb(amp0[3])) < 1.0;
      printf("  Start mit 100 Hz Vollpegel: Hochtöner (Kanal 1) %.1f dB, Tieftöner %.1f dB %s\n",rdb(amp0[0]),rdb(amp0[3]),good?"OK":"FEHLER"); assert(good);
      vc_engine_stop(); }
    assert(vc_engine_set_system(sp, NULL, 4, NULL) == 0);
    assert(vc_engine_start(1,2,512,err,256)==0);
    for(int c=0;c<10;c++) cycle4();
    printf("  System aktiv: %d Lautsprecher %s\n",vc_engine_system_count(),vc_engine_system_count()==4?"OK":"FEHLER"); assert(vc_engine_system_count()==4);

    double amp[4],ph[4],sum; double fr[]={100,500,2000,5000,15000};
    g_ampR=0.0;                                                 /* nur linker Kanal */
    for(int k=0;k<5;k++){ g_w=2*M_PI*fr[k]/48000.0; for(int c=0;c<20;c++) cycle4(); measure4(40,amp,ph,&sum);
      int good=fabs(rdb(sum))<0.05 && rdb(amp[1])<-100 && rdb(amp[2])<-100;
      printf("  L %5.0f Hz: TT %+6.1f dB · HT %+6.1f dB · Summe %+5.2f dB · R-Kanäle stumm %s\n",fr[k],rdb(amp[0]),rdb(amp[3]),rdb(sum),good?"OK":"FEHLER"); assert(good);
      if(k==2){ int g2=fabs(rdb(amp[0])+6.02)<0.05&&fabs(rdb(amp[3])+6.02)<0.05; printf("  Trennpunkt: beide -6,02 dB %s\n",g2?"OK":"FEHLER"); assert(g2); } }

    /* Polarität: Hochtöner invertiert → am Trennpunkt tiefe Auslöschung (Beweis, dass Invert wirkt) */
    g_w=2*M_PI*2000/48000.0;
    sp[1].invert=1; vc_engine_update_speaker(1,&sp[1]); for(int c=0;c<30;c++) cycle4(); measure4(40,amp,ph,&sum);
    { int good=rdb(sum)<-40; printf("  Hochtöner invertiert: Summe am Trennpunkt %.1f dB (Auslöschung) %s\n",rdb(sum),good?"OK":"FEHLER"); assert(good); }
    sp[1].invert=0; vc_engine_update_speaker(1,&sp[1]); for(int c=0;c<30;c++) cycle4();

    /* Pegel und Mute live */
    g_w=2*M_PI*300/48000.0;
    sp[0].gainDb=-6; vc_engine_update_speaker(0,&sp[0]); for(int c=0;c<30;c++) cycle4(); measure4(40,amp,ph,&sum);
    { double tt=rdb(amp[0]); int good=fabs(tt+6.0) < 0.05; printf("  Pegel Tieftöner -6 dB: %+.2f dB %s\n",tt,good?"OK":"FEHLER"); assert(good); }
    sp[0].gainDb=0; sp[0].mute=1; vc_engine_update_speaker(0,&sp[0]); for(int c=0;c<30;c++) cycle4(); measure4(20,amp,ph,&sum);
    { int good=rdb(amp[0])<-100; printf("  Mute Tieftöner: %.0f dB %s\n",rdb(amp[0]),good?"OK":"FEHLER"); assert(good); }
    sp[0].mute=0; vc_engine_update_speaker(0,&sp[0]); for(int c=0;c<30;c++) cycle4();

    /* Laufzeit: 1 ms = 48 Samples → Phasenverschiebung w·48 */
    g_w=2*M_PI*1234/48000.0; for(int c=0;c<10;c++) cycle4(); measure4(40,amp,ph,&sum); double p0=ph[0];
    sp[0].delayMs=1.0; vc_engine_update_speaker(0,&sp[0]); for(int c=0;c<10;c++) cycle4(); measure4(40,amp,ph,&sum);
    { double d=remainder(p0-ph[0] - g_w*48, 2*M_PI); /* Ausgang später → Phase sinkt um w·48 */
      int good=fabs(d)<0.01; printf("  Laufzeit 1 ms: Phasenfehler %.4f rad (= %.2f Samples) %s\n",d,d/g_w,good?"OK":"FEHLER"); assert(good); }
    sp[0].delayMs=0; vc_engine_update_speaker(0,&sp[0]); for(int c=0;c<10;c++) cycle4();

    /* Weiche live verstellen und Typ wechseln: keine NaN, danach korrekt */
    sp[1].hpHz=3000; sp[0].lpHz=3000; vc_engine_update_speaker(0,&sp[0]); vc_engine_update_speaker(1,&sp[1]);
    g_w=2*M_PI*3000/48000.0; for(int c=0;c<30;c++) cycle4(); measure4(40,amp,ph,&sum);
    { int good=fabs(rdb(amp[0])+6.02)<0.05&&fabs(rdb(amp[3])+6.02)<0.05&&fabs(rdb(sum))<0.05;
      printf("  Trennung live auf 3 kHz: %+.2f / %+.2f dB, Summe %+.2f %s\n",rdb(amp[0]),rdb(amp[3]),rdb(sum),good?"OK":"FEHLER"); assert(good); }
    sp[1].hpType=VC_XO_LR48; sp[0].lpType=VC_XO_LR48; vc_engine_update_speaker(0,&sp[0]); vc_engine_update_speaker(1,&sp[1]);
    int bad=0; for(int c=0;c<30;c++){ cycle4(); for(int i=0;i<HW;i++) if(!isfinite(ch4[0][i])||!isfinite(ch4[3][i])) bad=1; }
    measure4(40,amp,ph,&sum);
    { int good=!bad&&fabs(rdb(amp[3])+6.02)<0.05&&fabs(rdb(sum))<0.05; printf("  Typwechsel auf LR48 (mit kurzer Blende): HT %+.2f dB, Summe %+.2f %s\n",rdb(amp[3]),rdb(sum),good?"OK":"FEHLER"); assert(good); }

    /* Faltung je Lautsprecher: 0,5·Dirac auf dem Tieftöner, BYPASS überbrückt nur die Faltung */
    vc_engine_stop();
    sp[0].hpType=VC_XO_OFF; sp[0].lpType=VC_XO_LR24; sp[0].lpHz=2000; sp[1].hpType=VC_XO_LR24; sp[1].hpHz=2000;
    { float h[4800]={0}; h[0]=0.5f; float*chs[1]={h}; wav_write_float("/tmp/vc_ir_half.wav",chs,1,4800,48000); }
    VCFilter *fl[4]={ vc_filter_create_mono("/tmp/vc_ir_half.wav",0,48000,512,err,256), NULL, NULL, NULL };
    assert(fl[0]);
    vc_engine_set_system(sp, fl, 4, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
    g_w=2*M_PI*300/48000.0; for(int c=0;c<40;c++) cycle4(); measure4(40,amp,ph,&sum);
    { int good=fabs(rdb(amp[0])+6.02)<0.1; printf("  Korrekturfilter Tieftöner (0,5·Dirac): %+.2f dB %s\n",rdb(amp[0]),good?"OK":"FEHLER"); assert(good); }
    vc_engine_set_bypass(1); for(int c=0;c<20;c++) cycle4(); measure4(40,amp,ph,&sum);
    { int good=fabs(rdb(amp[0]))<0.1 && rdb(amp[3]) < -50; printf("  BYPASS: Tieftöner %+.2f dB, Hochtöner bei 300 Hz weiter %.1f dB (Weiche aktiv) %s\n",rdb(amp[0]),rdb(amp[3]),good?"OK":"FEHLER"); assert(good); }
    vc_engine_set_bypass(0);
    /* Lautheitsangleich je Lautsprecher: 0,5·Dirac wird auf Bypass-Lautstärke angehoben */
    vc_engine_stop();
    { float db=vc_filter_match_db("/tmp/vc_ir_half.wav",0,NULL,0,48000,&sp[0],1,err,256);
      VCFilter *fm[4]={ vc_filter_create_mono_gain("/tmp/vc_ir_half.wav",0,48000,512,db,err,256), NULL, NULL, NULL }; assert(fm[0]);
      vc_engine_set_system(sp, fm, 4, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
      for(int c=0;c<40;c++) cycle4(); measure4(40,amp,ph,&sum);
      int good=fabs(db-6.0206f)<0.01 && fabs(rdb(amp[0]))<0.05;
      printf("  Lautheitsangleich Tieftöner: %+.2f dB → mit Korrektur %+.2f dB (wie BYPASS) %s\n",db,rdb(amp[0]),good?"OK":"FEHLER"); assert(good); }

    /* Mono-Quelle (Subwoofer) */
    vc_engine_stop();
    VCSpeaker sub[1]={ { 2, 2, VC_XO_OFF, 20, VC_XO_LR24, 80, 0, 0, 0, 0 } };
    vc_engine_set_system(sub, NULL, 1, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
    g_w=2*M_PI*30/48000.0; g_ampR=1.0; for(int c=0;c<60;c++) cycle4(); measure4(150,amp,ph,&sum);   /* 150·512 = 48 Perioden */
    { XOFilter lp80; xo_design(&lp80, VC_XO_LR24, 0, 80, 48000); double re,im; xo_response(&lp80,30,&re,&im); double xo=10*log10(re*re+im*im);
      double a=rdb(amp[2]); g_ampR=0.0; for(int c=0;c<60;c++) cycle4(); measure4(150,amp,ph,&sum); double b=rdb(amp[2]);
      int good=fabs(a-xo)<0.02 && fabs(b-xo+6.02)<0.02 && rdb(amp[0])<-100;
      printf("  Subwoofer (L+R) auf Kanal 3: L=R %+.3f dB · nur L %+.3f dB (Weiche bei 30 Hz %+.3f) %s\n",a,b,xo,good?"OK":"FEHLER"); assert(good); }

    /* Korrektur für das ganze System (Stereo-Filter vor der Weiche): L = 0,5·Dirac, R = 1,0·Dirac */
    vc_engine_stop();
    { float h[4800]={0}; h[0]=1.0f; float*chs[1]={h}; wav_write_float("/tmp/vc_ir_one.wav",chs,1,4800,48000); }
    sp[0].lpType=VC_XO_LR24; sp[0].lpHz=2000; sp[2].lpType=VC_XO_LR24; sp[2].lpHz=2000;
    sp[1].hpType=VC_XO_LR24; sp[1].hpHz=2000; sp[3].hpType=VC_XO_LR24; sp[3].hpHz=2000;
    for(int k=0;k<4;k++){ sp[k].gainDb=0; sp[k].delayMs=0; sp[k].invert=0; sp[k].mute=0; }
    VCFilter *gfl = vc_filter_create("/tmp/vc_ir_half.wav",0,"/tmp/vc_ir_one.wav",0,48000,512,err,256); assert(gfl);
    vc_engine_set_system(sp, NULL, 4, gfl); assert(vc_engine_start(1,2,512,err,256)==0);
    g_ampR=1.0; g_phR=0; g_w=2*M_PI*300/48000.0; for(int c=0;c<40;c++) cycle4(); measure4(40,amp,ph,&sum);
    { int good=fabs(rdb(amp[0])+6.02)<0.05 && fabs(rdb(amp[1]))<0.05 && rdb(amp[3])<-50;
      printf("  Korrektur ganzes System: Tieftöner L %+.2f dB (Filter L 0,5), R %+.2f dB (Filter R 1,0), Weiche aktiv %s\n",rdb(amp[0]),rdb(amp[1]),good?"OK":"FEHLER"); assert(good); }
    vc_engine_set_bypass(1); for(int c=0;c<20;c++) cycle4(); measure4(40,amp,ph,&sum);
    { int good=fabs(rdb(amp[0]))<0.05 && fabs(rdb(amp[1]))<0.05 && rdb(amp[3])<-50;
      printf("  BYPASS: L %+.2f dB, R %+.2f dB, Hochtöner bei 300 Hz %.1f dB (Weiche aktiv) %s\n",rdb(amp[0]),rdb(amp[1]),rdb(amp[3]),good?"OK":"FEHLER"); assert(good); }
    vc_engine_set_bypass(0);
    /* Lautheitsangleich Stereo: gleiche Verstärkung für L und R (Balance bleibt), gemittelt über beide */
    { float db=0; vc_engine_stop();
      VCFilter *gm = vc_filter_create_matched("/tmp/vc_ir_half.wav",0,"/tmp/vc_ir_one.wav",0,48000,512,1,NULL,0,&db,err,256); assert(gm);
      vc_engine_set_system(sp, NULL, 4, gm); assert(vc_engine_start(1,2,512,err,256)==0);
      for(int c=0;c<40;c++) cycle4(); measure4(40,amp,ph,&sum);
      double want=-10*log10(0.625);
      int good=fabs(db-want)<0.01 && fabs(rdb(amp[0])-(want-6.0206))<0.05 && fabs(rdb(amp[1])-want)<0.05;
      printf("  Lautheitsangleich ganzes System: %+.2f dB auf beide Seiten → L %+.2f, R %+.2f dB (Abstand bleibt 6,02 dB) %s\n",db,rdb(amp[0]),rdb(amp[1]),good?"OK":"FEHLER"); assert(good); }
    /* Latenz: ohne Korrektur keine Zusatzlatenz, mit Korrektur (global oder je Lautsprecher) genau 1 Block */
    { double ph0, phG, phS; g_w=2*M_PI*30/48000.0;                 /* w·512 = 2,0 rad: eindeutig */
      sp[0].lpHz=2000; sp[2].lpHz=2000;
      vc_engine_stop(); vc_engine_set_system(sp, NULL, 4, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
      for(int c=0;c<60;c++) cycle4(); measure4(150,amp,ph,&sum); ph0=ph[0];
      { float h[4800]={0}; h[0]=1.0f; (void)h; }
      VCFilter *g1 = vc_filter_create("/tmp/vc_ir_one.wav",0,"/tmp/vc_ir_one.wav",0,48000,512,err,256);
      vc_engine_stop(); vc_engine_set_system(sp, NULL, 4, g1); assert(vc_engine_start(1,2,512,err,256)==0);
      for(int c=0;c<60;c++) cycle4(); measure4(150,amp,ph,&sum); phG=ph[0];
      VCFilter *fs[4]; for(int k=0;k<4;k++) fs[k]=vc_filter_create_mono("/tmp/vc_ir_one.wav",0,48000,512,err,256);
      vc_engine_stop(); vc_engine_set_system(sp, fs, 4, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
      for(int c=0;c<60;c++) cycle4(); measure4(150,amp,ph,&sum); phS=ph[0];
      double dG=remainder(ph0-phG,2*M_PI)/g_w, dS=remainder(ph0-phS,2*M_PI)/g_w;
      int good=fabs(dG-512)<0.5 && fabs(dS-512)<0.5;
      printf("  Latenz: Korrektur ganzes System +%.1f Samples, je Lautsprecher +%.1f (je 1 Block = 512), ohne: +0 %s\n",dG,dS,good?"OK":"FEHLER"); assert(good);
      /* Equalizer: allein ohne Latenz; zusammen mit einer Faltung genauso lang wie diese (Lautsprecher bleiben zeitgleich) */
      VCEqBand id1[1]={ {VC_EQ_PEAK,1000,0,1.0f,1} };
      VCFilter *fe[4]; for(int k=0;k<4;k++) fe[k]=vc_filter_create_eq(id1,1,NULL,0,0.0f,1);
      vc_engine_stop(); vc_engine_set_system(sp, fe, 4, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
      for(int c=0;c<60;c++) cycle4();
      measure4(150,amp,ph,&sum); double phE=ph[0];
      VCFilter *fm[4]={ vc_filter_create_eq(id1,1,NULL,0,0.0f,1), NULL, vc_filter_create_mono("/tmp/vc_ir_one.wav",0,48000,512,err,256), NULL };
      vc_engine_stop(); vc_engine_set_system(sp, fm, 4, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
      for(int c=0;c<60;c++) cycle4();
      measure4(150,amp,ph,&sum);
      double dE=remainder(ph0-phE,2*M_PI)/g_w, dM=remainder(ph0-ph[0],2*M_PI)/g_w, dC=remainder(ph0-ph[1],2*M_PI)/g_w;
      good=fabs(dE)<0.5 && fabs(dM-512)<0.5 && fabs(dC-512)<0.5;
      printf("  Latenz Equalizer: allein +%.1f, neben Faltung +%.1f (Faltung +%.1f) %s\n",dE,dM,dC,good?"OK":"FEHLER"); assert(good); }

    /* Equalizer je Lautsprecher: Tieftöner L Glocke -6 dB @ 300 Hz, nach der Weiche */
    { VCEqBand pk[1]={ {VC_EQ_PEAK,300,-6,2.0f,1} };
      VCFilter *fe[4]={ vc_filter_create_eq(pk,1,NULL,0,0.0f,1), NULL, NULL, NULL };
      vc_engine_stop(); vc_engine_set_system(sp, fe, 4, NULL); assert(vc_engine_start(1,2,512,err,256)==0);
      g_ampR=1.0; g_phR=0; g_w=2*M_PI*300/48000.0; for(int c=0;c<40;c++) cycle4();
      measure4(40,amp,ph,&sum);
      double xo=xodb(VC_XO_LR24,0,2000,300);
      int good=fabs(rdb(amp[0])-(xo-6))<0.05 && fabs(rdb(amp[1])-xo)<0.05;
      printf("  EQ Tieftöner L: %+.2f dB (erwartet %+.2f), Tieftöner R ohne EQ %+.2f %s\n",rdb(amp[0]),xo-6,rdb(amp[1]),good?"OK":"FEHLER"); assert(good);
      pk[0].gainDb=4; good=vc_engine_update_eq(0,pk,1,NULL,0,0.0f)==0 && vc_engine_update_eq(1,pk,1,NULL,0,0.0f)==-1 && vc_engine_update_eq(-1,pk,1,NULL,0,0.0f)==-1;
      for(int c=0;c<30;c++) cycle4();
      measure4(40,amp,ph,&sum);
      good=good && fabs(rdb(amp[0])-(xo+4))<0.05;
      printf("  Live auf +4 dB: %+.2f dB (erwartet %+.2f); Lautsprecher ohne EQ abgewiesen %s\n",rdb(amp[0]),xo+4,good?"OK":"FEHLER"); assert(good);
      vc_engine_set_bypass(1); for(int c=0;c<20;c++) cycle4();
      measure4(40,amp,ph,&sum);
      good=fabs(rdb(amp[0])-xo)<0.05 && rdb(amp[3])<-50;
      printf("  BYPASS: Tieftöner %+.2f dB (nur Weiche), Hochtöner bei 300 Hz %.1f dB %s\n",rdb(amp[0]),rdb(amp[3]),good?"OK":"FEHLER"); assert(good);
      vc_engine_set_bypass(0); }

    /* Equalizer für das ganze System: L Glocke +6 dB @ 300 Hz, R ohne – vor der Weiche */
    { VCEqBand gl[1]={ {VC_EQ_PEAK,300,6,1.0f,1} };
      VCFilter *ge=vc_filter_create_eq(gl,1,NULL,0,0.0f,0);
      vc_engine_stop(); vc_engine_set_system(sp, NULL, 4, ge); assert(vc_engine_start(1,2,512,err,256)==0);
      g_w=2*M_PI*300/48000.0; for(int c=0;c<40;c++) cycle4();
      measure4(40,amp,ph,&sum);
      double xo=xodb(VC_XO_LR24,0,2000,300);
      int good=fabs(rdb(amp[0])-(xo+6))<0.05 && fabs(rdb(amp[1])-xo)<0.05 && rdb(amp[3])<-50;
      printf("  EQ ganzes System: Tieftöner L %+.2f (erwartet %+.2f), R %+.2f (ohne), Weiche aktiv %s\n",rdb(amp[0]),xo+6,rdb(amp[1]),good?"OK":"FEHLER"); assert(good);
      gl[0].gainDb=-6; good=vc_engine_update_eq(-1,gl,1,NULL,0,0.0f)==0;
      for(int c=0;c<30;c++) cycle4();
      measure4(40,amp,ph,&sum);
      good=good && fabs(rdb(amp[0])-(xo-6))<0.05;
      printf("  Live auf -6 dB: %+.2f dB (erwartet %+.2f) %s\n",rdb(amp[0]),xo-6,good?"OK":"FEHLER"); assert(good); }

    /* zurück in den Stereo-Betrieb */
    vc_engine_set_system(NULL, NULL, 0, NULL); g_ampR=1.0; g_phR=1.0; g_w=2*M_PI*440/48000.0;
    for(int c=0;c<20;c++) cycle4(); measure4(20,amp,ph,&sum);
    { int good=vc_engine_system_count()==0 && fabs(rdb(amp[0]))<0.1 && fabs(rdb(amp[1]))<0.1 && rdb(amp[2])<-100 && rdb(amp[3])<-100;
      printf("  Stereo-Betrieb: Kanal 1/2 = L/R, 3/4 stumm %s\n",good?"OK":"FEHLER"); assert(good); }
  }
  g_amp=0.3; g_ampR=1.0;

  /* ==== Taktausgleich BlackHole → Ausgabegerät ==== */
  puts("Taktausgleich (BlackHole und Ausgabegerät mit verschiedenen Quarzen):");
  { float ppmS; int lk; long nOut;
    vc_engine_stop(); vc_engine_set_system(NULL,NULL,0,NULL); vc_engine_install_filter(NULL);
    vc_engine_set_gain_db(0); vc_engine_set_bypass(0);
    /* ohne Ausgleich: BlackHole 100 ppm langsamer → Puffer läuft leer → Lücke nach wenigen Minuten */
    vc_engine_set_clock_sync(0); assert(vc_engine_start(1,2,512,err,256)==0);
    int dOff=drift_run(-100,600,1000,1,&ppmS,&lk,&nOut);
    printf("  ohne Ausgleich, -100 ppm, 10 min: %d Aussetzer (Lücke) %s\n",dOff,dOff>0?"OK (erwartet)":"FEHLER"); assert(dOff>0);
    vc_engine_stop(); vc_engine_set_clock_sync(1);
    double cases[][2]={{-100,1000},{100,1000},{37,15000},{-250,15000}};
    for(int k=0;k<4;k++){
      assert(vc_engine_start(1,2,512,err,256)==0);
      int d=drift_run(cases[k][0],300,cases[k][1],1,&ppmS,&lk,&nOut);
      const float *y=g_dOut+nOut-65536; double wIn=2*M_PI*cases[k][1]/48000;
      double w=est_w(y,65536,wIn*(1+cases[k][0]*1e-6)); double res=fit_resid_db(y,65536,w);
      double ratioErr=(w/wIn-1)*1e6-cases[k][0];
      double mj=0; for(long i=nOut-200000;i<nOut;i++){ double j=fabs(g_dOut[i]-g_dOut[i-1]); if(j>mj) mj=j; }
      double slope=0.5*wIn;
      int good=d==0&&lk&&fabs(ppmS-cases[k][0])<1.0&&fabs(ratioErr)<0.5&&res<-100&&mj<slope*1.001;
      printf("  %+5.0f ppm, %5.0f Hz, 5 min: Aussetzer %d, gemessen %+.2f ppm, Restfehler %.1f dB, max. Sprung %.4f (Steigung %.4f) %s\n",
             cases[k][0],cases[k][1],d,ppmS,res,mj,slope,good?"OK":"FEHLER"); assert(good);
      vc_engine_stop();
    }
    /* Ultra Low: 64er-Puffer (1,3 ms), Callbacks bis 1 ms verspätet. Startet mit 2 Puffern; nach Aussetzern wächst der
       Sicherheitsabstand selbst, danach läuft es stabil */
    { int sizes[2]={64,128};
      for(int z=0;z<2;z++){
        assert(vc_engine_start(1,2,sizes[z],err,256)==0);
        int r0=vc_engine_ring_frames(), first=0;
        int second=jitter_run(sizes[z],-60,120,1.0,&first);
        int r1=vc_engine_ring_frames(); int good=second==0&&vc_engine_conv_block()==256;
        printf("  Ultra Low %3d Samples, Jitter bis 1 ms: Ring %d → %d Samples (%.1f → %.1f ms), Aussetzer erste Minute %d, zweite Minute %d %s\n",
               sizes[z],r0,r1,r0/48.0,r1/48.0,first,second,good?"OK":"FEHLER"); assert(good);
        vc_engine_stop(); }
      assert(vc_engine_start(1,2,64,err,256)==0);
      int first=0, second=jitter_run(64,-60,60,0.0,&first);
      int good=first==0&&second==0&&vc_engine_ring_frames()==2*64+32;
      printf("  Ultra Low 64 ohne Jitter: keine Aussetzer, Ring bleibt bei %d Samples (%.1f ms) %s\n",vc_engine_ring_frames(),vc_engine_ring_frames()/48.0,good?"OK":"FEHLER"); assert(good);
      vc_engine_stop(); }
    /* Ausgabegerät lehnt den kleinen Puffer ab und läuft mit 512 Samples (z. B. Bluetooth-Kopfhörer) */
    { fakeBufOut=512;
      assert(vc_engine_start(1,2,64,err,256)==0);
      int first=0, second=jitter_run(512,-60,60,0.3,&first);
      int good=first==0&&second==0;
      printf("  Gerät läuft mit 512 statt 64 Samples: Ring %d Samples, Aussetzer %d / %d %s\n",vc_engine_ring_frames(),first,second,good?"OK":"FEHLER");
      vc_engine_stop(); fakeBufOut=0; assert(good); }
    /* Bluetooth: mindestens 512er-Puffer und 4 Puffer Abstand, auch bei Ultra Low */
    { fakeTransport=kAudioDeviceTransportTypeBluetooth;
      assert(vc_engine_start(1,2,64,err,256)==0);
      int first=0, second=jitter_run(512,-60,60,2.0,&first);
      int good=vc_engine_hw_frames()==512&&first==0&&second==0&&vc_device_is_bluetooth(2);
      printf("  Bluetooth bei Ultra Low: Puffer %d, Ring %d Samples (%.1f ms), Jitter bis 2 ms: Aussetzer %d / %d %s\n",
             vc_engine_hw_frames(),vc_engine_ring_frames(),vc_engine_ring_frames()/48.0,first,second,good?"OK":"FEHLER");
      vc_engine_stop(); fakeTransport=0; assert(good); }
    /* Sample-Raten eines Geräts: feste Rate + Bereich → Standardraten, sortiert, ohne Doppelte */
    { double r[16]; int n=vc_device_rates(2,r,16);
      int good=n==4&&r[0]==44100&&r[1]==48000&&r[2]==88200&&r[3]==96000;
      printf("  Raten des Geräts (48 kHz + 44,1 … 96 kHz): %d →",n); for(int i=0;i<n;i++) printf(" %.0f",r[i]);
      printf(" %s\n",good?"OK":"FEHLER"); assert(good); }
    /* Messgerät (dBFS/LUFS) sieht die unveränderten BlackHole-Samples, nicht die umgerechneten:
       15 kHz bei 48 kHz trifft den Scheitel exakt (Sample-Peak 0,5 = -6,0206 dBFS) – umgerechnete Samples nicht */
    { assert(vc_engine_start(1,2,512,err,256)==0);
      vc_engine_set_gain_db(-12); vc_loudness_reset();
      drift_run(-250,40,15000,1,&ppmS,&lk,&nOut);
      float pk; vc_engine_input_stats(&pk);                       /* Spitze seit der letzten Abfrage */
      drift_run(-250,5,15000,1,&ppmS,&lk,&nOut);
      vc_engine_input_stats(&pk);
      double outPk=0; for(long i=nOut-48000;i<nOut;i++) if(fabs(g_dOut[i])>outPk) outPk=fabs(g_dOut[i]);
      double lu=vc_loudness_momentary();
      /* LUFS eines Sinus 0,5 in beiden Kanälen bei 15 kHz: K-Bewertung +~4,3 dB → Referenz über die Formel */
      int good=fabs(pk-(-6.0206))<0.001 && lk;
      printf("  Messgerät mit Taktausgleich (-250 ppm): Eingangs-Spitze %.4f dBFS (Rohsamples: -6.0206), Ausgang (Pegel -12 dB) %.2f dBFS, LUFS-M %.2f %s\n",
             pk,20*log10(outPk),lu,good?"OK":"FEHLER"); assert(good);
      vc_engine_set_gain_db(0); vc_engine_stop(); }
    /* ohne Zeitstempel (Rückfallebene): Füllstand direkt – regelt ebenfalls, keine Aussetzer */
    assert(vc_engine_start(1,2,512,err,256)==0);
    int d=drift_run(-80,1800,1000,0,&ppmS,&lk,&nOut);
    { int good=d==0&&lk&&fabs(ppmS+80)<10; printf("  ohne Zeitstempel (Rückfall), -80 ppm, 30 min: Aussetzer %d, gemessen %+.1f ppm %s\n",d,ppmS,good?"OK":"FEHLER"); assert(good); }
    vc_engine_stop(); }

  vc_engine_poll(); vc_engine_stop(); puts("Engine-Test bestanden.");
}
