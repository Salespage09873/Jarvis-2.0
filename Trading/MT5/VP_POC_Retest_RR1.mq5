//+------------------------------------------------------------------+
//| VP_POC_Retest_RR1.mq5                                            |
//| Volume Profile breakout -> POC retest -> reaction breakout        |
//| Profile uses bar tick-volume distributed across each bar range.   |
//| This is an approximation, not exchange-traded volume-at-price.     |
//+------------------------------------------------------------------+
#property strict
#property version "1.00"
#include <Trade/Trade.mqh>
CTrade trade;

input ENUM_TIMEFRAMES ProfileTF = PERIOD_M5;
input int ProfileBars = 20;
input int ProfileBins = 100;
input double ValueAreaPercent = 70.0;
input double POCTolerancePoints = 30;
input double StopBufferPoints = 10;
input double RiskCash = 2.0;
input int MaxTradesPerDay = 12;
input int MaxLossesPerDay = 3;
input double DailyLossPercent = 2.0;
input int SignalExpiryBars = 3;
input int MaxSpreadPoints = 0;
input int SlippagePoints = 20;
input bool AllowBuy = true;
input bool AllowSell = true;
input bool OnePositionAtATime = true;
input long MagicNumber = 26112602;

datetime lastBarTime=0;
int breakoutDirection=0; // +1 long, -1 short
datetime breakoutTime=0;
int pendingDirection=0;
double pendingTrigger=0, pendingSL=0;
datetime pendingSignalTime=0;
double cachedPOC=0, cachedVAH=0, cachedVAL=0;

//+------------------------------------------------------------------+
bool IsNewBar()
{
   datetime t=iTime(_Symbol,ProfileTF,0);
   if(t==0 || t==lastBarTime) return false;
   lastBarTime=t;
   return true;
}
//+------------------------------------------------------------------+
datetime DayStart()
{
   MqlDateTime d; TimeToStruct(TimeCurrent(),d);
   d.hour=0; d.min=0; d.sec=0;
   return StructToTime(d);
}
//+------------------------------------------------------------------+
void GetDailyStats(int &entries,int &losses,double &net)
{
   entries=0; losses=0; net=0;
   if(!HistorySelect(DayStart(),TimeCurrent())) return;

   for(int i=0;i<HistoryDealsTotal();i++)
   {
      ulong deal=HistoryDealGetTicket(i);
      if(!deal) continue;
      if(HistoryDealGetString(deal,DEAL_SYMBOL)!=_Symbol) continue;
      if(HistoryDealGetInteger(deal,DEAL_MAGIC)!=MagicNumber) continue;

      long entry=HistoryDealGetInteger(deal,DEAL_ENTRY);
      double p=HistoryDealGetDouble(deal,DEAL_PROFIT)
              +HistoryDealGetDouble(deal,DEAL_SWAP)
              +HistoryDealGetDouble(deal,DEAL_COMMISSION);

      if(entry==DEAL_ENTRY_IN || entry==DEAL_ENTRY_INOUT) entries++;
      if(entry==DEAL_ENTRY_OUT || entry==DEAL_ENTRY_OUT_BY || entry==DEAL_ENTRY_INOUT)
      {
         net+=p;
         if(p<0) losses++;
      }
   }
}
//+------------------------------------------------------------------+
bool HasOurPosition()
{
   for(int i=PositionsTotal()-1;i>=0;i--)
   {
      ulong ticket=PositionGetTicket(i);
      if(!ticket) continue;
      if(PositionGetString(POSITION_SYMBOL)==_Symbol &&
         PositionGetInteger(POSITION_MAGIC)==MagicNumber) return true;
   }
   return false;
}
//+------------------------------------------------------------------+
bool TradingAllowed()
{
   int n,l; double pnl;
   GetDailyStats(n,l,pnl);
   double bal=AccountInfoDouble(ACCOUNT_BALANCE);
   if(n>=MaxTradesPerDay || l>=MaxLossesPerDay || bal<=0) return false;
   if(pnl<=-bal*DailyLossPercent/100.0) return false;

   if(MaxSpreadPoints>0)
   {
      MqlTick q;
      if(!SymbolInfoTick(_Symbol,q)) return false;
      if((q.ask-q.bid)/_Point>MaxSpreadPoints) return false;
   }
   if(OnePositionAtATime && HasOurPosition()) return false;
   return true;
}
//+------------------------------------------------------------------+
//| Calculate approximate volume profile from previous closed bars    |
//| Each bar's tick volume is spread evenly over its high-low range.  |
//+------------------------------------------------------------------+
bool BuildProfile(double &poc,double &vah,double &val)
{
   if(ProfileBars<5 || ProfileBins<20) return false;
   MqlRates rates[];
   ArraySetAsSeries(rates,true);
   int got=CopyRates(_Symbol,ProfileTF,1,ProfileBars,rates);
   if(got<ProfileBars) return false;

   double hi=rates[0].high, lo=rates[0].low;
   for(int i=1;i<got;i++)
   {
      if(rates[i].high>hi) hi=rates[i].high;
      if(rates[i].low<lo) lo=rates[i].low;
   }
   if(hi<=lo) return false;

   double binSize=(hi-lo)/ProfileBins;
   double vol[];
   ArrayResize(vol,ProfileBins);
   ArrayInitialize(vol,0.0);

   for(int i=0;i<got;i++)
   {
      double barLow=rates[i].low, barHigh=rates[i].high;
      double tickVol=(double)rates[i].tick_volume;
      if(tickVol<=0) continue;
      int first=(int)MathFloor((barLow-lo)/binSize);
      int last=(int)MathFloor((barHigh-lo)/binSize);
      first=MathMax(0,MathMin(ProfileBins-1,first));
      last=MathMax(0,MathMin(ProfileBins-1,last));
      int count=last-first+1;
      if(count<1) continue;
      double share=tickVol/count;
      for(int b=first;b<=last;b++) vol[b]+=share;
   }

   int pocIndex=0;
   double total=0, maxVol=0;
   for(int b=0;b<ProfileBins;b++)
   {
      total+=vol[b];
      if(vol[b]>maxVol){maxVol=vol[b];pocIndex=b;}
   }
   if(total<=0 || maxVol<=0) return false;

   double target=total*MathMax(1.0,MathMin(99.0,ValueAreaPercent))/100.0;
   int left=pocIndex,right=pocIndex;
   double accumulated=vol[pocIndex];

   while(accumulated<target && (left>0 || right<ProfileBins-1))
   {
      double leftVol=(left>0)?vol[left-1]:-1;
      double rightVol=(right<ProfileBins-1)?vol[right+1]:-1;
      if(rightVol>leftVol)
      {
         right++;
         accumulated+=vol[right];
      }
      else
      {
         if(left>0){left--;accumulated+=vol[left];}
         else if(right<ProfileBins-1){right++;accumulated+=vol[right];}
      }
   }

   poc=lo+(pocIndex+0.5)*binSize;
   val=lo+left*binSize;
   vah=lo+(right+1)*binSize;
   return true;
}
//+------------------------------------------------------------------+
double CalculateLots(ENUM_ORDER_TYPE type,double entry,double sl)
{
   double risk=RiskCash;
   if(risk<=0) return 0;

   double profit=0;
   if(!OrderCalcProfit(type,_Symbol,1.0,entry,sl,profit)) return 0;
   double loss=MathAbs(profit);
   if(loss<=0) return 0;

   double step=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_STEP);
   double minLot=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MIN);
   double maxLot=SymbolInfoDouble(_Symbol,SYMBOL_VOLUME_MAX);
   if(step<=0 || loss*minLot>risk*1.001) return 0;

   double lots=MathFloor((risk/loss)/step)*step;
   lots=MathMax(minLot,MathMin(maxLot,lots));
   return NormalizeDouble(lots,8);
}
//+------------------------------------------------------------------+
void OnNewClosedBar()
{
   double poc,vah,val;
   if(!BuildProfile(poc,vah,val)) return;
   cachedPOC=poc; cachedVAH=vah; cachedVAL=val;

   MqlRates c[];
   ArraySetAsSeries(c,true);
   if(CopyRates(_Symbol,ProfileTF,0,3,c)!=3) return;
   MqlRates closed=c[1];
   double tol=POCTolerancePoints*_Point;

   // Breakout of the value area establishes direction.
   if(closed.close>vah)
   {
      breakoutDirection=1;
      breakoutTime=closed.time;
      pendingDirection=0;
      return;
   }
   if(closed.close<val)
   {
      breakoutDirection=-1;
      breakoutTime=closed.time;
      pendingDirection=0;
      return;
   }

   // After breakout, wait for a reaction candle that retests POC.
   if(breakoutDirection==1 && AllowBuy && closed.time>breakoutTime)
   {
      bool touched=(closed.low<=poc+tol && closed.high>=poc-tol);
      bool bullish=(closed.close>closed.open && closed.close>poc);
      if(touched && bullish)
      {
         pendingDirection=1;
         pendingTrigger=closed.high;
         pendingSL=closed.low-StopBufferPoints*_Point;
         pendingSignalTime=closed.time;
      }
   }
   else if(breakoutDirection==-1 && AllowSell && closed.time>breakoutTime)
   {
      bool touched=(closed.low<=poc+tol && closed.high>=poc-tol);
      bool bearish=(closed.close<closed.open && closed.close<poc);
      if(touched && bearish)
      {
         pendingDirection=-1;
         pendingTrigger=closed.low;
         pendingSL=closed.high+StopBufferPoints*_Point;
         pendingSignalTime=closed.time;
      }
   }

   // Cancel setup if breakout direction is invalidated by value area.
   if(breakoutDirection==1 && closed.close<val) breakoutDirection=0;
   if(breakoutDirection==-1 && closed.close>vah) breakoutDirection=0;

   if(pendingDirection!=0)
   {
      int age=iBarShift(_Symbol,ProfileTF,pendingSignalTime,true);
      if(age>SignalExpiryBars || age<0) pendingDirection=0;
   }
}
//+------------------------------------------------------------------+
void TryEntry()
{
   if(pendingDirection==0 || !TradingAllowed()) return;
   MqlTick q;
   if(!SymbolInfoTick(_Symbol,q)) return;

   bool buy=(pendingDirection==1);
   double entry=buy?q.ask:q.bid;

   if(buy && entry<=pendingTrigger) return;
   if(!buy && entry>=pendingTrigger) return;

   double sl=pendingSL;
   double distance=MathAbs(entry-sl);
   if(distance<=2*_Point) {pendingDirection=0;return;}

   double tp=buy?entry+distance:entry-distance;
   int digits=(int)SymbolInfoInteger(_Symbol,SYMBOL_DIGITS);
   sl=NormalizeDouble(sl,digits);
   tp=NormalizeDouble(tp,digits);

   int minStop=(int)SymbolInfoInteger(_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
   if(MathAbs(entry-sl)<minStop*_Point || MathAbs(entry-tp)<minStop*_Point)
      return;

   ENUM_ORDER_TYPE type=buy?ORDER_TYPE_BUY:ORDER_TYPE_SELL;
   double lots=CalculateLots(type,entry,sl);
   if(lots<=0)
   {
      Print("Volume Profile EA: minimum lot exceeds configured cash risk.");
      pendingDirection=0;
      return;
   }

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePoints);
   trade.SetTypeFillingBySymbol(_Symbol);

   bool ok=buy
      ?trade.Buy(lots,_Symbol,0,sl,tp,"VP POC retest buy")
      :trade.Sell(lots,_Symbol,0,sl,tp,"VP POC retest sell");

   if(ok && (trade.ResultRetcode()==TRADE_RETCODE_DONE ||
             trade.ResultRetcode()==TRADE_RETCODE_PLACED))
   {
      Print("VP trade opened. Lots=",lots," SL=",sl," TP=",tp,
            " POC=",cachedPOC," VAH=",cachedVAH," VAL=",cachedVAL);
      pendingDirection=0;
      breakoutDirection=0;
   }
   else
   {
      Print("Order failed: ",trade.ResultRetcode()," ",
            trade.ResultRetcodeDescription());
   }
}
//+------------------------------------------------------------------+
int OnInit()
{
   if(ProfileBars<5 || ProfileBins<20 || ValueAreaPercent<=0 ||
      ValueAreaPercent>=100 || RiskCash<=0 || StopBufferPoints<0)
      return INIT_PARAMETERS_INCORRECT;

   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetTypeFillingBySymbol(_Symbol);
   return INIT_SUCCEEDED;
}
//+------------------------------------------------------------------+
void OnTick()
{
   if(IsNewBar())
      OnNewClosedBar();

   TryEntry();
}
//+------------------------------------------------------------------+
