-module(pastry_metrics).

-export([
    average_hops/1,
    total_hops/1,
    success_rate/2,
    successful_requests/1,
    failed_requests/1,
    maximum_hops/1,
    minimum_hops/1
]).

%% ============================================================
%% AVERAGE HOPS
%% ============================================================

average_hops([]) ->
    0.0;

average_hops(HopCounts) ->
    total_hops(HopCounts) / length(HopCounts).

%% ============================================================
%% TOTAL HOPS
%% ============================================================

total_hops(HopCounts) ->
    lists:sum(HopCounts).

%% ============================================================
%% SUCCESSFUL REQUESTS
%% ============================================================

successful_requests(Results) ->

    length([
        Hops
        || {success, Hops} <- Results
    ]).

%% ============================================================
%% FAILED REQUESTS
%% ============================================================

failed_requests(Results) ->

    length([
        Result
        || Result = {failure, _Hops} <- Results
    ]).

%% ============================================================
%% SUCCESS RATE
%% ============================================================

success_rate(_Successful, 0) ->
    0.0;

success_rate(Successful, Total) ->
    Successful * 100 / Total.

%% ============================================================
%% MAXIMUM HOPS
%% ============================================================

maximum_hops([]) ->
    0;

maximum_hops(HopCounts) ->
    lists:max(HopCounts).

%% ============================================================
%% MINIMUM HOPS
%% ============================================================

minimum_hops([]) ->
    0;

minimum_hops(HopCounts) ->
    lists:min(HopCounts).