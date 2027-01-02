%% Test both possible durable prefixes around each atomic append.
A={'Request',1,1,2,7}, Back={'Request',2,1,3,21}, Short={'Request',3,1,2,73},
D='Debit', C='Credit', F='Refund',
'OutOfOrder'=M:deliver(B,A,C),
'OutOfOrder'=M:deliver(B,Back,F),
Plans=[
    {A,D,'Crediting',[{93,7},{100,0},{100,0}]},
    {Back,D,'Crediting',[{72,28},{100,0},{100,0}]},
    {Short,D,'Rejected',[{72,28},{100,0},{100,0}]},
    {A,C,'Done',[{72,21},{107,0},{100,0}]},
    {Back,C,'Refunding',[{72,21},{107,0},{100,0}]},
    {Back,F,'Compensated',[{93,0},{107,0},{100,0}]}
],
Replay=fun({Req,Step,Phase,Stock},{Rows,Book}) ->
    N=length(Rows),
    {some,Step}=M:retry(Book,Req),
    {'Applied',Proposal}=M:deliver(Book,Req,Step),
    %% Lost before commit. Discard proposal and retry from unchanged head.
    {some,Before}=M:recover(Rows,N),
    Book=Before,
    {'Applied',Proposal}=M:deliver(Before,Req,Step),
    %% Lost after commit. Retry from the next head without an acknowledgement.
    Next=Rows++[{N+1,Req,Step}],
    {some,Restored}=M:recover(Next,N+1),
    Proposal=Restored,
    {some,Phase}=M:status(Restored,element(2,Req)),
    Stock=[At(Restored,I)||I<-[1,2,3]],
    300=lists:sum([X+Y||{X,Y}<-Stock]),
    {'Duplicate',Phase}=M:deliver(Restored,Req,Step),
    none=M:recover(Next++[{N+2,Req,Step}],N+2),
    {Next,Restored}
end,
{Journal,Final}=lists:foldl(Replay,{[],B},Plans),
%% Duplicate and reverse acknowledgements. Consult the journal for each retry.
lists:foreach(fun({_,Req,Step}) ->
    {some,Final}=M:recover(Journal,6),
    {some,Current}=M:status(Final,element(2,Req)),
    {'Duplicate',Current}=M:deliver(Final,Req,Step),
    none=M:retry(Final,Req)
end,lists:reverse(Journal)++Journal),
%% The minimal missing-dedup control would apply this credit twice.
{some,Seven}=M:recover([{1,A,D},{2,A,C}],2),
{'Duplicate','Done'}=M:deliver(Seven,A,C),
{93,0}=At(Seven,1), {107,0}=At(Seven,2),
ok
