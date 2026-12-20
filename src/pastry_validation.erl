
-module(pastry_validation).

-export([run/1, run/2]).

-define(ID_SPACE, 65536).
-define(REQUEST_TIMEOUT, 5000).

%% Test keys cover boundaries, small values, middle values,
%% large values, and values near the end of the ID space.
default_keys() ->
    [
        0, 1, 2, 3, 7, 15, 31, 63,
        99, 127, 255, 256, 511, 1023,
        1024, 2048, 4095, 4096, 8191,
        8192, 16383, 16384, 32767,
        32768, 49151, 65534, 65535
    ].

run(Pids) ->
    run(Pids, default_keys()).

run(Pids, Keys)
    when is_map(Pids), is_list(Keys) ->

    LivePids = maps:filter(
        fun(_Id, Pid) ->
            is_process_alive(Pid)
        end,
        Pids
    ),

    NodeIds = lists:sort(maps:keys(LivePids)),

    ValidKeys = [
        Key
        || Key <- Keys,
           is_integer(Key),
           Key >= 0,
           Key < ?ID_SPACE
    ],

    io:format("~n====================================~n"),
    io:format("     ARBITRARY-KEY ROUTING TEST~n"),
    io:format("====================================~n"),
    io:format("Live peers: ~p~n", [length(NodeIds)]),
    io:format("Test keys: ~p~n", [length(ValidKeys)]),
    io:format(
        "Expected tests: ~p~n",
        [length(NodeIds) * length(ValidKeys)]
    ),

    Results = [
        test_one_route(
            SourceId,
            maps:get(SourceId, LivePids),
            Key,
            NodeIds
        )
        || SourceId <- NodeIds,
           Key <- ValidKeys
    ],

    Passed = length([
        ok
        || {ok, _Source, _Key, _Expected, _Actual, _Hops} <- Results
    ]),

    Failed = length([
        failed
        || {failed, _Source, _Key, _Expected, _Actual, _Hops} <- Results
    ]),

    Timeouts = length([
        timeout
        || {timeout, _Source, _Key, _Expected} <- Results
    ]),

    Total = length(Results),

    Rate = case Total of
        0 -> 0.0;
        _ -> Passed * 100 / Total
    end,

    SuccessfulHops = [
        Hops
        || {ok, _, _, _, _, Hops} <- Results
    ],

    AverageHops = case SuccessfulHops of
        [] -> 0.0;
        _ -> lists:sum(SuccessfulHops) / length(SuccessfulHops)
    end,

    io:format("~nROUTING VALIDATION RESULTS~n"),
    io:format("------------------------------------~n"),
    io:format("Total tests: ~p~n", [Total]),
    io:format("Correct destinations: ~p~n", [Passed]),
    io:format("Incorrect destinations: ~p~n", [Failed]),
    io:format("Timeouts: ~p~n", [Timeouts]),
    io:format("Correctness rate: ~.2f%~n", [Rate]),
    io:format("Average hops for correct routes: ~.3f~n", [AverageHops]),

    case Failed + Timeouts of
        0 ->
            io:format("ROUTING VALIDATION PASSED.~n");
        _ ->
            io:format("ROUTING VALIDATION FAILED. Inspect mismatches below.~n")
    end,

    io:format("------------------------------------~n"),

    {ok, #{
        total => Total,
        passed => Passed,
        failed => Failed,
        timeouts => Timeouts,
        correctness_rate => Rate,
        average_hops => AverageHops,
        details => Results
    }}.


test_one_route(SourceId, SourcePid, Key, NodeIds) ->

    Expected = closest_live_node(Key, NodeIds),
    Ref = make_ref(),

    SourcePid ! {
        route,
        self(),
        Ref,
        Key,
        "Arbitrary key validation"
    },

    receive

        {route_result, Ref, {delivered, Actual, _Payload}, Hops} ->

            case Actual =:= Expected of
                true ->
                    io:format(
                        "PASS source=~p key=~p expected=~p actual=~p hops=~p~n",
                        [SourceId, Key, Expected, Actual, Hops]
                    ),
                    {ok, SourceId, Key, Expected, Actual, Hops};

                false ->
                    io:format(
                        "FAIL source=~p key=~p expected=~p actual=~p hops=~p~n",
                        [SourceId, Key, Expected, Actual, Hops]
                    ),
                    {failed, SourceId, Key, Expected, Actual, Hops}
            end;

        {route_result, Ref, Error, Hops} ->
            io:format(
                "FAIL source=~p key=~p expected=~p error=~p hops=~p~n",
                [SourceId, Key, Expected, Error, Hops]
            ),
            {failed, SourceId, Key, Expected, Error, Hops}

    after ?REQUEST_TIMEOUT ->
        io:format(
            "TIMEOUT source=~p key=~p expected=~p~n",
            [SourceId, Key, Expected]
        ),
        {timeout, SourceId, Key, Expected}
    end.



closest_live_node(Key, NodeIds) ->
    hd(
        lists:sort(
            fun(A, B) ->
                DistanceA = circular_distance(Key, A),
                DistanceB = circular_distance(Key, B),

                case DistanceA =:= DistanceB of
                    true -> A < B;
                    false -> DistanceA < DistanceB
                end
            end,
            NodeIds
        )
    ).

circular_distance(A, B) ->
    Difference = abs(A - B),
    min(Difference, ?ID_SPACE - Difference).
