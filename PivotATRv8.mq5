//+------------------------------------------------------------------+
//|                                                    PivotATRv8.mq5  |
//|   Pivot Point do Monteiro - versao ATR (vencedora da varredura)  |
//|   Ativo: WIN (mini indice B3) | Timeframe do grafico: M5         |
//+------------------------------------------------------------------+
//  CONFIG VALIDADA POR WALK-FORWARD (900 combinacoes, 4 granularidades):
//    k=60 | stop = 1,6 x ATR14(ontem) | trailing = 0,2 x ATR14(ontem)
//    alvo = R1/S1 | 2 trades/dia | janela 10h-16h | MA21
//    stop 1,6xATR / trail 0,2xATR foi escolhido em 6 de 6 janelas.
//
//  OUT-OF-SAMPLE (a unica medida honesta):
//    12m/3m: 148 trades | +8.400 pts  | t 3,06 | acerto 68% | 3/3 janelas +
//     9m/3m: 211 trades | +11.460 pts | t 3,53 | acerto 68% | 4/4 janelas +
//     6m/3m: 302 trades | +13.132 pts | t 3,61 | acerto 68% | 5/6 janelas +
//    12m/6m: 191 trades | +6.838 pts  | t 3,54 | acerto 71% | 2/2 janelas +
//
//  IN-SAMPLE (referencia, NAO usar como expectativa):
//    635 trades | +29.354 pts | media +46,2/trade | t 6,35 | acerto 69%
//    DD -957 pts | max 5 perdas seguidas | pior trade -656 pts
//
//  REGRAS (sem look-ahead):
//    PP = (H+L+C de ontem)/3 | R1 = 2PP - L | S1 = 2PP - H
//    ATR = ATR14 do 5m de ONTEM (defasado 1 dia, sem look-ahead)
//    COMPRA: candle de 5min toca o PP e fecha acima, MA21 >= PP + K
//            entrada na ABERTURA do candle seguinte (nao no toque)
//            stop = entrada - 1,6 x ATR | alvo = R1
//    VENDA : espelho (MA21 <= PP - K), stop = entrada + 1,6 x ATR, alvo = S1
//    trailing: 0,2 x ATR (move so a favor, nunca contra)
//    zera as 17h
//
//  INSTALACAO
//    1. Arquivo > Abrir pasta de dados > MQL5 > Experts > salve este .mq5
//    2. No MetaEditor: F7 (compilar). Deve dar "0 errors"
//    3. Arraste para o grafico do WIN, timeframe M5
//    4. Habilite: botao "Algo Trading" verde + aba Expert Advisors permitir
//
//  IMPORTANTE: InPaper=false por padrao = ENVIA ORDEM.
//              CONTA DEMO  + InPaper=false -> ordens SIMULADAS. E o modo
//                correto para medir performance (P&L, acerto, drawdown).
//              CONTA REAL  + InPaper=false -> DINHEIRO DE VERDADE.
//                Se ainda nao validou o setup, use InPaper=true.
//              O EA imprime a conta no log na primeira linha (DEMO ou REAL).
//+------------------------------------------------------------------+
#property copyright "Diario BI Operacoes"
#property version   "8.00"
#property strict

#include <Trade\Trade.mqh>

//====================== PARAMETROS ======================
input group           "=== Operacao ==="
input bool   InPaper            = false;   // PAPER: true = so loga, NAO envia ordem (backtest: deixe FALSE)
input double QtdContratos       = 1.0;     // contratos por trade
input int    MaxTradesDia       = 2;       // maximo de trades no dia
input int    HoraInicio         = 10;      // comeca a operar (hora do servidor)
input int    HoraFim            = 16;      // para de abrir novas posicoes
input int    HoraZeragem        = 17;      // zera o que sobrou

input group           "=== Setup (config vencedora ATR) ==="
input double KAfast             = 60.0;    // pts minimos entre MA21 e o PP
input double StopATR            = 1.6;     // stop = StopATR x ATR14(ontem)
input double TrailATR           = 0.2;     // trailing = TrailATR x ATR14(ontem)
input int    PeriodoMA          = 21;      // periodo da media (em candles do grafico)
input int    PeriodoATR         = 14;      // periodo do ATR (em candles do grafico)
input double ATRMinimo          = 40.0;    // piso do ATR em pts (protecao contra gap)
input double ATRMaximo          = 600.0;   // teto do ATR em pts (protecao contra gap)
input bool   UsarTrailing       = true;    // stop movel
input bool   AlvoR1S1           = true;    // true = R1/S1 | false = MA21

input group           "=== Tecnico ==="
input long   MagicNumber        = 20261129;
input int    SlippagePontos     = 10;
input bool   NotificarCelular   = true;    // push no app MetaTrader (requer configuracao)
input bool   LogDiagnostico     = false;   // loga cada candle avaliado (use so p/ diagnosticar)

//========================================================
CTrade  trade;
double  pp = 0.0, r1 = 0.0, s1 = 0.0;
double  atrOntem = 0.0;
datetime diaAtual = 0;
int     tradesHoje = 0;
datetime ultimaBarraAvaliada = 0;

// estado do trailing (por posicao)
double  trailStopAtual = 0.0;
double  trailExtremo   = 0.0;
ulong   trailTicket    = 0;

int     hDiag = INVALID_HANDLE;   // arquivo de diagnostico

// contadores para o resumo do backtest
int     cBarras     = 0;
int     cToques     = 0;
int     cSinais     = 0;
int     cOrdensOk   = 0;
int     cOrdensErro = 0;
int     cPaperBlock = 0;

//+------------------------------------------------------------------+
//| Rodando no Strategy Tester?                                      |
//+------------------------------------------------------------------+
bool EhTester()
{
   // MQL_TESTER pode falhar em algumas versoes do MT5.
   // Alternativa: o tester nao tem AccountInfoInteger(ACCOUNT_LOGIN) real.
   return(MQLInfoInteger(MQL_TESTER) != 0);
}

//+------------------------------------------------------------------+
//| Conta DEMO? (o MT5 expoe isso em ACCOUNT_TRADE_MODE)             |
//+------------------------------------------------------------------+
bool ContaDemo()
{
   long modo = AccountInfoInteger(ACCOUNT_TRADE_MODE);
   return(modo == ACCOUNT_TRADE_MODE_DEMO || modo == ACCOUNT_TRADE_MODE_CONTEST);
}

//+------------------------------------------------------------------+
//| Hora do SERVIDOR (o tester pode rodar em outro fuso)             |
//+------------------------------------------------------------------+
int HoraServidor(datetime t)
{
   MqlDateTime d;
   TimeToStruct(t, d);
   return(d.hour);
}

//+------------------------------------------------------------------+
//| Modo paper de verdade? (no tester sempre opera)                  |
//+------------------------------------------------------------------+
bool ModoPaper()
{
   // SEM deteccao automatica de tester (foi o que falhou antes):
   // o controle e 100% o parametro InPaper.
   return(InPaper);
}

//+------------------------------------------------------------------+
//| Notificacao push no app MetaTrader do celular                     |
//+------------------------------------------------------------------+
void Notificar(string msg)
{
   Print(msg);
   if(NotificarCelular && !EhTester())
      SendNotification(msg);
}

//+------------------------------------------------------------------+
int OnInit()
{
   trade.SetExpertMagicNumber(MagicNumber);
   trade.SetDeviationInPoints(SlippagePontos);
   trade.SetTypeFilling(ORDER_FILLING_RETURN);

   if(_Period != PERIOD_M5)
   {
      Print("ERRO FATAL: o setup foi validado em M5. Grafico atual: ", EnumToString(_Period));
      Print("           Selecione M5 no Testador/grafico e rode de novo.");
      return(INIT_FAILED);
   }

   hDiag = FileOpen("PivotATR_diag.csv", FILE_WRITE|FILE_CSV|FILE_ANSI, ';');
   if(hDiag != INVALID_HANDLE)
      FileWrite(hDiag, "data", "hora", "pp", "atr", "cH", "cL", "cC", "ma21", "decisao");

   if(!CalcularPivot())
   {
      Print("AVISO: pivo ainda indisponivel (mercado fechado / historico curto).");
      Print("       O EA continua carregado e tenta de novo a cada tick/barra.");
      Print("       Dica: abra WINZ26 no grafico D1 uma vez para o MT5 baixar o historico.");
   }

   if(!CalcularATR())
   {
      Print("AVISO: ATR ainda indisponivel. O EA continua carregado.");
   }

   // ---- CHECAGEM DE HISTORICO (causa classica de "0 trades" no tester)
   int nb5 = Bars(_Symbol, _Period);
   int nbD1 = Bars(_Symbol, PERIOD_D1);
   datetime t5  = (nb5 > 0) ? iTime(_Symbol, _Period, nb5 - 1) : 0;
   datetime t5l = (nb5 > 0) ? iTime(_Symbol, _Period, 0) : 0;
   datetime tD1 = (nbD1 > 0) ? iTime(_Symbol, PERIOD_D1, nbD1 - 1) : 0;
   PrintFormat("HISTORICO: %s tem %d barras M5 (de %s ate %s) | %d barras D1 (de %s)",
               _Symbol, nb5, TimeToString(t5, TIME_DATE), TimeToString(t5l, TIME_DATE|TIME_MINUTES),
               nbD1, TimeToString(tD1, TIME_DATE));
   if(nb5 < 500)
      Print(">>> POUCAS BARRAS M5: o testador vai operar quase nada. Sincronize o historico do WINZ26.");
   if(nbD1 < 5)
      Print(">>> POUCAS BARRAS D1: sem historico diario o pivo nao sai (o EA cai no M15).");

   Print("CONTA: ", IntegerToString(AccountInfoInteger(ACCOUNT_LOGIN)), " | ",
         AccountInfoString(ACCOUNT_COMPANY), " | ",
         (ContaDemo() ? "DEMO (dinheiro simulado)" : "REAL (dinheiro de verdade)"),
         " | moeda ", AccountInfoString(ACCOUNT_CURRENCY));
   PrintFormat("=== PivotATR v8.00 INICIADO === %s | paper=%s | TESTER=%s | PP=%.0f R1=%.0f S1=%.0f | ATR=%.0f",
               _Symbol, (ModoPaper()?"SIM":"NAO"), (EhTester()?"SIM":"NAO"), pp, r1, s1, atrOntem);
   PrintFormat("CONTROLE: tick=%s period=%s periodo_MA=%d atr=%.0f horas %d-%d papel=%s",
               _Symbol, EnumToString(_Period), PeriodoMA, atrOntem, HoraInicio, HoraFim,
               (InPaper?"TRUE":"FALSE"));
   PrintFormat("stop=%.1fxATR | trail=%.1fxATR | k=%.0f | maxTrades=%d | janela %d-%dh | alvo=%s",
               StopATR, TrailATR, KAfast, MaxTradesDia, HoraInicio, HoraFim,
               (AlvoR1S1 ? "R1/S1" : "MA21"));

   if(NotificarCelular)
      Print("DICA: para push no celular, configure o MetaQuotes ID em Ferramentas > Opcoes > Notificacoes");

   if(!ModoPaper() && !EhTester() && !ContaDemo())
      Print(">>> ATENCAO: InPaper=false em conta REAL = ORDEM DE VERDADE COM DINHEIRO. Para simular, use InPaper=true.");
   if(!ModoPaper() && ContaDemo())
      Print(">>> OK: conta DEMO com InPaper=false = ordens simuladas, sem dinheiro real.");

   Notificar(StringFormat("PivotEA_ATR iniciado %s | PP=%.0f | ATR=%.0f | paper=%s",
                          _Symbol, pp, atrOntem, (ModoPaper()?"SIM":"NAO")));
   return(INIT_SUCCEEDED);
}

//+------------------------------------------------------------------+
void OnDeinit(const int reason)
{
   Print("=== PivotATR v8.00 FINALIZADO (motivo ", reason, ") ===");
   PrintFormat("RESUMO: barras avaliadas=%d | toques no PP=%d | sinais=%d | ordens OK=%d | erros=%d | bloqueadas por PAPER=%d",
               cBarras, cToques, cSinais, cOrdensOk, cOrdensErro, cPaperBlock);
   if(cPaperBlock > 0 && cOrdensOk == 0)
      Print(">>> PROBLEMA: InPaper=true bloqueou TODAS as ordens. Mude InPaper para FALSE.");
   if(cSinais == 0)
      Print(">>> NENHUM SINAL gerado: o preco nao tocou o PP na janela, ou a janela de horas esta errada.");

   if(hDiag != INVALID_HANDLE)
   {
      FileWrite(hDiag, "FIM", "", DoubleToString(pp,0), DoubleToString(atrOntem,0),
                IntegerToString(cBarras), IntegerToString(cToques), IntegerToString(cSinais),
                IntegerToString(cOrdensOk), IntegerToString(cPaperBlock));
      FileFlush(hDiag);
      FileClose(hDiag);
   }

   int h = FileOpen("PivotATR_resumo.txt", FILE_WRITE|FILE_TXT|FILE_ANSI);
   if(h != INVALID_HANDLE)
   {
      FileWriteString(h, StringFormat("barras=%d toques=%d sinais=%d ordensOK=%d erros=%d paperBlock=%d\r\n",
                                      cBarras, cToques, cSinais, cOrdensOk, cOrdensErro, cPaperBlock));
      FileWriteString(h, StringFormat("InPaper=%s PP=%.0f ATR=%.0f k=%.0f stop=%.1fxATR trail=%.1fxATR janela=%d-%d\r\n",
                                      (InPaper?"TRUE":"FALSE"), pp, atrOntem, KAfast, StopATR, TrailATR, HoraInicio, HoraFim));
      FileClose(h);
   }
}

//+------------------------------------------------------------------+
//| Pregao ainda em formacao?                                        |
//+------------------------------------------------------------------+
bool EmFormacao(datetime tBarra)
{
   MqlDateTime b, loc;
   TimeToStruct(tBarra, b);
   // SEMPRE TimeCurrent(): no tester e a data do backtest; ao vivo, a do servidor.
   // TimeLocal() NUNCA deve ser usado aqui (no tester seria a data real do PC).
   TimeToStruct(TimeCurrent(), loc);

   bool mesmoDiaLocal = (b.year == loc.year && b.mon == loc.mon && b.day == loc.day);
   if(!mesmoDiaLocal) return(false);
   return(loc.hour >= 8 && loc.hour < 19);
}

//+------------------------------------------------------------------+
//| Grava o pivo a partir de H/L/C de um pregao fechado              |
//+------------------------------------------------------------------+
bool GravarPivot(double h, double l, double c, datetime quando, string origem)
{
   if(h <= 0 || l <= 0 || c <= 0)
   {
      PrintFormat("PIVO: candle invalido H=%.1f L=%.1f C=%.1f (%s)", h, l, c, origem);
      return(false);
   }

   pp = (h + l + c) / 3.0;
   r1 = 2.0 * pp - l;
   s1 = 2.0 * pp - h;

   PrintFormat("PIVO (%s) [%s]: PP=%.0f | R1=%.0f | S1=%.0f | base H=%.0f L=%.0f C=%.0f [%s]",
               _Symbol, origem, pp, r1, s1, h, l, c,
               TimeToString(quando, TIME_DATE));
   return(true);
}

//+------------------------------------------------------------------+
//| Fonte 1: candle diario (D1) do ultimo pregao fechado             |
//+------------------------------------------------------------------+
bool PivotDoD1(double &h, double &l, double &c, datetime &quando)
{
   MqlRates d1[];
   ArraySetAsSeries(d1, true);
   int n = CopyRates(_Symbol, PERIOD_D1, 0, 40, d1);
   if(n < 2) return(false);   // precisa de pelo menos 2 barras (hoje + ontem)

   // O candle D1[0] e o dia ATUAL (em formacao). O pivo usa o ANTERIOR (fechado).
   // Nao depende de relogio: sempre pega d1[1] (o ultimo fechado).
   h = d1[1].high; l = d1[1].low; c = d1[1].close; quando = d1[1].time;
   return(h > 0 && l > 0 && c > 0);
}

//+------------------------------------------------------------------+
//| Fonte 2: agrega M15 do ultimo pregao fechado                     |
//+------------------------------------------------------------------+
bool PivotIntraday(double &h, double &l, double &c, datetime &quando, int &nBarras)
{
   MqlRates b[];
   ArraySetAsSeries(b, true);
   int n = CopyRates(_Symbol, PERIOD_M15, 0, 3000, b);
   if(n < 2) return(false);

   // Pula o dia ATUAL (em formacao) e pega o ANTERIOR (fechado)
   MqlDateTime hoje;
   TimeToStruct(b[0].time, hoje);

   int k = 0;
   while(k < n)
   {
      MqlDateTime d;
      TimeToStruct(b[k].time, d);
      if(d.year == hoje.year && d.mon == hoje.mon && d.day == hoje.day)
         k++;
      else
         break;
   }
   if(k >= n) return(false);

   MqlDateTime ref;
   TimeToStruct(b[k].time, ref);
   quando  = b[k].time;
   c       = b[k].close;
   nBarras = 0;
   h = 0; l = 0;

   for(; k < n; k++)
   {
      MqlDateTime d;
      TimeToStruct(b[k].time, d);
      if(d.year != ref.year || d.mon != ref.mon || d.day != ref.day) break;

      if(h <= 0 || b[k].high > h) h = b[k].high;
      if(l <= 0 || b[k].low  < l) l = b[k].low;
      nBarras++;
   }
   return(h > 0 && l > 0 && c > 0 && nBarras >= 5);
}

//+------------------------------------------------------------------+
//| Pivo: usa a fonte MAIS RECENTE entre D1 e intraday               |
//+------------------------------------------------------------------+
bool CalcularPivot()
{
   SymbolSelect(_Symbol, true);

   PrintFormat("RELOGIO: servidor %s",
               TimeToString(TimeCurrent(), TIME_DATE|TIME_MINUTES));

   double hD = 0, lD = 0, cD = 0; datetime qD = 0;
   bool okD = PivotDoD1(hD, lD, cD, qD);

   double hI = 0, lI = 0, cI = 0; datetime qI = 0; int nbI = 0;
   bool okI = PivotIntraday(hI, lI, cI, qI, nbI);

   bool ok = false;
   if(okD && okI)
   {
      if(qD != qI)
         PrintFormat("PIVO: D1 traz %s | M15 traz %s -> usando a mais recente",
                     TimeToString(qD, TIME_DATE), TimeToString(qI, TIME_DATE));
      ok = (qD >= qI) ? GravarPivot(hD, lD, cD, qD, "D1")
                      : GravarPivot(hI, lI, cI, qI, StringFormat("M15/%d barras", nbI));
   }
   else if(okD) ok = GravarPivot(hD, lD, cD, qD, "D1");
   else if(okI) ok = GravarPivot(hI, lI, cI, qI, StringFormat("M15/%d barras", nbI));
   else
   {
      Print("PIVO: sem dado (D1 e M15 vazios). Abra WINZ26 em D1 uma vez.");
      return(false);
   }
   if(!ok) return(false);

   datetime qsel = (okD && okI && qD >= qI) ? qD : qI;
   int dias = (int)((TimeCurrent() - qsel) / 86400);
   if(dias > 4)
      PrintFormat("AVISO: pivo usa pregao de %d dias atras (%s) - confira a base!",
                  dias, TimeToString(qsel, TIME_DATE));
   return(true);
}

//+------------------------------------------------------------------+
//| ATR14 do 5m de ONTEM (defasado 1 dia, sem look-ahead)            |
//+------------------------------------------------------------------+
bool CalcularATR()
{
   MqlRates b[];
   ArraySetAsSeries(b, true);
   int n = CopyRates(_Symbol, _Period, 0, 3000, b);
   if(n < PeriodoATR + 50) return(false);

   // Pula o dia ATUAL (em formacao) e pega o ANTERIOR (fechado)
   MqlDateTime hoje;
   TimeToStruct(b[0].time, hoje);

   int k = 0;
   while(k < n)
   {
      MqlDateTime d;
      TimeToStruct(b[k].time, d);
      if(d.year == hoje.year && d.mon == hoje.mon && d.day == hoje.day)
         k++;
      else
         break;
   }
   if(k >= n) return(false);

   // acha o ultimo dia fechado
   MqlDateTime ref;
   TimeToStruct(b[k].time, ref);

   // coleta as barras desse dia (do mais recente ao mais antigo)
   double trs[];
   ArrayResize(trs, 0);
   int cnt = 0;
   for(int j = k; j < n; j++)
   {
      MqlDateTime d;
      TimeToStruct(b[j].time, d);
      if(d.year != ref.year || d.mon != ref.mon || d.day != ref.day) break;

      // ArraySetAsSeries(true): indice MAIOR = candle MAIS ANTIGO.
      // O fechamento do candle ANTERIOR (no tempo) e b[j+1].
      // Se j+1 estourar o dia, usa a abertura do proprio candle.
      double prev_c;
      if(j + 1 < n)
      {
         MqlDateTime dprev;
         TimeToStruct(b[j + 1].time, dprev);
         if(dprev.year == ref.year && dprev.mon == ref.mon && dprev.day == ref.day)
            prev_c = b[j + 1].close;      // mesmo dia: ok
         else
            prev_c = b[j].open;           // primeira barra do dia
      }
      else
         prev_c = b[j].open;

      double tr = MathMax(b[j].high - b[j].low,
                          MathMax(MathAbs(b[j].high - prev_c),
                                  MathAbs(b[j].low - prev_c)));
      ArrayResize(trs, cnt + 1);
      trs[cnt] = tr;
      cnt++;
   }

   if(cnt < PeriodoATR) return(false);

   // media dos ultimos PeriodoATR TRs (do mais recente ao mais antigo)
   double soma = 0;
   for(int j = 0; j < PeriodoATR; j++)
      soma += trs[j];
   atrOntem = soma / PeriodoATR;

   // ---- LIMITE DE SANIDADE (o backtest Python usa este mesmo clip)
   // Sem isso, um gap grande no dia anterior infla o ATR e o stop/trailing
   // viram absurdos (ex.: ATR 2.800 -> stop 2.800 pts, trailing 840 pts).
   double atrBruto = atrOntem;
   if(atrOntem < ATRMinimo) atrOntem = ATRMinimo;
   if(atrOntem > ATRMaximo) atrOntem = ATRMaximo;

   PrintFormat("ATR14 (%s) [%s]: %.0f pts (bruto %.0f) | base %s",
               _Symbol, EnumToString(_Period), atrOntem, atrBruto,
               TimeToString(b[k].time, TIME_DATE));
   return(true);
}

//+------------------------------------------------------------------+
//| Arredonda para multiplo de 5 (tick do WIN)                       |
//+------------------------------------------------------------------+
double Tick5(double preco)
{
   return(NormalizeDouble(MathRound(preco / 5.0) * 5.0, _Digits));
}

//+------------------------------------------------------------------+
//| MA de N candles fechados                                         |
//+------------------------------------------------------------------+
double MediaMovel(int periodo)
{
   double closes[];
   ArraySetAsSeries(closes, true);
   int n = CopyClose(_Symbol, _Period, 0, periodo + 2, closes);
   if(n < periodo)
      return(0.0);

   double soma = 0.0;
   for(int i = 1; i <= periodo; i++)
      soma += closes[i];
   return(soma / periodo);
}

//+------------------------------------------------------------------+
//| Posicao aberta deste EA?                                         |
//+------------------------------------------------------------------+
bool TemPosicao()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == MagicNumber)
         return(true);
   }
   return(false);
}

double PosicaoLucroPontos()
{
   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) == _Symbol &&
         PositionGetInteger(POSITION_MAGIC) == MagicNumber)
      {
         double abertura = PositionGetDouble(POSITION_PRICE_OPEN);
         double atual   = PositionGetDouble(POSITION_PRICE_CURRENT);
         long   tipo    = PositionGetInteger(POSITION_TYPE);
         double pts = (tipo == POSITION_TYPE_BUY) ? (atual - abertura) : (abertura - atual);
         return(pts);
      }
   }
   return(0.0);
}

//+------------------------------------------------------------------+
//| Novo dia: reseta contadores e recalcula o pivo + ATR             |
//+------------------------------------------------------------------+
void VerificarNovoDia()
{
   MqlDateTime agora;
   TimeToStruct(TimeCurrent(), agora);
   datetime hoje = StringToTime(StringFormat("%04d.%02d.%02d", agora.year, agora.mon, agora.day));

   if(diaAtual != hoje)
   {
      diaAtual = hoje;
      tradesHoje = 0;
      CalcularPivot();
      CalcularATR();
   }
}

//+------------------------------------------------------------------+
//| Fecha a posicao                                                  |
//+------------------------------------------------------------------+
void Fechar(string motivo)
{
   double pts = PosicaoLucroPontos();
   if(ModoPaper())
   {
      Print("[PAPER] fecharia posicao - ", motivo, " | pts=", DoubleToString(pts, 1));
      return;
   }

   if(!trade.PositionClose(_Symbol))
      Notificar("ERRO ao fechar: " + trade.ResultRetcodeDescription());
   else
      Notificar(StringFormat("SAIDA %s (%s) | %+.0f pts | R$ %+.2f",
                             _Symbol, motivo, pts, pts * 0.20 * QtdContratos));

   trailStopAtual = 0.0;
   trailExtremo   = 0.0;
   trailTicket    = 0;
}

//+------------------------------------------------------------------+
//| Trailing stop: move o stop acompanhando o extremo                 |
//+------------------------------------------------------------------+
void GerirTrailing()
{
   if(!UsarTrailing || TrailATR <= 0 || atrOntem <= 0) return;

   double trailDist = TrailATR * atrOntem;

   for(int i = PositionsTotal() - 1; i >= 0; i--)
   {
      ulong ticket = PositionGetTicket(i);
      if(ticket == 0) continue;
      if(PositionGetString(POSITION_SYMBOL) != _Symbol) continue;
      if(PositionGetInteger(POSITION_MAGIC) != MagicNumber) continue;

      long   tipo     = PositionGetInteger(POSITION_TYPE);
      double abertura = PositionGetDouble(POSITION_PRICE_OPEN);
      double stopAtual= PositionGetDouble(POSITION_SL);
      double tpAtual  = PositionGetDouble(POSITION_TP);
      double bid      = SymbolInfoDouble(_Symbol, SYMBOL_BID);
      double ask      = SymbolInfoDouble(_Symbol, SYMBOL_ASK);

      if(trailTicket != ticket)
      {
         trailTicket   = ticket;
         trailStopAtual= stopAtual;
         trailExtremo  = (tipo == POSITION_TYPE_BUY) ? bid : ask;
      }

      double novoStop = 0.0;
      if(tipo == POSITION_TYPE_BUY)
      {
         trailExtremo = MathMax(trailExtremo, bid);
         novoStop = Tick5(trailExtremo - trailDist);
         if(novoStop > trailStopAtual && novoStop < bid)
         {
            if(trade.PositionModify(ticket, novoStop, tpAtual))
            {
               PrintFormat("TRAILING comprado: stop %.0f -> %.0f (extremo %.0f)",
                           trailStopAtual, novoStop, trailExtremo);
               trailStopAtual = novoStop;
            }
         }
      }
      else
      {
         trailExtremo = MathMin(trailExtremo, ask);
         novoStop = Tick5(trailExtremo + trailDist);
         if(novoStop < trailStopAtual && novoStop > ask)
         {
            if(trade.PositionModify(ticket, novoStop, tpAtual))
            {
               PrintFormat("TRAILING vendido: stop %.0f -> %.0f (extremo %.0f)",
                           trailStopAtual, novoStop, trailExtremo);
               trailStopAtual = novoStop;
            }
         }
      }
      break;
   }
}

//+------------------------------------------------------------------+
//| Zeragem de fim de dia                                            |
//+------------------------------------------------------------------+
void ZeragemFinal()
{
   if(!TemPosicao()) return;
   Print("ZERAGEM de fim de dia");
   Fechar("zeragem final");
}

//+------------------------------------------------------------------+
void OnTick()
{
   VerificarNovoDia();

   datetime agoraT = TimeCurrent();
   int hAgora = HoraServidor(agoraT);

   // 1) gestao de posicao aberta
   if(TemPosicao())
   {
      if(hAgora >= HoraZeragem)
      {
         ZeragemFinal();
         return;
      }

      GerirTrailing();
      return;
   }

   // 2) fora da janela: nada a fazer
   if(hAgora < HoraInicio || hAgora >= HoraFim) return;
   if(tradesHoje >= MaxTradesDia) return;
   if(pp <= 0)
   {
      CalcularPivot();
      if(pp <= 0) return;
      Notificar(StringFormat("PivotEA_ATR pivo recuperado %s | PP=%.0f", _Symbol, pp));
   }
   if(atrOntem <= 0)
   {
      CalcularATR();
      if(atrOntem <= 0)
      {
         atrOntem = 200.0;   // fallback: mediana historica do ATR no WIN
         Print("ATR indisponivel -> usando fallback de 200 pts");
      }
   }

   // 3) avalia uma vez por candle fechado
   datetime horaBarra = iTime(_Symbol, _Period, 0);
   if(horaBarra == ultimaBarraAvaliada) return;

   if(LogDiagnostico && cBarras < 5)
      PrintFormat("DIAG: barra %s | PP=%.0f | ATR=%.0f | hora=%d | janela %d-%d",
                  TimeToString(horaBarra, TIME_DATE|TIME_MINUTES), pp, atrOntem,
                  hAgora, HoraInicio, HoraFim);

   MqlRates barra[];
   ArraySetAsSeries(barra, true);
   if(CopyRates(_Symbol, _Period, 1, 1, barra) < 1) return;

   ultimaBarraAvaliada = horaBarra;

   double cH = barra[0].high, cL = barra[0].low, cC = barra[0].close;
   cBarras++;

   double maDiag = MediaMovel(PeriodoMA);
   if(hDiag != INVALID_HANDLE && cBarras <= 3000)
      FileWrite(hDiag, TimeToString(barra[0].time, TIME_DATE),
                TimeToString(barra[0].time, TIME_MINUTES),
                DoubleToString(pp, 0), DoubleToString(atrOntem, 0),
                DoubleToString(cH, 0), DoubleToString(cL, 0), DoubleToString(cC, 0),
                DoubleToString(maDiag, 0),
                (cL <= pp && cH >= pp) ? "TOCOU" : "sem_toque");

   if(!(cL <= pp && cH >= pp))
   {
      if(LogDiagnostico)
         PrintFormat("SEM TOQUE %s %s | candle H=%.0f L=%.0f | PP=%.0f",
                     TimeToString(barra[0].time, TIME_DATE|TIME_MINUTES), _Symbol, cH, cL, pp);
      return;
   }

   double ma = MediaMovel(PeriodoMA);
   if(ma <= 0) return;

   int lado = 0;
   if(cC > pp && ma >= pp + KAfast)       lado = 1;
   else if(cC < pp && ma <= pp - KAfast)  lado = -1;

   cToques++;
   if(lado == 0)
   {
      if(LogDiagnostico)
         PrintFormat("TOQUE sem contexto: close=%.0f pp=%.0f ma=%.0f (k=%.0f)", cC, pp, ma, KAfast);
      return;
   }
   cSinais++;

   // 4) entrada na ABERTURA do candle seguinte (sem look-ahead)
   double entrada = Tick5(barra[0].close);  // aproximacao: abertura do proximo
   double stopDist = StopATR * atrOntem;
   double stop    = Tick5(entrada - lado * stopDist);
   double alvo    = AlvoR1S1 ? Tick5(lado > 0 ? r1 : s1) : Tick5(ma);

   double ask = SymbolInfoDouble(_Symbol, SYMBOL_ASK);
   double bid = SymbolInfoDouble(_Symbol, SYMBOL_BID);

   PrintFormat("SINAL %s @ %.0f | stop %.0f (%.0f pts) | alvo %.0f | ATR=%.0f | ask=%.0f bid=%.0f",
               (lado > 0 ? "COMPRA" : "VENDA"), entrada, stop, stopDist, alvo, atrOntem, ask, bid);

   tradesHoje++;

   if(ModoPaper())
   {
      cPaperBlock++;
      Print("[PAPER] ordem NAO enviada (InPaper=true). Mude para FALSE para o backtest operar.");
      return;
   }

   bool ok = false;
   if(lado > 0) ok = trade.Buy(QtdContratos, _Symbol, ask, stop, alvo, "PivotMonteiroATR");
   else         ok = trade.Sell(QtdContratos, _Symbol, bid, stop, alvo, "PivotMonteiroATR");

   if(!ok)
   {
      cOrdensErro++;
      Notificar(StringFormat("ORDEM REJEITADA %s: %s", _Symbol,
                             trade.ResultRetcodeDescription()));
      tradesHoje--;
   }
   else
   {
      cOrdensOk++;
      Notificar(StringFormat("ENTRADA %s %s @ %.0f | stop %.0f | alvo %.0f",
                             (lado > 0 ? "COMPRA" : "VENDA"), _Symbol,
                             entrada, stop, alvo));
      trailTicket = 0;
   }
}
//+------------------------------------------------------------------+
