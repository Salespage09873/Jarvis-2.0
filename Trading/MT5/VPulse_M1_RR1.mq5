//+------------------------------------------------------------------+
//| VPulse_M1_RR1.mq5 - M1 trend pullback research EA                |
//| RR 1:1. Research prototype only. Test with broker real ticks.      |
//+------------------------------------------------------------------+
#property strict
#property version "1.00"
#include <Trade/Trade.mqh>
CTrade trade;

input ENUM_TIMEFRAMES SignalTF=PERIOD_M1;
input int FastEMA=9, SlowEMA=21, RSIPeriod=7, ATRPeriod=14;
input double StopATR=1.20, MinBodyATR=0.15;
input bool FixedCashRisk=true;
input double CashRisk=2.0, RiskPercent=0.25;
input int MaxTradesDay=12, MaxLossesDay=3, CooldownBars=2;
input double DailyLossPct=2.0;
input int MaxSpreadPoints=0, DeviationPoints=20;
input bool EnableBuy=true, EnableSell=true, SinglePosition=true;
input long Magic=26112601;

int hFast=INVALID_HANDLE,hSlow=INVALID_HANDLE,hRSI=INVALID_HANDLE,hATR=INVALID_HANDLE;
datetime seenBar=0,lastEntry=0;

bool NewBar(){
 datetime t=iTime(_Symbol,SignalTF,0);
 if(t==0||t==seenBar)return false;
 seenBar=t; return true;
}
datetime Today(){
 MqlDateTime d; TimeToStruct(TimeCurrent(),d);
 d.hour=0;d.min=0;d.sec=0;return StructToTime(d);
}
bool OwnPosition(){
 for(int i=PositionsTotal()-1;i>=0;i--){
  ulong t=PositionGetTicket(i); if(!t)continue;
  if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
     PositionGetInteger(POSITION_MAGIC)==Magic)return true;
 }
 return false;
}
void Stats(int &trades,int &losses,double &net){
 trades=0;losses=0;net=0;
 if(!HistorySelect(Today(),TimeCurrent()))return;
 for(int i=0;i<HistoryDealsTotal();i++){
  ulong d=HistoryDealGetTicket(i);if(!d)continue;
  if(HistoryDealGetString(d,DEAL_SYMBOL)!=_Symbol ||
     HistoryDealGetInteger(d,DEAL_MAGIC)!=Magic)continue;
  long e=HistoryDealGetInteger(d,DEAL_ENTRY);
  double p=HistoryDealGetDouble(d,DEAL_PROFIT)+
           HistoryDealGetDouble(d,DEAL_SWAP)+HistoryDealGetDouble(d,DEAL_COMMISSION);
  if(e==DEAL_ENTRY_IN||e==DEAL_ENTRY_INOUT)trades++;
  if(e==DEAL_ENTRY_OUT||e==DEAL_ENTRY_OUT_BY||e==DEAL_ENTRY_INOUT){
   net+=p;if(p<0)losses++;
  }
 }
}
bool Guards(){
 int n,l;double pnl;Stats(n,l,pnl);
 double bal=AccountInfoDouble(ACCOUNT_BALANCE);
 if(n>=MaxTradesDay||l>=MaxLossesDay||bal<=0)return false;
 if(pnl<=-bal*DailyLossPct/100.0)return false;
 if(MaxSpreadPoints>0){
  MqlTick q;if(!SymbolInfoTick(_Symbol,q))return false;
  if((q.ask-q.bid)/_Point>MaxSpreadPoints)return false;
 }
 if(SinglePosition&&OwnPosition())return false;
 if(lastEntry>0){
  int bars=iBarShift(_Symbol,SignalTF,lastEntry,true);
  if(bars>=0&&bars<CooldownBars)return false;
 }
 return true;
}
double Lots(ENUM_ORDER_TYPE type,double entry,double sl){
 double risk=FixedCashRisk?CashRisk:AccountInfoDouble(ACCOUNT_BALANCE)*RiskPercent/100.0;
 double profit=0;
 if(risk<=0||!OrderCalcProfit(type,_Symbol,1.0,entry,sl,profit))return 0;
 double loss=MathAbs(profit);if(loss<=0)return 0;
 double step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
 double minv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
 double maxv=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
 if(step<=0||loss*minv>risk*1.02)return 0; // don't exceed risk to meet min lot
 double v=MathFloor((risk/loss)/step)*step;
 v=MathMax(minv,MathMin(maxv,v));
 return NormalizeDouble(v,8);
}
void Evaluate(){
 if(!Guards())return;
 double f[3],s[3],r[3],a[3];MqlRates c[3];
 ArraySetAsSeries(f,true);ArraySetAsSeries(s,true);ArraySetAsSeries(r,true);
 ArraySetAsSeries(a,true);ArraySetAsSeries(c,true);
 if(CopyBuffer(hFast,0,0,3,f)!=3||CopyBuffer(hSlow,0,0,3,s)!=3||
    CopyBuffer(hRSI,0,0,3,r)!=3||CopyBuffer(hATR,0,0,3,a)!=3||
    CopyRates(_Symbol,SignalTF,0,3,c)!=3)return;
 if(a[1]<=0||MathAbs(c[1].close-c[1].open)<a[1]*MinBodyATR)return;

 bool up=f[1]>s[1]&&c[1].close>s[1];
 bool dn=f[1]<s[1]&&c[1].close<s[1];
 bool buy=EnableBuy&&up&&c[1].low<=f[1]&&c[1].close>f[1]&&
          c[1].close>c[1].open&&r[1]>=50&&r[1]<=68&&r[2]<=r[1];
 bool sell=EnableSell&&dn&&c[1].high>=f[1]&&c[1].close<f[1]&&
           c[1].close<c[1].open&&r[1]<=50&&r[1]>=32&&r[2]>=r[1];
 if(!buy&&!sell)return;
 MqlTick q;if(!SymbolInfoTick(_Symbol,q))return;
 bool isBuy=buy;ENUM_ORDER_TYPE ot=isBuy?ORDER_TYPE_BUY:ORDER_TYPE_SELL;
 double entry=isBuy?q.ask:q.bid,dist=a[1]*StopATR;
 double sl=isBuy?entry-dist:entry+dist,tp=isBuy?entry+dist:entry-dist;
 int digits=(int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS);
 sl=NormalizeDouble(sl,digits);tp=NormalizeDouble(tp,digits);
 int stopLevel=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
 if(MathAbs(entry-sl)<stopLevel*_Point||MathAbs(entry-tp)<stopLevel*_Point)return;
 double volume=Lots(ot,entry,sl);if(volume<=0)return;
 trade.SetExpertMagicNumber(Magic);trade.SetDeviationInPoints(DeviationPoints);
 trade.SetTypeFillingBySymbol(_Symbol);
 bool ok=isBuy?trade.Buy(volume,_Symbol,0,sl,tp,"VPulse RR1 buy"):
                trade.Sell(volume,_Symbol,0,sl,tp,"VPulse RR1 sell");
 if(ok&&(trade.ResultRetcode()==TRADE_RETCODE_DONE||
          trade.ResultRetcode()==TRADE_RETCODE_PLACED))
  lastEntry=iTime(_Symbol,SignalTF,0);
 else Print("Trade failed: ",trade.ResultRetcode()," ",trade.ResultRetcodeDescription());
}
int OnInit(){
 if(FastEMA<2||SlowEMA<=FastEMA||StopATR<=0||CashRisk<=0)return INIT_PARAMETERS_INCORRECT;
 hFast=iMA(_Symbol,SignalTF,FastEMA,0,MODE_EMA,PRICE_CLOSE);
 hSlow=iMA(_Symbol,SignalTF,SlowEMA,0,MODE_EMA,PRICE_CLOSE);
 hRSI=iRSI(_Symbol,SignalTF,RSIPeriod,PRICE_CLOSE);
 hATR=iATR(_Symbol,SignalTF,ATRPeriod);
 if(hFast==INVALID_HANDLE||hSlow==INVALID_HANDLE||hRSI==INVALID_HANDLE||hATR==INVALID_HANDLE)return INIT_FAILED;
 trade.SetExpertMagicNumber(Magic);trade.SetTypeFillingBySymbol(_Symbol);
 return INIT_SUCCEEDED;
}
void OnDeinit(const int reason){
 if(hFast!=INVALID_HANDLE)IndicatorRelease(hFast);
 if(hSlow!=INVALID_HANDLE)IndicatorRelease(hSlow);
 if(hRSI!=INVALID_HANDLE)IndicatorRelease(hRSI);
 if(hATR!=INVALID_HANDLE)IndicatorRelease(hATR);
}
void OnTick(){if(NewBar())Evaluate();}
